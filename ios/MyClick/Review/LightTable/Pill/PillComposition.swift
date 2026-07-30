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

/// A BESPOKE L2 ROW a branch can ask for INSTEAD of its caption-tile grid, for a state whose control is not a
/// tile at all. `LazyVGrid` gives every child exactly one cell and has no column spanning, so a continuous
/// control (a slider) placed as a grid item would be handed one ~92pt track — roughly 46pt of usable track,
/// which is not a control. A branch in such a state vends this TAG and the view layer renders the whole row
/// itself (`PillL2Row.accessoryBody`), keeping the same L2 container, background and touch-swallowing.
///
/// A TAG, deliberately — a plain enum case with no SwiftUI in it. `PillNode` is pure data (strings + closures)
/// and that purity is what lets the entire chrome tree be driven by tests with no host; a `View` or a `Binding`
/// stored here would end that. The VALUE the control reads and writes rides the node's ordinary closures
/// (`accessoryValue` / `onAccessoryValue`), exactly as `isOn` / `activate` carry a toggle's state.
enum PillL2Accessory: Equatable {
    /// Loupe erase brush (Carl, 2026-07-28) — the brush-size slider moved OFF the photo and into this panel,
    /// on ONE row beside the back chevron and the brush chips. Loupe only: the filmstrip has no brush-size
    /// control and must not gain one.
    case brushSize
}

/// L2 presentation chrome (model `presentation.l2.chrome`).
enum PillL2Chrome: Equatable {
    /// Default — icon + caption + status line (ToolCard-style tiles).
    case captionStatus
    /// Wrapping name-only chip cloud (Stream Click filters). Contrast-only On/Off.
    case multiSelectCloud
    /// Format sheet (#72) — title + mode hint + labeled Aspect / Quality pill clouds (variant B).
    case formatClouds
}

/// Glyph source for a chip — SF Symbol pair, custom ToolIconView kind, shutter miniature,
/// self-timer (approach D), Settings-equivalent effect swatch, sticker glyph, or unset.
enum PillGlyph: Equatable {
    case sfSymbol(on: String, off: String?)
    case custom(ToolIconKind)
    case shutter(CaptureMode)
    /// Viewfinder self-timer face + hand + yellow badge when armed (`SelfTimerIcon`).
    case selfTimer(SelfTimerDelay)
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
    /// THE BESPOKE L2 ROW this branch is asking for right now, or nil for the ordinary caption-tile grid. Set
    /// by the host builder from live truth (the loupe's Remove branch sets `.brushSize` only while the erase
    /// brush is armed), so the grid returns the moment the state ends. See `PillL2Accessory`.
    var accessory: PillL2Accessory? = nil
    /// The accessory control's current value, and the closed range it may take. Plain `Double`s through plain
    /// closures — the same shape as `isOn` / `badge` — so the view can build its own local `Binding` without
    /// this model ever importing SwiftUI. nil when the node vends no accessory.
    var accessoryValue: (() -> Double)? = nil
    var accessoryBounds: ClosedRange<Double> = 0...1
    /// Write-back for the accessory control. The host clamps; this is only the seam.
    var onAccessoryValue: ((Double) -> Void)? = nil
    var badge: (() -> Int)? = nil
    var requiresConfirm: Bool = false
    /// AK9 — the ARMED CONSEQUENCE HINT for a `requiresConfirm` action: plain-English copy naming what the
    /// confirming tap will actually DO, floated in a capsule beside the open menu while the tile is armed
    /// (see `PillArmedCueCapsule` + `FloatingToolPill.chromeArmedCueLayer`). This is the capability
    /// `PillTool.confirmCue` carries for the tool-card `ActionTile`; the pill-chrome migration dropped it, so
    /// actions that CRYPTO-SHRED (Retract) or destroy pixels (Apply brush, Shred all) were gated by nothing
    /// but a three-second "Tap again" — a confirmation wildly out of proportion to the consequence.
    ///
    /// A CLOSURE, not a String, so live session truth (a count, a name) can be woven in at arm time — the
    /// same pattern as `isOn` / `isEnabled` / `badge`. nil for every toggle, branch, and reversible action.
    var confirmCueText: (() -> String)? = nil
    /// THE DISABLED-REASON COPY for a node that `isEnabled()` turns off — plain-English text naming WHY the
    /// tool cannot act right now. A refused tap floats it in the pill's existing transient hint capsule
    /// (`FloatingToolPill.barTransient`, the same capsule a toggle's flip-time explanation uses), so the user
    /// learns the limit instead of tapping a dead control. Seeded by the stills-only edit gate
    /// (`StillOnlyEditAvailability` — the Remove branch and its children, and the Face blur toggle); nil for
    /// every node whose disabled state needs no explanation.
    ///
    /// A CLOSURE, not a String, so live session truth (which photo is centred, what kind of media it is) is
    /// read at tap time — the same pattern as `isOn` / `isEnabled` / `badge` / `confirmCueText`.
    var disabledHintText: (() -> String)? = nil
    var visibility: PillVisibility? = nil
    var placement: PillPlacement? = nil
    var children: [PillNode] = []
    var isOn: () -> Bool = { false }
    var isEnabled: () -> Bool = { true }
    var activate: () -> Void = {}
    /// Branch open side-effect (enter DoF / Remove mode). Called when the branch opens; close tears down via `onClose`.
    var onBranchOpen: (() -> Void)? = nil
    var onBranchClose: (() -> Void)? = nil
    /// AF23 — an optional "clear / reset" action surfaced in the TOP-LEFT slot of THIS branch's L2 menu (the
    /// back-button slot, which is empty while un-drilled). Only Stream's Filters branch sets it (→ reset every
    /// active filter). Rendered by `PillL2Row` when the branch is open and un-drilled; nil = no such control.
    var l2ClearAction: (() -> Void)? = nil

