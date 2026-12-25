// Browsing an SSH host's files in the panel under the terminal: open to edit, upload (drop
// them in), download, new folder, rename, delete. Each step is one sftp or scp run with your
// ssh config, keys and agent, so nothing stays connected in between.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct RemoteEntry: Identifiable, Equatable {
    enum Kind { case folder, link, file }
    let name: String
    let kind: Kind
    let size: UInt64
    /// As sftp writes it: "Dec 24 23:51", or "Jan  2  2020" when it's older.
    let date: String
    var id: String { name }
}

/// sftp, one short script at a time.
enum SFTP {
    /// `s` as one word of an sftp script. nil for control characters: a line break would start
    /// a new command, and `!` runs one on this Mac.
    static func quote(_ s: String) -> String? {
        guard !s.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return nil }
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Run a command with quoted arguments on `host`; its output, or why it failed.
    static func run(_ host: String, _ lines: [(command: String, args: [String])]) -> Outcome {
        guard let to = SSHHosts.arguments(host) else { return .failed("\(host) doesn't look like an SSH host") }
        var script = ""
        for l in lines {
            let args = l.args.map(quote)
            guard !args.contains(nil) else { return .failed("That name has characters in it that can't be sent.") }
            script += "@" + ([l.command] + args.compactMap { $0 }).joined(separator: " ") + "\n"
        }
        let port = to.count == 3 ? ["-P", to[1]] : []
        return RemoteFiles.tool("sftp", ["-b", "-"] + port + [to.last!], input: script)
    }

    /// The folder's full path and what's in it. `path` nil: the home folder.
    static func list(_ host: String, _ path: String?) -> Result<(path: String, entries: [RemoteEntry]), Refused> {
        switch run(host, (path.map { [("cd", [$0])] } ?? []) + [("pwd", []), ("ls -lan", [])]) {
        case .failed(let e): return .failure(Refused(why: e))
        case .ok(let out):
            let lines = out.split(separator: "\n").map(String.init)
            let head = "Remote working directory: "
            guard let at = lines.firstIndex(where: { $0.hasPrefix(head) }) else { return .failure(Refused(why: "\(host) didn't answer like an SFTP server.")) }
            return .success((String(lines[at].dropFirst(head.count)), lines[(at + 1)...].compactMap(entry).sorted {
                ($0.kind == .folder) != ($1.kind == .folder) ? $0.kind == .folder : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }))
        }
    }

    struct Refused: Error { let why: String }

    /// `-rw-r--r--    ? 501      0               3 Dec 24 23:51 name with spaces`
    private static let line = try! NSRegularExpression(pattern: #"^(\S)\S{9,10}\s+\S+\s+\S+\s+\S+\s+(\d+) (\S{3}\s+\d+\s+[\d:]+) (.+)$"#)

    static func entry(_ s: String) -> RemoteEntry? {
        guard let m = line.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        let part = { (i: Int) in String(s[Range(m.range(at: i), in: s)!]) }
        let name = part(4)
        // The name becomes part of a path here too, so a server doesn't get to put a / in it.
        guard name != ".", name != "..", !name.contains("/") else { return nil }
        return RemoteEntry(name: name, kind: part(1) == "d" ? .folder : part(1) == "l" ? .link : .file, size: UInt64(part(2)) ?? 0, date: part(3))
    }
}

@MainActor
final class RemoteBrowser: ObservableObject {
    struct Transfer: Identifiable {
        enum State: Equatable { case running, done, failed(String) }
        let id = UUID()
        let name: String
        let upload: Bool
        var state = State.running
        /// Where a download landed.
        var local: URL?
        fileprivate var process: Process?
    }

    /// The host shown in the panel; nil shows this Mac's files.
    @Published private(set) var host: String?
    @Published private(set) var path = ""
    @Published private(set) var entries: [RemoteEntry] = []
    @Published private(set) var loading = false
    @Published private(set) var error = ""
    @Published private(set) var transfers: [Transfer] = []

