// Bratty's own surfaces, worked out from the active terminal theme, so panels, editor, preview
// and browser match the terminal. No dependencies beyond Foundation and Observation.
//
// HOW TO USE IT
// - Native views: keep using `BrattyTokens.Colors.*` (`.color` / `.nsColor`). They follow the theme.
//   Layers: set cgColor in `updateLayer` or `viewDidChangeEffectiveAppearance` (both re-run on a theme change).
// - Web content and syntax colors: `BrattyTokens.ChromeTheme.shared.palette(dark:)`, where `dark` is the
//   view's effective appearance; rebuild on `ChromeTheme.didChange`. nil: no theme loaded (tools, tests).

import Foundation

extension BrattyTokens {

    /// The chrome colors of one theme (one side of `light:X,dark:Y`). Every color is 0xRRGGBB, opaque.
    public struct ChromePalette: Equatable, Sendable {

        /// What a theme file (plus the user's color overrides) says.
        public struct Source: Equatable, Sendable {
            public var background: UInt32
            public var foreground: UInt32
            /// The 16 ANSI colors; a missing index falls back to a Nord color.
            public var ansi: [Int: UInt32]
            public var selection: UInt32?
            public var cursor: UInt32?

            public init(background: UInt32, foreground: UInt32, ansi: [Int: UInt32] = [:],
                        selection: UInt32? = nil, cursor: UInt32? = nil) {
                self.background = background
                self.foreground = foreground
                self.ansi = ansi
                self.selection = selection
                self.cursor = cursor
            }
        }

        /// The theme's own lightness (not the macOS appearance).
        public let isDark: Bool

        // Terminal colors as the theme has them (editor, code blocks).
        public let terminalBackground: UInt32
        public let terminalForeground: UInt32
        public let ansi: [UInt32]          // 16
        public let selection: UInt32
        public let cursor: UInt32

        // Surfaces.
        /// Window and content background (the terminal's).
        public let window: UInt32
        public let sidebar: UInt32
        /// Panels and cards on the window.
        public let panel: UInt32
        /// Toasts, fields, popovers.
        public let elevated: UInt32
        public let hover: UInt32
        public let selected: UInt32
        public let hairline: UInt32
        public let strongBorder: UInt32

        /// The six surfaces text is drawn on.
        public var surfaces: [UInt32] { [window, sidebar, panel, elevated, hover, selected] }

        // Text: WCAG 4.5:1 or better on every surface.
        public let textPrimary: UInt32
        public let textSecondary: UInt32
        public let textTertiary: UInt32

        // Color roles. accent and link: 4.5:1 on every surface; the rest 3:1.
        public let accent: UInt32
        /// Text on a fill of `accent`, `info` or `warning`.
        public let onAccent: UInt32
        public let link: UInt32
        public let success: UInt32
        public let warning: UInt32
        public let danger: UInt32
        public let info: UInt32
        /// Six chart series.
        public let chart: [UInt32]
        public let agentClaude: UInt32
        public let agentCodex: UInt32
        public let agentOther: UInt32

        public init(_ s: Source) {
            let bg = s.background
            let dark = BrattyTokens.contrast(0xFFFFFF, bg) >= BrattyTokens.contrast(0x000000, bg)
            let pole: UInt32 = dark ? 0xFFFFFF : 0x000000
            isDark = dark

            let fallback: [UInt32] = [0x3B4252, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x88C0D0, 0xE5E9F0]
            let colors = (0..<16).map { s.ansi[$0] ?? fallback[$0 % 8] }
            ansi = colors
            terminalBackground = bg
            terminalForeground = s.foreground
            selection = s.selection ?? BrattyTokens.mix(bg, s.foreground, 0.2)
            cursor = s.cursor ?? s.foreground

            // Neutral steps between background and foreground, so they keep the theme's hue. A step that
            // would leave no readable text (mid-tone backgrounds) is pulled back.
            func step(_ t: Double) -> UInt32 {
                var t = t
                var c = BrattyTokens.mix(bg, s.foreground, t)
                while t > 0.005, BrattyTokens.contrast(pole, c) < 4.8 {
                    t *= 0.7
                    c = BrattyTokens.mix(bg, s.foreground, t)
                }
                return c
            }
            window = bg
            sidebar = BrattyTokens.shade(bg, by: dark ? -0.022 : -0.018)
            panel = step(0.035)
            elevated = step(0.065)
            hover = step(0.07)
            selected = step(0.12)
            hairline = BrattyTokens.mix(bg, s.foreground, 0.13)
            strongBorder = BrattyTokens.mix(bg, s.foreground, 0.28)
            let on = [window, sidebar, panel, elevated, hover, selected]

            func readable(_ c: UInt32, _ ratio: Double) -> UInt32 { BrattyTokens.readable(c, on: on, ratio: ratio, toward: pole) }
            let primary = readable(s.foreground, 7)
            textPrimary = primary
            textSecondary = readable(BrattyTokens.mix(primary, bg, 0.18), 5.5)
            textTertiary = readable(BrattyTokens.mix(primary, bg, 0.34), 4.5)

            // The theme's blue carries the accent; a theme whose blue is gray uses cyan or magenta.
            let hue = [4, 6, 5].map { colors[$0] }.first { BrattyTokens.chroma($0) > 0.04 } ?? colors[4]
            accent = readable(hue, 4.5)
            link = readable(colors[4], 4.5)
            onAccent = BrattyTokens.contrast(bg, readable(hue, 4.5)) >= 4.5 ? bg : (dark ? 0x000000 : 0xFFFFFF)
            success = readable(colors[2], 3)
            warning = readable(colors[3], 4.5)  // needs-input badges carry text
            danger = readable(colors[1], 3)
            info = readable(colors[6], 4.5)
            chart = [4, 2, 3, 5, 6, 1].map { readable(colors[$0], 3) }
            agentClaude = readable(BrattyTokens.mix(colors[1], colors[3], 0.45), 3)
            agentCodex = readable(colors[2], 3)
            agentOther = readable(colors[5], 3)
        }
    }