    /// The live CONSEQUENCE HINT to show while this action is ARMED, or nil when it has none. Mirrors
    /// `PillTool.confirmCue`: a DISABLED action never vends one, because it cannot arm either
    /// (`ActionGate.tap` returns `.ignore` for it), so a hint would describe something that cannot happen.
    /// Blank copy reads as NO hint rather than rendering an empty capsule.
    var confirmCue: String? {
        guard isEnabled() else { return nil }
        guard let text = confirmCueText?() else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The live REASON this node is currently refusing taps, or nil when it is enabled (an enabled tool has
    /// nothing to excuse). The exact INVERSE guard of `confirmCue` above — the two can never both speak.
    /// Blank copy reads as NO hint rather than flashing an empty capsule.
    var disabledHint: String? {
        guard !isEnabled() else { return nil }
        guard let text = disabledHintText?() else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// L2 status line for captionStatus chrome. Empty for contrastOnly (cloud uses fill, not text).
    /// An ARMED action reads "Tap again" here — the INSTRUCTION. The CONSEQUENCE is deliberately NOT here:
    /// this line is `lineLimit(1)` inside a grid cell, so a sentence would truncate. It rides in the
    /// floating `confirmCue` capsule instead.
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

/// Host-vended surface pack — surface tools plus Misc's children. Settings stays under Misc; the direct
/// My Clicks Hub and trailing collapse control are composed by `FloatingToolPill`, not duplicated in this tree.
struct PillChrome {
    var nodes: [PillNode]
}

/// Adaptive L1 geometry shared by rendering and tests. Surface chips stay L1; when the complete row cannot fit,
/// the existing flow pattern wraps whole chips while keeping the trailing Hub + collapse anchor atomic.
struct PillChromeL1Layout: Equatable {
    enum Anchor: String, Equatable, Hashable {
        case navigation
        case myClicksHub
        case collapse
    }

    let toolIDs: [String]
    let anchors: [Anchor]
    let capsuleWidth: CGFloat
    let totalWidth: CGFloat
    let rowCount: Int
    let fitsAvailableWidth: Bool
    let showsDivider: Bool

    static func navigationWidth(
        showsOutHandle: Bool,
        showsDepthBreadcrumb: Bool,
        outHandleWidth: CGFloat = 34,
        depthBreadcrumbWidth: CGFloat = 23,
        spacing: CGFloat = 7
    ) -> CGFloat {
        var widths: [CGFloat] = []
        if showsOutHandle { widths.append(outHandleWidth) }
        if showsDepthBreadcrumb { widths.append(depthBreadcrumbWidth) }
        return widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * spacing
    }

    func chromeHeight(
        barHeight: CGFloat,
        toolHeight: CGFloat,
        lineSpacing: CGFloat
    ) -> CGFloat {
        let rows = max(1, rowCount)
        return barHeight + CGFloat(rows - 1) * (toolHeight + lineSpacing)
    }

    static func resolve(
        toolIDs: [String],
        availableWidth: CGFloat,
        navigationWidth: CGFloat,
        showsHub: Bool,
        showsCollapse: Bool,
        toolWidth: CGFloat = 34,
        hubWidth: CGFloat = 52,
        collapseWidth: CGFloat = 34,
        spacing: CGFloat = 7,
        leadingInset: CGFloat = 10,
        trailingInset: CGFloat = 3,
        gripWidth: CGFloat = 14,
        outerMargin: CGFloat = 4
    ) -> Self {
        var anchors: [Anchor] = []
        if navigationWidth > 0 { anchors.append(.navigation) }
        if showsHub { anchors.append(.myClicksHub) }
        if showsCollapse { anchors.append(.collapse) }

        let showsDivider = !toolIDs.isEmpty && !anchors.isEmpty
        var anchorPartWidths: [CGFloat] = []
        if showsDivider { anchorPartWidths.append(1) }
        for anchor in anchors {
            switch anchor {
            case .navigation: anchorPartWidths.append(navigationWidth)
            case .myClicksHub: anchorPartWidths.append(hubWidth)
            case .collapse: anchorPartWidths.append(collapseWidth)
            }
        }
        let anchorWidth = anchorPartWidths.reduce(0, +)
            + CGFloat(max(0, anchorPartWidths.count - 1)) * spacing

        var flowItemWidths = Array(repeating: toolWidth, count: toolIDs.count)
        if anchorWidth > 0 { flowItemWidths.append(anchorWidth) }
        let preferredContentWidth = flowItemWidths.reduce(0, +)
            + CGFloat(max(0, flowItemWidths.count - 1)) * spacing
        let horizontalInsets = leadingInset + trailingInset
        let preferredCapsuleWidth = preferredContentWidth + horizontalInsets

        let usableTotalWidth = max(0, availableWidth - outerMargin * 2)
        let maximumCapsuleWidth = max(0, usableTotalWidth - gripWidth)
        let capsuleWidth = min(preferredCapsuleWidth, maximumCapsuleWidth)
        let contentWidth = max(0, capsuleWidth - horizontalInsets)
        let rowCount = rowsNeeded(for: flowItemWidths, maxWidth: contentWidth, spacing: spacing)
        let widestItem = flowItemWidths.max() ?? 0
        let totalWidth = capsuleWidth + gripWidth
        let fits = totalWidth <= usableTotalWidth && widestItem <= contentWidth

        return Self(
            toolIDs: toolIDs,
            anchors: anchors,
            capsuleWidth: capsuleWidth,
            totalWidth: totalWidth,
            rowCount: rowCount,
            fitsAvailableWidth: fits,
            showsDivider: showsDivider
        )
    }

    private static func rowsNeeded(for widths: [CGFloat], maxWidth: CGFloat, spacing: CGFloat) -> Int {
        guard !widths.isEmpty else { return 0 }
        var rows = 1
        var rowWidth: CGFloat = 0
        for width in widths {
            let next = rowWidth == 0 ? width : rowWidth + spacing + width
            if rowWidth > 0 && next > maxWidth {
                rows += 1
                rowWidth = width
            } else {
                rowWidth = next
            }
        }
        return rows
    }
}

/// Direct L1 navigation routes kept pure so the rendered Hub button and composition tests exercise one path.
enum PillChromeL1Routing {
    static func openMyClicks(using controls: PillSystemControls) {
        controls.onMyClick()
    }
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