    /// Opens a file in a tab to edit it (set by the app).
    var edit: (RemoteFiles.Copy) -> Void = { _ in }
    var downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    private var seq = 0
    /// A few at a time: each is a connection, and servers refuse too many at once.
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()

    /// A folder on a host. Actions that ask first take the one shown when they were chosen,
    /// since another may be showing by the time you answer.
    struct Place: Equatable {
        let host: String, path: String
        func full(_ name: String) -> String { path.hasSuffix("/") ? path + name : path + "/" + name }
    }
    var place: Place? { host.flatMap { path.isEmpty ? nil : Place(host: $0, path: path) } }

    func open(_ host: String) {
        self.host = host
        path = ""
        entries = []
        load(nil)
    }

    func close() {
        host = nil
        seq += 1 // a listing on its way is for nobody
        error = ""
        entries = []
    }

    /// Show a folder. `orOpen`: a link, which may turn out to be a file.
    func load(_ to: String?, orOpen file: Bool = false) {
        guard let host else { return }
        seq += 1
        let mine = seq
        loading = true
        background { SFTP.list(host, to) } then: { [self] r in
            guard mine == seq else { return }
            loading = false
            switch r {
            case .success(let l): path = l.path; entries = l.entries; error = ""
            case .failure(let e):
                if file, let to { edit(RemoteFiles.Copy(host: host, path: to)) } else { error = e.why }
            }
        }
    }

    func reload() { load(path.isEmpty ? nil : path) }

    func activate(_ e: RemoteEntry) {
        guard let place else { return }
        let host = place.host, p = place.full(e.name)
        switch e.kind {
        case .folder: load(p)
        case .link: load(p, orOpen: true)
        case .file:
            if e.size > 2_000_000 {
                error = "\(e.name) is too big to edit here (\(Format.bytes(e.size))). Download it from its right-click menu."
            } else {
                edit(RemoteFiles.Copy(host: host, path: p))
            }
        }
    }

    // MARK: Changes

    /// `what` failed, and the usual reason when the server gives none (it says "Failure").
    private func change(_ at: Place, _ command: String, _ args: [String], what: String, usually: String) {
        background { SFTP.run(at.host, [(command, args)]) } then: { [self] r in
            guard host == at.host else { return }
            guard case .failed(let e) = r else { return reload() }
            // sftp's line is `remote rename "/a" to "/b": Failure`; the reason is at the end.
            let reason = e.hasPrefix("remote ") ? e.components(separatedBy: "\": ").last! : e
            error = "\(what): \(reason == "Failure" ? usually : reason)"
        }
    }

    private func named(_ name: String, _ then: (String) -> Void) {
        if name.isEmpty || name == "." || name == ".." || name.contains("/") { error = "\"\(name)\" can't be a file name."; return }
        then(name)
    }

    func newFolder(_ name: String, in at: Place) { named(name) { change(at, "mkdir", [at.full($0)], what: "Couldn't create \($0)", usually: "something with that name is there already.") } }
    /// -l: refuses when the new name is taken; the usual rename replaces that file.
    func rename(_ e: RemoteEntry, to name: String, in at: Place) { named(name) { change(at, "rename -l", [at.full(e.name), at.full($0)], what: "Couldn't rename \(e.name)", usually: "something called \($0) is there already.") } }
    /// A folder has to be empty.
    func delete(_ e: RemoteEntry, in at: Place) { change(at, e.kind == .folder ? "rmdir" : "rm", [at.full(e.name)], what: "Couldn't delete \(e.name)", usually: e.kind == .folder ? "it isn't empty." : "the host refused.") }

    // MARK: Transfers

