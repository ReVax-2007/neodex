// SSH hosts, editing files on them, broadcasting a command to several panes, and command
// forms: the features borrowed from Ashy Terminal. The palette and Shell menu use these.

import AppKit

/// A value, or a message saying why there isn't one.
enum Outcome { case ok(String), failed(String) }

// MARK: SSH hosts

/// A host to ssh to: from ~/.ssh/config, Tailscale, or typed by hand earlier.
struct SSHHost {
    /// What `ssh` is given: the config's Host name, a Tailscale name, or user@host.
    let target: String
    /// Where the port check connects: HostName, a Tailscale address, or the target itself.
    let address: String
    let port: Int
    /// The comment after the Host line's names (`Host web # PROXMOX`), "VPN" for Tailscale.
    let tag: String
    var endpoint: String { "\(address):\(port)" }
}

enum SSHHosts {
    /// Each Host block's names with its HostName, Port and tag.
    static func entries() -> [SSHHost] {
        var hosts: [SSHHost] = []
        var visited = Set<String>()
        read(NSHomeDirectory() + "/.ssh/config", into: &hosts, visited: &visited)
        return hosts
    }

    /// Picker entries: ssh config, then Tailscale machines, then hosts typed earlier.
    @MainActor static func everything() -> [SSHHost] {
        var seen = Set<String>()
        let typed = recent.compactMap { r -> SSHHost? in
            guard let args = arguments(r) else { return nil }
            let host = args.last!, port = args.count == 3 ? Int(args[1]) ?? 22 : 22
            let address = host.split(separator: "@").last.map(String.init) ?? host
            return SSHHost(target: r, address: address, port: port, tag: "recent")
        }
        return (entries() + peers + typed).filter { seen.insert($0.target).inserted }
    }

