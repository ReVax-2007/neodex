// The Files panel under the terminal: the focused pane's folder, pinned and frequent
// places, and a folder menu (go there, new tab, pin, copy path, open in an app).
// A port of FilesPanel.svelte, FolderMenu.svelte and places.svelte.ts.

import AppKit
import CNeodexCore
import SwiftUI

struct DirEntry: Codable, Identifiable {
    let name: String
    let path: String
    let isDir: Bool
    let isSymlink: Bool
    let hidden: Bool
    let size: UInt64
    /// ms since the epoch.
    let modified: Double?
    var id: String { path }
}

struct Listing: Codable {
    let path: String
    let parent: String?
    let entries: [DirEntry]
    let mount: String?
    let mountUsedPct: Double?
}

struct FolderApp: Codable, Identifiable {
    let name: String
    let path: String
    var id: String { path }
}

private struct FolderResult<T: Codable>: Codable {
    let ok: T?
    let error: String?
}

/// Pinned folders, visit counts (for Frequent) and the last app a folder was opened in.
@MainActor
final class Places: ObservableObject {
    private struct Visit: Codable {
        var n: Int
        var last: Double
    }

    private struct Saved: Codable {
        var pinned: [String] = []
        var visits: [String: Visit] = [:]
        var lastApp: String?
    }

    private static let key = "places"
    private static let maxTracked = 300

    @Published private var saved: Saved
    @Published private(set) var apps: [FolderApp] = []

    init() {
        saved = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let a: [FolderApp] = Core.decode(neodex_folder_apps()) ?? []
            DispatchQueue.main.async { self?.apps = a }
        }
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    var pinned: [String] { saved.pinned }
    func isPinned(_ dir: String) -> Bool { saved.pinned.contains(dir) }

    func togglePin(_ dir: String) {
        guard !dir.isEmpty else { return } // no folder yet
        if isPinned(dir) { saved.pinned.removeAll { $0 == dir } } else { saved.pinned.append(dir) }
        persist()
    }

    /// Visits weighted by recency, like zoxide's frecency.
    private func score(_ v: Visit, now: Double) -> Double {
        let age = now - v.last
        return Double(v.n) * (age < 3_600_000 ? 4 : age < 86_400_000 ? 2 : age < 7 * 86_400_000 ? 1 : 0.25)
    }

    func visit(_ dir: String) {
        guard !dir.isEmpty else { return }
        let now = Date().timeIntervalSince1970 * 1000
        saved.visits[dir] = Visit(n: (saved.visits[dir]?.n ?? 0) + 1, last: now)
        if saved.visits.count > Self.maxTracked {
            // Forget the least useful folders.
            let drop = saved.visits.sorted { score($0.value, now: now) < score($1.value, now: now) }.prefix(saved.visits.count - Self.maxTracked)
            for (k, _) in drop { saved.visits[k] = nil }
        }
        persist()
    }

    /// Most visited folders that aren't pinned (home and / are too common to be useful).
    func frequent(_ limit: Int) -> [String] {
        let now = Date().timeIntervalSince1970 * 1000
        let home = NSHomeDirectory()
        return saved.visits
            .filter { !saved.pinned.contains($0.key) && $0.key != "/" && $0.key != home }
            .sorted { score($0.value, now: now) > score($1.value, now: now) }
            .prefix(limit)
            .map(\.key)
    }

    /// Apps in menu order: the one used last first.
    var appsByUse: [FolderApp] {
        guard let last = apps.first(where: { $0.path == saved.lastApp }) else { return apps }
        return [last] + apps.filter { $0.path != last.path }
    }

    /// nil, or why it couldn't.
    func open(_ dir: String, in app: FolderApp) -> String? {
        let r: FolderResult<Bool?>? = Core.decode(neodex_open_in_app(app.path, dir))
        if let e = r?.error ?? (r == nil ? "no answer" : nil) { return "Couldn't open \(dir) in \(app.name): \(e)" }
        saved.lastApp = app.path
        persist()
        return nil
    }
}

/// The listing of the focused pane's folder, reloaded when it changes or a command ends.
@MainActor
final class FilesModel: ObservableObject {
    @Published private(set) var listing: Listing?
    @Published private(set) var error = ""
    private var seq = 0

