// Files opened from the Files panel, as tabs after the terminal tabs: text in an editor
// (⌘S saves), markdown rendered with an Edit switch, images shown. A port of FileViewer.svelte.

import AppKit
import CNeodexCore
import SwiftUI

private struct TextFile: Decodable {
    let text: String?
    let size: UInt64
    let tooLarge: Bool
}

private struct CoreAnswer<T: Decodable>: Decodable {
    let ok: T?
    let error: String?
}

private let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "ico", "avif", "svg", "tif", "tiff", "heic"]
private let markdownExtensions: Set<String> = ["md", "markdown", "mdx"]
private let proseExtensions: Set<String> = ["md", "markdown", "mdx", "txt", "text", "log", "rst"]
private let maxImage: UInt64 = 40 * 1024 * 1024

@MainActor
final class FileDoc: NSObject, ObservableObject, NSTextViewDelegate {
    enum Mode { case loading, text, image(NSImage), unsupported }

    let path: String
    /// Set when this is a local copy of a file on an SSH host: saving uploads it back.
    var remote: RemoteFiles.Copy? { didSet { remoteBase = FileManager.default.contents(atPath: path) } }
    /// What the host's file held when it was last copied here or saved there.
    private var remoteBase: Data?
    var name: String { (path as NSString).lastPathComponent }
    /// Where the file lives, for the header: `host:path` for a remote copy.
    var location: String { remote?.spec ?? path }
    var ext: String { (path as NSString).pathExtension.lowercased() }
    var isMarkdown: Bool { markdownExtensions.contains(ext) }

    @Published private(set) var mode: Mode = .loading
    @Published var note = ""
    @Published private(set) var dirty = false
    @Published private(set) var saving = false
    /// Markdown opens rendered; Edit switches to the editor (and gives it the keyboard).
    @Published var preview = false {
        didSet { if !preview { focusSoon() } }
    }
    /// The text as last read or saved.
    private var saved = ""
    /// Syntax colouring for this kind of file, if there is one.
    private let syntax: Syntax?
    private let font: NSFont
    private var palette: Palette
    private var recolour: DispatchWorkItem?