    private static func read(_ path: String, into hosts: inout [SSHHost], visited: inout Set<String>) {
        guard visited.insert(path).inserted, visited.count < 32,
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        // The block being read: its names and tag, then HostName and Port as they come.
        var names: [String] = [], tag = "", hostName: String?, port = 22
        func finish() {
            hosts += names.map { SSHHost(target: $0, address: hostName ?? $0, port: port, tag: tag) }
            names = []; tag = ""; hostName = nil; port = 22
        }
        for raw in text.split(whereSeparator: \.isNewline) {
            // A # starts a comment; on a Host line it's the host's tag.
            let parts = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let words = (parts.first ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
            guard let key = words.first?.lowercased() else { continue }
            switch key {
            case "host", "match":
                finish()
                if key == "host" {
                    names = words.dropFirst().filter { !$0.contains(where: { "*?!".contains($0) }) }
                    tag = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
                }
            case "hostname": if words.count > 1 { hostName = words[1] }
            case "port": if words.count > 1 { port = Int(words[1]) ?? 22 }
            case "include":
                finish()
                for pattern in words.dropFirst() {
                    let full = pattern.hasPrefix("/") ? pattern
                        : pattern.hasPrefix("~") ? NSHomeDirectory() + pattern.dropFirst()
                        : NSHomeDirectory() + "/.ssh/" + pattern
                    for file in glob(full) { read(file, into: &hosts, visited: &visited) }
                }
            default: break
            }
        }
        finish()
    }

    private static func glob(_ pattern: String) -> [String] {
        var g = glob_t()
        defer { globfree(&g) }
        guard Darwin.glob(pattern, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_matchc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }

    /// The tailscale command: on PATH (Homebrew), or inside Tailscale.app.
    private static var tailscaleBinary: String? {
        ["/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
         "/Applications/Tailscale.app/Contents/Resources/bin/tailscale"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Online Tailscale machines, as last read by `refreshTailscale`.
    @MainActor private static var peers: [SSHHost] = []
    @MainActor private static var refreshing = false

    /// Ask Tailscale in the background (it takes a moment, or longer if it's stuck).
    @MainActor static func refreshTailscale(_ done: (@MainActor () -> Void)? = nil) {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = tailscale()
            DispatchQueue.main.async { MainActor.assumeIsolated { peers = found; refreshing = false; done?() } }
        }
    }

    /// Online Tailscale machines (other than this one), by their MagicDNS name.
    private static func tailscale() -> [SSHHost] {
        guard let bin = tailscaleBinary else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["status", "--json"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let peers = json["Peer"] as? [String: [String: Any]] else { return [] }
        return peers.values.compactMap { peer -> SSHHost? in
            guard peer["Online"] as? Bool == true else { return nil }
            let ip = (peer["TailscaleIPs"] as? [String])?.first { !$0.contains(":") }
            let dns = (peer["DNSName"] as? String).map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
            guard let address = ip ?? dns else { return nil }
            let short = dns.flatMap { $0.split(separator: ".").first.map(String.init) } ?? (peer["HostName"] as? String) ?? address
            return SSHHost(target: dns ?? address, address: address, port: 22, tag: "VPN · \(short)")
        }.sorted { $0.target < $1.target }
    }

    /// Whether something answers on `host:port` within `timeout` seconds (like `nc -z -w 1`).
    static func answers(_ host: String, port: Int, timeout: Double = 1) -> Bool {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &list) == 0, let first = list else { return false }
        defer { freeaddrinfo(list) }
        var ai: UnsafeMutablePointer<addrinfo>? = first
        while let a = ai {
            defer { ai = a.pointee.ai_next }
            let fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            if connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0 { return true }
            guard errno == EINPROGRESS else { continue }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&pfd, 1, Int32(timeout * 1000)) == 1 else { continue }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            if getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 { return true }
        }
        return false
    }

    /// Hosts typed into "Connect to SSH host…", most recent first.
    static var recent: [String] { UserDefaults.standard.stringArray(forKey: "sshRecent") ?? [] }

    static func remember(_ host: String) {
        let list = [host] + recent.filter { $0 != host }
        UserDefaults.standard.set(Array(list.prefix(12)), forKey: "sshRecent")
    }

    /// `[user@]host[:port]` as ssh arguments, or nil if it doesn't look like a host.
    static func arguments(_ spec: String) -> [String]? {
        let s = spec.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, !s.hasPrefix("-"), !s.contains(where: { $0.isWhitespace || "'\"`$;&|<>\\".contains($0) }) else { return nil }
        if let colon = s.lastIndex(of: ":"), s.filter({ $0 == ":" }).count == 1, let port = Int(s[s.index(after: colon)...]) {
            return ["-p", String(port), String(s[..<colon])]
        }
        return [s]
    }
}

// MARK: Editing a file on an SSH host

/// Copies a remote file here to edit it, and back on save, with scp. Uses your ssh config,
/// keys and agent; a host that asks for a password can't be used (there's no terminal).
enum RemoteFiles {
    struct Copy {
        /// `[user@]host[:port]`, or a name from ssh config.
        let host: String
        let path: String
        var spec: String { "\(host):\(path)" }

        /// scp's port option, and its name for this file. scp hands the path to the server as
        /// it is (no shell reads it), so it isn't quoted; `reading`: scp expands wildcards in
        /// a path it downloads, so those are escaped.
        fileprivate func scpName(reading: Bool) -> (options: [String], name: String)? {
            guard let args = SSHHosts.arguments(host) else { return nil }
            let p = reading ? path.replacingOccurrences(of: #"([\\*?\[\]])"#, with: #"\\$1"#, options: .regularExpression) : path
            return (args.count == 3 ? ["-P", args[1]] : [], "\(args.last!):\(p)")
        }
    }

    /// Run scp or sftp without a terminal; its output, or why it failed. `started` gets the
    /// process, to cancel it with.
    static func tool(_ name: String, _ args: [String], input: String = "", started: (Process) -> Void = { _ in }) -> Outcome {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/" + name)
        p.arguments = ["-q", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15"] + args
        // UTF-8, or sftp writes accents in names as codes; English, for the messages looked for here.
        p.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8"]) { $1 }
        let stdin = Pipe(), out = Pipe(), err = Pipe()
        p.standardInput = stdin
        p.standardOutput = out
        p.standardError = err
        // Before it runs: afterwards, one that has quit already would end this app (SIGPIPE).
        // The scripts are far smaller than what a pipe holds.
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try? stdin.fileHandleForWriting.close()
        do { try p.run() } catch { return .failed(error.localizedDescription) }
        started(p)
        var errors = Data()
        let read = DispatchGroup()
        read.enter()
        // Its own thread: on a shared queue, enough of these at once would wait for each other forever.
        Thread.detachNewThread { errors = err.fileHandleForReading.readDataToEndOfFile(); read.leave() }
        let output = out.fileHandleForReading.readDataToEndOfFile()
        read.wait()
        p.waitUntilExit()
        guard p.terminationStatus != 0 else { return .ok(String(decoding: output, as: UTF8.self)) }
        let msg = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(msg.isEmpty ? "\(name) exited with \(p.terminationStatus)" : msg)
    }

    private static func scp(_ args: [String], started: (Process) -> Void = { _ in }) -> String? {
        if case .failed(let e) = tool("scp", args, started: started) { return e }
        return nil
    }

    /// Copy a file or folder from the host to `local`, which isn't there yet.
    static func get(_ c: Copy, to local: String, started: (Process) -> Void) -> String? {
        guard let n = c.scpName(reading: true) else { return "\(c.host) doesn't look like an SSH host" }
        return scp(["-r"] + n.options + [n.name, local], started: started)
    }

    /// Copy a file or folder into a folder on the host.
    static func put(_ local: String, into dir: Copy, started: (Process) -> Void) -> String? {
        guard let n = dir.scpName(reading: false) else { return "\(dir.host) doesn't look like an SSH host" }
        return scp(["-r"] + n.options + [local, n.name], started: started)
    }

    /// Download `host:path` into a private temporary folder; the local path, or why not.
    static func fetch(_ c: Copy, done: @escaping @MainActor (Outcome) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("neoDEX-remote/\(UUID().uuidString)", isDirectory: true)
            let result: Outcome
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let local = dir.appendingPathComponent((c.path as NSString).lastPathComponent.isEmpty ? "file" : (c.path as NSString).lastPathComponent).path
                if let e = download(c, to: local) { result = .failed(e) } else { result = .ok(local) }
            } catch {
                result = .failed(error.localizedDescription)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(result) } }
        }
    }

    private static func download(_ c: Copy, to local: String) -> String? {
        guard let n = c.scpName(reading: true) else { return "\(c.host) doesn't look like an SSH host" }
        return scp(n.options + [n.name, local])
    }

    enum Push { case done, failed(String), changed(String) }

    /// Upload `local` back to where it came from. `base` is what the host had when it was
    /// last copied: if it has something else now, nothing is uploaded and the answer is
    /// `.changed`. nil uploads regardless.
    static func push(_ local: String, to c: Copy, base: Data?, done: @escaping @MainActor (Push) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = upload(local, to: c, base: base)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(result) } }
        }
    }

    private static func upload(_ local: String, to c: Copy, base: Data?) -> Push {
        guard let n = c.scpName(reading: false) else { return .failed("\(c.host) doesn't look like an SSH host") }
        if let base {
            let now = (local as NSString).deletingLastPathComponent + "/.now-\(UUID().uuidString)"
            defer { try? FileManager.default.removeItem(atPath: now) }
            if let e = download(c, to: now) {
                guard e.contains("No such file") else { return .failed(e) }
                return .changed("It isn't there any more.")
            }
            guard FileManager.default.contents(atPath: now) == base else {
                return .changed("Someone or something else changed it.")
            }
        }
        return scp(n.options + [local, n.name]).map { .failed($0) } ?? .done
    }

    /// `host:/path` (or `host:path`, relative to the remote home folder); `host:port:/path` too.
    static func parse(_ spec: String) -> Copy? {
        let s = spec.trimmingCharacters(in: .whitespaces)
        guard let colon = s.firstIndex(of: ":"), colon != s.startIndex else { return nil }
        var host = String(s[..<colon]), path = String(s[s.index(after: colon)...])
        if let next = path.firstIndex(of: ":"), Int(path[..<next]) != nil {
            host += ":" + path[..<next]
            path = String(path[path.index(after: next)...])
        }
        guard SSHHosts.arguments(host) != nil, !path.isEmpty else { return nil }
        return Copy(host: host, path: path)
    }
}