    func load(_ path: String) {
        guard !path.isEmpty else { return }
        seq += 1
        let mine = seq
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r: FolderResult<Listing>? = Core.decode(neodex_list_dir(path))
            DispatchQueue.main.async {
                // Only the newest request may land: after `cd a; cd b`, a slow `a` mustn't win.
                guard let self, mine == self.seq else { return }
                if let l = r?.ok {
                    self.listing = l
                    self.error = ""
                } else {
                    self.error = r?.error ?? "no answer"
                }
            }
        }
    }
}

func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

func prettyPath(_ p: String) -> String {
    let home = NSHomeDirectory()
    return p == home ? "~" : p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
}

/// The folder menu, at the pointer.
@MainActor
enum FolderMenu {
    private final class Item: NSMenuItem {
        var run: () -> Void = {}
        @objc func fire() { run() }
    }

    static func show(_ dir: String, ui: UIModel, places: Places, report: @escaping (String) -> Void) {
        let menu = NSMenu()
        let head = NSMenuItem(title: (dir as NSString).lastPathComponent.isEmpty ? "/" : (dir as NSString).lastPathComponent, action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        func add(_ title: String, _ run: @escaping () -> Void) {
            let i = Item(title: title, action: #selector(Item.fire), keyEquivalent: "")
            i.target = i
            i.run = run
            menu.addItem(i)
        }
        add("Go Here in the Terminal") { report(ui.changeDir(dir) ?? "") }
        add("New Tab Here") { ui.newTabIn(dir) }
        add(places.isPinned(dir) ? "Unpin" : "Pin to Places") { places.togglePin(dir) }
        add("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(dir, forType: .string)
        }
        if !places.appsByUse.isEmpty {
            menu.addItem(.separator())
            for app in places.appsByUse {
                add("Open in \(app.name)") { report(places.open(dir, in: app) ?? "") }
            }
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

/// A small text or icon button in a panel's title row.
struct ToolButton: View {
    @EnvironmentObject var ui: UIModel
    let label: String
    let icon: String?
    let on: Bool
    let help: String
    let action: () -> Void

    init(_ label: String, icon: String? = nil, on: Bool = false, help: String = "", action: @escaping () -> Void) {
        self.label = label; self.icon = icon; self.on = on; self.help = help.isEmpty ? label : help; self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.system(size: 10)) }
                if !label.isEmpty { Text(label).lineLimit(1).truncationMode(.head) }
            }
            .font(Type.ui(Type.label))
            .foregroundColor(on ? ui.palette.accent : ui.palette.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Under the terminal: this Mac's files, or an SSH host's while one is being browsed.
struct BottomPanel: View {
    @EnvironmentObject var remote: RemoteBrowser
    var body: some View {
        if let host = remote.host { RemotePanel(model: remote, host: host) } else { FilesPanel() }
    }
}

struct FilesPanel: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var openFiles: OpenFiles
    @EnvironmentObject var places: Places
    @StateObject private var files = FilesModel()
    @AppStorage("filesShowHidden") private var showHidden = false
    @AppStorage("filesView") private var view = "grid"
    @State private var notice = ""
    private static let maxShown = 400

    var body: some View {
        let p = ui.palette
        let shown = (files.listing?.entries ?? []).filter { showHidden || !$0.hidden }
        Panel(title: "Filesystem", grow: true) {
            HStack(alignment: .top, spacing: 12) {
                placesList.frame(width: 168)
                Rectangle().fill(p.line).frame(width: 1)
                VStack(alignment: .leading, spacing: 0) {
                    if !files.error.isEmpty {
                        Text("Can't list this folder: \(files.error). cd somewhere else in the terminal to load another folder.")
                            .font(Type.ui(Type.meta)).foregroundColor(p.warn).padding(4)
                    } else {
                        ScrollView {
                            if view == "grid" { grid(Array(shown.prefix(Self.maxShown))) } else { list(Array(shown.prefix(Self.maxShown))) }
                            if let l = files.listing, shown.isEmpty {
                                note(l.entries.isEmpty ? "This folder is empty." : "Only dotfiles here. Use Show dotfiles above to list them.")
                            }
                            if shown.count > Self.maxShown { note("+\(shown.count - Self.maxShown) more not shown") }
                        }
                    }
                    if !notice.isEmpty { note(notice) }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 12) {
                (Text("Disk ") + Text(files.listing?.mount ?? "--").foregroundColor(p.text))
                (Text(files.listing?.mountUsedPct.map { String(format: "%.0f%%", $0) } ?? "--%").foregroundColor(p.text) + Text(" used"))
                Bar(fraction: (files.listing?.mountUsedPct ?? 0) / 100, height: 6)
            }
            .font(Type.ui(Type.meta)).monospacedDigit().foregroundColor(p.muted)
            .padding(.top, 8)
        }
        .overlay(alignment: .topTrailing) { tools.padding(.top, 8).padding(.trailing, 12) }
        .onAppear { files.load(ui.cwdPath) }
        .onChange(of: ui.cwdPath) { files.load($0) }
        .onChange(of: ui.commandTick) { _ in files.load(ui.cwdPath) }
    }

    private var tools: some View {
        let p = ui.palette
        let pinned = places.isPinned(ui.cwdPath)
        return HStack(spacing: 12) {
            ToolButton(showHidden ? "Hide dotfiles" : "Show dotfiles") { showHidden.toggle() }
            ToolButton("", icon: "square.grid.2x2", on: view == "grid", help: "Grid view") { view = "grid" }
            ToolButton("", icon: "list.bullet", on: view == "list", help: "List view") { view = "list" }
            ToolButton(pinned ? "Pinned" : "Pin", icon: "pin", on: pinned, help: pinned ? "Unpin this folder" : "Pin this folder to Places") {
                places.togglePin(ui.cwdPath)
            }
            ToolButton("Open in…", icon: "arrow.up.forward.square", help: "Open this folder in an app, a new tab…") {
                FolderMenu.show(ui.cwdPath, ui: ui, places: places, report: report)
            }
            Text(prettyPath(ui.cwdPath)).font(Type.ui(Type.meta)).foregroundColor(p.text).lineLimit(1).truncationMode(.head)
        }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(Type.ui(Type.meta)).foregroundColor(ui.palette.muted).padding(4)
    }

    private func report(_ msg: String) {
        notice = msg
        if !msg.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if notice == msg { notice = "" } }
        }
    }

    private func activate(_ e: DirEntry) {
        if e.isDir { cd(e.path) } else { openFiles.open(e.path) }
    }

    private func cd(_ path: String) {
        if let err = ui.changeDir(path) { report(err) }
    }

    // MARK: Places

    private var placesList: some View {
        let p = ui.palette
        let frequent = places.frequent(6)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                section("Pinned")
                ForEach(places.pinned, id: \.self) { place($0) }
                if places.pinned.isEmpty { hint("Pin folders with the pin button or a folder's right-click menu.") }
                section("Frequent").padding(.top, 10)
                ForEach(frequent, id: \.self) { place($0) }
                if frequent.isEmpty { hint("Folders you visit often show up here.") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityLabel("Places")
        .foregroundColor(p.text)
    }

    private func section(_ s: String) -> some View {
        Text(s.uppercased()).font(Type.ui(Type.label)).tracking(1.4).foregroundColor(ui.palette.muted).padding(.bottom, 4)
    }

    private func hint(_ s: String) -> some View {
        Text(s).font(Type.ui(Type.meta)).foregroundColor(ui.palette.muted).fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
    }

    private func place(_ d: String) -> some View {
        PlaceRow(dir: d, here: d == ui.cwdPath, go: { cd(d) }, menu: { FolderMenu.show(d, ui: ui, places: places, report: report) })
            .contextMenu { folderMenuItems(d) }
    }

    // MARK: Entries

    private func grid(_ entries: [DirEntry]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 6)], spacing: 4) {
            if let up = files.listing?.parent {
                GridItemView(name: "Go up", symbol: "arrow.up.square", dim: false, link: false, path: nil) { cd(up) }
            }
            ForEach(entries) { e in
                GridItemView(name: e.name, symbol: e.isDir ? "folder.fill" : e.isSymlink ? "link" : "doc.fill",
                             dim: e.hidden, link: e.isSymlink, path: e.path) { activate(e) }
                    .contextMenu { if e.isDir { folderMenuItems(e.path) } }
            }
        }
    }

    private func list(_ entries: [DirEntry]) -> some View {
        LazyVStack(spacing: 0) {
            if let up = files.listing?.parent {
                ListRowView(entry: nil, title: "Go up") { cd(up) }
            }
            ForEach(entries) { e in
                ListRowView(entry: e, title: e.name) { activate(e) }
                    .contextMenu { if e.isDir { folderMenuItems(e.path) } }
            }
        }
    }

    @ViewBuilder private func folderMenuItems(_ dir: String) -> some View {
        Button("Go Here in the Terminal") { cd(dir) }
        Button("New Tab Here") { ui.newTabIn(dir) }
        Button(places.isPinned(dir) ? "Unpin" : "Pin to Places") { places.togglePin(dir) }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(dir, forType: .string)
        }
        if !places.appsByUse.isEmpty {
            Divider()
            ForEach(places.appsByUse) { app in
                Button("Open in \(app.name)") { report(places.open(dir, in: app) ?? "") }
            }
        }
    }
}

