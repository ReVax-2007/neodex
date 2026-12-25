// libghostty's app object and the callbacks it makes into this app.

import AppKit
import GhosttyKit

final class Engine {
    static private(set) var shared: Engine!

    let app: ghostty_app_t
    weak var delegate: AppDelegate?
    private var config: ghostty_config_t?

    /// ghostty_init sets LANGUAGE (which the shells inherit) from the macOS language list,
    /// e.g. "en_CA.UTF-8:fr_CA.UTF-8". gettext programs such as git skip a language they have
    /// no translation for, and English never has one (it's the original text), so that list
    /// gave French. Nothing after English can be wanted, so cut the list there, and empty it
    /// when English comes first (LANG then decides, as in Terminal.app). A LANGUAGE neoDEX was
    /// started with is put back instead.
    ///
    /// Never unsetenv after ghostty_init: it keeps environ as a slice of fixed length, so a
    /// shorter list leaves a null entry in it and the first surface crashes reading that.
    private static func trimLanguage() {
        guard let value = getenv("LANGUAGE").map({ String(cString: $0) }) else { return }
        let kept = value.split(separator: ":").prefix { !$0.lowercased().hasPrefix("en") }
        setenv("LANGUAGE", kept.joined(separator: ":"), 1)
    }

    /// Start the engine with neoDEX's settings (font, theme colours).
    static func start(delegate: AppDelegate, config: String) -> Bool {
        let ownLanguage = getenv("LANGUAGE").map { String(cString: $0) }
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == 0,
              let cfg = makeConfig(config) else { return false }
        if let ownLanguage { setenv("LANGUAGE", ownLanguage, 1) } else { trimLanguage() }

        var rt = ghostty_runtime_config_s(
            userdata: nil,
            supports_selection_clipboard: false,
            wakeup_cb: { _ in DispatchQueue.main.async { Engine.shared.map { ghostty_app_tick($0.app) } } },
            action_cb: { _, target, action in Engine.action(target, action) },
            read_clipboard_cb: { ud, _, state, mimes, n, _ in Engine.readClipboard(ud, state, mimes, n) },
            confirm_read_clipboard_cb: { ud, _, state, request in Engine.confirmClipboard(ud, state, request) },
            write_clipboard_cb: { _, location, contents, n, _ in Engine.writeClipboard(location, contents, n) },
            close_surface_cb: { ud, alive in
                guard let pane = PaneView.from(ud) else { return }
                DispatchQueue.main.async { pane.delegate?.paneClosed(pane, processAlive: alive) }
            }
        )
        guard let app = ghostty_app_new(&rt, cfg) else { return false }
        shared = Engine(app: app, delegate: delegate)
        shared.config = cfg
        ghostty_app_set_focus(app, NSApp.isActive)
        return true
    }

    /// Settings: Ghostty's defaults, then neoDEX's (`base`: font and theme), then your
    /// own engine.conf if there is one (Ghostty's config format).
    private static func makeConfig(_ base: String) -> ghostty_config_t? {
        guard let cfg = ghostty_config_new() else { return nil }
        let dir = NSHomeDirectory() + "/Library/Application Support/neoDEX"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let generated = dir + "/engine-theme.conf"
        if (try? base.write(toFile: generated, atomically: true, encoding: .utf8)) != nil {
            ghostty_config_load_file(cfg, generated)
        }
        let mine = dir + "/engine.conf"
        if FileManager.default.fileExists(atPath: mine) { ghostty_config_load_file(cfg, mine) }
        ghostty_config_finalize(cfg)
        return cfg
    }

    /// New settings (a theme change): every pane picks them up.
    func reload(config: String) {
        guard let cfg = Self.makeConfig(config) else { return }
        ghostty_app_update_config(app, cfg)
        // The engine keeps using the config it's given; the one it replaced can go.
        if let old = self.config { ghostty_config_free(old) }
        self.config = cfg
    }

    private init(app: ghostty_app_t, delegate: AppDelegate) {
        self.app = app
        self.delegate = delegate
    }