// MARK: Command forms

/// A fill-in form that builds a command line. In the template, `{Label}` or
/// `{Label=default}` is a field (its value is shell-quoted), and `[ … ]` is left out when
/// any field inside it is empty.
struct CommandForm {
    let name: String
    let template: String

    static let builtin: [CommandForm] = [
        CommandForm(name: "Find files by name", template: "find {Folder=.} -name {Name pattern=*.txt}[ -mtime -{Changed in the last N days}]"),
        CommandForm(name: "Find text in files", template: "grep -rn[ --include={Only files matching}] {Text} {Folder=.}"),
        CommandForm(name: "Compress a folder (tar.gz)", template: "tar -czf {Archive=archive.tar.gz} {Folder}"),
        CommandForm(name: "Extract an archive", template: "tar -xf {Archive}[ -C {Into folder}]"),
        CommandForm(name: "Zip files", template: "zip -r {Zip file=archive.zip} {Files or folder}"),
        CommandForm(name: "Disk usage of a folder", template: "du -sh {Folder=.}"),
        CommandForm(name: "What's listening on a port", template: "lsof -nP -iTCP:{Port} -sTCP:LISTEN"),
        CommandForm(name: "Copy files to an SSH host", template: "scp -r {Local files} {Host}:{Remote folder=~}"),
        CommandForm(name: "Sync a folder to an SSH host (rsync)", template: "rsync -avh --progress {Local folder}/ {Host}:{Remote folder}"),
        CommandForm(name: "Forward a port from an SSH host", template: "ssh -N -L {Local port}:localhost:{Remote port} {Host}"),
        CommandForm(name: "Follow a log file", template: "tail -n {Lines=100} -f {File}"),
        CommandForm(name: "Recent system log", template: "log show --last {How long=10m}[ --predicate {Predicate}]"),
        CommandForm(name: "Git: commits touching a file", template: "git log --oneline --follow -- {File}"),
        CommandForm(name: "Docker: shell in a container", template: "docker exec -it {Container} {Shell=sh}"),
        CommandForm(name: "Kill what's on a port", template: "lsof -ti tcp:{Port} | xargs kill"),
    ]