    /// Kept for the doc's life, so undo history and scroll survive switching tabs.
    let scroll: NSScrollView
    let textView: NSTextView
    /// Its own: the window's would mix every file's edits.
    private let undo = UndoManager()
    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    init(path: String, palette p: Palette, font: NSFont) {
        self.path = path
        syntax = Syntax.forFile(path)
        self.font = font
        palette = p
        scroll = NSTextView.scrollableTextView()
        textView = scroll.documentView as! NSTextView
        super.init()
        let tv = textView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        for off in [\NSTextView.isAutomaticQuoteSubstitutionEnabled, \.isAutomaticDashSubstitutionEnabled,
                    \.isAutomaticTextReplacementEnabled, \.isAutomaticSpellingCorrectionEnabled,
                    \.isContinuousSpellCheckingEnabled, \.isAutomaticLinkDetectionEnabled] {
            tv[keyPath: off] = false
        }
        tv.font = font
        tv.textContainerInset = NSSize(width: 8, height: 10)
        tv.drawsBackground = false
        scroll.drawsBackground = false
        tv.setAccessibilityLabel(name)
        // Prose wraps; code keeps long lines and scrolls sideways.
        if !proseExtensions.contains(ext) {
            scroll.hasHorizontalScroller = true
            tv.isHorizontallyResizable = true
            tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            tv.textContainer?.widthTracksTextView = false
            tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        tv.delegate = self
        apply(p)
        load()
    }

    func apply(_ p: Palette) {
        palette = p
        textView.textColor = NSColor(p.text)
        textView.insertionPointColor = NSColor(p.accent)
        textView.selectedTextAttributes = [.backgroundColor: NSColor(p.accent).withAlphaComponent(0.3)]
        colour()
    }

    /// Colour the text by its syntax (big files stay plain, so typing stays quick).
    private func colour() {
        guard let syntax, let storage = textView.textStorage, storage.length <= Syntax.maxLength else { return }
        syntax.apply(to: storage, font: font, palette: palette)
    }

    /// When the file was last changed on disk, as of our last read or save.
    private var diskStamp: Date?
    nonisolated private static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// Showing the tab again: pick up changes made elsewhere (in a terminal, say), unless
    /// there are edits here, which `save` then asks about.
    func reloadIfChanged() {
        guard case .text = mode, !dirty, Self.modified(path) != diskStamp else { return }
        load()
    }

    private func load() {
        let path = path, ext = ext
        DispatchQueue.global(qos: .userInitiated).async {
            let stamp = Self.modified(path) // before reading: a change during the read shows up next time
            let loaded: (Mode, String, String) // mode, text, note
            if imageExtensions.contains(ext) {
                let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64) ?? 0
                if size > maxImage {
                    loaded = (.unsupported, "", "This image is \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)), too large to show here.")
                } else if let img = NSImage(contentsOfFile: path) {
                    loaded = (.image(img), "", "")
                } else {
                    loaded = (.unsupported, "", "This image can't be shown here.")
                }
            } else {
                let r: CoreAnswer<TextFile>? = Core.decode(neodex_read_text_file(path))
                if let f = r?.ok, let text = f.text {
                    loaded = (.text, text, "")
                } else if let f = r?.ok {
                    loaded = (.unsupported, "", f.tooLarge
                        ? "This file is \(ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file)), too large to open here."
                        : "This file isn't text, so it can't be shown here.")
                } else {
                    loaded = (.unsupported, "", "Couldn't open \((path as NSString).lastPathComponent): \(r?.error ?? "unknown error").")
                }
            }
            DispatchQueue.main.async { [self] in
                if dirty { return } // typed in while it was being read again
                diskStamp = stamp
                if case .text = loaded.0 {
                    undo.removeAllActions() // they refer to the old text
                    textView.string = loaded.1
                    // Compare against the text view's own copy, so a fresh file never shows as modified.
                    saved = textView.string
                    colour()
                    preview = isMarkdown
                }
                note = loaded.2
                mode = loaded.0
                focusSoon()
            }
        }
    }

    func textDidChange(_ notification: Notification) {
        // Lengths first: a full compare of a big file on every key costs.
        let text = textView.string
        dirty = (text as NSString).length != (saved as NSString).length || text != saved
        // Colour again once typing pauses.
        recolour?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.colour() }
        recolour = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Save, then say whether the file ended up with no unsaved edits. A file on an SSH host
    /// counts as saved once it's there.
    func save(_ then: @escaping (Bool) -> Void = { _ in }) {
        guard case .text = mode, dirty else { return then(!dirty) }
        guard !saving else { return then(false) }
        if remote == nil, Self.modified(path) != diskStamp {
            guard confirm("\(name) changed on disk since you opened it.", "Saving replaces those changes with yours.") else { return then(false) }
        }
        let text = textView.string
        let r: CoreAnswer<Bool?>? = Core.decode(neodex_write_text_file(path, text))
        if let e = r?.error ?? (r == nil ? "unknown error" : nil) {
            note = "Couldn't save: \(e). Your edits are still here; press ⌘S to try again."
            return then(false)
        }
        diskStamp = Self.modified(path)
        if let remote { return upload(text, to: remote, base: remoteBase ?? Data(), then) }
        didSave(text)
        then(!dirty)
    }

    private func didSave(_ text: String) {
        saved = text
        dirty = textView.string != saved
        note = ""
    }

    /// The edits stay marked unsaved until the host has them.
    private func upload(_ text: String, to remote: RemoteFiles.Copy, base: Data?, _ then: @escaping (Bool) -> Void) {
        saving = true
        note = "Uploading to \(remote.host)…"
        RemoteFiles.push(path, to: remote, base: base) { [self] result in
            saving = false
            switch result {
            case .done:
                remoteBase = FileManager.default.contents(atPath: path)
                didSave(text)
                then(!dirty)
            case .failed(let e):
                note = "Not saved on \(remote.host): \(e). Your edits are still here; press ⌘S to try again."
                then(false)
            case .changed(let what):
                note = ""
                guard confirm("\(name) changed on \(remote.host) since you opened it.", what + " Saving replaces it with yours.") else { return then(false) }
                upload(text, to: remote, base: nil, then)
            }
        }
    }