    // MARK: - Current theme

    /// The palettes of the active theme. Tokens read them at draw time.
    public final class ChromeTheme: @unchecked Sendable {
        public static let shared = ChromeTheme()
        /// Posted on the main thread after the palettes changed.
        public static let didChange = Notification.Name("bratty.chromeThemeDidChange")

        private let lock = NSLock()
        private var light: ChromePalette?
        private var dark: ChromePalette?

        public func palette(dark isDark: Bool) -> ChromePalette? {
            lock.lock()
            defer { lock.unlock() }
            return isDark ? dark : light
        }

        /// Set both sides (nil: the built-in Nord tokens). False: nothing changed.
        @discardableResult
        public func replace(light newLight: ChromePalette?, dark newDark: ChromePalette?) -> Bool {
            lock.lock()
            let changed = light != newLight || dark != newDark
            light = newLight
            dark = newDark
            lock.unlock()
            if changed {
                ColorOverrides.shared.bump()
                NotificationCenter.default.post(name: Self.didChange, object: nil)
            }
            return changed
        }
    }

    // MARK: - Color math (sRGB hex; mixing and shading in OKLab)

    /// WCAG 2 contrast ratio.
    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    static func luminance(_ hex: UInt32) -> Double {
        let c = linear(hex)
        return 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2
    }

    private static func linear(_ hex: UInt32) -> (Double, Double, Double) {
        func lin(_ v: UInt32) -> Double {
            let x = Double(v & 0xFF) / 255
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return (lin(hex >> 16), lin(hex >> 8), lin(hex))
    }

    private static func oklab(_ hex: UInt32) -> (Double, Double, Double) {
        let (r, g, b) = linear(hex)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    private static func fromOklab(_ c: (Double, Double, Double)) -> UInt32 {
        let l = pow(c.0 + 0.3963377774 * c.1 + 0.2158037573 * c.2, 3)
        let m = pow(c.0 - 0.1055613458 * c.1 - 0.0638541728 * c.2, 3)
        let s = pow(c.0 - 0.0894841775 * c.1 - 1.2914855480 * c.2, 3)
        func gamma(_ v: Double) -> UInt32 {
            let x = min(max(v, 0), 1)
            let y = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
            return UInt32((y * 255).rounded())
        }
        return gamma(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s) << 16
            | gamma(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s) << 8
            | gamma(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }

    /// `t` of the way from `a` to `b`.
    static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        let x = oklab(a), y = oklab(b)
        return fromOklab((x.0 + (y.0 - x.0) * t, x.1 + (y.1 - x.1) * t, x.2 + (y.2 - x.2) * t))
    }

    static func shade(_ hex: UInt32, by delta: Double) -> UInt32 {
        let c = oklab(hex)
        return fromOklab((min(max(c.0 + delta, 0), 1), c.1, c.2))
    }

    static func chroma(_ hex: UInt32) -> Double {
        let c = oklab(hex)
        return (c.1 * c.1 + c.2 * c.2).squareRoot()
    }

    /// `color`, moved toward `pole` just far enough to reach `ratio` on every surface.
    static func readable(_ color: UInt32, on surfaces: [UInt32], ratio: Double, toward pole: UInt32) -> UInt32 {
        var c = color
        var t = 0.0
        while t < 1, surfaces.contains(where: { contrast(c, $0) < ratio }) {
            t = min(1, t + 0.04)
            c = mix(color, pole, t)
        }
        return c
    }
}
