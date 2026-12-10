// The session manager (⇧⌘S): neodexd's workspaces, live or saved. Switch to one, start a
// new one, rename, end a workspace's shells (it stays saved), or forget a saved one.

import AppKit
import SwiftUI

@MainActor
final class SessionsModel: ObservableObject {
    /// The workspaces while the manager is open, else nil.
    @Published private(set) var list: [Summary]?
    @Published private(set) var current = ""
    @Published var error = ""

    /// Set by the app; each answers nil or why not.
    var load: () throws -> (current: String, list: [Summary]) = { ("", []) }
    var switchTo: (String) -> String? = { _ in nil }
    var rename: (_ from: String, _ to: String) -> String? = { _, _ in nil }
    var kill: (String) -> String? = { _ in nil }
    var forget: (String) -> String? = { _ in nil }
    /// Closing gives the keyboard back to the terminal.
    var closed: () -> Void = {}

    func open() {
        error = ""
        reload()
    }

    func reload() {
        do {
            let r = try load()
            current = r.current
            // The current one first, then live ones, then saved ones; by name within.
            list = r.list.sorted { a, b in
                let ka = (a.name == current ? 0 : a.live ? 1 : 2), kb = (b.name == current ? 0 : b.live ? 1 : 2)
                return ka != kb ? ka < kb : a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        } catch {
            self.error = "\(error)"
            list = list ?? []
        }
    }

    func close() {
        list = nil
        closed()
    }

    /// Runs an action; on success refreshes (or closes, for a switch).
    func perform(_ result: String?, closing: Bool = false) {
        if let result { error = result; return }
        error = ""
        if closing { close() } else { reload() }
    }

    /// Letters, digits, '.', '_' or '-', as neodexd allows.
    static func validName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64 && !s.hasPrefix(".")
            && s.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || ".-_".unicodeScalars.contains($0) }
    }

    func confirm(_ title: String, _ detail: String, _ button: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.addButton(withTitle: button).hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
}

struct SessionManager: View {
    @EnvironmentObject var ui: UIModel
    @ObservedObject var model: SessionsModel
    let list: [Summary]
    @State private var query = ""
    @State private var index = 0
    @State private var renaming: (name: String, to: String)?

    private var typed: String { query.trimmingCharacters(in: .whitespaces) }
    private var shown: [Summary] {
        typed.isEmpty ? list : list.filter { $0.name.localizedCaseInsensitiveContains(typed) }
    }
    /// Return with no match starts a new workspace of that name.
    private var creates: Bool { !typed.isEmpty && !list.contains { $0.name == typed } }

    var body: some View {
        let p = ui.palette
        let rows = shown
        ZStack(alignment: .top) {
            Color.black.opacity(0.35).contentShape(Rectangle()).onTapGesture { model.close() }
            VStack(spacing: 0) {
                HStack {
                    Text("SESSIONS").font(Type.ui(Type.label)).tracking(1.4).foregroundColor(p.muted)
                    Spacer()
                    Text("Shells keep running when you switch away or quit.").font(Type.ui(Type.meta)).foregroundColor(p.muted)
                }
                .padding(.horizontal, 12).padding(.top, 10)
                PaletteField(text: $query, placeholder: "Filter, or type a new name and press Return",
                             textColor: NSColor(p.text), placeholderColor: NSColor(p.muted)) { key in
                    switch key {
                    case .down: index = rows.isEmpty ? 0 : (index + 1) % rows.count
                    case .up: index = rows.isEmpty ? 0 : (index - 1 + rows.count) % rows.count
                    case .enter:
                        if creates || rows.isEmpty { create() } else if rows.indices.contains(index) { open(rows[index]) }
                    case .escape: model.close()
                    }
                }
                .frame(height: 22)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.name) { i, s in row(s, selected: i == index && !creates) }
                        if creates {
                            Button(action: create) {
                                HStack {
                                    Text("New session ") + Text(typed).foregroundColor(p.accent)
                                    Spacer()
                                    Text("↩").font(Type.mono(Type.meta)).foregroundColor(p.muted)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(p.accentFaint)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if !SessionsModel.validName(typed) {
                                Text("Use letters, digits, '.', '_' or '-'.").font(Type.ui(Type.meta)).foregroundColor(p.warn)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 6)
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)

                if !model.error.isEmpty {
                    Text(model.error).font(Type.ui(Type.meta)).foregroundColor(p.danger)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 6)
                }
                HStack(spacing: 14) {
                    hint("↩", "switch"); hint("↑↓", "choose"); hint("esc", "close")
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }
            }
            .font(Type.ui(Type.body))
            .foregroundColor(p.text)
            .frame(width: 600)
            .background(p.bg)
            .overlay(Rectangle().stroke(p.lineHi, lineWidth: 1))
            .shadow(color: .black.opacity(0.55), radius: 24, y: 18)
            .padding(.top, 100)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Sessions")
        }
        .onChange(of: query) { _ in index = 0 }
    }