    private func confirm(_ title: String, _ info: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.addButton(withTitle: "Save Anyway")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Once SwiftUI has put the editor in the window, give it the keyboard if this tab is
    /// showing and nothing else has it.
    private func focusSoon() {
        DispatchQueue.main.async { [self] in
            guard let w = textView.window, keyTarget === textView, w.firstResponder === w else { return }
            w.makeFirstResponder(textView)
        }
    }

    func openInDefaultApp() { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }

    /// Where the keyboard goes when this tab is shown: the editor, or nowhere (so keys
    /// don't reach a hidden terminal).
    var keyTarget: NSResponder? {
        if case .text = mode, !preview { return textView }
        return nil
    }
}

@MainActor
final class OpenFiles: ObservableObject {
    @Published private(set) var docs: [FileDoc] = []
    /// The file tab shown in place of the terminal, if any.
    @Published var active: String? {
        didSet {
            if active != nil { tasksShown = false }
            if active != oldValue { current?.reloadIfChanged() }
        }
    }
    /// The TASKS tab is shown in place of the terminal.
    @Published var tasksShown = false {
        didSet { if tasksShown { active = nil } }
    }

    func showTerminal() {
        active = nil
        tasksShown = false
    }

    private let ui: UIModel
    init(ui: UIModel) { self.ui = ui }

    var current: FileDoc? { docs.first { $0.path == active } }

    private var editorFont: NSFont {
        let size = CGFloat(ui.config.fontSize ?? 13)
        return ui.config.fontFamily.flatMap { NSFont(name: $0, size: size) } ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    func open(_ path: String, remote: RemoteFiles.Copy? = nil) {
        if !docs.contains(where: { $0.path == path }) {
            let doc = FileDoc(path: path, palette: ui.palette, font: editorFont)
            doc.remote = remote
            docs.append(doc)
        }
        active = path
    }

    func themeChanged(_ t: Theme) { for d in docs { d.apply(t.palette) } }

    /// Closes a file tab, asking first when it has unsaved edits.
    func close(_ path: String) {
        guard let doc = docs.first(where: { $0.path == path }) else { return }
        confirmDiscard([doc]) { [weak self] ok in
            guard ok, let self, let i = self.docs.firstIndex(where: { $0 === doc }) else { return }
            self.docs.remove(at: i)
            if self.active == path { self.active = self.docs.isEmpty ? nil : self.docs[min(i, self.docs.count - 1)].path }
        }
    }

    var hasUnsaved: Bool { docs.contains(where: \.dirty) }

    /// Before quitting: true when nothing unsaved is left (saved, discarded, or none).
    func confirmDiscardAll(_ then: @escaping (Bool) -> Void) { confirmDiscard(docs, then) }

    private func confirmDiscard(_ list: [FileDoc], _ then: @escaping (Bool) -> Void) {
        guard let doc = list.first(where: \.dirty) else { return then(true) }
        let rest = Array(list.drop { $0 !== doc }.dropFirst())
        active = doc.path
        let a = NSAlert()
        a.messageText = "Save your changes to \(doc.name)?"
        a.informativeText = "Your changes are lost if you don't save them."
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Don't Save").hasDestructiveAction = true
        switch a.runModal() {
        case .alertFirstButtonReturn: doc.save { [self] ok in ok ? confirmDiscard(rest, then) : then(false) }
        case .alertThirdButtonReturn: confirmDiscard(rest, then)
        default: then(false)
        }
    }
}

// MARK: Views

struct FileTabButton: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var files: OpenFiles
    @ObservedObject var doc: FileDoc
    @State private var hover = false

