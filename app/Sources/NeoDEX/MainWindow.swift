// The window, laid out like neoDEX: header, System column at the left, the terminal (with
// its tab strip) in the middle. SwiftUI around AppKit terminal panes.

import AppKit
import SwiftUI

/// Holds the active tab's view; the terminal area in SwiftUI shows this.
final class TerminalContainer: NSView {
    var content: NSView? {
        didSet {
            guard content !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let content {
                content.frame = bounds
                content.autoresizingMask = [.width, .height]
                addSubview(content)
            }
        }
    }
}

struct TerminalHost: NSViewRepresentable {
    let container: TerminalContainer
    func makeNSView(context: Context) -> TerminalContainer { container }
    func updateNSView(_ nsView: TerminalContainer, context: Context) {}
}

struct RootView: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var sessions: SessionsModel
    @EnvironmentObject var files: OpenFiles
    @EnvironmentObject var tasks: TasksPage
    @EnvironmentObject var search: SearchModel
    let terminal: TerminalContainer
    let side: SideModels
    let approvals: ApprovalsModel

    var body: some View {
        let p = ui.palette
        VStack(spacing: 0) {
            Header()
            HStack(alignment: .top, spacing: 10) {
                if !ui.terminalOnly {
                    SystemColumn().frame(width: 330)
                }
                VStack(spacing: 10) {
                    VStack(spacing: 0) {
                        TabStrip()
                        ZStack {
                            TerminalHost(container: terminal)
                                .overlay { if ui.typingInto > 0 { TypingBanner() } }
                                .overlay(alignment: .topTrailing) { if search.pane != nil { SearchBar(model: search) } }
                            if let doc = files.current { FileViewerView(doc: doc).id(doc.path) }
                            if files.tasksShown {
                                TasksView(page: tasks, model: tasks.model) {
                                    guard ui.runCommand("get_it_done", false) == nil else { return false }
                                    files.showTerminal()
                                    return true
                                }
                            }
                        }
                    }
                    .background(p.bg)
                    .overlay(Rectangle().stroke(p.line, lineWidth: 1))
                    if !ui.terminalOnly {
                        BottomPanel().frame(height: 260)
                    }
                }
                if !ui.terminalOnly {
                    RightColumn(side: side).frame(width: 300)
                }
            }
            .padding(ui.terminalOnly ? 0 : 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay {
            if let items = ui.paletteItems { CommandPalette(items: items).id(ui.paletteOpenings) }
        }
        .overlay {
            if let list = sessions.list { SessionManager(model: sessions, list: list) }
        }
        .overlay { ApprovalPopup(approvals: approvals) }
        .background(DotGrid())
        .background(p.bg)
        .ignoresSafeArea()
        .preferredColorScheme(p.isLight ? .light : .dark)
    }
}

/// The faint dot grid behind everything.
struct DotGrid: View {
    @EnvironmentObject var ui: UIModel
    var body: some View {
        let c = ui.palette.line.opacity(0.5)
        Canvas { ctx, size in
            var x: CGFloat = 11
            while x < size.width {
                var y: CGFloat = 11
                while y < size.height {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 0.5, y: y - 0.5, width: 1, height: 1)), with: .color(c))
                    y += 22
                }
                x += 22
            }
        }
    }
}

struct Header: View {
    @EnvironmentObject var ui: UIModel

