import AppKit
import SwiftUI
import BrattyTokens
@testable import BrattyUI

// The `[brand]` checks of `--settings` (called from checkAppIcons): the mark, its one-shot
// animation, the About window and the accent's contrast.

/// OKLab distance of two sRGB hex colors.
private func distance(_ a: UInt32, _ b: UInt32) -> Double {
    func lab(_ v: UInt32) -> [Double] {
        let r = srgbToLinear[Int(v >> 16 & 0xFF)], g = srgbToLinear[Int(v >> 8 & 0xFF)], b = srgbToLinear[Int(v & 0xFF)]
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return [0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s]
    }
    return zip(lab(a), lab(b)).map { ($0 - $1) * ($0 - $1) }.reduce(0, +).squareRoot()
}

/// `top` at `alpha` over `bottom`.
private func over(_ top: UInt32, _ alpha: Double, _ bottom: UInt32) -> UInt32 {
    [16, 8, 0].reduce(0) { out, shift in
        let t = Double(top >> shift & 0xFF), b = Double(bottom >> shift & 0xFF)
        return out | UInt32((t * alpha + b * (1 - alpha)).rounded()) << shift
    }
}

private func animationKeys(_ layer: CALayer) -> [String] {
    (layer.animationKeys() ?? []) + (layer.sublayers ?? []).flatMap(animationKeys)
}

@MainActor
func checkBrand(_ r: Report, _ c: BrattyController) async {
    typealias C = BrattyTokens.Colors
    // The built-in tokens (no theme loaded); `--theme` checks the themed ones.
    BrattyTokens.ChromeTheme.shared.replace(light: nil, dark: nil)
    for dark in [false, true] {
        let side = dark ? "dark" : "light"
        let accent = C.accent.resolved(dark: dark).hex
        let surfaces = [C.windowBackground, C.sidebarBackground, C.elevatedBackground].map { $0.resolved(dark: dark).hex }
        let pill = C.rowSelected.resolved(dark: dark)
        let all = surfaces + surfaces.prefix(2).map { over(pill.hex, Double(pill.alpha), $0) }
        let worst = all.map { wcagRatio(lum(accent), lum($0)) }.min()!
        r.check("[brand] the \(side) accent is AA on every surface and on the selected pill", worst >= 4.5, "\(hex(accent)) \(worst)")
        let on = wcagRatio(lum(C.onAccent.resolved(dark: dark).hex), lum(accent))
        r.check("[brand] \(side) text on the accent is AA", on >= 4.5, "\(on)")
        let red = accent >> 16 & 0xFF, green = accent >> 8 & 0xFF, blue = accent & 0xFF
        r.check("[brand] the \(side) accent is a raspberry", red > blue && blue > green, hex(accent))
        for (name, token) in [("needs input", C.stateNeedsInput), ("error", C.stateFailed), ("done", C.stateDone)] {
            let d = distance(accent, token.resolved(dark: dark).hex)
            r.check("[brand] \(side) \(name) stays distinct from the accent", d >= 0.06, "\(d)")
        }
    }

    let renderer = ImageRenderer(content: BrattyMark().frame(width: 312, height: 340).environment(\.colorScheme, .light))
    renderer.scale = 1
    if let image = renderer.cgImage {
        let rep = NSBitmapImageRep(cgImage: image)
        func at(_ x: Int, _ y: Int) -> NSColor { rep.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)! }
        r.check("[brand] the mark renders: cursor eye, tongue, clear corner",
                at(229, 100).alphaComponent > 0.9 && at(229, 100).redComponent < 0.2
                && at(180, 295).alphaComponent > 0.9 && at(180, 295).redComponent > 0.8 && at(10, 10).alphaComponent < 0.05,
                "\(at(229, 100)) \(at(180, 295)) \(at(10, 10))")
    } else {
        r.check("[brand] the mark renders: cursor eye, tongue, clear corner", false, "no image")
    }

    let player = MarkPlayer()
    r.check("[brand] a new mark is at rest and runs nothing", player.atRest && !player.running)
    player.play(reduceMotion: true, lowPower: false)
    r.check("[brand] Reduce Motion: nothing plays", player.atRest && !player.running)
    player.play(reduceMotion: false, lowPower: true)
    r.check("[brand] Low Power Mode: nothing plays", player.atRest && !player.running)
    player.play(reduceMotion: false, lowPower: false)
    r.check("[brand] otherwise it plays", player.running)
    let ended = await waitFor(4) { !player.running }
    r.check("[brand] the animation ends by itself, at rest", ended && player.atRest)
    player.play(reduceMotion: false, lowPower: false)
    player.stop()
    r.check("[brand] stop leaves it at rest", player.atRest && !player.running)

    let host = NSHostingView(rootView: BrattyMark(animated: true).frame(width: 96, height: 105))
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 96, height: 105), styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    await sleepMs(2500)
    let keys = host.layer.map(animationKeys) ?? []
    r.check("[brand] no layer animation is left after the animated mark", keys.isEmpty, "\(keys)")
    window.contentView = nil

    c.showAbout()
    r.check("[brand] the About window exists and is titled", c.aboutWindow?.title == "About Bratty")
    r.check("[brand] About links to the repository, licenses and credits",
            AboutView.links.map(\.title) == ["Repository", "License", "Third-party notices", "Credits"]
            && AboutView.links.allSatisfy { $0.url.isFileURL || $0.url.absoluteString.hasPrefix("https://github.com/w159/bratty") })
}