    var body: some View {
        let p = ui.palette
        let active = files.active == doc.path
        HStack(spacing: 8) {
            Image(systemName: "doc.text").font(.system(size: 10))
            Text(doc.remote.map { "\(doc.name) (\($0.host))" } ?? doc.name).lineLimit(1).truncationMode(.middle)
            if doc.dirty { Circle().fill(p.warn).frame(width: 6, height: 6).accessibilityLabel("unsaved") }
            Button { files.close(doc.path) } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
            }
            .buttonStyle(.plain)
            .opacity(hover ? 1 : 0.55)
            .help("Close file (⌘W)")
            .accessibilityLabel("Close \(doc.name)")
        }
        .font(Type.ui(Type.meta))
        .foregroundColor(active ? p.accent : hover ? p.text : p.muted)
        .padding(.horizontal, 12)
        .frame(maxWidth: 220, maxHeight: .infinity)
        .background(active ? p.accentFaint : .clear)
        .overlay(alignment: .bottom) { if active { Rectangle().fill(p.accent).frame(height: 2) } }
        .overlay(alignment: .trailing) { Rectangle().fill(p.line).frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { files.active = doc.path }
        .onHover { hover = $0 }
        .help(doc.location)
    }
}

struct FileViewerView: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var files: OpenFiles
    @ObservedObject var doc: FileDoc

