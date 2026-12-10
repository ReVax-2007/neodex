// Talking to neodexd over its socket: one JSON request per line, one JSON reply per line.

import Foundation

struct DaemonError: Error, CustomStringConvertible {
    let description: String
}

final class Daemon {
    /// The neodexd binary: beside this app's executable, or $NEODEXD_BIN.
    static let binary: String = {
        if let env = ProcessInfo.processInfo.environment["NEODEXD_BIN"] { return env }
        let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
            .resolvingSymlinksInPath().standardizedFileURL
        return exe.deletingLastPathComponent().appendingPathComponent("neodexd").path
    }()

    static var dir: String {
        ProcessInfo.processInfo.environment["NEODEXD_DIR"] ?? (NSHomeDirectory() + "/Library/Application Support/neoDEX")
    }
    static var socketPath: String { dir + "/neodexd.sock" }
    /// While this file exists, panes colour their output (`neodexd highlight`).
    static var highlightFlag: String { dir + "/highlight" }

    private var fd: Int32 = -1
    private var buffer = Data()

    /// Connect, starting the daemon first if it isn't running (`neodexd ls` starts it,
    /// detached, so it outlives this app).
    init() throws {
        if !connect() {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: Self.binary)
            p.arguments = ["ls"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            guard connect() else { throw DaemonError(description: "couldn't start neodexd (\(Self.binary))") }
        }
        try send(["hello": "control"])
        _ = try reply()
    }

    deinit { if fd >= 0 { close(fd) } }

    /// After a timeout the stream may be mid-message: the next request connects afresh.
    private func dropConnection() {
        if fd >= 0 { close(fd) }
        fd = -1
        buffer.removeAll()
    }

    private func connect() -> Bool {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(Self.socketPath.utf8CString)
        guard path.count <= MemoryLayout.size(ofValue: addr.sun_path) else { close(s); return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            path.withUnsafeBytes { buf.copyMemory(from: $0) }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard ok else { close(s); return false }
        // A daemon that went away is an error to report, not a SIGPIPE that kills the app.
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // Calls run on the main thread: a daemon that stops answering mustn't hang the app.
        var wait = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        if fd >= 0 { close(fd) }
        fd = s
        buffer.removeAll()
        return true
    }

    private func send(_ obj: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: obj)
        data.append(0x0A)
        try data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress! + off, raw.count - off)
                if n < 0, errno == EINTR { continue }
                if n < 0, errno == EAGAIN { dropConnection(); throw DaemonError(description: Self.slow) }
                if n <= 0 { throw DaemonError(description: Self.gone) }
                off += n
            }
        }
    }

    private func reply() throws -> Any? {
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                guard let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                    throw DaemonError(description: "bad reply from neodexd")
                }
                if obj["ok"] as? Bool == true { return obj["data"] }
                throw DaemonError(description: obj["error"] as? String ?? "neodexd refused")
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            if n < 0, errno == EAGAIN {
                // Its answer may still come and would be taken for the next one's.
                dropConnection()
                throw DaemonError(description: Self.slow)
            }
            if n <= 0 { throw DaemonError(description: Self.gone) }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }

    /// Send a request (`op` plus its fields); the reply's data. A dropped connection is
    /// made again once: a daemon that restarted answers; one that is gone fails again.
    @discardableResult
    func request(_ op: String, _ fields: [String: Any] = [:]) throws -> Any? {
        var obj = fields
        obj["op"] = op
        do {
            try send(obj)
            return try reply()
        } catch let e as DaemonError where e.description == Self.gone {
            // A few tries: a busy daemon can refuse a connection for a moment.
            var tries = 0
            while !connect() {
                tries += 1
                if tries == 3 { throw e }
                usleep(100_000)
            }
            try send(["hello": "control"])
            _ = try reply()
            try send(obj)
            return try reply()
        }
    }
    static let gone = "neodexd went away"
    static let slow = "neodexd isn't answering"

    /// The workspace isn't running: the daemon says so, or the daemon itself is gone (even
    /// after connecting again), which ended its shells. Other errors are passing.
    static func isNotRunning(_ error: Error) -> Bool {
        guard let d = (error as? DaemonError)?.description else { return false }
        return d.hasPrefix("no workspace") || d == gone
    }

    private func decode<T: Decodable>(_ value: Any?) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: value ?? NSNull(), options: .fragmentsAllowed)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func list() throws -> [Summary] { try decode(request("list")) }
    func get(_ name: String) throws -> Workspace { try decode(request("get", ["name": name])) }
    func create(_ name: String, cwd: String) throws -> Workspace {
        try decode(request("create", ["name": name, "cwd": cwd]))
    }
    func resurrect(_ name: String) throws -> Workspace { try decode(request("resurrect", ["name": name])) }
    /// A new pane in `cwd`; `run` is typed into its shell once it starts.
    func spawn(_ name: String, cwd: String?, run: String? = nil) throws -> UInt32 {
        var f: [String: Any] = ["name": name]
        if let cwd { f["cwd"] = cwd }
        if let run { f["run"] = run }
        return try decode(request("spawn", f))
    }
    func setLayout(_ name: String, _ ws: Workspace) throws {
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ws))
        try request("set_layout", ["name": name, "workspace": obj])
    }
    func killPane(_ id: UInt32) throws { try request("kill_pane", ["pane": id]) }
    func kill(_ name: String) throws { try request("kill", ["name": name]) }
    func forget(_ name: String) throws { try request("forget", ["name": name]) }
    func rename(_ name: String, to: String) throws { try request("rename", ["name": name, "to": to]) }
    /// Type into a pane, as if from the keyboard.
    func input(_ id: UInt32, _ text: String) throws { try request("input", ["pane": id, "text": text]) }
    func paneCwd(_ id: UInt32) -> String? {
        (try? request("pane_info", ["pane": id]) as? [String: Any])?["cwd"] as? String
    }
}
