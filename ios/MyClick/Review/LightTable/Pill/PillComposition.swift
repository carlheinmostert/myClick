// MyClick/Review/LightTable/Pill/PillComposition.swift
//
// Pure composition model for the redesigned Floating Tool Pill (floating-toolbar-model.json v11+).
// No SwiftUI. Hosts build a `PillChrome` tree; the pill renders L1 icon-only + at most one exclusive
// L2 captionStatus row, with in-place drill beyond L2. Chevron + bottom ToolCard are retired.

import Foundation

/// Chip kinds locked in the model: toggle | branch | action | navigate.
enum PillChipKind: String, Equatable, CaseIterable {
    case toggle
    case branch
    case action
    case navigate
}

/// Environment dimensions used by visibility + placement.promoteToL1When predicates.
struct PillComposeEnv: Equatable {
    var surface: PillSurface
    /// Light Table context when applicable (`strip` / `loupeAtFit` / `loupeZoomed`); nil elsewhere.
    var context: String? = nil
    /// Capture / media mode rawValue (`photo` / `video` / `live`); nil when not viewfinder.
    var mode: String? = nil
    var selectionCount: Int = 0
    var undoStackNonEmpty: Bool = false
}

/// One predicate entry — fields within an entry are AND'd; arrays of entries are OR'd (model conventions).
struct PillEnvPredicate: Equatable {
    var surface: PillSurface? = nil
    var context: String? = nil
    var mode: [String]? = nil
    var selectionMin: Int? = nil
    var undoStackNonEmpty: Bool? = nil

    func matches(_ env: PillComposeEnv) -> Bool {
        if let surface, surface != env.surface { return false }
        if let context, context != env.context { return false }
        if let mode, let envMode = env.mode {
            if !mode.contains(envMode) { return false }
        } else if mode != nil, env.mode == nil {
            return false
        }
        if let selectionMin, env.selectionCount < selectionMin { return false }
        if let undoStackNonEmpty, env.undoStackNonEmpty != undoStackNonEmpty { return false }
        return true
    }
}

/// Optional visibility gate. Omit / default visible with empty when = always visible.
struct PillVisibility: Equatable {
    enum Baseline: String, Equatable { case visible, hidden }
    var `default`: Baseline
    var when: [PillEnvPredicate]

    func isVisible(in env: PillComposeEnv) -> Bool {
        let matched = when.contains { $0.matches(env) }
        switch `default` {
        case .visible: return matched ? false : true
        case .hidden:  return matched ? true : false
        }
    }
}

/// L2 home + optional L1 promotion (orthogonal to visibility). Seeded: Mic #9.
struct PillPlacement: Equatable {
    var home: String = "l2"
    var parent: String
    var promoteToL1When: [PillEnvPredicate]
}

/// How an L2 tile's status line is derived.
enum PillStatusKind: Equatable {
    case onOff
    case branch
    case action
    case none
    /// multiSelectCloud — filled invert vs hollow; no On/Off text.
    case contrastOnly
}

/// L2 presentation chrome (model `presentation.l2.chrome`).
enum PillL2Chrome: Equatable {
    /// Default — icon + caption + status line (ToolCard-style tiles).
    case captionStatus
    /// Wrapping name-only chip cloud (Stream Click filters). Contrast-only On/Off.
    case multiSelectCloud
}

/// Glyph source for a chip — SF Symbol pair, custom ToolIconView kind, shutter miniature,
/// Settings-equivalent effect swatch, sticker glyph, or unset.
enum PillGlyph: Equatable {
    case sfSymbol(on: String, off: String?)
    case custom(ToolIconKind)
    case shutter(CaptureMode)
    /// Live Settings-equivalent obscure preview (`SyntheticFace.swatch` / `StyleSwatchCache`).
    case effectSwatch(ObscureStyle)
    /// Bundled sticker glyph asset (`StickerGlyphDisc`).
    case stickerGlyph(ObscureStyle.StickerGlyph)
    case unset
}

/// One node in the host-vended pill tree. Closures read live session truth (same pattern as `PillTool`).
struct PillNode: Identifiable {
    let id: String
    let kind: PillChipKind
    let label: String
    var glyph: PillGlyph
    var statusKind: PillStatusKind
    /// Optional L2 status override (e.g. branch example "3 variants"). When nil, derived from kind/state.
    var statusExample: String? = nil
    /// L2 chrome for this branch (children inherit the parent's chrome when rendering the open row).
    var l2Chrome: PillL2Chrome = .captionStatus
    var badge: (() -> Int)? = nil
    var requiresConfirm: Bool = false
    var visibility: PillVisibility? = nil
    var placement: PillPlacement? = nil
    var children: [PillNode] = []
    var isOn: () -> Bool = { false }
    var isEnabled: () -> Bool = { true }
    var activate: () -> Void = {}
    /// Branch open side-effect (enter DoF / Remove mode). Called when the branch opens; close tears down via `onClose`.
    var onBranchOpen: (() -> Void)? = nil
    var onBranchClose: (() -> Void)? = nil

    /// L2 status line for captionStatus chrome. Empty for contrastOnly (cloud uses fill, not text).
    func statusLine(armed: Bool = false) -> String {
        if let statusExample { return statusExample }
        switch statusKind {
        case .onOff:         return isOn() ? "On" : "Off"
        case .branch:        return "Tap to open"
        case .action:        return armed ? "Tap again" : "Tap"
        case .none:          return ""
        case .contrastOnly:  return ""
        }
    }
}