    var body: some View {
        let p = ui.palette
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 10) {
                    Text(doc.location).font(Type.mono(Type.meta)).foregroundColor(p.muted)
                        .lineLimit(1).truncationMode(.head).textSelection(.enabled)
                    if doc.dirty {
                        Text("UNSAVED").font(Type.ui(Type.label)).tracking(1).foregroundColor(p.warn)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .overlay(Rectangle().stroke(p.warn, lineWidth: 1))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !doc.note.isEmpty, case .text = doc.mode {
                    Text(doc.note).font(Type.ui(Type.meta)).foregroundColor(p.warn).lineLimit(2)
                }
                if case .text = doc.mode {
                    if doc.isMarkdown {
                        BarButton(title: doc.preview ? "Edit" : "Preview") { doc.preview.toggle() }
                    }
                    BarButton(title: "Save ⌘S", disabled: !doc.dirty || doc.saving) { doc.save() }
                }
                BarButton(title: "Open in default app") { doc.openInDefaultApp() }
            }
            .padding(.horizontal, 10).frame(minHeight: 32)
            .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

            ZStack {
                // The editor stays in place while previewing markdown, so edits and undo survive.
                EditorHost(scroll: doc.scroll).opacity(isEditing ? 1 : 0).allowsHitTesting(isEditing)
                switch doc.mode {
                case .loading:
                    message("Opening \(doc.name)…")
                case .image(let img):
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
                        .frame(maxWidth: img.size.width, maxHeight: img.size.height)
                        .padding(16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(p.accentFaint.opacity(0.5))
                        .accessibilityLabel(doc.name)
                case .unsupported:
                    VStack(alignment: .leading, spacing: 12) {
                        Text(doc.note).font(Type.ui(Type.body)).foregroundColor(p.muted)
                        HStack(spacing: 6) {
                            BarButton(title: "Open in default app") { doc.openInDefaultApp() }
                            BarButton(title: "Close tab") { files.close(doc.path) }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                case .text:
                    if doc.preview { MarkdownView(text: doc.textView.string, palette: p) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(p.bg)
    }

    private var isEditing: Bool {
        if case .text = doc.mode { return !doc.preview }
        return false
    }

    private func message(_ s: String) -> some View {
        Text(s).font(Type.ui(Type.body)).foregroundColor(ui.palette.muted).padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct BarButton: View {
    @EnvironmentObject var ui: UIModel
    let title: String
    var disabled = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = ui.palette
        let lit = hover && !disabled
        Button(action: action) {
            Text(title).font(Type.ui(Type.meta)).lineLimit(1)
                .foregroundColor(lit ? p.accent : p.text)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .overlay(Rectangle().stroke(lit ? p.accent : p.lineHi, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .onHover { hover = $0 }
    }
}

private struct EditorHost: NSViewRepresentable {
    let scroll: NSScrollView
    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        attach(to: box)
        return box
    }
    func updateNSView(_ box: NSView, context: Context) {
        if scroll.superview !== box { attach(to: box) }
    }
    private func attach(to box: NSView) {
        for v in box.subviews where v !== scroll { v.removeFromSuperview() }
        scroll.removeFromSuperview()
        scroll.frame = box.bounds
        scroll.autoresizingMask = [.width, .height]
        box.addSubview(scroll)
    }
}

/// Rendered markdown in a read-only text view; web links open in the browser.
private struct MarkdownView: NSViewRepresentable {
    let text: String
    let palette: Palette

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.drawsBackground = false
        scroll.drawsBackground = false
        tv.textContainerInset = NSSize(width: 22, height: 18)
        tv.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let tv = scroll.documentView as! NSTextView
        // Every colour counts: themes can share an accent and differ in the rest.
        var h = Hasher()
        h.combine(text)
        h.combine(String(describing: palette))
        let key = h.finalize()
        guard context.coordinator.shown != key else { return }
        context.coordinator.shown = key
        tv.linkTextAttributes = [.foregroundColor: NSColor(palette.accent), .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        tv.textStorage?.setAttributedString(Markdown.render(text, palette))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var shown: Int?
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            if let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
            return true // never anything else (file: links, app schemes)
        }
    }
}

enum Markdown {
    /// Blocks (headings, paragraphs, lists, quotes, code) as styled text, from Foundation's
    /// markdown parser.
    static func render(_ source: String, _ p: Palette) -> NSAttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let md = try? AttributedString(markdown: source, options: opts) else {
            return NSAttributedString(string: source, attributes: [.foregroundColor: NSColor(p.text), .font: NSFont.systemFont(ofSize: 14)])
        }
        let body = NSFont.systemFont(ofSize: 14)
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let out = NSMutableAttributedString()
        var lastBlock: Int?
        var lastItem: Int?

        for run in md.runs {
            let comps = run.presentationIntent?.components ?? []
            let block = comps.first?.identity
            var font = body
            var color = NSColor(p.text)
            var background: NSColor?
            let para = NSMutableParagraphStyle()
            para.lineSpacing = 4
            para.paragraphSpacing = 10

            var prefix = ""
            for c in comps {
                switch c.kind {
                case .header(let level):
                    font = .systemFont(ofSize: [24, 19, 16, 15, 14, 14][min(level, 6) - 1], weight: .medium)
                    color = NSColor(p.accent)
                    para.paragraphSpacingBefore = 12
                case .codeBlock:
                    font = mono
                    background = NSColor(p.accentFaint)
                    para.lineSpacing = 2
                    para.paragraphSpacing = 0
                case .blockQuote:
                    color = NSColor(p.muted)
                    para.headIndent = 14; para.firstLineHeadIndent = 14
                case .listItem(let ordinal):
                    if lastItem != c.identity, block != lastBlock {
                        let ordered = comps.contains { if case .orderedList = $0.kind { return true }; return false }
                        prefix = ordered ? "\(ordinal). " : "•  "
                        lastItem = c.identity
                    }
                    para.headIndent = 18; para.firstLineHeadIndent = 4
                    para.paragraphSpacing = 4
                default: break
                }
            }
            if block != lastBlock {
                if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
                lastBlock = block
            }
            let inline = run.inlinePresentationIntent ?? []
            if inline.contains(.code) { font = mono; background = NSColor(p.accentFaint) }
            if inline.contains(.stronglyEmphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            if inline.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }

            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
            if let background { attrs[.backgroundColor] = background }
            if let link = run.link { attrs[.link] = link }
            if inline.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if !prefix.isEmpty {
                var pa = attrs; pa[.foregroundColor] = NSColor(p.accentDim); pa.removeValue(forKey: .link)
                out.append(NSAttributedString(string: prefix, attributes: pa))
            }
            out.append(NSAttributedString(string: String(md[run.range].characters), attributes: attrs))
        }
        return out
    }
}