    private func hint(_ k: String, _ v: String) -> some View {
        HStack(spacing: 4) {
            Text(k).font(Type.mono(Type.meta)).foregroundColor(ui.palette.accent)
            Text(v).font(Type.ui(Type.meta)).foregroundColor(ui.palette.muted)
        }
    }

    @ViewBuilder private func row(_ s: Summary, selected: Bool) -> some View {
        let p = ui.palette
        let isCurrent = s.name == model.current
        HStack(spacing: 10) {
            Circle().fill(s.live ? p.ok : p.lineHi).frame(width: 7, height: 7)
                .help(s.live ? "Shells running" : "Saved; opening it starts its shells again")
            if let r = renaming, r.name == s.name {
                PanelField(placeholder: "New name", text: Binding(get: { renaming?.to ?? "" }, set: { renaming?.to = $0 }),
                           mono: true, onSubmit: { commitRename() }, onEscape: { renaming = nil }, focusTick: 1)
            } else {
                Text(s.name).font(Type.mono(Type.body)).foregroundColor(selected ? p.accent : p.text).lineLimit(1)
                if isCurrent {
                    Text("THIS WINDOW").font(Type.ui(Type.label)).tracking(1).foregroundColor(p.accent)
                        .padding(.horizontal, 5).padding(.vertical, 1).overlay(Rectangle().stroke(p.accent, lineWidth: 1))
                }
                Text(detail(s)).font(Type.ui(Type.meta)).foregroundColor(p.muted).lineLimit(1)
                Spacer(minLength: 8)
                if selected || isCurrent {
                    RowButton(title: "Rename") { renaming = (s.name, s.name) }
                    if s.live && !isCurrent {
                        RowButton(title: "End shells", danger: true) {
                            if model.confirm("End the shells in \(s.name)?", "Programs running in its \(s.panes) panes stop. Its tabs and folders stay saved, so you can open it again.", "End Shells") {
                                model.perform(model.kill(s.name))
                            }
                        }
                    }
                    if !s.live && !isCurrent {
                        RowButton(title: "Forget", danger: true) {
                            if model.confirm("Forget \(s.name)?", "Its saved tabs and folders are deleted. This can't be undone.", "Forget") {
                                model.perform(model.forget(s.name))
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(selected ? p.accentFaint : .clear)
        .contentShape(Rectangle())
        .onTapGesture { open(s) }
        .onHover { if $0, let i = shown.firstIndex(where: { $0.name == s.name }) { index = i } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(s.name), \(detail(s))\(isCurrent ? ", this window" : "")")
    }

    private func detail(_ s: Summary) -> String {
        let tabs = "\(s.tabs) tab\(s.tabs == 1 ? "" : "s")"
        guard s.live else { return "\(tabs) · saved" }
        let panes = "\(s.panes) pane\(s.panes == 1 ? "" : "s")"
        let shown = s.attached > 0 && s.name != model.current ? " · open elsewhere" : ""
        return "\(tabs) · \(panes)\(shown)"
    }

    private func open(_ s: Summary) {
        guard s.name != model.current else { return model.close() }
        model.perform(model.switchTo(s.name), closing: true)
    }

    private func create() {
        guard SessionsModel.validName(typed) else { return }
        model.perform(model.switchTo(typed), closing: true)
    }

    private func commitRename() {
        guard let r = renaming else { return }
        let to = r.to.trimmingCharacters(in: .whitespaces)
        guard to != r.name else { renaming = nil; return }
        guard SessionsModel.validName(to) else { model.error = "Use letters, digits, '.', '_' or '-' in a name."; return }
        renaming = nil
        model.perform(model.rename(r.name, to))
    }
}

private struct RowButton: View {
    @EnvironmentObject var ui: UIModel
    let title: String
    var danger = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = ui.palette
        Button(action: action) {
            Text(title).font(Type.ui(Type.meta))
                .foregroundColor(hover ? (danger ? p.danger : p.accent) : p.text)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .overlay(Rectangle().stroke(hover ? (danger ? p.danger : p.accent) : p.lineHi, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
