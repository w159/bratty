import AppKit
import IOSurface
@testable import BrattyUI

// `bratty-apptest --images`: the vendored Ghostty draws Kitty graphics protocol images (no iTerm2 OSC 1337,
// no Sixel). A pane's program emits a solid blue 64x64 RGB image, chunked (m=1), and the frame is read
// back from the layer's IOSurface as GpuIdle does: the blue must be on screen, still there after the
// idle release (scripts/ghostty.patch, 3 s) and a redraw, and the terminal must answer a=q with OK.

private let idleRelease = 3600  // ms: the patch's 3 s, plus a margin
private let side = 64

/// Pane program: what is appended to `<BRATTY_SINK_DIR>/<pane>.out` is printed in the pane, and what the
/// terminal sends back (query answers) is written to `<pane>.bin`.
private func imagePaneProgram(_ dir: URL) -> String {
    let f = dir.appendingPathComponent("image-pane.sh")
    try? """
    #!/bin/sh
    out="$BRATTY_SINK_DIR/$BRATTY_PANE_ID.out"
    : > "$out"
    : > "$BRATTY_SINK_DIR/$BRATTY_PANE_ID.bin"
    stty raw -echo
    tail -f "$out" &
    T=$!
    trap 'kill $T' EXIT HUP TERM
    touch "$BRATTY_SINK_DIR/$BRATTY_PANE_ID.ready"
    cat > "$BRATTY_SINK_DIR/$BRATTY_PANE_ID.bin"
    """.write(to: f, atomically: true, encoding: .utf8)
    chmod(f.path, 0o755)
    return f.path
}

@MainActor
private func emit(_ p: Pane, _ text: String) {
    let f = sinks.dir.appendingPathComponent("\(p.id).out")
    if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
}

/// A solid blue `side` x `side` image, direct transmission, 24-bit RGB, in chunks of 4096 characters.
private func kittyImage(id: Int) -> String {
    let rgb = Data((0 ..< side * side).flatMap { _ in [UInt8(0), 0, 255] })
    let chars = Array(rgb.base64EncodedString())
    let chunks = stride(from: 0, to: chars.count, by: 4096).map { String(chars[$0 ..< min($0 + 4096, chars.count)]) }
    var out = ""
    for (i, chunk) in chunks.enumerated() {
        let more = i < chunks.count - 1 ? 1 : 0
        let head = i == 0 ? "a=T,f=24,s=\(side),v=\(side),i=\(id),m=\(more)" : "m=\(more)"
        out += "\u{1b}_G\(head);\(chunk)\u{1b}\\"
    }
    return out
}

/// The frame on screen: the layer's IOSurface (nil when the layer has none).
@MainActor
private func frame(_ p: Pane) -> IOSurfaceRef? {
    guard let contents = p.surface.layer?.contents else { return nil }
    return unsafeBitCast(contents as AnyObject, to: IOSurfaceRef.self)
}

/// Pure-blue pixels of the pane's frame (BGRA, as Ghostty's Metal renderer draws it); nil when unreadable.
@MainActor
private func blue(_ p: Pane) -> Int? {
    guard let s = frame(p), IOSurfaceGetPixelFormat(s) == 0x42475241 /* 'BGRA' */ else { return nil }
    IOSurfaceLock(s, .readOnly, nil)
    defer { IOSurfaceUnlock(s, .readOnly, nil) }
    let w = IOSurfaceGetWidth(s), h = IOSurfaceGetHeight(s), row = IOSurfaceGetBytesPerRow(s)
    let base = IOSurfaceGetBaseAddress(s).assumingMemoryBound(to: UInt8.self)
    var n = 0
    for y in 0 ..< h {
        let line = base + y * row
        for x in 0 ..< w where line[x * 4] > 200 && line[x * 4 + 1] < 60 && line[x * 4 + 2] < 60 { n += 1 }
    }
    return n
}

@MainActor
func runImages() async -> Int32 {
    let r = Report()
    let c = makeController()
    let prog = imagePaneProgram(URL(fileURLWithPath: env["BRATTY_STATE_DIR"]!))
    r.section = "images"
    for w in c.model.workspaces { c.closeWorkspace(w) }  // (makes a fresh one; replaced below)
    let ws = c.newWorkspace(program: prog)
    for w in c.model.workspaces where w !== ws { c.closeWorkspace(w) }
    let p = ws.panes[0]
    guard await sinks.waitReady(p.id) else { r.check("the pane runs the image program", false); return finish(r, c) }
    // Not focused (the window is not key in headless runs): the pane may release its GPU resources.
    p.surface.focusDidChange(false)
    emit(p, "ready\r\n")
    _ = await waitFor(3) { frame(p) != nil }
    r.check("(setup) the pane has drawn a frame we can read", blue(p) != nil, "\(String(describing: blue(p)))")
    let before = blue(p) ?? -1
    r.check("(setup) no blue on screen yet", before == 0, "\(before)")

    // The query: an image id is required, the answer is OK.
    emit(p, "\u{1b}_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\u{1b}\\")
    r.check("the terminal answers a Kitty graphics query with OK",
            await sinks.wait(p.id, contains: "\u{1b}_Gi=31;OK\u{1b}\\"), sinks.text(p.id))

    // Draw: transmit and display at the cursor, in 4 chunks.
    let command = kittyImage(id: 7)
    emit(p, command)
    let expected = side * side
    let drawn = await waitFor(3) { (blue(p) ?? 0) >= expected * 3 / 4 }
    let shown = blue(p) ?? -1
    r.check("a chunked Kitty image (\(command.utf8.count) bytes) is on screen: \(side)x\(side) blue pixels", drawn, "blue \(shown) of \(expected)")
    r.check("...and it was answered OK", await sinks.wait(p.id, contains: "\u{1b}_Gi=7;OK\u{1b}\\"), sinks.text(p.id))

    // The idle release keeps the frame; a redraw after it still has the image.
    await sleepMs(idleRelease)
    let idle = blue(p) ?? -1
    r.check("after the 3 s idle release the frame still shows the image", idle == shown, "\(idle) vs \(shown)")
    emit(p, "after idle\r\n")
    await sleepMs(800)  // the text draws a new frame on a rebuilt swap chain
    let redrawn = blue(p) ?? -1
    r.check("a redraw after the release still draws the image", redrawn >= expected * 3 / 4 && redrawn <= expected * 5 / 4,
            "blue \(redrawn) of \(expected) (before \(shown))")
    return finish(r, c)
}