    // MARK: Actions (keybindings and programs asking for things)

    private static func action(_ target: ghostty_target_s, _ action: ghostty_action_s) -> Bool {
        let pane = target.tag == GHOSTTY_TARGET_SURFACE ? PaneView.of(target.target.surface) : nil
        guard let delegate = shared?.delegate else { return false }
        switch action.tag {
        case GHOSTTY_ACTION_NEW_SPLIT:
            guard let pane else { return false }
            let dir = action.action.new_split
            let down = dir == GHOSTTY_SPLIT_DIRECTION_DOWN || dir == GHOSTTY_SPLIT_DIRECTION_UP
            let before = dir == GHOSTTY_SPLIT_DIRECTION_LEFT || dir == GHOSTTY_SPLIT_DIRECTION_UP
            DispatchQueue.main.async { delegate.split(pane, direction: down ? "down" : "right", before: before) }
        case GHOSTTY_ACTION_NEW_TAB, GHOSTTY_ACTION_NEW_WINDOW:
            DispatchQueue.main.async { delegate.newTab(from: pane) }
        case GHOSTTY_ACTION_CLOSE_TAB, GHOSTTY_ACTION_CLOSE_WINDOW:
            guard let pane else { return false }
            DispatchQueue.main.async { delegate.closeTab(containing: pane.id) }
        case GHOSTTY_ACTION_GOTO_SPLIT:
            guard let pane else { return false }
            let next = action.action.goto_split != GHOSTTY_GOTO_SPLIT_PREVIOUS
                && action.action.goto_split != GHOSTTY_GOTO_SPLIT_LEFT
                && action.action.goto_split != GHOSTTY_GOTO_SPLIT_UP
            DispatchQueue.main.async { delegate.focusNeighbour(of: pane, next: next) }
        case GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM:
            guard let pane else { return false }
            DispatchQueue.main.async { delegate.toggleZoom(pane) }
        case GHOSTTY_ACTION_GOTO_TAB:
            let to = action.action.goto_tab
            DispatchQueue.main.async {
                switch to {
                case GHOSTTY_GOTO_TAB_PREVIOUS: delegate.stepTab(-1)
                case GHOSTTY_GOTO_TAB_NEXT: delegate.stepTab(1)
                case GHOSTTY_GOTO_TAB_LAST: delegate.selectTab(delegate.ui.tabs.count - 1)
                default: delegate.selectTab(Int(to.rawValue) - 1)
                }
            }
        case GHOSTTY_ACTION_MOVE_TAB:
            let by = Int(action.action.move_tab.amount)
            DispatchQueue.main.async { delegate.moveTab(delegate.ui.activeTab, delegate.ui.activeTab + by) }
        case GHOSTTY_ACTION_SET_TITLE:
            guard let pane, let p = action.action.set_title.title else { return false }
            let title = String(cString: p)
            DispatchQueue.main.async { pane.title = title; delegate.titleChanged(pane) }
        case GHOSTTY_ACTION_TOGGLE_COMMAND_PALETTE:
            DispatchQueue.main.async { delegate.togglePalette() }
        case GHOSTTY_ACTION_TOGGLE_FULLSCREEN:
            DispatchQueue.main.async { delegate.toggleFullScreen() }
        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            // The shell ended: drop its pane now. (Not handled, so that if only the program
            // showing the pane died, the engine still says so in it.)
            guard let pane else { return false }
            DispatchQueue.main.async { pane.delegate?.paneClosed(pane, processAlive: false) }
            return false
        case GHOSTTY_ACTION_START_SEARCH:
            guard let pane else { return false }
            let text = action.action.start_search.needle.map { String(cString: $0) } ?? ""
            DispatchQueue.main.async { delegate.search.open(pane, text: text) }
        case GHOSTTY_ACTION_END_SEARCH:
            guard let pane else { return false }
            DispatchQueue.main.async { if delegate.search.pane === pane { delegate.search.close() } }
        case GHOSTTY_ACTION_SEARCH_TOTAL:
            guard let pane else { return false }
            let n = action.action.search_total.total
            DispatchQueue.main.async { if delegate.search.pane === pane { delegate.search.total = n < 0 ? nil : Int(n) } }
        case GHOSTTY_ACTION_SEARCH_SELECTED:
            guard let pane else { return false }
            let n = action.action.search_selected.selected
            DispatchQueue.main.async { if delegate.search.pane === pane { delegate.search.selected = n < 0 ? nil : Int(n) } }
        case GHOSTTY_ACTION_RING_BELL:
            DispatchQueue.main.async {
                NSSound.beep()
                if let pane { delegate.rang(pane) }
            }
        case GHOSTTY_ACTION_QUIT:
            DispatchQueue.main.async { NSApp.terminate(nil) }
        default:
            return false
        }
        return true
    }

