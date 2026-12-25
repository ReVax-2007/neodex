// ⇧⌘P: every action by name, plus jumping to a tab, a theme, a saved command or a folder.
// A port of CommandPalette.svelte.

import AppKit
import SwiftUI

struct PaletteItem {
    let label: String
    var hint: String?
    /// The heading it's listed under when nothing is typed ("SSH", "Forms"…).
    var group = ""
    /// A status dot: true green (answers), false red (doesn't), nil none (or faint while dim).
    var up: Bool?
    /// Shown greyed out (an SSH host still being checked).
    var dim = false
    let run: () -> Void
}

enum PaletteSearch {
    /// Subsequence match; earlier and tighter matches rank higher. 0: no match.
    static func score(_ label: String, _ q: String) -> Int {
        guard !q.isEmpty else { return 1 }
        let l = Array(label.lowercased()), query = q.lowercased()
        var at = -1, gaps = 0
        for c in query {
            guard let i = l[(at + 1)...].firstIndex(of: c) else { return 0 }
            gaps += i - at - 1
            at = i
        }
        return 1000 - gaps + (label.lowercased().hasPrefix(query) ? 500 : 0)
    }

    static func top(_ items: [PaletteItem], _ q: String, limit: Int = 60) -> [PaletteItem] {
        items.map { ($0, score($0.label, q)) }
            .filter { $0.1 > 0 }
            .enumerated()
            .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .prefix(limit)
            .map(\.element.0)
    }
}

struct CommandPalette: View {
    @EnvironmentObject var ui: UIModel
    let items: [PaletteItem]
    @State private var query = ""
    @State private var index = 0

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    /// Everything, in its groups, until you type; then the best matches.
    private var shown: [PaletteItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        var found = PaletteSearch.top(items, q)
        // A picker offers what was typed, unless it's already in the list.
        if !found.contains(where: { $0.label == q }), let typed = ui.paletteTyped?(q) { found.append(typed) }
        return found
    }

    var body: some View {
        let p = ui.palette
        let list = shown
        ZStack(alignment: .top) {
            Color.black.opacity(0.35)
                .contentShape(Rectangle())
                .onTapGesture { ui.closePalette() }
            VStack(spacing: 0) {
                PaletteField(text: $query, placeholder: ui.palettePlaceholder ?? "Search actions, SSH hosts, forms, tabs, themes, folders",
                             textColor: NSColor(p.text), placeholderColor: NSColor(p.muted)) { key in
                    switch key {
                    case .down: index = list.isEmpty ? 0 : (index + 1) % list.count
                    case .up: index = list.isEmpty ? 0 : (index - 1 + list.count) % list.count
                    case .enter: choose(list.indices.contains(index) ? list[index] : nil)
                    case .escape: ui.closePalette()
                    }
                }
                .frame(height: 22)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(list.enumerated()), id: \.offset) { i, it in
                                if !searching, !it.group.isEmpty, i == 0 || list[i - 1].group != it.group {
                                    Text(it.group.uppercased())
                                        .font(Type.ui(Type.label)).tracking(1.2).foregroundColor(p.muted)
                                        .padding(.horizontal, 12).padding(.top, i == 0 ? 4 : 10).padding(.bottom, 3)
                                        .accessibilityAddTraits(.isHeader)
                                }
                                Button { choose(it) } label: {
                                    HStack(spacing: 12) {
                                        if it.up != nil || it.dim {
                                            Circle().fill(it.up.map { $0 ? p.ok : p.danger } ?? p.muted.opacity(0.35)).frame(width: 7, height: 7)
                                                .accessibilityLabel(it.up.map { $0 ? "answers" : "doesn't answer" } ?? "checking")
                                        }
                                        Text(it.label).lineLimit(1).truncationMode(.tail).layoutPriority(1)
                                        Spacer(minLength: 0)
                                        if let h = it.hint { Text(h).font(Type.mono(Type.meta)).foregroundColor(p.muted).lineLimit(1) }
                                        if searching, it.hint == nil, !it.group.isEmpty {
                                            Text(it.group).font(Type.ui(Type.meta)).foregroundColor(p.muted).lineLimit(1)
                                        }
                                    }
                                    .font(Type.ui(Type.body))
                                    .foregroundColor(i == index ? p.accent : it.dim ? p.muted : p.text)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(i == index ? p.accentFaint : .clear)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(i)
                                .onHover { if $0 { index = i } }
                                .accessibilityAddTraits(i == index ? .isSelected : [])
                            }
                            if list.isEmpty {
                                Text("No matching command.").font(Type.ui(Type.body)).foregroundColor(p.muted)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(maxHeight: 460)
                    .fixedSize(horizontal: false, vertical: list.count < 14)
                    .onChange(of: index) { i in scroller.scrollTo(i) }
                }
            }
            .frame(width: 560)
            .background(p.bg)
            .overlay(Rectangle().stroke(p.lineHi, lineWidth: 1))
            .shadow(color: .black.opacity(0.55), radius: 24, y: 18)
            .padding(.top, 120)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Command palette")
        }
        .onChange(of: query) { _ in index = 0 }
    }

    private func choose(_ it: PaletteItem?) {
        guard let it else { return }
        ui.closePalette()
        it.run()
    }
}

enum PaletteKey { case up, down, enter, escape }

/// The palette's text field: AppKit, so arrow keys, Return and Escape reach it on macOS 13.
struct PaletteField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var label = "Command"
    let textColor: NSColor
    let placeholderColor: NSColor
    let onKey: (PaletteKey) -> Void

    /// Takes the keyboard as soon as it's in the window.
    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
    }

    func makeNSView(context: Context) -> NSTextField {
        let f = Field()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: Type.value)
        f.delegate = context.coordinator
        f.setAccessibilityLabel(label)
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
        f.textColor = textColor
        f.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: placeholderColor, .font: NSFont.systemFont(ofSize: Type.value),
        ])
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PaletteField
        init(_ p: PaletteField) { parent = p }

        func controlTextDidChange(_ n: Notification) {
            if let f = n.object as? NSTextField { parent.text = f.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            let key: PaletteKey? = switch sel {
            case #selector(NSResponder.moveUp(_:)): .up
            case #selector(NSResponder.moveDown(_:)): .down
            case #selector(NSResponder.insertNewline(_:)): .enter
            case #selector(NSResponder.cancelOperation(_:)): .escape
            default: nil
            }
            guard let key else { return false }
            parent.onKey(key)
            return true
        }
    }
}
