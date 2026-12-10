// neoDEX's themes (the list is generated from legacy/src/lib/themes.ts) and the colours derived
// from them, worked out the same way as cssVars() there.

import AppKit
import SwiftUI

struct Theme: Identifiable, Equatable {
    let id: String
    let name: String
    let group: String
    let bg: String
    let panel: String
    let accent: String
    let text: String
    let muted: String
    let ok: String
    let warn: String
    let danger: String
    /// Terminal colour overrides (xterm.js names); the rest are xterm.js's defaults.
    let ansi: [String: String]

    static let fallback = all[0]
    static func find(_ id: String) -> Theme? { all.first { $0.id == id } }
}

// MARK: Colour maths (from themes.ts)

struct RGB: Equatable {
    var r, g, b: Double

    init(_ hex: String) {
        let n = UInt32(hex.dropFirst(), radix: 16) ?? 0
        r = Double((n >> 16) & 255)
        g = Double((n >> 8) & 255)
        b = Double(n & 255)
    }

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    var hex: String {
        String(format: "#%02x%02x%02x", Int(r.rounded()), Int(g.rounded()), Int(b.rounded()))
    }

    func mix(_ o: RGB, _ t: Double) -> RGB {
        RGB(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t)
    }

    var luminance: Double {
        func f(_ v: Double) -> Double {
            let v = v / 255
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)
    }

    func contrast(_ o: RGB) -> Double {
        let (x, y) = (max(luminance, o.luminance), min(luminance, o.luminance))
        return (x + 0.05) / (y + 0.05)
    }

    /// Moved toward `toward` just far enough to be readable on `bg`.
    func readable(on bg: RGB, toward: RGB) -> RGB {
        var t = 0.0
        while t <= 1 {
            let c = mix(toward, t)
            if c.contrast(bg) >= 4.6 { return c }
            t += 0.05
        }
        return toward
    }

    func color(_ alpha: Double = 1) -> Color {
        Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255, opacity: alpha)
    }
}

/// The colours the interface uses, as the web app's CSS variables.
struct Palette {
    let bg, panel, accent, accentDim, accentFaint, line, lineHi, text, muted, ok, warn, danger: Color
    let isLight: Bool

    init(_ t: Theme) {
        let surface = RGB(t.panel).mix(RGB(t.bg), 0.18)
        let accent = RGB(t.accent)
        let text = RGB(t.text)
        bg = RGB(t.bg).color()
        panel = RGB(t.panel).color(0.82)
        self.accent = accent.color()
        accentDim = accent.mix(surface, 0.4).readable(on: surface, toward: accent).color()
        accentFaint = accent.color(0.08)
        line = accent.color(0.2)
        lineHi = accent.color(0.45)
        self.text = text.color()
        muted = RGB(t.muted).readable(on: surface, toward: text).color()
        ok = RGB(t.ok).readable(on: surface, toward: text).color()
        warn = RGB(t.warn).readable(on: surface, toward: text).color()
        danger = RGB(t.danger).readable(on: surface, toward: text).color()
        isLight = RGB(t.bg).luminance > 0.5
    }
}

extension Theme {
    var palette: Palette { Palette(self) }

    private static let ansiNames = [
        "black", "red", "green", "yellow", "blue", "magenta", "cyan", "white",
        "brightBlack", "brightRed", "brightGreen", "brightYellow", "brightBlue", "brightMagenta", "brightCyan", "brightWhite",
    ]
    /// xterm.js's default colours, which the web app's terminals use where a theme sets none.
    private static let xtermDefaults = [
        "#000000", "#cd3131", "#0dbc79", "#e5e510", "#2472c8", "#bc3fbc", "#11a8cd", "#e5e5e5",
        "#666666", "#f14c4c", "#23d18b", "#f5f543", "#3b8eea", "#d670d6", "#29b8db", "#e5e5e5",
    ]

    /// Settings for Ghostty's engine (its config format): this theme's terminal colours.
    var engineConfig: String {
        var lines = [
            "background = \(bg)",
            "foreground = \(ansi["foreground"] ?? text)",
            "cursor-color = \(ansi["cursor"] ?? accent)",
            "cursor-text = \(bg)",
            "selection-background = \(ansi["selectionBackground"] ?? RGB(accent).mix(RGB(bg), 0.7).hex)",
        ]
        if let fg = ansi["selectionForeground"] { lines.append("selection-foreground = \(fg)") }
        for (i, name) in Self.ansiNames.enumerated() {
            lines.append("palette = \(i)=\(ansi[name] ?? Self.xtermDefaults[i])")
        }
        return lines.joined(separator: "\n")
    }
}