private struct PlaceRow: View {
    @EnvironmentObject var ui: UIModel
    let dir: String
    let here: Bool
    let go: () -> Void
    let menu: () -> Void
    @State private var hover = false

    var body: some View {
        let p = ui.palette
        let name = (dir as NSString).lastPathComponent
        HStack(spacing: 0) {
            Button(action: go) {
                Text(name.isEmpty ? "/" : name).font(Type.ui(Type.body)).foregroundColor(here ? p.accent : p.text)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 3).padding(.horizontal, 4).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(dir): go here")
            Button(action: menu) {
                Image(systemName: "ellipsis").font(.system(size: 10)).foregroundColor(p.muted)
                    .padding(.horizontal, 4).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hover ? 1 : 0)
            .help("Open in an app, new tab, pin…")
            .accessibilityLabel("More for \(name)")
        }
        .background(hover ? p.accentFaint : .clear)
        .onHover { hover = $0 }
    }
}

/// A grid cell. Files and folders can be dragged onto a terminal to type their path.
private struct GridItemView: View {
    @EnvironmentObject var ui: UIModel
    let name: String
    let symbol: String
    let dim: Bool
    let link: Bool
    let path: String?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = ui.palette
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 24, weight: .light)).foregroundColor(p.accentDim).frame(height: 32)
                Text(name).font(Type.ui(Type.meta)).foregroundColor(p.text).lineLimit(1).truncationMode(.middle)
                    .underline(link)
            }
            .padding(.vertical, 6).padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .background(hover ? p.accentFaint : .clear)
            .overlay(Rectangle().stroke(hover ? p.lineHi : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(dim ? 0.55 : 1)
        .onHover { hover = $0 }
        .help(path ?? "Go up")
        .onDrag { path.map { NSItemProvider(object: URL(fileURLWithPath: $0) as NSURL) } ?? NSItemProvider() }
    }
}

