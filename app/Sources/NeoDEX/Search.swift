// Find in a pane's scrollback (⌘F). The engine searches and highlights; this is the bar.

import AppKit
import Combine
import SwiftUI

@MainActor
final class SearchModel: ObservableObject {
    /// The pane being searched, while the bar is up.
    @Published private(set) var pane: PaneView?
    @Published var needle = "" { didSet { if needle != oldValue { search() } } }
    /// Matches, and which one is selected (from 0), once the engine has counted.
    @Published var total: Int?
    @Published var selected: Int?
    /// Changes when ⌘F is pressed again, so the field takes the keyboard back.
    @Published private(set) var openings = 0
    /// Set by the app: give the keyboard back to a pane.
    var focus: (PaneView) -> Void = { _ in }
    private var pending: DispatchWorkItem?

    /// `text`: what to search for (the selection), or empty to keep the last search.
    func open(_ p: PaneView, text: String) {
        if pane !== p { close(focusing: false) }
        pane = p
        openings += 1
        if !text.isEmpty, text != needle { needle = text } else { search() }
    }

    func close(focusing: Bool = true) {
        guard let p = pane else { return }
        pending?.cancel()
        pane = nil
        total = nil
        selected = nil
        p.perform("end_search")
        if focusing { focus(p) }
    }

    func step(next: Bool) { pane?.perform(next ? "navigate_search:next" : "navigate_search:previous") }

    /// One or two letters match nearly everything, so wait to see if more are coming.
    private func search() {
        pending?.cancel()
        guard pane != nil else { return }
        total = nil
        selected = nil
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pane?.perform("search:\(self.needle)")
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (needle.isEmpty || needle.count > 2 ? 0 : 0.3), execute: work)
    }
}

struct SearchBar: View {
    @EnvironmentObject var ui: UIModel
    @ObservedObject var model: SearchModel

    private var count: String {
        if model.needle.isEmpty { return "" }
        guard let total = model.total else { return "…" }
        if total == 0 { return "no matches" }
        return model.selected.map { "\($0 + 1) of \(total)" } ?? "\(total)"
    }

    var body: some View {
        let p = ui.palette
        HStack(spacing: 8) {
            PaletteField(text: $model.needle, placeholder: "Find in this pane", label: "Find in this pane",
                         textColor: NSColor(p.text), placeholderColor: NSColor(p.muted)) { key in
                switch key {
                case .up: model.step(next: false)
                case .down: model.step(next: true)
                case .enter: model.step(next: NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
                case .escape: model.close()
                }
            }
            .frame(width: 220, height: 20)
            .id(model.openings)
            Text(count).font(Type.mono(Type.meta)).foregroundColor(model.total == 0 ? p.warn : p.muted)
                .lineLimit(1).frame(minWidth: 70, alignment: .trailing)
            button("chevron.up", "Previous match (⇧⌘G)") { model.step(next: false) }
            button("chevron.down", "Next match (⌘G)") { model.step(next: true) }
            button("xmark", "Close (Esc)") { model.close() }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(p.bg)
        .overlay(Rectangle().stroke(p.lineHi, lineWidth: 1))
        .padding(10)
    }

    private func button(_ icon: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundColor(ui.palette.muted)
                .frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}
