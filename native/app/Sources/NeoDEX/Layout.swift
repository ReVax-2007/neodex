// The workspace model, as neodexd stores it (see neodexd/src/layout.rs).

import Foundation

struct Node: Codable, Equatable {
    var direction: String?   // "right" (side by side) or "down" (stacked); nil for a pane
    var size: Double?        // percent of the parent split
    var panes: [Node] = []
    var pane: UInt32?
    var cwd: String?
    var run: String?

    init(pane: UInt32) { self.pane = pane }

    init(direction: String, size: Double?, panes: [Node]) {
        self.direction = direction
        self.size = size
        self.panes = panes
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        direction = try c.decodeIfPresent(String.self, forKey: .direction)
        size = try c.decodeIfPresent(Double.self, forKey: .size)
        panes = try c.decodeIfPresent([Node].self, forKey: .panes) ?? []
        pane = try c.decodeIfPresent(UInt32.self, forKey: .pane)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        run = try c.decodeIfPresent(String.self, forKey: .run)
    }

    var paneIds: [UInt32] {
        if let pane { return [pane] }
        return panes.flatMap(\.paneIds)
    }

    /// Put `new` beside pane `id`: in its split if that runs the same way, else in a new
    /// split that takes the pane's place. `before` puts it left of or above the pane.
    mutating func split(_ id: UInt32, direction: String, before: Bool, new: UInt32) -> Bool {
        if pane == id {
            var old = self
            old.size = nil
            let leaf = Node(pane: new)
            self = Node(direction: direction, size: size, panes: before ? [leaf, old] : [old, leaf])
            return true
        }
        if self.direction == direction, let i = panes.firstIndex(where: { $0.pane == id }) {
            panes.insert(Node(pane: new), at: before ? i : i + 1)
            for j in panes.indices { panes[j].size = nil } // equal shares
            return true
        }
        for i in panes.indices where panes[i].split(id, direction: direction, before: before, new: new) {
            return true
        }
        return false
    }
}

struct Floating: Codable, Equatable {
    var pane: UInt32?
    var cwd: String?
    var run: String?
    var x: Double = 20
    var y: Double = 20
    var width: Double = 60
    var height: Double = 60
}

struct Tab: Codable, Equatable {
    var name: String = ""
    var root: Node
    var floating: [Floating] = []

    init(name: String, root: Node) {
        self.name = name
        self.root = root
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        root = try c.decode(Node.self, forKey: .root)
        floating = try c.decodeIfPresent([Floating].self, forKey: .floating) ?? []
    }

    var paneIds: [UInt32] { root.paneIds + floating.compactMap(\.pane) }
}

struct Workspace: Codable, Equatable {
    var tabs: [Tab]
    var active: Int = 0

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        tabs = try c.decode([Tab].self, forKey: .tabs)
        active = try c.decodeIfPresent(Int.self, forKey: .active) ?? 0
    }

    func tabIndex(of pane: UInt32) -> Int? {
        tabs.firstIndex { $0.paneIds.contains(pane) }
    }
}

struct Summary: Codable {
    var name: String
    var live: Bool
    var tabs: Int
    var panes: Int
    var attached: Int
}