private struct ListRowView: View {
    @EnvironmentObject var ui: UIModel
    let entry: DirEntry?
    let title: String
    let action: () -> Void
    @State private var hover = false

    private var kind: String {
        guard let e = entry else { return "" }
        if e.isDir { return e.isSymlink ? "Folder link" : "Folder" }
        let ext = e.name.contains(".") && !e.name.hasPrefix(".") ? (e.name as NSString).pathExtension.uppercased() : ""
        return (e.isSymlink ? "Link " : "") + (ext.isEmpty ? "File" : "\(ext) file")
    }

    var body: some View {
        let p = ui.palette
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: entry == nil ? "arrow.up" : entry!.isDir ? "folder" : "doc").font(.system(size: 10)).foregroundColor(p.accentDim)
                Text(title).foregroundColor(p.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(kind).frame(width: 90, alignment: .leading)
                Text(entry.map { $0.isDir ? "" : Format.bytes($0.size) } ?? "").frame(width: 70, alignment: .trailing)
                Text(entry?.modified.map { Date(timeIntervalSince1970: $0 / 1000).formatted(date: .numeric, time: .shortened) } ?? "")
                    .frame(width: 130, alignment: .trailing)
            }
            .font(Type.ui(Type.body)).monospacedDigit().foregroundColor(p.muted)
            .padding(.vertical, 3).padding(.horizontal, 6)
            .background(hover ? p.accentFaint : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(entry?.hidden == true ? 0.55 : 1)
        .onHover { hover = $0 }
        .onDrag { entry.map { NSItemProvider(object: URL(fileURLWithPath: $0.path) as NSURL) } ?? NSItemProvider() }
    }
}
