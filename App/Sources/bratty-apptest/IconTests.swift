import AppKit
import SwiftUI
@testable import BrattyUI

// The app icons: the builder (`--icon-build`, run by assets/make-icns.sh), the `[app-icon]`
// checks of `--settings`, and `--icon-shots [D]`.

private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
private let assets = repo.appendingPathComponent("assets")
private let iconDir = assets.appendingPathComponent("icons")

/// The colors of assets/icon.svg, which is the default: tile top / bottom, face, tongue, tongue
/// fold. Every variant swaps these five; the shape is the same in all.
private let base = ["#2E2140", "#17121F", "#FFF4E8", "#FF3D71", "#C41F50"]
private let palettes: [(id: String, colors: [String])] = [
    ("bratty", base),
    ("graphite", ["#3F434A", "#25272C", "#FFF4E8", "#FF3D71", "#C41F50"]),
    ("midnight", ["#101216", "#000000", "#FFF4E8", "#FF3D71", "#C41F50"]),
    ("forest", ["#1F4D36", "#112F20", "#FFF4E8", "#FF6B92", "#C41F50"]),
    ("ember", ["#8A2E1B", "#55180E", "#FFF4E8", "#FFB454", "#D98A24"]),
    ("blush", ["#E0245A", "#C41F50", "#FFF4E8", "#17121F", "#2E2140"]),
]

private func variantSVG(_ source: String, _ colors: [String]) -> String {
    // Through placeholders: a new color may equal another base color.
    let marked = base.enumerated().reduce(source) { $0.replacingOccurrences(of: $1.element, with: "@\($1.offset)@") }
    return colors.enumerated().reduce(marked) { $0.replacingOccurrences(of: "@\($1.offset)@", with: $1.element) }
}

private func bitmap(_ px: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    draw(ctx)
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}

private func writePNG(_ image: CGImage, _ url: URL) throws {
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
}

@MainActor
func runIconBuild() -> Int32 {
    do {
        let source = try String(contentsOf: assets.appendingPathComponent("icon.svg"), encoding: .utf8)
        let fm = FileManager.default
        try fm.createDirectory(at: iconDir, withIntermediateDirectories: true)
        for p in palettes {
            let svg = variantSVG(source, p.colors)
            try svg.write(to: iconDir.appendingPathComponent("\(p.id).svg"), atomically: true, encoding: .utf8)
            guard let image = NSImage(data: Data(svg.utf8)) else { print("FAIL  cannot read \(p.id).svg"); return 1 }
            let flat = bitmap(1024) { _ in image.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024)) }
            // The drop shadow is added here: CoreSVG has no filters.
            let master = bitmap(1024) { ctx in
                ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.28))
                ctx.draw(flat, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
            }
            func scaled(_ px: Int) -> CGImage { bitmap(px) { $0.draw(master, in: CGRect(x: 0, y: 0, width: px, height: px)) } }
            try writePNG(scaled(512), iconDir.appendingPathComponent("\(p.id).png"))
            guard p.id == AppIcons.defaultID else { continue }
            let set = fm.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
            try? fm.removeItem(at: set)
            try fm.createDirectory(at: set, withIntermediateDirectories: true)
            for size in [16, 32, 128, 256, 512] {
                try writePNG(scaled(size), set.appendingPathComponent("icon_\(size)x\(size).png"))
                try writePNG(scaled(size * 2), set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
            }
            let tool = Process()
            tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
            tool.arguments = ["-c", "icns", set.path, "-o", assets.appendingPathComponent("AppIcon.icns").path]
            try tool.run()
            tool.waitUntilExit()
            guard tool.terminationStatus == 0 else { print("FAIL  iconutil"); return 1 }
        }
        print("PASS  icons written to \(iconDir.path)")
        return 0
    } catch {
        print("FAIL  \(error)")
        return 1
    }
}