    /// Into a hidden folder of its own first, then beside your other downloads under a name
    /// that's free at that moment: nothing already there is replaced, or removed on a failure.
    func download(_ e: RemoteEntry, in at: Place) {
        let fm = FileManager.default, folder = downloads
        let staging = folder.appendingPathComponent(".neodex-\(UUID().uuidString)", isDirectory: true)
        let here = staging.appendingPathComponent(e.name)
        let from = RemoteFiles.Copy(host: at.host, path: at.full(e.name))
        start(Transfer(name: e.name, upload: false)) { started in
            do { try fm.createDirectory(at: staging, withIntermediateDirectories: false) } catch { return error.localizedDescription }
            return RemoteFiles.get(from, to: here.path, started: started)
        } done: { [self] t in
            defer { try? fm.removeItem(at: staging) }
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: here.path, isDirectory: &isFolder) else { return }
            if case .failed(let why) = t.state {
                // scp copies what it can of a folder and then says it failed: keep what came.
                // Half a file is no use, nor is what you cancelled.
                guard isFolder.boolValue, why != Self.cancelled else { return }
                update(t.id) { $0.state = .failed("Not everything could be copied: \(why)") }
            }
            let base = (e.name as NSString).deletingPathExtension, ext = (e.name as NSString).pathExtension
            var to = folder.appendingPathComponent(e.name), n = 2
            while true {
                do {
                    try fm.moveItem(at: here, to: to) // refuses a name that's taken
                    update(t.id) { $0.local = to }
                    return
                } catch CocoaError.fileWriteFileExists {
                    to = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                    n += 1
                } catch {
                    update(t.id) { $0.state = .failed(error.localizedDescription) }
                    return
                }
            }
        }
    }

    private static let cancelled = "Cancelled"

    /// Copy files and folders into a folder. `replace` is asked with the names that
    /// are there already.
    func upload(_ files: [URL], to at: Place, replace: @escaping @MainActor ([String]) -> Bool) {
        guard !files.isEmpty else { return }
        background { SFTP.list(at.host, at.path) } then: { [self] r in
            let there: [RemoteEntry]
            switch r {
            case .failure(let e): error = e.why; return
            case .success(let l): there = l.entries
            }
            // Some hosts (a Mac) take readme.txt and README.txt for one file.
            let names = Set(there.map { $0.name.lowercased() })
            let taken = files.map(\.lastPathComponent).filter { names.contains($0.lowercased()) }.sorted()
            guard taken.isEmpty || replace(taken) else { return }
            let to = RemoteFiles.Copy(host: at.host, path: at.full(""))
            for f in files {
                start(Transfer(name: f.lastPathComponent, upload: true)) { RemoteFiles.put(f.path, into: to, started: $0) } done: { [self] _ in
                    if place == at { reload() }
                }
            }
        }
    }

    private func start(_ t: Transfer, _ work: @escaping (@escaping (Process) -> Void) -> String?, done: @escaping @MainActor (Transfer) -> Void) {
        transfers.insert(t, at: 0)
        let id = t.id
        let started: (Process) -> Void = { p in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.update(id) { t in
                    t.process = p
                    if t.state != .running { p.terminate() } // cancelled as it began
                }
            } }
        }
        queue.addOperation { [weak self] in
            // Cancelled while it waited its turn?
            let wanted = DispatchQueue.main.sync { MainActor.assumeIsolated { self?.transfers.contains { $0.id == id && $0.state == .running } ?? false } }
            let failed = wanted ? work(started) : nil
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                self.update(id) { t in
                    t.process = nil
                    if t.state == .running { t.state = failed.map { .failed($0) } ?? .done }
                }
                if let t = self.transfers.first(where: { $0.id == id }) { done(t) }
            } }
        }
    }

    private func update(_ id: UUID, _ f: (inout Transfer) -> Void) {
        if let i = transfers.firstIndex(where: { $0.id == id }) { f(&transfers[i]) }
    }

    func cancel(_ t: Transfer) {
        update(t.id) { $0.state = .failed(Self.cancelled) }
        t.process?.terminate()
    }

    func clearFinished() { transfers.removeAll { $0.state != .running } }

    private func background<T>(_ work: @escaping () -> T, then: @escaping @MainActor (T) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = work()
            DispatchQueue.main.async { MainActor.assumeIsolated { then(r) } }
        }
    }
}

