import Foundation

// The PURE, view-independent navigation model for a GENERIC cascading multi-level select toolbar
// (`MultiLevelSelectBar`). It is DATA-DRIVEN by a tree of `MultiLevelSelectNode`s and encodes the
// south-growing cascade semantics from toolbar-proto-3.html with NO SwiftUI and NO knowledge of any
// concrete domain (styles, stickers, anything). The SwiftUI `MultiLevelSelectBar` renders this and
// drives it; it holds none of the navigation logic itself.
//
// This file MUST NOT reference `ObscureStyle` or any style type. The style picker is a SEPARATE
// consumer (`StylePickerBar`) that maps its catalog into this generic tree.
//
// CASCADE SHAPE (proto). A floating toolbar docks near the top; tapping the palette drops a row of
// the ROOT's children below it. Drilling a child that has children APPENDS its children as a new row
// BELOW the current bottom row. Rows always append at the bottom in correct top-to-bottom order,
// never inserted between. Selecting a different parent at any level REPLACES every row below it.
//
//   toolbar ──────────────────  (base action row, always present)
//     level-1 row  (ROOT.children)
//       level-2 row  (a drilled level-1 parent's children)
//         …generic to any depth.

/// One node in the generic select tree. A node is either a PARENT (has children — drilling it appends
/// its children as a new cascade row) or a LEAF (`children` empty — selecting it applies a value). The
/// `value` is an opaque payload the host interprets (a style token, an id, anything); the model never
/// looks inside it beyond identity + label formatting the host provides.
///
/// Generic over the leaf payload `Value` so a consumer keeps its own strong type end-to-end without the
/// model ever naming it. `id` is the stable identity used for path tracking and chip diffing.
struct MultiLevelSelectNode<Value: Equatable>: Identifiable, Equatable {
    /// Stable identity — unique among its siblings (a key or token). Used for path tracking + diffing.
    let id: String
    /// A human label for the node — used only for the transient label text + accessibility. Chips are
    /// text-free; this never renders on a chip.
    let label: String
    /// The leaf payload, present ONLY on leaves. A parent carries `nil` (it applies nothing itself).
    let value: Value?
    /// The node's children. Empty ⇒ this is a LEAF. Non-empty ⇒ a PARENT that drills into a new row.
    let children: [MultiLevelSelectNode<Value>]

    init(id: String, label: String, value: Value? = nil, children: [MultiLevelSelectNode<Value>] = []) {
        self.id = id
        self.label = label
        self.value = value
        self.children = children
    }

    /// A LEAF applies a value on select; a PARENT drills. (A node with both a value and children is
    /// treated as a parent — drilling wins; the proto has no such node, but this keeps the rule total.)
    var isLeaf: Bool { children.isEmpty }
}

/// What a single tap on a chip resolves to, given the tree — the pure intent the view acts on. Tapping
/// a parent DRILLS (append its children as a new row, replacing rows below); tapping a leaf SELECTS.
enum MultiLevelSelectTap<Value: Equatable>: Equatable {
    case drill(nodeID: String)   // parent chip → append its children below (replace lower rows)
    case select(Value)           // leaf chip → apply the value (single tap keeps the bar open)
}

/// THE GENERIC CASCADE NAVIGATION STATE MACHINE. Pure value semantics: mutate it and read its derived
/// rows; the view renders from it. It knows the root tree and the currently-applied leaf id (for the
/// active-path marks and the reopen level), nothing about the domain.
struct MultiLevelSelectModel<Value: Equatable>: Equatable {
    typealias Node = MultiLevelSelectNode<Value>

    /// The synthetic root whose children are the level-1 row. The root itself is never rendered as a chip.
    let root: Node
    /// The chain of active PARENT nodes whose children are shown as rows, top-to-bottom.
    ///   path[0] == root          → row 0 shows root.children (level 1)
    ///   path[1] == a level-1 parent → row 1 shows its children (level 2)
    ///   …generic to any depth.
    private(set) var path: [Node]
    /// The chosen child id in each rendered row (the active drill at that level), for the active-path mark.
    private(set) var activeIDAt: [String?]
    /// The id of the leaf whose value is currently applied (or nil if nothing applied yet). Drives the
    /// selected-leaf mark + the reopen level.
    private(set) var appliedLeafID: String?

    /// Open at the root: one row (root.children). `appliedLeafID` seeds the selected mark + reopen chain.
    init(root: Node, appliedLeafID: String? = nil) {
        self.root = root
        self.appliedLeafID = appliedLeafID
        self.path = [root]
        self.activeIDAt = [nil]
        // Reopen at the applied leaf's level: rebuild the active parent chain down to that leaf. Each
        // parent in the chain becomes the active id in the row it was drilled from (its slot), then is
        // appended as the parent of the NEXT row (which opens with no active drill yet — a trailing nil).
        if let leafID = appliedLeafID, let chain = Self.parentChain(to: leafID, in: root), !chain.isEmpty {
            path = [root]
            activeIDAt = [nil]
            for parent in chain {
                activeIDAt[activeIDAt.count - 1] = parent.id   // mark active in the current bottom row
                path.append(parent)
                activeIDAt.append(nil)                          // the newly appended row starts unselected
            }
        }
    }

    // MARK: derived rows