/// sRGB components of a pixel, x / y in the 1024 artboard (top-left origin).
private func pixel(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> NSColor {
    rep.colorAt(x: x * rep.pixelsWide / 1024, y: y * rep.pixelsHigh / 1024)!.usingColorSpace(.sRGB)!
}

private func contrast(_ a: NSColor, _ b: NSColor) -> Double {
    func lum(_ c: NSColor) -> Double {
        let l = [c.redComponent, c.greenComponent, c.blueComponent].map { v -> Double in
            v <= 0.04045 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
    }
    let (x, y) = (lum(a), lum(b))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

/// Mean luma of the opaque pixels of the largest representation.
private func averageLuma(_ url: URL) -> Double {
    guard let image = NSImage(contentsOf: url) else { return 1 }
    let rep = NSBitmapImageRep(cgImage: bitmap(256) { _ in image.draw(in: NSRect(x: 0, y: 0, width: 256, height: 256)) })
    var sum = 0.0, n = 0.0
    for x in 0..<256 {
        for y in 0..<256 {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.9 else { continue }
            sum += 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
            n += 1
        }
    }
    return n > 0 ? sum / n : 1
}

@MainActor
private func accessibilityLabels(_ element: Any, _ depth: Int = 0) -> [String] {
    // SwiftUI's nodes answer these without declaring NSAccessibilityProtocol.
    guard depth < 30, let e = element as? NSObject else { return [] }
    func get(_ name: String) -> Any? {
        e.responds(to: Selector((name))) ? e.value(forKey: name) : nil
    }
    let own = get("accessibilityRole") as? String == NSAccessibility.Role.button.rawValue
        ? [get("accessibilityLabel") as? String ?? ""] : []
    return own + (get("accessibilityChildren") as? [Any] ?? []).flatMap { accessibilityLabels($0, depth + 1) }
}

@MainActor
private func host(_ model: SettingsModel, dark: Bool) async -> (NSWindow, NSView) {
    let v = NSHostingView(rootView: Form { AppIconSection(model: model) }.formStyle(.grouped).frame(width: 640, height: 280))
    let w = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 640, height: 280), styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.contentView = v
    v.layoutSubtreeIfNeeded()
    await sleepMs(400)
    v.layoutSubtreeIfNeeded()
    return (w, v)
}

@MainActor
func checkAppIcons(_ r: Report, _ c: BrattyController, _ m: SettingsModel) async {
    AppIcons.directory = iconDir
    let ids = AppIcons.all.map(\.id), names = AppIcons.all.map(\.name)
    r.check("[app-icon] six variants with unique ids and names", ids.count == 6 && Set(ids).count == 6 && Set(names).count == 6, "\(ids)")
    r.check("[app-icon] the builder has a palette for every choice", ids == palettes.map(\.id), "\(ids)")
    r.check("[app-icon] the default is bratty", AppIcons.defaultID == "bratty" && c.settings.appIcon == "bratty" && m.appIcon == "bratty")
    let sizes = ids.map { AppIcons.image($0)?.representations.first?.pixelsWide ?? 0 }
    r.check("[app-icon] every variant's resource loads at 512px or more", sizes.allSatisfy { $0 >= 512 }, "\(sizes)")

    var applied: [NSImage?] = []
    let seam = c.applyIconImage
    c.applyIconImage = { applied.append($0) }
    m.chooseAppIcon("forest")
    r.check("[app-icon] choosing a variant applies that variant's image", applied.count == 1
            && applied[0]?.tiffRepresentation != nil && applied[0]?.tiffRepresentation == AppIcons.image("forest")?.tiffRepresentation)
    let reread = BrattySettings(url: c.settings.url).appIcon
    r.check("[app-icon] the choice round-trips through the settings file", reread == "forest", reread)
    m.chooseAppIcon("bratty")
    r.check("[app-icon] choosing the default applies nil", applied.count == 2 && applied[1] == nil)
    c.settings.appIcon = "no-such-icon"
    r.check("[app-icon] an unknown id falls back to the default", BrattySettings(url: c.settings.url).appIcon == "bratty")
    c.settings.appIcon = "classic"
    r.check("[app-icon] a saved Classic choice falls back to the default", BrattySettings(url: c.settings.url).appIcon == "bratty")
    c.settings.appIcon = "navy"
    r.check("[app-icon] a saved Navy choice falls back to the default", BrattySettings(url: c.settings.url).appIcon == "bratty")
    c.settings.appIcon = "bratty"
    c.applyIconImage = seam

    // SwiftUI builds its accessibility tree only once a client asks for it.
    NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    let (window, view) = await host(m, dark: false)
    let labels = accessibilityLabels(view).filter { $0.hasSuffix(" app icon") }
    r.check("[app-icon] the picker has six buttons labelled '<Name> app icon'", labels == names.map { "\($0) app icon" }, "\(labels)")
    window.contentView = nil

    let shipped = averageLuma(assets.appendingPathComponent("AppIcon.icns"))
    r.check("[app-icon] the bundled AppIcon.icns is dark", shipped < 0.4, "\(shipped)")

    for id in ids {
        // Body: above the face, between the prompt and the eye, under the face.
        // Face: the eye, the prompt's point, the middle of the smirk; then the tongue.
        guard let data = try? Data(contentsOf: iconDir.appendingPathComponent("\(id).png")), let rep = NSBitmapImageRep(data: data) else {
            r.check("[app-icon] the \(id) face stands out from its background", false, "no \(id).png")
            continue
        }
        let body = [pixel(rep, 512, 200), pixel(rep, 512, 380), pixel(rep, 400, 840)]
        let face = [pixel(rep, 658, 378), pixel(rep, 436, 378), pixel(rep, 512, 672)]
        let worst = face.flatMap { g in body.map { contrast(g, $0) } }.min()!
        r.check("[app-icon] the \(id) face stands out from its background", worst >= 3, "\(worst)")
        let tongue = body.map { contrast(pixel(rep, 560, 756), $0) }.min()!
        r.check("[app-icon] the \(id) tongue is there", tongue >= 2, "\(tongue)")
    }

    await checkBrand(r, c)
}

@MainActor
func runIconShots(_ dir: URL?) async -> Int32 {
    let dir = dir ?? repo.appendingPathComponent(".atlas/evidence/icon-shots")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    AppIcons.directory = iconDir
    let c = makeController()
    c.openSettings()
    guard let m = c.settingsModel else { return 1 }
    do {
        // Six at 128pt, 2x, on mid gray.
        let w = 6 * 280 + 24, h = 304
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for (i, icon) in AppIcons.all.enumerated() {
            guard let image = AppIcons.image(icon.id)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 1 }
            ctx.draw(image, in: CGRect(x: 24 + i * 280, y: 24, width: 256, height: 256))
        }
        try writePNG(ctx.makeImage()!, dir.appendingPathComponent("icons.png"))
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let (window, v) = await host(m, dark: dark)
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return 1 }
            v.cacheDisplay(in: v.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!
                .write(to: dir.appendingPathComponent("settings-app-icon-\(dark ? "dark" : "light").png"))
            window.contentView = nil
        }
        print("PASS  wrote \(dir.path)")
        return 0
    } catch {
        print("FAIL  \(error)")
        return 1
    }
}