    /// Your forms from ~/.config/neodex/forms.toml, then the built-in ones.
    static func all() -> [CommandForm] { user() + builtin }

    /// `[[form]]` tables with `name = "…"` and `command = "…"`.
    static func user() -> [CommandForm] {
        guard let text = try? String(contentsOfFile: NSHomeDirectory() + "/.config/neodex/forms.toml", encoding: .utf8) else { return [] }
        var forms: [CommandForm] = []
        var name: String?, command: String?
        func flush() {
            if let n = name, let c = command { forms.append(CommandForm(name: n, template: c)) }
            name = nil; command = nil
        }
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == "[[form]]" { flush(); continue }
            guard let eq = line.firstIndex(of: "="), !line.hasPrefix("#") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard let q = v.first, q == "\"" || q == "'", v.count >= 2, v.last == q else { continue }
            v = String(v.dropFirst().dropLast())
            if q == "\"" { v = v.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\") }
            if key == "name" { name = v } else if key == "command" { command = v }
        }
        flush()
        return forms
    }

    struct Field { let label: String; let initial: String }

    var fields: [Field] {
        var out: [Field] = [], seen = Set<String>()
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            let inner = rest[rest.index(after: open)..<close]
            let parts = inner.split(separator: "=", maxSplits: 1).map(String.init)
            if let label = parts.first, seen.insert(label).inserted {
                out.append(Field(label: label, initial: parts.count > 1 ? parts[1] : ""))
            }
            rest = rest[rest.index(after: close)...]
        }
        return out
    }

    /// The command line for these values (by label), or the label of a required field left empty.
    func build(_ values: [String: String]) -> Outcome {
        func fill(_ s: Substring) -> String? {
            var out = "", rest = s
            while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
                out += rest[..<open]
                let label = String(rest[rest.index(after: open)..<close].split(separator: "=", maxSplits: 1).first ?? "")
                let v = values[label, default: ""]
                if v.isEmpty { return nil }
                // A leading ~/ stays unquoted, so the shell still expands it.
                out += v == "~" ? "~" : v.hasPrefix("~/") ? "~/" + shellQuote(String(v.dropFirst(2))) : shellQuote(v)
                rest = rest[rest.index(after: close)...]
            }
            return out + rest
        }
        var out = "", rest = Substring(template)
        while let open = rest.firstIndex(of: "["), let close = rest[open...].firstIndex(of: "]") {
            guard let head = fill(rest[..<open]) else { return .failed(firstEmpty(rest[..<open], values)) }
            out += head + (fill(rest[rest.index(after: open)..<close]) ?? "")
            rest = rest[rest.index(after: close)...]
        }
        guard let tail = fill(rest) else { return .failed(firstEmpty(rest, values)) }
        return .ok(out + tail)
    }

    private func firstEmpty(_ s: Substring, _ values: [String: String]) -> String {
        CommandForm(name: "", template: String(s)).fields.first { values[$0.label, default: ""].isEmpty }?.label ?? ""
    }
}