// MARK: View

struct RemotePanel: View {
    @EnvironmentObject var ui: UIModel
    @ObservedObject var model: RemoteBrowser
    let host: String
    @AppStorage("filesShowHidden") private var showHidden = false
    @State private var dropping = false

    var body: some View {
        let p = ui.palette
        let shown = model.entries.filter { showHidden || !$0.name.hasPrefix(".") }
        Panel(title: "Files on \(host)", grow: true) {
            HStack(alignment: .top, spacing: 12) {
                transfers.frame(width: 168)
                Rectangle().fill(p.line).frame(width: 1)
                VStack(alignment: .leading, spacing: 0) {
                    if !model.error.isEmpty { note(model.error, p.warn) }
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if !model.path.isEmpty, model.path != "/" {
                                RemoteRow(entry: nil, action: { model.load((model.path as NSString).deletingLastPathComponent) })
                            }
                            ForEach(shown) { e in
                                RemoteRow(entry: e, action: { model.activate(e) }).contextMenu { if let at = model.place { menu(e, at) } }
                            }
                        }
                        if model.loading, model.entries.isEmpty { note("Connecting to \(host)…", p.muted) }
                        else if shown.isEmpty, !model.path.isEmpty {
                            note(model.entries.isEmpty ? "This folder is empty. Drop files here to upload them." : "Only dotfiles here. Use Show dotfiles above to list them.", p.muted)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
                .overlay { if dropping { Rectangle().stroke(p.accent, lineWidth: 1).allowsHitTesting(false) } }
                .onDrop(of: [.fileURL], isTargeted: $dropping, perform: drop)
            }
            .frame(maxHeight: .infinity)
        }
        .overlay(alignment: .topTrailing) { tools.padding(.top, 8).padding(.trailing, 12) }
    }

    private var tools: some View {
        HStack(spacing: 12) {
            ToolButton(showHidden ? "Hide dotfiles" : "Show dotfiles") { showHidden.toggle() }
            ToolButton("Upload…", icon: "arrow.up.doc", help: "Copy files or folders into this folder") {
                guard let at = model.place else { return }
                let o = NSOpenPanel()
                o.canChooseDirectories = true
                o.allowsMultipleSelection = true
                o.prompt = "Upload"
                if o.runModal() == .OK { model.upload(o.urls, to: at, replace: confirmReplace) }
            }
            ToolButton("New folder", icon: "folder.badge.plus") {
                guard let at = model.place else { return }
                if let n = Dialogs.ask("New folder", "In \(at.path) on \(host).", placeholder: "Name", button: "Create"), !n.isEmpty { model.newFolder(n, in: at) }
            }
            ToolButton("", icon: "arrow.clockwise", help: "Reload this folder") { model.reload() }
            ToolButton(model.path.isEmpty ? "…" : model.path, help: "Go to a folder on \(host)") {
                if let to = Dialogs.ask("Go to a folder on \(host)", "Its full path, like /var/log.", initial: model.path, button: "Go"), !to.isEmpty { model.load(to) }
            }
            .frame(maxWidth: 260)
            ToolButton("Close", icon: "xmark", help: "Back to this Mac's files") { model.close() }
        }
    }

    private var transfers: some View {
        let p = ui.palette
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("TRANSFERS").font(Type.ui(Type.label)).tracking(1.4).foregroundColor(p.muted)
                    Spacer()
                    if model.transfers.contains(where: { $0.state != .running }) { ToolButton("Clear") { model.clearFinished() } }
                }
                ForEach(model.transfers) { t in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Image(systemName: t.upload ? "arrow.up" : "arrow.down").font(.system(size: 9)).foregroundColor(p.accentDim)
                                .accessibilityLabel(t.upload ? "Upload" : "Download")
                            Text(t.name).font(Type.ui(Type.body)).foregroundColor(p.text).lineLimit(1).truncationMode(.middle)
                        }
                        switch t.state {
                        case .running: HStack { Text("Copying…"); Spacer(); ToolButton("Cancel") { model.cancel(t) } }
                        case .done:
                            if let l = t.local { ToolButton("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([l]) } } else { Text("Uploaded") }
                        case .failed(let e):
                            Text(e).foregroundColor(p.warn).lineLimit(3).help(e)
                            if let l = t.local { ToolButton("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([l]) } }
                        }
                    }
                    .font(Type.ui(Type.label)).foregroundColor(p.muted)
                }
                if model.transfers.isEmpty {
                    Text("Drop files or folders on the list to upload them. Right-click a file to download it.")
                        .font(Type.ui(Type.meta)).foregroundColor(p.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func menu(_ e: RemoteEntry, _ at: RemoteBrowser.Place) -> some View {
        Button("Open") { model.activate(e) }
        Button("Download") { model.download(e, in: at) }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(at.full(e.name), forType: .string)
        }
        Divider()
        Button("Rename…") {
            if let n = Dialogs.ask("Rename \(e.name)", "\(at.full(e.name)) on \(host).", initial: e.name, button: "Rename"), !n.isEmpty, n != e.name { model.rename(e, to: n, in: at) }
        }
        Button("Delete…") {
            if ask("Delete \(e.name) from \(host)?", at.full(e.name) + "\n\n" + (e.kind == .folder ? "Only an empty folder can be deleted here. " : "") + "There's no Trash on the host: this can't be undone.", "Delete") { model.delete(e, in: at) }
        }
    }

    private func note(_ s: String, _ c: Color) -> some View {
        Text(s).font(Type.ui(Type.meta)).foregroundColor(c).padding(4).textSelection(.enabled)
    }

    private func ask(_ title: String, _ info: String, _ button: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.addButton(withTitle: button).hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    private func confirmReplace(_ names: [String]) -> Bool {
        ask(names.count == 1 ? "Replace \(names[0]) on \(host)?" : "Replace \(names.count) items on \(host)?",
            (names.count > 1 ? names.prefix(8).joined(separator: ", ") + (names.count > 8 ? "…" : "") + "\n\n" : "")
                + "They're in this folder already. In a folder, only the files with the same names are replaced. This can't be undone.", "Replace")
    }

    private func drop(_ items: [NSItemProvider]) -> Bool {
        guard let at = model.place else { return false }
        let group = DispatchGroup()
        var urls: [URL] = []
        for i in items where i.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = i.loadObject(ofClass: URL.self) { u, _ in
                DispatchQueue.main.async { if let u, u.isFileURL { urls.append(u) }; group.leave() }
            }
        }
        group.notify(queue: .main) { model.upload(urls, to: at, replace: confirmReplace) }
        return true
    }
}

private struct RemoteRow: View {
    @EnvironmentObject var ui: UIModel
    /// nil: the "Go up" row.
    let entry: RemoteEntry?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = ui.palette
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: entry == nil ? "arrow.up" : entry!.kind == .folder ? "folder" : entry!.kind == .link ? "link" : "doc")
                    .font(.system(size: 10)).foregroundColor(p.accentDim).frame(width: 14)
                Text(entry?.name ?? "Go up").foregroundColor(p.text).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                Text(entry.map { $0.kind == .file ? Format.bytes($0.size) : "" } ?? "").frame(width: 80, alignment: .trailing)
                Text(entry?.date ?? "").frame(width: 100, alignment: .trailing)
            }
            .font(Type.ui(Type.body)).monospacedDigit().foregroundColor(p.muted)
            .padding(.vertical, 3).padding(.horizontal, 6)
            .background(hover ? p.accentFaint : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(entry?.name.hasPrefix(".") == true ? 0.55 : 1)
        .onHover { hover = $0 }
    }
}