    var body: some View {
        let p = ui.palette
        HStack(spacing: 16) {
            HStack(spacing: 1) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 20, height: 20).clipShape(RoundedRectangle(cornerRadius: 5))
                    .padding(.trailing, 7)
                Text("neo").font(Type.ui(13, .light)).tracking(1).foregroundColor(p.accentDim)
                Text("DEX").font(Type.ui(13, .bold)).tracking(2).foregroundColor(p.accent)
            }
            Text(ui.cwd).font(Type.mono(Type.meta)).foregroundColor(p.muted).lineLimit(1).truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !ui.notice.isEmpty {
                HStack(spacing: 6) {
                    Text(ui.notice).lineLimit(1)
                    Button("×") { ui.notice = "" }.buttonStyle(.plain).accessibilityLabel("Dismiss")
                }
                .font(Type.ui(Type.meta)).foregroundColor(p.warn)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .overlay(Rectangle().stroke(p.warn, lineWidth: 1))
            }
            Button { ui.openSessions() } label: {
                HStack(spacing: 6) {
                    Text("SESSION").font(Type.ui(Type.label)).tracking(1.4).foregroundColor(p.muted)
                    Text(ui.workspace).font(Type.mono(Type.meta)).foregroundColor(p.accent).lineLimit(1)
                }
                .padding(.horizontal, 8).padding(.vertical, 2)
                .overlay(Rectangle().stroke(p.lineHi, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Switch, start or rename sessions (⇧⌘S)")
            .accessibilityLabel("Session \(ui.workspace). Open the session manager")
            Button { ui.terminalOnly.toggle() } label: {
                Text(ui.terminalOnly ? "SHOW PANELS" : "TERMINAL ONLY")
                    .font(Type.ui(Type.label)).tracking(1.4)
                    .foregroundColor(ui.terminalOnly ? p.accent : p.muted)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .overlay(Rectangle().stroke(ui.terminalOnly ? p.accent : p.lineHi, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("\(ui.terminalOnly ? "Show" : "Hide") the panels (⌘B)")
            HStack(spacing: 6) {
                Text("THEME").font(Type.ui(Type.label)).tracking(1.4).foregroundColor(p.muted)
                Menu {
                    ForEach([("neodex", "neoDEX"), ("dark", "Dark"), ("light", "Light")], id: \.0) { group, label in
                        Section(label) {
                            ForEach(Theme.all.filter { $0.group == group }) { t in
                                Button(t.name) { ui.setTheme(t) }
                            }
                        }
                    }
                } label: {
                    Text(ui.theme.name).font(Type.ui(Type.meta))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 4).padding(.vertical, 1)
                .overlay(Rectangle().stroke(p.lineHi, lineWidth: 1))
            }
        }
        .padding(.leading, 84) // the window's traffic lights
        .padding(.trailing, 12)
        .frame(height: 30)
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
    }
}

/// Up while keys go to every pane in the tab: hard to miss, since one wrong key goes to all.
struct TypingBanner: View {
    @EnvironmentObject var ui: UIModel
    var body: some View {
        let p = ui.palette
        ZStack(alignment: .bottom) {
            Rectangle().stroke(p.warn, lineWidth: 2).allowsHitTesting(false)
            HStack(spacing: 10) {
                Text("TYPING IN \(ui.typingInto) PANES").font(Type.ui(Type.label)).tracking(1.4)
                Button("Stop ⌥⌘I") { ui.stopTypingIntoAll() }.buttonStyle(.plain).font(Type.ui(Type.meta)).underline()
            }
            .foregroundColor(p.bg)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(p.warn)
        }
    }
}

struct TabStrip: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var files: OpenFiles
    @EnvironmentObject var tasks: TasksPage

    var body: some View {
        let p = ui.palette
        HStack(spacing: 0) {
            ForEach(Array(ui.tabs.enumerated()), id: \.element.id) { i, tab in
                TabButton(index: i, tab: tab, active: i == ui.activeTab && files.active == nil && !files.tasksShown, closable: ui.tabs.count > 1)
            }
            TasksTabButton(model: tasks.model)
            ForEach(files.docs, id: \.path) { FileTabButton(doc: $0) }
            Button { ui.newTab() } label: {
                Text("+").font(Type.ui(Type.value)).foregroundColor(p.muted)
                    .padding(.horizontal, 12).padding(.vertical, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New tab (⌘T)")
            .accessibilityLabel("New tab")
            Spacer(minLength: 0)
        }
        .frame(height: 28)
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
    }
}

struct TabButton: View {
    @EnvironmentObject var ui: UIModel
    let index: Int
    let tab: TabInfo
    let active: Bool
    let closable: Bool
    @State private var hover = false
    @State private var dropping = false
    private static let dragPrefix = "neodex-tab:"

    var body: some View {
        let p = ui.palette
        let color: Color? = Tab.colors.first(where: { $0.name == tab.color }).map { RGB($0.hex).color() }
        HStack(spacing: 8) {
            if let color { RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 8, height: 8).accessibilityLabel(tab.color ?? "") }
            Text(tab.title).lineLimit(1).truncationMode(.tail)
            if tab.zoomed { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 9)).help("One pane is zoomed (⇧⌘↩)").accessibilityLabel("zoomed") }
            if tab.bell { Image(systemName: "bell.fill").font(.system(size: 9)).foregroundColor(p.warn).accessibilityLabel("bell rang") }
            if closable {
                Button { ui.closeTab(index) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
                }
                .buttonStyle(.plain)
                .opacity(hover ? 1 : 0.55)
                .help("Close tab")
                .accessibilityLabel("Close tab \(tab.title)")
            }
        }
        .font(Type.ui(Type.meta))
        .foregroundColor(active ? p.accent : hover ? p.text : p.muted)
        .padding(.horizontal, 12)
        .frame(maxWidth: 220, maxHeight: .infinity)
        .background(active ? p.accentFaint : .clear)
        .overlay(alignment: .bottom) { if active { Rectangle().fill(color ?? p.accent).frame(height: 2) } }
        .overlay(alignment: .trailing) { Rectangle().fill(p.line).frame(width: 1) }
        .overlay(alignment: .leading) { if dropping { Rectangle().fill(p.accent).frame(width: 2) } }
        .contentShape(Rectangle())
        .onTapGesture { ui.selectTab(index) }
        .onDrag { NSItemProvider(object: "\(TabButton.dragPrefix)\(index)" as NSString) }
        .onDrop(of: [.plainText], isTargeted: $dropping) { items in
            _ = items.first?.loadObject(ofClass: NSString.self) { s, _ in
                guard let s = s as? String, s.hasPrefix(TabButton.dragPrefix), let from = Int(s.dropFirst(TabButton.dragPrefix.count)) else { return }
                DispatchQueue.main.async { ui.moveTab(from, index) }
            }
            return true
        }
        .contextMenu {
            Button("Rename…") { ui.renameTab(index) }
            Menu("Colour") {
                ForEach(Tab.colors, id: \.name) { c in
                    Button { ui.colorTab(index, c.name) } label: { Text((tab.color == c.name ? "✓ " : "") + c.name.capitalized) }
                }
                Divider()
                Button("None") { ui.colorTab(index, nil) }
            }
            Divider()
            Button("Move Left") { ui.moveTab(index, index - 1) }.disabled(index == 0)
            Button("Move Right") { ui.moveTab(index, index + 1) }.disabled(index == ui.tabs.count - 1)
            if closable {
                Divider()
                Button("Close Tab") { ui.closeTab(index) }
            }
        }
        .onHover { hover = $0 }
        .help(index < 9 ? "\(tab.title) · ⌘\(index + 1)" : tab.title)
    }
}

@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let terminal = TerminalContainer()

    init(ui: UIModel, stats: StatsModel, side: SideModels, places: Places, approvals: ApprovalsModel, files: OpenFiles, tasks: TasksPage, sessions: SessionsModel, search: SearchModel, remote: RemoteBrowser) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 720, height: 420)
        window.contentView = NSHostingView(rootView: RootView(terminal: terminal, side: side, approvals: approvals).environmentObject(ui).environmentObject(stats).environmentObject(places).environmentObject(files).environmentObject(tasks).environmentObject(sessions).environmentObject(search).environmentObject(remote))
        window.delegate = self
        applyTheme(ui.theme, opacity: ui.config.backgroundOpacity ?? 1)
        window.center()
        window.setFrameAutosaveName("neodex-main")
    }

    /// Closing the window quits. Asked first, so Cancel (unsaved files) leaves it open.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func applyTheme(_ t: Theme, opacity: Double) {
        let bg = RGB(t.bg)
        window.backgroundColor = NSColor(srgbRed: bg.r / 255, green: bg.g / 255, blue: bg.b / 255, alpha: opacity)
        window.isOpaque = opacity >= 1
        window.appearance = NSAppearance(named: RGB(t.bg).luminance > 0.5 ? .aqua : .darkAqua)
    }
}