/// Host-vended surface pack — L1 tools for the active surface. myClick + Settings compose under Misc L2
/// (not as L1 durable anchors). Trailing collapse/expand is owned by `FloatingToolPill`, not this tree.
struct PillChrome {
    var nodes: [PillNode]
}

/// Pure exclusive-expand + L2 drill + promotion helpers. Unit-testable with no host.
enum PillComposition {
    /// Toggle exclusive L1 branch: tapping the open branch closes it; tapping another opens that one alone.
    static func exclusiveToggle(openID: String?, tappedID: String) -> String? {
        openID == tappedID ? nil : tappedID
    }

    /// Whether a placement-promoted chip should also appear on L1 for this env.
    static func shouldPromote(placement: PillPlacement, env: PillComposeEnv) -> Bool {
        placement.promoteToL1When.contains { $0.matches(env) }
    }

    /// Filter a node (and its children) by visibility. Hidden ≠ removed from the model tree the host built —
    /// this is the compose-time filter.
    static func visible(_ node: PillNode, in env: PillComposeEnv) -> PillNode? {
        if let visibility = node.visibility, !visibility.isVisible(in: env) { return nil }
        var copy = node
        copy.children = node.children.compactMap { visible($0, in: env) }
        return copy
    }

    /// Effective L1 = surface nodes (visibility-filtered) + promoted L2 children whose promoteToL1When matches.
    /// Promoted chips keep their home under the open branch's L2; they are ALSO mirrored onto L1.
    /// Undo / navigate / toggles / branches that are top-level compose as-is. Misc never duplicates an L1 id
    /// except via promotion.
    static func composeL1(chrome: PillChrome, env: PillComposeEnv) -> [PillNode] {
        let roots = chrome.nodes.compactMap { visible($0, in: env) }
        var l1 = roots
        var seen = Set(l1.map(\.id))
        for root in roots {
            appendPromotions(from: root, env: env, into: &l1, seen: &seen)
        }
        return l1
    }

    private static func appendPromotions(from node: PillNode, env: PillComposeEnv,
                                         into l1: inout [PillNode], seen: inout Set<String>) {
        for child in node.children {
            if let placement = child.placement,
               shouldPromote(placement: placement, env: env),
               !seen.contains(child.id),
               let vis = visible(child, in: env) {
                l1.append(vis)
                seen.insert(vis.id)
            }
            appendPromotions(from: child, env: env, into: &l1, seen: &seen)
        }
    }

    /// L2 children of the open L1 branch, after visibility filter. nil when no branch open / unknown id.
    static func l2Children(chrome: PillChrome, openBranchID: String?, env: PillComposeEnv) -> [PillNode]? {
        guard let openBranchID,
              let branch = find(id: openBranchID, in: chrome.nodes),
              branch.kind == .branch else { return nil }
        return branch.children.compactMap { visible($0, in: env) }
    }

    /// Resolve the visible row after an in-place drill path (ids of branch nodes drilled into on L2).
    /// `drillPath` is the stack of parent ids under the open L1 branch; empty = show the branch's direct children.
    static func drilledChildren(chrome: PillChrome, openBranchID: String?,
                                drillPath: [String], env: PillComposeEnv) -> (nodes: [PillNode], canGoBack: Bool)? {
        guard var row = l2Children(chrome: chrome, openBranchID: openBranchID, env: env) else { return nil }
        var path = drillPath
        while let next = path.first {
            path = Array(path.dropFirst())
            guard let parent = row.first(where: { $0.id == next }), parent.kind == .branch else {
                // Fail loud: invalid drill path — return empty rather than silently showing the wrong row.
                return (nodes: [], canGoBack: !drillPath.isEmpty)
            }
            row = parent.children.compactMap { visible($0, in: env) }
        }
        return (nodes: row, canGoBack: !drillPath.isEmpty)
    }

    /// Drill into a branch on the L2 row (append its id). No-op for non-branches.
    static func drill(path: [String], into nodeID: String, kind: PillChipKind) -> [String] {
        guard kind == .branch else { return path }
        return path + [nodeID]
    }

    /// Pop one drill level (back arrow). Empty path stays empty.
    static func drillBack(_ path: [String]) -> [String] {
        guard !path.isEmpty else { return path }
        return Array(path.dropLast())
    }

    /// Find a node by id anywhere in the tree.
    static func find(id: String, in nodes: [PillNode]) -> PillNode? {
        for n in nodes {
            if n.id == id { return n }
            if let hit = find(id: id, in: n.children) { return hit }
        }
        return nil
    }

    /// Assert Misc children do not duplicate any top-level L1 id (except placement-promoted chips).
    static func miscDuplicatesL1(chrome: PillChrome) -> [String] {
        let l1IDs = Set(chrome.nodes.map(\.id))
        guard let misc = chrome.nodes.first(where: { $0.id.hasSuffix(".misc") || $0.id == "misc" }) else {
            return []
        }
        return misc.children.compactMap { child in
            guard l1IDs.contains(child.id) else { return nil }
            // Placement-promoted chips intentionally share identity across L1 + L2 home.
            if child.placement != nil { return nil }
            return child.id
        }
    }
}
