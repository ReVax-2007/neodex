// Claude Code's and Codex's permission requests as a popup: the agents' PermissionRequest
// hooks POST to 127.0.0.1:47821 and wait for Allow or Deny (neodex_core::approvals).
// A port of ApprovalPopup.svelte.

import AppKit
import CNeodexCore
import SwiftUI

struct ApprovalRequest: Identifiable {
    let id: UInt64
    let agent: String
    let tool: String
    let input: [String: Any]
    let cwd: String?

    init?(_ d: [String: Any]) {
        guard let id = (d["id"] as? NSNumber)?.uint64Value else { return nil }
        self.id = id
        agent = d["agent"] as? String ?? "An agent"
        tool = d["tool"] as? String ?? "unknown tool"
        input = d["input"] as? [String: Any] ?? [:]
        cwd = d["cwd"] as? String
    }

    /// The most useful one-line summary of what the agent wants to do.
    var summary: (label: String, value: String) {
        if let c = input["command"] as? String { return ("Command", c) }
        if let c = input["command"] as? [Any] { return ("Command", c.map { "\($0)" }.joined(separator: " ")) }
        if let f = input["file_path"] as? String { return ("File", f) }
        if let u = input["url"] as? String { return ("URL", u) }
        if let p = input["pattern"] as? String { return ("Pattern", p) }
        let data = try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys])
        return ("Input", data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}")
    }

    var detail: String? { (input["description"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
}

@MainActor
final class ApprovalsModel: ObservableObject {
    /// Open requests, oldest first; the first is the one shown.
    @Published private(set) var queue: [ApprovalRequest] = []
    /// When the current request appeared: input is ignored briefly after, so the second
    /// click of a double-click or a held key meant for something else can't answer it.
    private var shownAt = Date.distantPast
    private static let armFor: TimeInterval = 0.5

    var current: ApprovalRequest? { queue.first }

    /// Starts the server. If the port is taken (the legacy neoDEX is running), the agents'
    /// requests go there instead; this tries again every 30 s and takes over once it's free.
    func start() {
        // Kept for the life of the process: the listener calls back with it.
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if !retained { _ = Unmanaged.passRetained(self); retained = true }
        let r: CoreError? = Core.decode(neodex_approvals_start({ json, ctx in
            guard let json, let ctx,
                  let obj = try? JSONSerialization.jsonObject(with: Data(String(cString: json).utf8)) as? [String: Any]
            else { return }
            let model = Unmanaged<ApprovalsModel>.fromOpaque(ctx).takeUnretainedValue()
            let request = (obj["request"] as? [String: Any]).flatMap(ApprovalRequest.init)
            let closed = (obj["closed"] as? NSNumber)?.uint64Value
            DispatchQueue.main.async {
                if let request { model.add(request) }
                if let closed { model.remove(closed) }
            }
        }, ctx))
        if let e = r?.error, !e.contains("already started") {
            log("approvals: \(e)")
            // The port is likely held by another app: take over once it quits.
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [self] in start() }
        }
    }
    private var retained = false

    private func add(_ r: ApprovalRequest) {
        guard !queue.contains(where: { $0.id == r.id }) else { return }
        let before = current?.id
        queue.append(r)
        queue.sort { $0.id < $1.id }
        // An older request arriving late goes first: re-arm, so a click meant for the one
        // that was showing can't answer it.
        if current?.id != before { shownAt = Date() }
        NSApp.requestUserAttention(.informationalRequest)
    }

    private func remove(_ id: UInt64) {
        let wasFirst = queue.first?.id == id
        queue.removeAll { $0.id == id }
        if wasFirst { shownAt = Date() }
    }

    func answer(_ allow: Bool) {
        guard let r = current, Date().timeIntervalSince(shownAt) >= Self.armFor else { return }
        remove(r.id)
        let res: CoreError? = Core.decode(neodex_approvals_respond(r.id, allow))
        if let e = res?.error { log("approvals: \(e)") }
    }

    /// Esc denies; allowing needs ⌘↩ or a click, so a stray Return meant for the terminal
    /// can't approve. Returns true when the key was ours.
    func handle(_ e: NSEvent) -> Bool {
        guard current != nil else { return false }
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let deny = e.keyCode == 53 && mods.isEmpty
        let allow = (e.keyCode == 36 || e.keyCode == 76) && mods == .command
        guard deny || allow else { return false }
        if !e.isARepeat { answer(allow) }
        return true
    }
}

/// The error half of a {"ok": ...} / {"error": "..."} answer.
private struct CoreError: Decodable { let error: String? }

struct ApprovalPopup: View {
    @EnvironmentObject var ui: UIModel
    @ObservedObject var approvals: ApprovalsModel

    var body: some View {
        if let r = approvals.current {
            let p = ui.palette
            let s = r.summary
            ZStack(alignment: .top) {
                Color.black.opacity(0.45).contentShape(Rectangle())
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        (Text("\(r.agent) wants to use ") + Text(r.tool).foregroundColor(p.accent))
                            .font(Type.ui(Type.value))
                        Spacer(minLength: 0)
                        if approvals.queue.count > 1 {
                            Text(verbatim: "1 of \(approvals.queue.count)").font(Type.ui(Type.meta)).foregroundColor(p.muted).monospacedDigit()
                        }
                    }
                    .padding(.bottom, 8)
                    if let d = r.detail {
                        Text(d).font(Type.ui(Type.body)).lineSpacing(3).padding(.bottom, 12)
                    }
                    Text(s.label.uppercased()).font(Type.ui(Type.label)).tracking(1.4).foregroundColor(p.muted)
                    ScrollView {
                        Text(s.value).font(Type.mono(Type.body)).lineSpacing(3).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                    }
                    .frame(maxHeight: 300).fixedSize(horizontal: false, vertical: true)
                    .background(p.accentFaint)
                    .overlay(Rectangle().stroke(p.lineHi, lineWidth: 1))
                    .padding(.top, 4).padding(.bottom, 8)
                    if let cwd = r.cwd {
                        Text("in \(cwd)").font(Type.mono(Type.meta)).foregroundColor(p.muted).padding(.bottom, 16)
                    }
                    HStack(spacing: 8) {
                        Spacer()
                        ApprovalButton(title: "Deny", key: "esc", filled: false) { approvals.answer(false) }
                        ApprovalButton(title: "Allow", key: "⌘↩", filled: true) { approvals.answer(true) }
                    }
                }
                .foregroundColor(p.text)
                .padding(.horizontal, 16).padding(.vertical, 14)
                .frame(width: 620)
                .background(p.bg)
                .overlay(Rectangle().stroke(p.lineHi, lineWidth: 1))
                .shadow(color: .black.opacity(0.55), radius: 24, y: 18)
                .padding(.top, 110)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(r.agent) wants to use \(r.tool)")
                .accessibilityAddTraits(.isModal)
            }
            .id(r.id)
            .transition(.opacity)
        }
    }
}

private struct ApprovalButton: View {
    @EnvironmentObject var ui: UIModel
    let title: String
    let key: String
    let filled: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = ui.palette
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(Type.ui(Type.body))
                Text(key).font(Type.mono(Type.label)).opacity(0.8)
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .foregroundColor(filled ? p.bg : (hover ? p.danger : p.text))
            .background(filled ? p.accent.opacity(hover ? 0.9 : 1) : .clear)
            .overlay(Rectangle().stroke(filled ? p.accent : (hover ? p.danger : p.lineHi), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityHint(filled ? "Command-Return" : "Escape")
    }
}