    /// One rendered row per entry in `path`, each carrying that parent's children as chips, in
    /// top-to-bottom order (level 1 first). New rows append at the BOTTOM — the array order IS that order.
    var rows: [MultiLevelSelectRow<Value>] {
        path.enumerated().map { level, parent in
            let chips = parent.children.map { node in
                MultiLevelSelectChip(
                    id: node.id,
                    label: node.label,
                    value: node.value,
                    isLeaf: node.isLeaf,
                    isActivePath: activeIDAt[level] == node.id && !node.isLeaf,
                    isSelected: node.isLeaf && node.id == appliedLeafID)
            }
            return MultiLevelSelectRow(level: level, chips: chips)
        }
    }

    // MARK: navigation

    /// Resolve a chip tap to its intent WITHOUT mutating — the view uses this to decide drill vs select
    /// and to gate the double-tap (double only commits on a leaf).
    func tapIntent(nodeID: String, atLevel level: Int) -> MultiLevelSelectTap<Value>? {
        guard let node = node(id: nodeID, atLevel: level) else { return nil }
        if node.isLeaf, let value = node.value { return .select(value) }
        if !node.isLeaf { return .drill(nodeID: node.id) }
        return nil
    }

    /// Drill into a parent at `level`: TRUNCATE every row below `level`, mark this parent active in its
    /// row, then APPEND its children as the new bottom row. No-op if the node is a leaf or missing.
    mutating func drill(nodeID: String, atLevel level: Int) {
        guard level < path.count, let node = node(id: nodeID, atLevel: level), !node.isLeaf else { return }
        path = Array(path.prefix(level + 1))
        activeIDAt = Array(activeIDAt.prefix(level + 1))
        activeIDAt[level] = node.id
        path.append(node)
        activeIDAt.append(nil)
    }

    /// Record that a leaf was selected. Marks it applied + remembers it as the active id in its row (so a
    /// re-open lands on the same leaf). The rows are unchanged (select keeps the cascade open).
    mutating func select(nodeID: String, atLevel level: Int) {
        guard level < path.count, let node = node(id: nodeID, atLevel: level), node.isLeaf else { return }
        appliedLeafID = node.id
        if level < activeIDAt.count { activeIDAt[level] = node.id }
    }

    /// The value of a leaf id, or nil if it is not a leaf / not found. The host uses this to apply.
    func value(forLeaf nodeID: String, atLevel level: Int) -> Value? {
        node(id: nodeID, atLevel: level).flatMap { $0.isLeaf ? $0.value : nil }
    }

    // MARK: transient label

    /// The transient label text for a leaf id — the host reads this to flash "Variant · Category" on
    /// apply. Format: for a leaf nested under a parent, "<leaf label> · <parent label>" (leaf first),
    /// matching the proto's "Variant · Category". For a top-level leaf (directly under root), the bare
    /// leaf label. Pure so it is unit-tested with no host.
    func transientLabel(forLeaf nodeID: String) -> String? {
        guard let (leaf, parent) = Self.locate(leaf: nodeID, in: root) else { return nil }
        if let parent, parent.id != root.id { return "\(leaf.label) · \(parent.label)" }
        return leaf.label
    }

    // MARK: node lookup

    /// The node with `id` in the row rendered at `level` (a child of `path[level]`).
    private func node(id: String, atLevel level: Int) -> Node? {
        guard level < path.count else { return nil }
        return path[level].children.first { $0.id == id }
    }

    // MARK: static tree helpers

    /// The chain of PARENT nodes from root down to (but excluding) the leaf `leafID` — the drill path a
    /// re-open should restore. Empty when the leaf sits directly under root; nil when the leaf is absent.
    static func parentChain(to leafID: String, in root: Node) -> [Node]? {
        func walk(_ node: Node, _ acc: [Node]) -> [Node]? {
            for child in node.children {
                if child.id == leafID { return acc }               // found the leaf: acc is its parent chain
                if !child.isLeaf, let hit = walk(child, acc + [child]) { return hit }
            }
            return nil
        }
        return walk(root, [])
    }

    /// Locate a leaf and its immediate parent anywhere in the tree.
    private static func locate(leaf leafID: String, in root: Node) -> (leaf: Node, parent: Node?)? {
        func walk(_ node: Node, parent: Node?) -> (Node, Node?)? {
            if node.id == leafID, node.isLeaf { return (node, parent) }
            for child in node.children {
                if let hit = walk(child, parent: node) { return hit }
            }
            return nil
        }
        // The root itself is never a leaf; search its subtree.
        for child in root.children {
            if let hit = walk(child, parent: root) { return hit }
        }
        return nil
    }
}

/// One rendered cascade row — its level (0 = the level-1 row directly under the toolbar) and its chips.
struct MultiLevelSelectRow<Value: Equatable>: Equatable, Identifiable {
    let level: Int
    let chips: [MultiLevelSelectChip<Value>]
    var id: Int { level }
}

/// One rendered chip — the pure display model the view draws (round chip, blue accent when active/
/// selected, "more inside" affordance when drillable). Carries no rendering: the view maps `value` +
/// `isLeaf` through a host-provided preview provider.
struct MultiLevelSelectChip<Value: Equatable>: Equatable, Identifiable {
    let id: String
    let label: String
    let value: Value?
    /// True ⇒ selecting applies `value`; false ⇒ tapping drills (draws the "more inside" affordance).
    let isLeaf: Bool
    /// True when this drillable chip is the active parent whose children are shown below (blue accent).
    let isActivePath: Bool
    /// True when this leaf is the currently-applied value (blue ring).
    let isSelected: Bool
}