    // MARK: Clipboard (plain text)

    private static let textMime = "text/plain"

    private static func complete(_ surface: ghostty_surface_t, _ state: UnsafeMutableRawPointer?, text: String?, confirmed: Bool) {
        guard let text else {
            ghostty_surface_deny_clipboard_request(surface, state)
            return
        }
        textMime.withCString { mime in
            text.withCString { data in
                var content = ghostty_clipboard_content_s(mime: mime, data: data, len: strlen(data))
                withUnsafePointer(to: &content) { ptr in
                    var done = ghostty_clipboard_complete_s(
                        contents: ptr, contents_len: 1, available: nil, available_len: 0,
                        confirmed: confirmed, remember: false)
                    ghostty_surface_complete_clipboard_request(surface, &done, state)
                }
            }
        }
    }

    private static func readClipboard(
        _ ud: UnsafeMutableRawPointer?, _ state: UnsafeMutableRawPointer?,
        _ mimes: UnsafePointer<UnsafePointer<CChar>?>?, _ n: Int
    ) -> ghostty_clipboard_read_result_e {
        guard let surface = PaneView.from(ud)?.surface else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        let wantsText = (0..<n).contains { i in mimes?[i].map { String(cString: $0).hasPrefix("text/plain") } ?? false }
        guard wantsText, let text = NSPasteboard.general.string(forType: .string) else {
            return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
        }
        complete(surface, state, text: text, confirmed: false)
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    /// The engine asks before a risky paste (it could run commands) and before a program
    /// reads the clipboard. Pastes are asked about; programs reading it are refused.
    private static func confirmClipboard(
        _ ud: UnsafeMutableRawPointer?, _ state: UnsafeMutableRawPointer?,
        _ request: ghostty_clipboard_request_e
    ) {
        guard let pane = PaneView.from(ud), let surface = pane.surface else { return }
        DispatchQueue.main.async { [weak pane] in
            guard pane?.surface == surface else { return } // the pane closed meanwhile
            guard request == GHOSTTY_CLIPBOARD_REQUEST_PASTE,
                  let text = NSPasteboard.general.string(forType: .string) else {
                ghostty_surface_deny_clipboard_request(surface, state)
                return
            }
            let alert = NSAlert()
            alert.messageText = "Paste text that can run commands?"
            alert.informativeText = "It has line breaks or control characters, so the shell may run it as soon as it's pasted."
            alert.addButton(withTitle: "Paste")
            alert.addButton(withTitle: "Cancel")
            let ok = alert.runModal() == .alertFirstButtonReturn
            // The modal runs the event loop: the pane may have closed (and its surface been
            // freed) while it was up.
            guard pane?.surface == surface else { return }
            complete(surface, state, text: ok ? text : nil, confirmed: true)
        }
    }

    private static func writeClipboard(
        _ location: ghostty_clipboard_e, _ contents: UnsafePointer<ghostty_clipboard_content_s>?, _ n: Int
    ) {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let contents else { return }
        for i in 0..<n {
            let c = contents[i]
            guard let mime = c.mime, String(cString: mime).hasPrefix("text/plain"), let data = c.data else { continue }
            let text = String(decoding: UnsafeRawBufferPointer(start: data, count: c.len), as: UTF8.self)
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            return
        }
    }
}
