// What the window shows: the theme, terminal font, tabs, panels on or off. The theme and
// font come from ~/.config/neodex/config.toml, shared with the web app.

import AppKit
import SwiftUI

struct TabInfo: Identifiable, Equatable {
    let id: Int
    var title: String
    /// The name you gave it, if any, and its colour.
    var name: String?
    var color: String?
    /// The bell rang in it while another tab was showing.
    var bell = false
    /// One of its panes fills it, hiding the others.
    var zoomed = false
}

@MainActor
final class UIModel: ObservableObject {
    @Published var theme: Theme
    @Published var terminalOnly = UserDefaults.standard.bool(forKey: "terminalOnly") {
        didSet { UserDefaults.standard.set(terminalOnly, forKey: "terminalOnly") }
    }
    @Published var tabs: [TabInfo] = []
    @Published var activeTab = 0
    /// How many panes get what's typed (0: just the focused one), and turning that off.
    @Published var typingInto = 0
    var stopTypingIntoAll: () -> Void = {}
    @Published var cwd = ""
    /// The focused pane's folder, in full.
    @Published var cwdPath = ""
    /// Goes up when a pane's title changes, which shells do after each command.
    @Published var commandTick = 0
    /// A problem with config.toml, shown in the header.
    @Published var notice = ""

    let config: FileConfig
    var palette: Palette { theme.palette }

    /// Set by the app: switch, open and close tabs.
    var selectTab: (Int) -> Void = { _ in }
    var newTab: () -> Void = {}
    var closeTab: (Int) -> Void = { _ in }
    var moveTab: (_ from: Int, _ to: Int) -> Void = { _, _ in }
    var renameTab: (Int) -> Void = { _ in }
    var colorTab: (Int, String?) -> Void = { _, _ in }
    /// The engine needs the new colours.
    var themeChanged: (Theme) -> Void = { _ in }
    /// Run a command line in the focused pane (`insert`: only type it). nil, or why not.
    var runCommand: (_ line: String, _ insert: Bool) -> String? = { _, _ in "No terminal" }

    /// `cd` the focused pane, as if typed. nil, or why not.
    func changeDir(_ path: String) -> String? {
        runCommand("cd -- \(shellQuote(path))", false).map { _ in "The terminal is busy. Quit the running program first, or open a new tab here." }
    }

    /// The command palette's items while it's open (built by the app), else nil.
    @Published var paletteItems: [PaletteItem]?
    /// Set while the palette is a picker (the SSH hosts): its prompt, and a row for what
    /// was typed when nothing in the list is it.
    var palettePlaceholder: String?
    var paletteTyped: ((String) -> PaletteItem?)?
    /// Changes each time the palette opens, so it starts with an empty search.
    @Published var paletteOpenings = 0
    /// Set by the app: build the items and open, or close and give the terminal the keys.
    var openPalette: () -> Void = {}
    var closePalette: () -> Void = {}

    /// The neodexd workspace this window shows.
    @Published var workspace = ""
    var openSessions: () -> Void = {}

    /// Set by the app: a new tab with its shell in `dir`.
    var newTabIn: (String) -> Void = { _ in }

    func shows(_ panel: String) -> Bool { !config.hidePanels.contains(panel) }

    init() {
        config = FileConfig.read()
        let chosen = config.theme ?? UserDefaults.standard.string(forKey: "theme")
        theme = chosen.flatMap(Theme.find) ?? .fallback
        if let spec = config.theme, Theme.find(spec) == nil {
            notice = "config.toml: theme \"\(spec)\" isn't one the native app has yet (using \(theme.name))"
        }
    }

    func setTheme(_ t: Theme) {
        theme = t
        UserDefaults.standard.set(t.id, forKey: "theme")
        themeChanged(t)
    }

    /// The engine's settings: font, opacity, padding, then the theme's colours.
    var engineConfig: String {
        var lines = [
            "font-family = \(config.fontFamily ?? "SF Mono")",
            "font-size = \(config.fontSize ?? 13)",
            "window-padding-x = 8",
            "window-padding-y = 6",
            "window-padding-balance = true",
            "adjust-cell-height = 10%",
            "keybind = alt+super+i=unbind", // Ghostty's inspector, which isn't here; ⌥⌘I types in all panes
        ]
        if let o = config.backgroundOpacity { lines.append("background-opacity = \(o)") }
        lines.append(theme.engineConfig)
        return lines.joined(separator: "\n") + "\n"
    }
}

/// The top-level settings of ~/.config/neodex/config.toml this app uses. (Profiles,
/// keybindings and panels come when the config code moves into the shared core.)
struct FileConfig {
    var theme: String?
    var fontFamily: String?
    var fontSize: Double?
    var backgroundOpacity: Double?
    /// Panels to leave out: battery, processes, network, commands, tasks, claude, this-mac.
    var hidePanels: [String] = []

    static func read() -> FileConfig {
        let path = NSHomeDirectory() + "/.config/neodex/config.toml"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return FileConfig() }
        var c = FileConfig()
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { break } // tables ([profiles…]) come after the top-level keys
            guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let hash = value.range(of: " #") { value = String(value[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces) }
            let string = value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 ? String(value.dropFirst().dropLast()) : nil
            switch key {
            case "theme": c.theme = string
            case "font-family": c.fontFamily = string
            case "font-size": c.fontSize = Double(value)
            case "background-opacity": c.backgroundOpacity = Double(value).map { min(1, max(0.2, $0)) }
            case "hide-panels":
                c.hidePanels = value.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
                    .filter { !$0.isEmpty }
            default: break
            }
        }
        return c
    }
}