// MARK: Dialogs

@MainActor
enum Dialogs {
    /// One line of text, or nil if cancelled.
    static func ask(_ title: String, _ info: String, placeholder: String = "", initial: String = "", button: String = "OK") -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        f.placeholderString = placeholder
        f.stringValue = initial
        a.accessoryView = f
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        return f.stringValue.trimmingCharacters(in: .whitespaces)
    }

    /// A form's values by label, or nil if cancelled.
    static func fill(_ form: CommandForm, values: [String: String] = [:]) -> [String: String]? {
        let a = NSAlert()
        a.messageText = form.name
        a.informativeText = "The command is typed into the terminal for you to check, then press Return. Fields in [brackets] may be left empty: \(form.template)"
        a.addButton(withTitle: "Type It")
        a.addButton(withTitle: "Cancel")
        let grid = NSGridView()
        grid.rowSpacing = 6
        var inputs: [(String, NSTextField)] = []
        for f in form.fields {
            let label = NSTextField(labelWithString: f.label)
            let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
            input.stringValue = values[f.label] ?? f.initial
            input.widthAnchor.constraint(equalToConstant: 260).isActive = true
            grid.addRow(with: [label, input])
            inputs.append((f.label, input))
        }
        grid.column(at: 0).xPlacement = .trailing
        grid.frame.size = grid.fittingSize
        a.accessoryView = grid
        a.window.initialFirstResponder = inputs.first?.1
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        return Dictionary(uniqueKeysWithValues: inputs.map { ($0.0, $0.1.stringValue.trimmingCharacters(in: .whitespaces)) })
    }

    /// A command line and the panes to type it into, or nil if cancelled.
    static func broadcast(panes: [(id: UInt32, label: String, checked: Bool)], last: String) -> (text: String, panes: [UInt32], run: Bool)? {
        let a = NSAlert()
        a.messageText = "Broadcast to panes"
        a.informativeText = "Type a command once; it goes to every pane you tick."
        a.addButton(withTitle: "Send")
        a.addButton(withTitle: "Cancel")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = "Command"
        field.stringValue = last
        field.widthAnchor.constraint(equalToConstant: 360).isActive = true
        stack.addArrangedSubview(field)
        let run = NSButton(checkboxWithTitle: "Press Return after it (run it)", target: nil, action: nil)
        run.state = .on
        stack.addArrangedSubview(run)
        let boxes = panes.map { p -> (UInt32, NSButton) in
            let b = NSButton(checkboxWithTitle: p.label, target: nil, action: nil)
            b.state = p.checked ? .on : .off
            stack.addArrangedSubview(b)
            return (p.id, b)
        }
        stack.frame.size = stack.fittingSize
        a.accessoryView = stack
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let chosen = boxes.filter { $0.1.state == .on }.map(\.0)
        return (field.stringValue, chosen, run.state == .on)
    }

    static func tell(_ title: String, _ info: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.runModal()
    }
}
