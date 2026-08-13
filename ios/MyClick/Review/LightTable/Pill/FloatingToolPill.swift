// MyClick/Review/LightTable/Pill/FloatingToolPill.swift
//
// THE SHARED FLOATING TOOLBAR — one free-floating L1/L2 surface used by Viewfinder, Light Table, and Stream.
//
// CHROME L1 VISUAL + ACCESSIBILITY ORDER:
//   [ surface tools ] | [ navigation ] [ My Clicks Hub ] [ collapse chevron ] [ drag grip ]
//   Settings lives under Misc L2. On constrained portrait widths, whole L1 items flow onto another row while
//   retaining their hierarchy and source order; navigation + Hub + collapse remain one atomic trailing cluster,
//   so Hub is always immediately beside the chevron and the toolbar never clips or scrolls horizontally.
//   - STATUS TOGGLES (left zone, leading): the surface's BAR toggle set (manual-obscure / face-markers; the mic
//     is card-only this wave), each a small chip that is now CLICKABLE — a tap flips it IN PLACE (no card
//     needed). They are BOTH the status indicators (the old HUD's job) AND the quick shortcuts. They render the
//     toggle's small SF Symbol (the rich custom glyph stays on the card), inverted when on (the monochrome
//     on/off rule), counter-rotated in landscape.
//   - UNDO CHIP (left zone, temporary, this wave): a dashed-ring chip that appears only while an undo is
//     available (a just-shredded batch can be taken back — shreds only; develop is the one-way leak boundary,
//     never undoable) and clears the instant there is nothing to undo. Its dashed ring marks it as the transient
//     member of the cluster. It sits at the trailing end of the left zone, right against the divider, so the
//     left zone grows leftward. The same undo also lives as a gated card action (actions mirror to the card);
//     only this temporary shortcut is bar-side.
//   - DIVIDER (the seam): a thin hairline shown ONLY when the left zone has content — i.e. there are bar toggles
//     OR the undo chip is present. When the left zone is empty (the viewfinder case: the in-handle is the nav,
//     the mic is card-only so there are no bar toggles, and there is no undo) NO divider is drawn, so the bar
//     reads cleanly as `[ in-handle ] [ tool button ] [ grip ]`. The nav cluster is on the RIGHT of the divider,
//     so it never forces a divider on its own.
//   - NAV CLUSTER (right zone, leading — the drill-out + depth, this wave): the loupe drill-OUT handle PLUS the
//     three-dot DEPTH BREADCRUMB (F15 — restored). (The viewfinder drill-IN handle was REMOVED in #12 — the Light
//     Table entry + count now live solely on RingNavShell's right-edge PeanutHandle, so the viewfinder bar
//     carries no nav cluster. The strip's POWER out handle was removed outright in F16 — the left/right surface
//     tabs are the way in and out of the Light Table now — so on the strip the nav cluster is the BREADCRUMB
//     ALONE.) The drill-OUT handle is a back chevron: one press steps back a rung within the loupe (zoom -> fit
//     -> strip), a long-press jumps straight to the camera. The three-dot DEPTH BREADCRUMB reads the
//     `PillNavDepth` ladder (L1 = strip + streams · L2 = loupe at fit · L3 = loupe zoomed past fit), filling
//     every dot up to and including the current rung — the ONE where-you-are gauge on the bar now. NAVIGATION is
//     bar-only: the out-handle is never duplicated into the card.
//   - TOOL BUTTON (right zone, trailing): the sliders glyph — a TAP opens the TOOL CARD (the "teacher": the same
//     labelled toggles WITH descriptions, plus the gated Shred-all / Undo / Import actions — Keep all + Develop
//     were removed in #20). The bar is the shortcut; the card is the instructive long form. Not redundancy. A
//     DRAG starting on the tool button
//     MOVES the bar (same free-float reposition as the grip, AH24): the shared `dragGesture` rides the button
//     via `.highPriorityGesture`, so a stationary tap falls through to the open-card action while a finger past
//     the threshold repositions the bar.
//   - DRAG GRIP (far right): two lines tracing the toolbar's own trailing silhouette, pushed out a fixed
//     clearance — the dedicated drag handle. On a lone capsule that trace IS the old cap-hug; with an L2/L3
//     card butted below or above, it follows the whole joined shape (C8, `PillGripSilhouette`). It shows in
//     EVERY state including collapsed. Dragging the toggles / nav handle never moves the bar (they're
//     tap-only); the grip AND the tool button both reposition it.
//
// FREE FLOAT (Carl): the bar drops wherever you leave it — it does NOT edge-snap any more — clamped only so it
// stays fully on-screen, and kept clear of the shutter / power bands by the host's `safeFrame` (already inset).
// It DEFAULTS to top-centre and remembers its position PER SURFACE and PER ORIENTATION (portrait + landscape
// keep independent rests). The geometry is the pure `PillFloat` round-trip; positions are measured against the
// host's DEVICE-TRUE `safeFrame` in the host's named coordinate space (never a nested-reader lie).
//
// CONTRACTS (each load-bearing):
//   - RENDER GATE: `tools.isEmpty -> EmptyView` (a surface with no tools shows nothing).
//   - TAP = TOGGLE / OPEN, DRAG = MOVE: toggle chips flip on tap; the tool button opens the card on a tap and
//     drags the bar on a finger move (AH24); the grip drags. The drag gesture rides the grip AND the tool button
//     via `.highPriorityGesture` with a `minimumDistance` threshold, so a stationary tap on the button still
//     opens the card and a drag never steals a toggle tap (the toggle chips carry no drag).
//   - ARM-CONFIRM IS THE ONLY DESTRUCTIVE PATH: a card ACTION arms on a tap and fires only on a second tap
//     within the ~3s window (`ActionGate`); a SAFE action (today: none on the Light Table card — Keep all was
//     removed in #20; Import is ungated one-tap) fires on one tap. Only one destructive action is armed
//     at a time; arming another, tapping a toggle, or closing the card all disarm.
//   - MONOCHROME: a single accent (white), no colour-coding. "On" / "armed" reads as a fill + ring, not a hue.

import SwiftUI

// MARK: - Hit testing (strip passthrough fix)

/// Load-bearing: every floating-toolbar chrome cluster must swallow touches across its FULL laid-out
/// bounds (glass fill, L1/L2 padding, grip arcs) — not only individual chip `Button`s. Without this,
/// SwiftUI hit-tests only the explicit chip discs; transparent glass/padding passes taps through to
/// Light Table face markers underneath ("Who is this?" on a toolbar tap).
///
/// C24 — SWALLOWING IS NOW TWO THINGS, because there are two graphs to swallow in. SwiftUI's hit-test graph is
/// handled by the `contentShape` + near-invisible fill below. The Light Table loupe's tap observer is NOT in that
/// graph: it is a WINDOW-level recogniser that never hit-tests (`LoupeTapCatcher`), so it saw every toolbar tap
/// as a photo tap no matter what shape the chrome declared. The second half is a `ChromeTouchClaim`, planted by
/// the same modifier — which is what makes it structural rather than remembered.
enum FloatingToolbarHitChrome {
    /// Regression anchor — every mounted chrome cluster applies `View.floatingToolbarSwallowsTouches()`.
    ///
    /// HONEST LIMIT: this constant proves nothing on its own, and its test asserting `true` is why the anchor did
    /// not hold. The real gate is `ChromeTouchClaimTests`, which mounts each surface in a `UIHostingController`
    /// and asserts a live claim covers what it paints.
    static let appliesFullBoundsContentShape = true

    /// The claim label every cluster registers under, so a swallowed tap is identifiable in `loupe-tap-diag.txt`.
    static let claimLabel = "toolbar.chrome.cluster"
}

extension View {
    /// Swallow touches across the full laid-out chrome bounds — see `FloatingToolbarHitChrome`.
    /// Nearly-invisible fill + `contentShape` so glass/padding between chips is a real hit target
    /// (bare `contentShape` alone can still miss under translucent materials on device), PLUS a window-level
    /// `ChromeTouchClaim` so the loupe's window observer refuses the same touch.
    ///
    /// Internal (was private) because the claim makes this the one statement of "this is floating-toolbar
    /// chrome", and surfaces outside this file need to make it.
    func floatingToolbarSwallowsTouches() -> some View {
        contentShape(Rectangle())
            .background(Color.white.opacity(0.001))
            .claimsChromeTouches(FloatingToolbarHitChrome.claimLabel)
    }
}

struct FloatingToolPill: View {
    /// Which surface this instance serves (drives the persisted rest key + the host's tool registration).
    let surface: PillSurface
    /// The tools this surface vends (toggles + actions). EMPTY -> the bar renders nothing.
    let tools: [PillTool]
    /// The DEVICE-TRUE safe frame, threaded from the host's root capture, already inset out of the shutter /
    /// power bands. The bar free-floats + clamps inside this rect, in `coordinateSpaceName`.
    let safeFrame: CGRect
    /// The host's NAMED coordinate space the bar measures its centre + drag against.
    let coordinateSpaceName: String
    /// Read the persisted rest for a surface IN A GIVEN ORIENTATION (the host wires this to `AppSettings`).
    let restFor: (PillSurface, PillOrientation) -> PillRest
    /// Persist a new rest for a surface IN A GIVEN ORIENTATION after a drop (the host wires this to `AppSettings`).
    let onRestChanged: (PillSurface, PillOrientation, PillRest) -> Void
    /// How far to lift the TOOL CARD's content off the pill frame's bottom (AH15). The pill's frame is sized to
    /// the device-true screen, which can be TALLER than the visible area it's anchored in, so its bottom (and a
    /// card bottom-anchored to it) hangs off-screen. The host passes the overhang here; the card adds it to its
    /// bottom padding so its bottom row lands on the visible bottom. Only the card moves — the bar stays put.
    var cardBottomInset: CGFloat = 0

    /// THE STREAM SURFACE'S CONSOLIDATED CHROME (§15.2 / #494). nil on every camera / Light Table mount — when
    /// nil this pill behaves EXACTLY as before (the toggle/action/nav path below). When NON-nil, the pill renders
    /// the Stream's controls instead — a compact bar (Inbound|Outbound direction + the tool button) plus a
    /// tap-to-open card holding the direction, the per-Click display filters (with a "+N" overflow), the
    /// Feed/5-min/30-min/Day zoom, and the selected-photo Download / Retract arm-confirm actions — reusing the
    /// SAME free-float / drag / clamp / persist geometry and capsule chrome. This is the locked decision that the
    /// Stream has no top app bar and no bottom action bar; all of its chrome lives in this one floating pill.
    var streamChrome: StreamPillChrome? = nil

    /// THE DRILL-OUT HANDLE (loupe surfaces, part 3). nil on the viewfinder AND on the strip (F16 removed the
    /// strip's power out handle — the left/right surface tabs are the way in and out of the Light Table now). When
    /// present the bar's leading slot is the single back-chevron handle. A SINGLE press runs `onSingle` (the
    /// host's per-surface route: loupe-to-strip / loupe-zoom-to-fit); a LONG press runs `onToCamera` (straight to
    /// the camera from any depth). The three-dot depth breadcrumb (F15) is a SIBLING in the nav cluster, not part
    /// of this handle, so it can also mount standalone on the strip.
    var outHandle: OutHandle? = nil

    /// THE DRILL DEPTH BREADCRUMB (F15 — restored). The three-rung ladder the bar's nav cluster expresses, with
    /// the L1/L2/L3 semantics:
    ///   - `.table` -> L1, the strip + streams (the default Light Table band)
    ///   - `.photo` -> L2, the loupe at fit (double-tap to fit fullscreen)
    ///   - `.zoom`  -> L3, the loupe zoomed past fit (pinch beyond fullscreen)
    /// NON-nil on the three Light Table surfaces (`.table` / `.loupeAtFit` / `.loupeZoomed`); nil on the
    /// viewfinder and Stream (no drill-ladder nav there). When present the bar draws a three-dot BREADCRUMB
    /// beside the out-handle (loupe surfaces) or STANDALONE (the strip, whose out handle F16 removed): every
    /// dot UP TO AND INCLUDING the current depth is filled (a depth gauge, not a single marker). This is the
    /// `PillNavDepth` gauge — NOT `LoupeZoomLevel` (the loupe's internal fit/medium/max zoom rung), which F15
    /// had wrongly been using as the bar's depth indicator.
    var depth: PillNavDepth? = nil

    /// Whether a temporary UNDO chip is shown on the bar right now — true while a shred can be taken
    /// back OR the centred photo has Applied edits on its undo stack (ADR-0035). Develop is the one-way
    /// leak boundary and is never undoable. The chip wears a dashed ring (the transient member of the
    /// cluster). nil-safe: a surface that never offers undo leaves this false.
    var undoAvailable: Bool = false
    /// Badge on the Undo chip = photo-level edit-stack depth (ADR-0035 §5.3). 0 hides the badge (shred-only
    /// undo, or empty edit stack). Distinct from shred-undo, which has no count.
    var editUndoDepth: Int = 0
    /// Take back the pending shred OR one Applied edit (part 4 + ADR-0035). Wired by the host; the bar's
    /// temporary chip and the card's gated Undo action BOTH call this. Shreds and edits only — a developed
    /// print has left the device and cannot be reached.
    var onUndo: () -> Void = {}

    /// The reusable My Clicks Hub L1 control plus the Settings Misc entry. Legacy bars retain their own
    /// existing paired controls while the chrome path uses only My Clicks at the trailing anchor.
    var systemControls: PillSystemControls? = nil

    /// Persist collapsed/expanded per collapse group (Viewfinder / Light Table / Stream). Defaults to
    /// construction-free AppSettings statics when the host leaves these unset.
    var collapsedFor: (PillSurface) -> Bool = { AppSettings.storedIsPillCollapsed(for: $0) }
    var onCollapsedChanged: (PillSurface, Bool) -> Void = { AppSettings.storedSetPillCollapsed($1, for: $0) }

    /// THE SOUTHWARD CASCADE EXTENSION (legacy Styles / BrushSubMenu). RETIRED as the primary UX when
    /// `chrome` is set — L2 captionStatus + in-place drill replace the cascade. Kept optional so older
    /// call sites / harnesses that still pass a cascade do not break mid-migration.
    var cascade: AnyView? = nil

    /// Redesign chrome (floating-toolbar-model v11+). When non-nil the pill renders L1 icon-only + at most
    /// one exclusive L2 captionStatus row — NO chevron-down, NO bottom ToolCard / StreamPillCard. Hosts
    /// build this via `PillChromeBuilders`. When nil, the legacy `tools` / `streamChrome` paths remain
    /// (tests + mid-migration); production mounts should pass chrome.
    var chrome: PillChrome? = nil
    /// Environment for visibility + Mic promotion. Required when `chrome` is set.
    var composeEnv: PillComposeEnv? = nil
    /// Bumped by the host to force-collapse an open L2 branch (e.g. self-timer countdown start).
    var collapseBranchTrigger: Int = 0
    /// Video recording cue for Capture mode shutter glyphs (viewfinder). Ignored elsewhere.
    var isRecording: Bool = false
    /// Light Table plate brush ownership (X32): erase brush / DoF refine. When true, the L2 dismiss
    /// scrim must not steal plate hits, and arming from L2 retracts the branch without `onBranchClose`.
    /// Viewfinder / Stream leave the default `{ false }`.
    var plateBrushArmed: () -> Bool = { false }
    /// Stream X20 — any Filters/Clicks constraint live. When true and collapsed, Tools capsule shows
    /// `TOOLS › Filtered` and grows to fit (not a fixed width / white-dot cue).
    var streamViewConstrained: () -> Bool = { false }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// THE DRILL-OUT HANDLE inputs (part 3) — the single consistent back button on the loupe surfaces.
    struct OutHandle {
        /// The current drill depth (the loupe rung; used for the handle's a11y identifier).
        let depth: PillNavDepth
        /// Single-press: step back one rung (the host wires the per-surface `PillOutRoute` closure).
        let onSingle: () -> Void
        /// Long-press: go straight to the camera from any depth (close the loupe if open, then power off).
        let onToCamera: () -> Void
    }

    // MARK: feel constants (first pass — tunable on device)

    private let barHeight: CGFloat = 46
    private let toggleChip: CGFloat = 34
    private let toolButtonSize: CGFloat = 40
    private let gripReach: CGFloat = 13     // how far the grip's outlines may extend past the toolbar's edge (AH12)
    private let gripGap: CGFloat = 1        // the grip butts against the toolbar, hugging its silhouette
    /// The two grip outlines' CLEARANCE from the toolbar's own trailing silhouette (C8). Formerly written as
    /// `capR + 2.5` / `capR + 6` about a circle centred from a frame that already began `gripGap` past the cap;
    /// the same two lines land in the same place, now measured against the silhouette itself rather than against
    /// a frame edge — which is what makes them traceable around a shape that is not a bare capsule.
    private let gripOutlineOffsets: [CGFloat] = [3.5, 7]
    /// How far both ends of the grip's trace stop short of the toolbar's flat top / bottom edges, so the stroke's
    /// round line caps never poke past them.
    private let gripEndInset: CGFloat = 2
    private let cornerTuck: CGFloat = 3     // tight trailing pad so the tool button nestles in the right cap (AH13)
    private let barSpacing: CGFloat = 7
    private let l1LineSpacing: CGFloat = 6
    private let hPad: CGFloat = 10
    private let dropMargin: CGFloat = 4    // small, so the bar can sit nearly flush to any screen edge (AH3)
    // NAV CLUSTER + UNDO CHIP feel (this wave — first pass, tunable on device).
    private let outHandleSize: CGFloat = 34   // the loupe drill-OUT handle (a back-chevron; loupe-only since F16)
    private let depthDotSize: CGFloat = 5     // one depth-breadcrumb dot diameter (F15 three-dot depth gauge)
    private let depthDotGap: CGFloat = 4      // spacing between the three depth dots
    private let undoChipSize: CGFloat = 34    // the temporary undo chip (matches a toggle chip)
    // System-control geometry. Chrome reserves exactly the My Clicks Hub chip; Settings remains in Misc L2.
    private let systemControlSize: CGFloat = 34   // Settings chip (circular, matches a toggle chip)
    private let myClickChipHeight: CGFloat = 34   // the myClick capsule's height (a glyph + count)
    private let myClickChipWidth: CGFloat = 52    // the myClick capsule's width (glyph + a 1-2 digit count)
    private let collapseHandleSize: CGFloat = 34  // trailing collapse chip (matches L1 discs)
    private let toolsCapsuleHeight: CGFloat = 40  // collapsed Tools Capsule
    private let toolsCapsuleWidth: CGFloat = 108
    /// Collapsed capsule min width; grows when X20 Filtered tag is showing.
    private let toolsCapsuleMinWidth: CGFloat = 108

    // MARK: drag + card state

    /// The bar's absolute centre WHILE dragging (nil at rest). Set on the grip drag; cleared + persisted on drop.
    @State private var dragCentre: CGPoint?
    /// The resolved centre captured on the drag's first tick, so each tick applies the cumulative translation
    /// to a fixed base (no per-tick compounding).
    @State private var dragStartBase: CGPoint = .zero

    /// Whether the tool card is open. RETIRED as primary UX when `chrome` is set (no chevron / no card).
    /// Legacy path only: the tool button opens it; the scrim / handle / a fired action closes it.
    @State private var cardOpen = false
    /// The single currently-armed action's id, or nil (single-arm lives here). Shared by L2 destructive chips.
    @State private var armedActionID: String?
    /// The armed action's countdown ring fraction (0 -> 1); pinned to 1 under reduce-motion. 0 at rest.
    @State private var armProgress: CGFloat = 0
    @State private var armTask: Task<Void, Never>?

    /// Exclusive L1 branch currently open (at most one). nil = L1 only.
    @State private var openBranchID: String?
    /// In-place L2 drill stack (branch ids under the open L1 parent). Empty = show that branch's children.
    @State private var drillPath: [String] = []
    /// Measured chrome capsule height (L1 + optional L2). Drives clamp math when L2 wraps vertically.
    @State private var measuredChromeHeight: CGFloat = 46
    /// Entire FT collapsed (Tools Capsule). Seeded from per-group persistence on appear / surface change.
    @State private var isCollapsed: Bool = false
    /// X26 — L2 dual-edge expand session. Direction + frozen L1 edge chosen at open; cleared on close.
    @State private var l2ExpandSession: PillFloat.L2ExpandSession?
    /// Measured L2/L3 overlay panel height — drives north hang offset (L2 sits above frozen L1).
    @State private var measuredL2PanelHeight: CGFloat = 0

    /// K38 — the transient hint shown briefly when a toggle is flipped DIRECTLY on the bar (card closed). Mirrors
    /// the card's own flip-time hint (AH17 in ToolCard.swift) so a bar tap and a card tap explain the same "what
    /// just occurred" — both read from `tool.stateMeaning`, so the two copies can never drift.
    @State private var barTransient: BarTransientHint?

    /// Whether the redesign chrome path is active (no chevron, no bottom card).
    private var usesChrome: Bool { chrome != nil }

    /// Effective L1 chips from chrome + env (visibility + promotion). Empty when chrome unset.
    private var chromeL1: [PillNode] {
        guard let chrome, let env = composeEnv else { return [] }
        return PillComposition.composeL1(chrome: chrome, env: env)
    }

    /// Drilled L2 row for the open branch, if any.
    private var chromeL2: (nodes: [PillNode], canGoBack: Bool)? {
        guard let chrome, let env = composeEnv else { return nil }
        return PillComposition.drilledChildren(
            chrome: chrome, openBranchID: openBranchID, drillPath: drillPath, env: env)
    }

    /// The toggles the BAR renders as chips — the card's toggles MINUS any card-only tool (the mic, this wave).
    /// The card still renders every toggle; this is the bar's stricter subset (`barToggles`). Legacy path only.
    private var toggleTools: [PillTool] { usesChrome ? [] : ToolCardSections.barToggles(tools) }

    /// The CURRENT device orientation, derived purely from the device-true `safeFrame` shape.
    private var orientation: PillOrientation { PillOrientation.from(safeFrame: safeFrame) }

    /// Whether the bar shows a leading NAV cluster right now (part 3): a Light Table out-handle AND/OR the
    /// three-dot depth breadcrumb (F15 — restored). The viewfinder drill-IN handle was removed (#12) — the Light
    /// Table entry + count now live solely on RingNavShell's right-edge PeanutHandle — so the only nav cluster
    /// left is the Light Table's drill-OUT handle (loupe only, F16) and the depth breadcrumb (all three Light
    /// Table surfaces). Drives the render gate (an otherwise-empty bar may still need to mount for the nav) and
    /// the bar width math (`barSize`).
    private var showsOutHandle: Bool { outHandle != nil }
    private var showsNavCluster: Bool { showsOutHandle || showsDepthBreadcrumb }

    /// Whether the THREE-DOT DEPTH BREADCRUMB (F15) shows right now — when a `depth` is present. Decoupled from
    /// the out handle so the strip (whose out handle F16 removed) still mounts the breadcrumb at L1.
    private var showsDepthBreadcrumb: Bool { depth != nil }

    /// The breadcrumb's drawn width (three dots + their gaps), 0 when it is not shown.
    private var depthBreadcrumbWidth: CGFloat {
        guard showsDepthBreadcrumb else { return 0 }
        let dots = CGFloat(PillNavDepth.allCases.count)
        return dots * depthDotSize + max(0, dots - 1) * depthDotGap
    }

    /// The leading NAV cluster's drawn width: the out-handle chevron (when mounted — loupe only, F16) PLUS the
    /// three-dot depth breadcrumb (F15 — restored, shown on all three Light Table surfaces), with one
    /// `barSpacing` between them when both are present. 0 when neither is shown, so the bar shrinks back to just
    /// its toggles + tool button.
    private var navClusterWidth: CGFloat {
        PillChromeL1Layout.navigationWidth(
            showsOutHandle: showsOutHandle,
            showsDepthBreadcrumb: showsDepthBreadcrumb,
            outHandleWidth: outHandleSize,
            depthBreadcrumbWidth: depthBreadcrumbWidth,
            spacing: barSpacing
        )
    }

    /// Whether the bar's LEFT zone (left of the divider) has any content right now: chrome L1 chips, OR legacy
    /// bar toggle chips / temporary undo chip. Drives the DIVIDER gate and the bar width math.
    private var hasLeftZone: Bool {
        if usesChrome { return !chromeL1.isEmpty || (undoAvailable && !chromeL1.contains { $0.id.contains(".undo") }) }
        return !toggleTools.isEmpty || undoAvailable
    }

    /// Whether legacy bars render their existing My Clicks + Settings pair.
    private var showsSystemControls: Bool { !usesChrome && systemControls != nil }

    /// Chrome's direct My Clicks Hub action, immediately before the collapse chevron.
    private var showsMyClickHub: Bool { usesChrome && systemControls != nil }

    /// Trailing collapse control on chrome L1 (handle-collapse). Always present when chrome is active + expanded.
    private var showsCollapseHandle: Bool { usesChrome && !isCollapsed }

    /// The legacy My Clicks + Settings cluster width.
    private var systemControlsWidth: CGFloat {
        guard showsSystemControls else { return 0 }
        return myClickChipWidth + systemControlSize
    }

    /// Adaptive L1 plan. Individual L1 chips remain L1; only their visual rows reflow when the complete loupe
    /// composition would exceed the device-true safe width. Navigation + Hub + collapse remain one atomic tail.
    private var chromeL1Layout: PillChromeL1Layout {
        PillChromeL1Layout.resolve(
            toolIDs: chromeL1.map(\.id),
            availableWidth: safeFrame.width,
            navigationWidth: showsNavCluster ? navClusterWidth : 0,
            showsHub: showsMyClickHub,
            showsCollapse: showsCollapseHandle,
            toolWidth: toggleChip,
            hubWidth: myClickChipWidth,
            collapseWidth: collapseHandleSize,
            spacing: barSpacing,
            leadingInset: hPad,
            trailingInset: cornerTuck,
            gripWidth: gripBandWidth,
            outerMargin: dropMargin
        )
    }

    /// L1 capsule width (no grip). L2 is capped to this — never widens the FT (`l2-no-widen`).
    private var l1CapsuleWidth: CGFloat { chromeL1Layout.capsuleWidth }

    /// One L1 row preserves the original 46pt height. Wrapped rows add one chip-height plus compact line spacing.
    private var chromeL1Height: CGFloat {
        chromeL1Layout.chromeHeight(
            barHeight: barHeight,
            toolHeight: toggleChip,
            lineSpacing: l1LineSpacing
        )
    }

    /// L2 chrome for the currently open branch (`captionStatus` default; `formatClouds` for Format #72;
    /// `multiSelectCloud` retained but unused since AF40 moved Clicks onto the caption-tile grid).
    /// AF18 — resolve from the DEEPEST drilled node (`drillPath.last`), not the open L1 branch, so a nested
    /// branch (e.g. Stream Clicks under Filters) is read from the id reached by DRILLING (drillPath = [clicks])
    /// rather than the open L1 id. `find` walks the whole tree, so the drilled id resolves. Both
    /// `estimateL2PanelHeight` call sites and the `PillL2Row` render read this, so they stay consistent.
    private var openBranchL2Chrome: PillL2Chrome {
        guard let id = drillPath.last ?? openBranchID,
              let node = chrome.flatMap({ PillComposition.find(id: id, in: $0.nodes) }) else {
            return .captionStatus
        }
        return node.l2Chrome
    }

    /// AF23 — the OPEN L1 branch's optional "Clear all filters" action (Stream Filters declares one via
    /// `l2ClearAction`). Resolved from `openBranchID` (the L1 branch), not the drilled node, so it belongs to
    /// the branch's own L2. `PillL2Row` renders it in the top-left slot only while un-drilled (no back button).
    private var openBranchClearAction: (() -> Void)? {
        guard let id = openBranchID,
              let node = chrome.flatMap({ PillComposition.find(id: id, in: $0.nodes) }) else { return nil }
        return node.l2ClearAction
    }

    /// Format sheet (#72) meta — title is always "Format"; hint/lock come from the open branch.
    private var openFormatBranch: PillNode? {
        guard let id = openBranchID, id.contains(".format"),
              let node = chrome.flatMap({ PillComposition.find(id: id, in: $0.nodes) }),
              node.l2Chrome == .formatClouds else { return nil }
        return node
    }

    private var openFormatSheetTitle: String { openFormatBranch?.label ?? "Format" }

    private var openFormatSheetHint: String { openFormatBranch?.statusExample ?? "" }

    /// Recording lock — Format values cannot change while Video is recording.
    private var openFormatSheetLocked: Bool {
        guard openFormatBranch != nil else { return false }
        return isRecording || (openFormatBranch?.statusExample?.contains("locked") == true)
    }

    /// The bar's on-screen size — width locked to L1; height grows when L2 wraps vertically. EVERY state,
    /// collapsed included, reserves the drag handle's band on top of its capsule (C8, `PillGripBand`).
    /// Collapsed Tools Capsule width — fixed when unconstrained; grow-to-fit when Filtered (X20 Option C).
    private var collapsedCapsuleWidth: CGFloat {
        streamViewConstrained() ? max(toolsCapsuleMinWidth, 168) : toolsCapsuleWidth
    }

    /// The width the DRAG HANDLE reserves beside the toolbar, on EVERY state that shows one: its clearance from
    /// the toolbar's edge plus how far its outlines reach out. The handle's own frame is exactly this wide and
    /// starts exactly at the toolbar's trailing edge, so the reserved width and the drawn width are one number —
    /// which is what the collapsed state was missing (its `barSize` reserved none, so no handle could be drawn).
    private var gripBandWidth: CGFloat { gripGap + gripReach }

    private var barSize: CGSize {
        if usesChrome {
            if isCollapsed {
                // C8 — the collapsed Tools Capsule carries a drag handle again (founder reversal 2026-07-27 of
                // `collapsed-affordance-tools-capsule`), so it reserves the handle's band like every other state.
                // Whole-surface drag and whole-surface tap-to-expand are unchanged; the handle is additive.
                return CGSize(
                    width: PillGripBand.footprintWidth(capsuleWidth: collapsedCapsuleWidth,
                                                      bandWidth: gripBandWidth),
                    height: toolsCapsuleHeight)
            }
            // X35 — layout footprint is L1 only. L2/L3 hangs as a sibling layer (see chromeL2HangLayer) so
            // opening Styles (Watercolor/Dots) cannot grow restingFrame and shove Streams/strip down.
            let w = PillGripBand.footprintWidth(capsuleWidth: l1CapsuleWidth, bandWidth: gripBandWidth)
            let h = chromeL1Height
            return CGSize(width: w, height: h)
        }
        // STREAM bar (legacy additive): compact capsule + tool button — only when chrome is unset.
        if streamChrome != nil {
            let streamChips: CGFloat = 4
            let chipsW = streamChips * toggleChip
            let sysW: CGFloat = showsSystemControls ? systemControlsWidth : 0
            var children = Int(streamChips) + 1
            if showsSystemControls { children += 2 }
            let interChildSpacing = CGFloat(max(0, children - 1)) * barSpacing
            let capsuleW = hPad + chipsW + sysW + interChildSpacing + toolButtonSize + cornerTuck
            return CGSize(
                width: PillGripBand.footprintWidth(capsuleWidth: capsuleW, bandWidth: gripBandWidth),
                height: barHeight)
        }
        let n = CGFloat(toggleTools.count)
        let togglesW = n * toggleChip
        let undoW: CGFloat = undoAvailable ? undoChipSize : 0
        let dividerW: CGFloat = hasLeftZone ? 1 : 0
        let navW: CGFloat = showsNavCluster ? navClusterWidth : 0
        let sysW: CGFloat = showsSystemControls ? systemControlsWidth : 0

        var children = Int(n) + 1
        if showsSystemControls { children += 2 }
        if undoAvailable { children += 1 }
        if hasLeftZone { children += 1 }
        if showsNavCluster { children += 1 }
        let interChildSpacing = CGFloat(max(0, children - 1)) * barSpacing

        let capsuleW = hPad + sysW + togglesW + undoW + dividerW + navW + toolButtonSize
                     + interChildSpacing + cornerTuck
        let w = PillGripBand.footprintWidth(capsuleWidth: capsuleW, bandWidth: gripBandWidth)
        return CGSize(width: w, height: barHeight)
    }

    /// The full rendered frame in host coordinates. Both centre clamping and top-leading conversion use the same
    /// `barSize`, so wrapped L1/L2 rows cannot spill past the top or bottom edge.
    /// X26: while an L2 session is frozen, place from the frozen L1 edge (prefer south / fallback north) —
    /// never recentre on the growing height.
    private var restingFrame: CGRect {
        if let dc = dragCentre {
            return PillFloat.clampedFrame(around: dc, in: safeFrame, size: barSize, margin: dropMargin)
        }
        if let session = l2ExpandSession, openBranchID != nil, !isCollapsed {
            return PillFloat.resolveFrame(session: session, size: barSize)
        }
        return PillFloat.resolveFrame(
            anchorUnit: restFor(surface, orientation).anchorUnit,
            in: safeFrame,
            size: barSize,
            margin: dropMargin
        )
    }

    /// L1-only frame used to start an X26 expand session (centre-anchored rest at L1 height).
    private var l1OnlyRestingFrame: CGRect {
        let l1Size = CGSize(
            width: PillGripBand.footprintWidth(capsuleWidth: l1CapsuleWidth, bandWidth: gripBandWidth),
            height: chromeL1Height
        )
        if let dc = dragCentre {
            return PillFloat.clampedFrame(around: dc, in: safeFrame, size: l1Size, margin: dropMargin)
        }
        return PillFloat.resolveFrame(
            anchorUnit: restFor(surface, orientation).anchorUnit,
            in: safeFrame,
            size: l1Size,
            margin: dropMargin
        )
    }

    /// Centre retained for legacy `.position`, hints, and persisted drag math.
    private var restingCentre: CGPoint {
        CGPoint(x: restingFrame.midX, y: restingFrame.midY)
    }

    var body: some View {
        // Redesign chrome path: L1 + exclusive L2, no card. Preferred when host vends `chrome`.
        if usesChrome {
            chromeBarBody
        } else if streamChrome != nil {
            streamBarBody
        } else if tools.isEmpty && !showsNavCluster && !showsSystemControls {
            EmptyView()
        } else {
            barBody
        }
    }

    // MARK: redesign chrome path (no chevron / no card)

    private var chromeBarBody: some View {
        ZStack(alignment: .topLeading) {
            // Host-level scrim — tap outside an expanded L2 retracts to L1 (ToolCard parity).
            // Not shown while collapsed (no L2 possible). X32: also omitted while a plate brush is
            // armed — the full-glass scrim was swallowing erase/DoF refine strokes on the photo.
            if FloatingToolbarBrushChromePolicy.showsDismissScrim(
                branchOpen: openBranchID != nil,
                isCollapsed: isCollapsed,
                plateBrushArmed: plateBrushArmed()) {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { collapseChromeBranch() }
                    // C24 — the scrim is DRAWN (a 28% wash over the whole picture), so every tap on it is the
                    // toolbar's: it retracts the branch and must not ALSO place a manual mask / select a marker /
                    // open the identity menu underneath. The claim is applied AFTER `ignoresSafeArea` so it
                    // covers the expanded box the wash actually paints, edge to edge.
                    .claimsChromeTouches("toolbar.chrome.scrim")
                    .accessibilityIdentifier("toolbar.chrome.scrim")
                    .accessibilityLabel("Dismiss tools")
            }

            Group {
                if isCollapsed {
                    toolsCapsuleWithGrip
                } else {
                    chromeBarCapsule
                }
            }
            .offset(x: barTopLeading.x, y: barTopLeading.y)
            // Above the L2 scrim in paint + hit order so toolbar chrome always owns its real estate.
            .zIndex(1)

            // C8 — THE DRAG HANDLE, for the EXPANDED chrome only (the collapsed capsule carries its own inside
            // `toolsCapsuleWithGrip`, where no card can hang and an HStack sibling is enough). It is a sibling
            // layer rather than an HStack sibling of the bar because it now traces the WHOLE toolbar silhouette:
            // with a card open south it runs BELOW the bar row, and with one open north it starts ABOVE the bar's
            // top — neither of which an HStack pinned to the bar row's box can express without leaving a phantom
            // hit region over the photo. Placed in host coordinates like `chromeL2HangLayer`, so it is laid out
            // AND hit-tested where it paints (the X35 lesson).
            // MUST stay conditional. The doc above says "expanded chrome only", but saying it is not enforcing
            // it: mounted unconditionally, the collapsed state drew TWO handles — the correct one inside
            // `toolsCapsuleWithGrip`, and a phantom offset by `l1CapsuleWidth` (the EXPANDED row's width,
            // 250-350pt) rather than `collapsedCapsuleWidth` (108pt). That lands 100-250pt right of the
            // collapsed pill, over the photo, and it is not merely dead space: `gripOutline` strokes it
            // visibly, and it carries the drag gesture plus a 12pt hit slop and `floatingToolbarSwallowsTouches`
            // — a touch-swallowing zone on the picture. Exactly the phantom hit region this layer was moved to
            // host space to avoid. `PillGripSilhouetteTests` is pure geometry and cannot see a composition
            // fault, which is why the suite stayed green.
            if !isCollapsed {
                chromeDragGripLayer
                    .zIndex(1)
            }

            // The L2/L3 hang panel — a real sibling layer above the scrim (X35-fix). Placed in host
            // coordinates via its own `.offset`, so it is hit-tested where it paints (no longer a dead
            // overlay on the offset L1 container). Same zIndex as the L1 bar, declared after it → paints
            // above the scrim; the two never overlap in hit region (L2 hangs north/south of L1).
            chromeL2HangLayer
                .zIndex(1)

            // AK9 — the armed action's consequence cue, hung on the L2 panel's outer edge. Declared AFTER the
            // panel and at a higher zIndex so it paints above it; it is outside the panel's glass clip, which
            // is the whole point (see `chromeArmedCueLayer`).
            chromeArmedCueLayer
                .zIndex(2)

            if let hint = barTransient, !isCollapsed {
                Text(hint.text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 230)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.black.opacity(0.92), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
                    // C24 — a 92%-black capsule floating over the picture. It is INERT to SwiftUI
                    // (`allowsHitTesting(false)`, below) because a tap on it should do nothing, but "nothing"
                    // has to mean nothing: without the claim the loupe's window observer took the same tap and
                    // placed a mask on the photo behind the hint. Claimed on the capsule, before `.position`, so
                    // the rect is the drawn plate and not the positioning frame around it.
                    .claimsChromeTouches("toolbar.chrome.hint")
                    .position(x: restingCentre.x, y: restingCentre.y - barSize.height / 2 - 28)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .id(hint.id)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: openBranchID)
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: drillPath)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: isCollapsed)
        // X38 — PreferenceKey → @State during the preference-application phase of a view update is
        // exactly `Publishing changes from within view updates`. On Light Table bean-open that looped
        // with live-camera / session republishes and froze the MainActor. Defer past the update cycle;
        // skip no-ops so a stable height does not re-enter.
        .onPreferenceChange(ChromeCapsuleHeightKey.self) { new in
            guard new != measuredChromeHeight else { return }
            DispatchQueue.main.async { measuredChromeHeight = new }
        }
        .onPreferenceChange(ChromeL2PanelHeightKey.self) { new in
            guard new != measuredL2PanelHeight else { return }
            DispatchQueue.main.async { measuredL2PanelHeight = new }
        }
        .onAppear { syncCollapsedFromStore() }
        .onChange(of: surface) { _, _ in syncCollapsedFromStore() }
        .onChange(of: collapseBranchTrigger) { _, _ in
            // Host signal (self-timer countdown start): close L2 without waiting for a scrim tap.
            if openBranchID != nil { collapseChromeBranch() }
        }
        .onChange(of: openBranchID) { _, next in
            syncL2ExpandSession(openBranchID: next)
        }
        .onChange(of: measuredChromeHeight) { _, _ in
            // Keep the frozen session; only the grown height is re-applied via restingFrame.
            if openBranchID != nil, l2ExpandSession == nil {
                syncL2ExpandSession(openBranchID: openBranchID)
            }
        }
    }

    /// Seed / refresh collapse state from per-group persistence (collapse-memory-per-surface).
    private func syncCollapsedFromStore() {
        isCollapsed = collapsedFor(surface)
        if isCollapsed {
            // Collapse always discards L2 — expanding returns to L1 only.
            openBranchID = nil
            drillPath = []
            disarm()
        }
    }

    private func setCollapsed(_ collapsed: Bool) {
        if collapsed {
            collapseChromeBranch()
        }
        isCollapsed = collapsed
        onCollapsedChanged(surface, collapsed)
        Haptics.tap()
    }

    /// X26 — begin or clear the dual-edge L2 expand freeze. Direction chosen once at open from L1 position
    /// + free space (Island = north obstruction via safeFrame.minY). L1 X/Y frozen until L2 closes.
    /// X35 — `expandedHeight` is only for choosing north vs south hang side; `barSize` / `restingFrame`
    /// stay L1-sized because L2 paints as an overlay (not a layout sibling that grows the chrome).
    private func syncL2ExpandSession(openBranchID next: String?) {
        guard next != nil, !isCollapsed else {
            clearL2ExpandSession()
            return
        }
        if l2ExpandSession != nil { return }  // freeze for this open; recompute only on next open
        let l1Frame = l1OnlyRestingFrame
        // Realistic L2 height at open — the old +96 under-estimate falsely preferred south near the
        // bottom edge (1616 Fail: More L2 hung south and clipped / looked un-oriented).
        let l2H: CGFloat
        if let l2 = chromeL2 {
            l2H = PillFloat.estimateL2PanelHeight(
                nodeCount: l2.nodes.count,
                chrome: openBranchL2Chrome,
                canGoBack: l2.canGoBack,
                hasClear: openBranchClearAction != nil,
                capsuleWidth: l1CapsuleWidth
            )
        } else {
            l2H = PillFloat.estimateL2PanelHeight(
                nodeCount: 3, chrome: .captionStatus, canGoBack: false, capsuleWidth: l1CapsuleWidth)
        }
        let expandedH = l1Frame.height + l2H
        l2ExpandSession = PillFloat.beginL2ExpandSession(
            l1Frame: l1Frame,
            expandedHeight: expandedH,
            in: safeFrame,
            margin: dropMargin,
            northObstructionMaxY: safeFrame.minY
        )
    }

    /// THE COLLAPSED AFFORDANCE — the Tools Capsule plus its drag handle.
    ///
    /// C8 / founder reversal 2026-07-27: the collapsed pill gets a handle back. `collapsed-affordance-tools-capsule`
    /// (Carl pick, refined 2026-07-10) had removed it — "no grip dots, whole capsule surface draggable, whole
    /// capsule surface taps to expand". Those two behaviours are UNCHANGED and stay the primary interaction; the
    /// handle is ADDITIVE, a visual cue that this thing moves, and it carries the same gesture as the capsule so a
    /// tap on it expands and a drag on it repositions exactly as anywhere else on the pill. The collapsed pill is
    /// `gripBandWidth` (~14pt) wider to make room, reserved in `barSize` — which is what was actually missing: the
    /// collapsed branch of `barSize` returned a size with no handle band at all, so no width existed to draw into.
    ///
    /// No card can hang off a collapsed pill, so the handle is a plain HStack sibling here (the expanded chrome
    /// needs `chromeDragGripLayer` because its trace can run past the bar row in either direction).
    private var toolsCapsuleWithGrip: some View {
        HStack(spacing: 0) {
            toolsCapsule
            gripOutline(for: collapsedGripSilhouette)
                .highPriorityGesture(toolsCapsuleGesture)
        }
        .fixedSize()
        // C24 — the collapsed affordance was the ONE chrome cluster with no cluster-level swallow: the capsule
        // itself is covered by its glass, but the grip band beside it (a stroked silhouette plus a 12pt hit slop,
        // ~14pt of drawn chrome) was not, so a tap on the collapsed pill's handle also reached the photo.
        .floatingToolbarSwallowsTouches()
    }

    /// The collapsed pill's silhouette — a bare capsule, so the trace is the cap-hug and nothing else.
    private var collapsedGripSilhouette: PillGripSilhouette {
        PillGripSilhouette(barHeight: toolsCapsuleHeight, barCornerRadius: toolsCapsuleHeight / 2)
    }

    /// Collapsed affordance — Tools Capsule (v15 lock): frosted glass, "Tools" + chevron. Whole surface
    /// draggable; whole surface tap-to-expand. The drag handle beside it is added by `toolsCapsuleWithGrip`.
    /// X20 Option C: when Stream filters/Clicks constrain the view, show `TOOLS › Filtered` and grow-to-fit.
    private var toolsCapsule: some View {
        let constrained = streamViewConstrained()
        return HStack(spacing: 8) {
            Text("Tools")
                .font(.system(size: 12, weight: .semibold))
                .tracking(0.7)
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.92))
            if constrained {
                Text("›")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                Text("Filtered")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: true, vertical: false)
            }
            Image(systemName: "chevron.up")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
        }
        .padding(.horizontal, 16)
        .frame(height: toolsCapsuleHeight)
        .frame(minWidth: toolsCapsuleMinWidth)
        .frame(width: constrained ? nil : toolsCapsuleWidth)
        .fixedSize(horizontal: constrained, vertical: false)
        .floatingToolsGlassChrome(Capsule(), surface: .toolsCapsule)
        .contentShape(Capsule())
        .highPriorityGesture(toolsCapsuleGesture)
        .accessibilityIdentifier("toolbar.toolsCapsule")
        .accessibilityLabel(constrained ? "Tools, Filtered" : "Tools")
        .accessibilityHint("Expands the floating toolbar")
        .accessibilityAddTraits(.isButton)
    }

    /// Whole-capsule drag to reposition; a tap (sub-threshold travel) expands.
    private var toolsCapsuleGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
            .onChanged { value in
                if dragCentre == nil {
                    dragStartBase = PillFloat.resolve(anchorUnit: restFor(surface, orientation).anchorUnit,
                                                      in: safeFrame, size: barSize, margin: dropMargin)
                }
                dragCentre = CGPoint(x: dragStartBase.x + value.translation.width,
                                     y: dragStartBase.y + value.translation.height)
            }
            .onEnded { value in
                let travel = hypot(value.translation.width, value.translation.height)
                if travel < 8 {
                    dragCentre = nil
                    setCollapsed(false)
                    return
                }
                let dropped = CGPoint(x: dragStartBase.x + value.translation.width,
                                      y: dragStartBase.y + value.translation.height)
                let clamped = PillFloat.clampCentre(dropped, in: safeFrame, size: barSize, margin: dropMargin)
                let unit = PillFloat.normalize(centre: clamped, in: safeFrame)
                onRestChanged(surface, orientation, PillRest(anchorUnit: unit, edge: .top))
                dragCentre = nil
            }
    }

    /// The expanded chrome's L1 capsule. C8 — the drag handle is NO LONGER an HStack sibling here; it became
    /// `chromeDragGripLayer`, its own host-space layer, because its trace follows the whole toolbar silhouette
    /// and can run above or below this row. This container is therefore the L1 capsule alone; the handle's
    /// 14pt band is still reserved in `barSize`, so nothing about placement or clamping moved.
    private var chromeBarCapsule: some View {
        Group {
            // L1 is the only layout participant. L2/L3 (Styles Watercolor/Dots, Faces, etc.) hang as an
            // overlay so opening a branch cannot insert vertical space above Streams / strip content (X35).
            chromeL1Row
                .frame(width: l1CapsuleWidth, height: chromeL1Height)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ChromeCapsuleHeightKey.self, value: geo.size.height)
                    }
                )
                .floatingToolsGlassChrome(chromeL1Shape, surface: .expandedToolbar)
                // X35-fix: the L2/L3 panel is NOT an overlay here any more. Hung as an `.overlay` on this
                // L1 row it painted OUTSIDE the row's `.floatingToolbarSwallowsTouches()` contentShape (an
                // L1-only rectangle on a container that is itself `.offset` out of its box), so the tiles were
                // dead to touch and the dismiss scrim swallowed every tap. It is now a first-class sibling
                // layer in `chromeBarBody` (see `chromeL2HangLayer`), laid out AND hit-tested where it paints.
                .animation(.timingCurve(0.2, 0.9, 0.3, 1.02, duration: 0.18), value: openBranchID)
                .animation(.timingCurve(0.2, 0.9, 0.3, 1.02, duration: 0.18), value: drillPath)
                .accessibilityIdentifier("toolpill.\(surface.rawValue)")
        }
        .fixedSize()
        .floatingToolbarSwallowsTouches()
    }

    /// C8 — THE EXPANDED TOOLBAR'S DRAG HANDLE, traced from `chromeGripSilhouette` and placed in host
    /// coordinates. Its layer starts exactly at the L1 capsule's trailing edge and at the silhouette's own top
    /// (which is the bar's top with no card or a card hung south, and the CARD's top when one hangs north), so
    /// the trace's origin and the toolbar's trailing-top corner are the same point by construction.
    @ViewBuilder
    private var chromeDragGripLayer: some View {
        let silhouette = chromeGripSilhouette
        // Same container shape the grip sat in as an HStack sibling (`.fixedSize()` + the swallow on the
        // container, the hit slop on the grip itself), so its touch behaviour is unchanged — only where the
        // container is placed, and how tall it is, moved.
        HStack(spacing: 0) {
            gripOutline(for: silhouette)
                .highPriorityGesture(dragGesture)
        }
        .fixedSize()
        .floatingToolbarSwallowsTouches()
        .offset(x: barTopLeading.x + l1CapsuleWidth,
                y: barTopLeading.y + silhouette.topY)
    }

    /// The EXPANDED toolbar's trailing silhouette, as the handle traces it: the L1 bar row (its real height, so a
    /// wrapped two-row bar is traced as the taller shape it is), rounded at the pill radius on the corners L1
    /// still rounds — plus the open L2/L3 card when there is one. Every number here is the same one the toolbar
    /// itself draws with, so the handle can never disagree with the shape it is hugging: the bar's height is
    /// `chromeL1Height` (what `chromeBarCapsule` frames and what `l2HangY` measures from), the pill radius is
    /// `barHeight / 2` (what `chromeL1Shape` and `chromeL2HangLayer` round with), the card's height is
    /// `l2HangHeight` (the measured `ChromeL2PanelHeightKey` value, the estimate until it has laid out), its
    /// width is `l2PanelWidth`, and the hang side is the frozen `l2ExpandsNorth`.
    private var chromeGripSilhouette: PillGripSilhouette {
        let radius = barHeight / 2
        var card: PillGripSilhouette.Card?
        if chromeL2 != nil, openBranchID != nil, !isCollapsed {
            card = PillGripSilhouette.Card(
                height: l2HangHeight,
                cornerRadius: radius,
                trailingOverhang: l2PanelWidth - l1CapsuleWidth,
                hangsNorth: l2ExpandsNorth
            )
        }
        return PillGripSilhouette(barHeight: chromeL1Height, barCornerRadius: radius, card: card)
    }

    /// The open L2/L3 panel's WIDTH. Pinned to the L1 capsule today (`l2-no-widen`, and `chromeL2HangLayer`
    /// frames the panel with exactly this). Read as a value rather than assumed, so a panel that ever differed
    /// is simply traced as it is — with a jog at the seam — instead of the handle drawing a shape that is not there.
    private var l2PanelWidth: CGFloat { l1CapsuleWidth }

    /// Which way the open L2/L3 panel hangs off L1 (X26 froze the choice for the life of one open).
    private var l2ExpandsNorth: Bool { l2ExpandSession?.direction == .north }

    /// The open L2/L3 panel's HEIGHT — the measured value once it has laid out, the pure estimate until then.
    /// Shared by the panel itself and by the armed-cue layer that floats beside it, so the two can never
    /// disagree about where the panel's edges are. Zero when no branch is open.
    private var l2HangHeight: CGFloat {
        guard let l2 = chromeL2 else { return 0 }
        if measuredL2PanelHeight > 0 { return measuredL2PanelHeight }
        return PillFloat.estimateL2PanelHeight(
            nodeCount: l2.nodes.count,
            chrome: openBranchL2Chrome,
            canGoBack: l2.canGoBack,
            hasClear: openBranchClearAction != nil,
            capsuleWidth: l1CapsuleWidth
        )
    }

    /// Host-space Y of the open L2/L3 panel's TOP edge: south butts the panel top under L1's bottom, north
    /// butts the panel bottom above L1's top so L1 never moves.
    private var l2HangY: CGFloat {
        l2ExpandsNorth ? barTopLeading.y - l2HangHeight : barTopLeading.y + chromeL1Height
    }

    /// Vertical band the armed-cue capsule is aligned inside, so it can be pinned to the panel's OUTER edge
    /// without knowing how tall the wrapped copy turned out. Generous — a longer cue simply overhangs the
    /// band rather than being cut off (nothing clips here).
    private let armedCueBand: CGFloat = 140
    /// Breathing room between the L2 panel's outer edge and the armed-cue capsule.
    private let armedCueGap: CGFloat = 8

    /// AK9 — THE ARMED CONSEQUENCE CUE. While a `requiresConfirm` L2 action is armed, its `confirmCue` floats
    /// here: the plain-English sentence naming what the confirming tap actually does (Retract crypto-shreds
    /// the wrapped key; Apply brush paints a person out; Shred all destroys every undecided shot). Before this
    /// existed, the entire confirmation for a crypto-shred was a 3-second "Tap again" on the tile.
    ///
    /// A SIBLING LAYER, never an overlay inside the L2 panel. The shared glass chrome ends in
    /// `.clipShape(shape)` (see `FloatingToolsGlassModifier`), so a capsule hung inside the panel would be
    /// SILENTLY CUT OFF for any tile in the panel's first row — and Retract and Apply brush both land in row
    /// one. A consequence warning that quietly truncates is worse than none, so it hangs outside the clip.
    ///
    /// It sits on the panel's OUTER edge — the side away from L1 — so it never covers the armed tile or the
    /// countdown ring the user is watching. Declared after the panel in `chromeBarBody`'s ZStack, so it paints
    /// above it. Inert to touch: the confirming tap belongs to the tile, and a capsule that swallowed it would
    /// strand the user mid-gate.
    @ViewBuilder
    private var chromeArmedCueLayer: some View {
        if let armedActionID, openBranchID != nil, !isCollapsed,
           let armed = chromeL2?.nodes.first(where: { $0.id == armedActionID }),
           let cue = armed.confirmCue {
            let expandNorth = l2ExpandsNorth
            PillArmedCueCapsule(text: cue)
                .frame(width: l1CapsuleWidth,
                       height: armedCueBand,
                       alignment: expandNorth ? .bottom : .top)
                .offset(
                    x: barTopLeading.x,
                    y: expandNorth
                        ? l2HangY - armedCueBand - armedCueGap
                        : l2HangY + l2HangHeight + armedCueGap
                )
                .allowsHitTesting(false)
                .transition(.opacity)
                .accessibilityIdentifier("toolbar.chrome.armedCue")
        }
    }

    /// L2/L3 branch panel as a FIRST-CLASS SIBLING LAYER in `chromeBarBody`'s ZStack — NOT an `.overlay`
    /// on the L1 container. The L1 container is `.offset` out of its own box and carries an L1-only
    /// `.floatingToolbarSwallowsTouches()` contentShape, so an overlay hung off it paints where SwiftUI
    /// refuses to hit-test it (the X35 dead-panel bug — every tile tap fell through to the dismiss scrim).
    /// Mirrors the `barBody` sibling pattern (host coordinate space, not an offset-container overlay): the
    /// panel's top-leading corner is placed in the ZStack's own space via `.offset` from the L1 bar's
    /// top-leading origin (`barTopLeading`), so it is laid out AND hit-tested exactly where it paints.
    /// X35 preserved: this is a floating hang, never a layout sibling — `barSize` stays L1-only, so opening
    /// L2 cannot grow `restingFrame` / push Streams / strip down. North hang uses an explicit upward offset
    /// so the L1 icon X/Y stay frozen; south butts the panel top under L1.
    @ViewBuilder
    private var chromeL2HangLayer: some View {
        if let l2 = chromeL2, openBranchID != nil, !isCollapsed {
            let expandNorth = l2ExpandsNorth
            // Host-space top-leading corner of the hang: L1's leading edge; south butts the panel top
            // under L1's bottom, north butts the panel bottom above L1's top so L1 never moves.
            let hangY = l2HangY
            // X43 — square the edge that BUTTS L1 so the L1 row + this panel read as ONE rounded container
            // (a single clean four-corner outline), not two pills pinched together. South hang butts the
            // panel's TOP against L1 → square its top; north hang butts the panel's BOTTOM → square its bottom.
            let r = barHeight / 2
            let l2Shape = UnevenRoundedRectangle(
                topLeadingRadius: expandNorth ? r : 0,
                bottomLeadingRadius: expandNorth ? 0 : r,
                bottomTrailingRadius: expandNorth ? 0 : r,
                topTrailingRadius: expandNorth ? r : 0,
                style: .continuous)
            PillL2Row(
                nodes: l2.nodes,
                canGoBack: l2.canGoBack,
                chrome: openBranchL2Chrome,
                maxWidth: l1CapsuleWidth,
                armedActionID: armedActionID,
                armProgress: armProgress,
                isRecording: isRecording,
                formatTitle: openFormatSheetTitle,
                formatHint: openFormatSheetHint,
                formatLocked: openFormatSheetLocked,
                onBack: {
                    // AF27 option (b) — drilling back OUT of a branch leaves it: tear down its side-effects (an
                    // armed Focus / Remove plate brush) before popping, so nothing stays armed one level up.
                    fireBranchTeardown(id: drillPath.last)
                    drillPath = PillComposition.drillBack(drillPath)
                    disarm()
                },
                onTap: { handleChromeL2Tap($0) },
                // AF23 — reset in place: the menu stays open so the tiles visibly return to their default
                // (off) state; the scrim tap remains the way out. Haptic mirrors the other L2 taps.
                onClear: openBranchClearAction.map { action in { Haptics.tap(); action() } }
            )
            .frame(width: l1CapsuleWidth)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: ChromeL2PanelHeightKey.self, value: geo.size.height)
                }
            )
            .floatingToolsGlassChrome(l2Shape, surface: .expandedToolbar)
            .floatingToolbarSwallowsTouches()
            .offset(x: barTopLeading.x, y: hangY)
            .accessibilityIdentifier("toolbar.chrome.l2")
        }
    }

    private var chromeL1Row: some View {
        PillFlowLayout(spacing: barSpacing, lineSpacing: l1LineSpacing) {
            ForEach(chromeL1) { node in
                PillL1Chip(
                    node: node,
                    size: toggleChip,
                    branchOpen: openBranchID == node.id,
                    isRecording: isRecording,
                    onTap: { handleChromeL1Tap(node) }
                )
            }
            if !chromeL1Layout.anchors.isEmpty {
                HStack(spacing: barSpacing) {
                    if chromeL1Layout.showsDivider {
                        Rectangle()
                            .fill(.white.opacity(0.18))
                            .frame(width: 1, height: barHeight * 0.46)
                    }
                    ForEach(chromeL1Layout.anchors, id: \.self) { anchor in
                        chromeL1Anchor(anchor)
                    }
                }
                .frame(height: toggleChip)
                .fixedSize()
            }
        }
        .frame(width: max(0, l1CapsuleWidth - hPad - cornerTuck), alignment: .topLeading)
        .padding(.leading, hPad)
        .padding(.trailing, cornerTuck)
        .padding(.vertical, (barHeight - toggleChip) / 2)
        .frame(width: l1CapsuleWidth, height: chromeL1Height, alignment: .topLeading)
    }

    /// The atomic trailing cluster is one flow item, so reflow can never separate My Clicks from collapse.
    @ViewBuilder
    private func chromeL1Anchor(_ anchor: PillChromeL1Layout.Anchor) -> some View {
        switch anchor {
        case .navigation:
            HStack(spacing: barSpacing) {
                if showsOutHandle, let h = outHandle {
                    OutHandleView(handle: h, size: outHandleSize)
                }
                if showsDepthBreadcrumb, let d = depth {
                    DepthBreadcrumbView(depth: d, dotSize: depthDotSize, dotGap: depthDotGap)
                }
            }
            .fixedSize()
        case .myClicksHub:
            if let controls = systemControls {
                MyClickBarButton(controls: controls, width: myClickChipWidth, height: myClickChipHeight) {
                    collapseChromeBranch()
                    Haptics.tap()
                    PillChromeL1Routing.openMyClicks(using: controls)
                }
            }
        case .collapse:
            collapseHandleChip
        }
    }

    /// Trailing L1 collapse control — frosted-glass chevron-down disc (same chrome as Tools Capsule).
    /// Tap collapses; drag repositions the bar.
    private var collapseHandleChip: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: collapseHandleSize * 0.42, weight: .semibold))
            .foregroundStyle(.white.opacity(0.92))
            .frame(width: collapseHandleSize, height: collapseHandleSize)
            .floatingToolsGlassChrome(Circle(), surface: .collapseChevron)
            .contentShape(Circle())
            .highPriorityGesture(collapseHandleGesture)
            .accessibilityIdentifier("toolbar.handle.collapse")
            .accessibilityLabel("Collapse toolbar")
            .accessibilityHint("Drag to move the toolbar")
            .accessibilityAddTraits(.isButton)
    }

    /// Collapse-handle drag to reposition; a tap (sub-threshold travel) collapses.
    private var collapseHandleGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
            .onChanged { value in
                if dragCentre == nil {
                    dragStartBase = PillFloat.resolve(anchorUnit: restFor(surface, orientation).anchorUnit,
                                                      in: safeFrame, size: barSize, margin: dropMargin)
                }
                dragCentre = CGPoint(x: dragStartBase.x + value.translation.width,
                                     y: dragStartBase.y + value.translation.height)
            }
            .onEnded { value in
                let travel = hypot(value.translation.width, value.translation.height)
                if travel < 8 {
                    dragCentre = nil
                    setCollapsed(true)
                    return
                }
                let dropped = CGPoint(x: dragStartBase.x + value.translation.width,
                                      y: dragStartBase.y + value.translation.height)
                let clamped = PillFloat.clampCentre(dropped, in: safeFrame, size: barSize, margin: dropMargin)
                let unit = PillFloat.normalize(centre: clamped, in: safeFrame)
                onRestChanged(surface, orientation, PillRest(anchorUnit: unit, edge: .top))
                dragCentre = nil
            }
    }

    private func clearL2ExpandSession() {
        l2ExpandSession = nil
        measuredL2PanelHeight = 0
    }

    /// AF27 option (b) — fire `onBranchClose` for a branch id, resolved ANYWHERE in the tree. Used to tear down
    /// a DRILLED branch (e.g. Light Table Focus / Remove nested under Edit) when the user leaves it. The Light
    /// Table teardowns are idempotent, and this is a safe no-op for drilled branches that carry no
    /// `onBranchClose` (Stream Direction / Clicks, the Styles families).
    private func fireBranchTeardown(id: String?) {
        guard let id else { return }
        chrome.flatMap { PillComposition.find(id: id, in: $0.nodes) }?.onBranchClose?()
    }

    /// AF27 option (b) — before an open L1 branch closes, tear down every branch still on the drill stack,
    /// DEEPEST first, so an armed Focus / Remove plate brush never survives an ancestor (Edit) closing.
    private func fireDrilledBranchTeardowns() {
        for id in drillPath.reversed() { fireBranchTeardown(id: id) }
    }

    private func handleChromeL1Tap(_ node: PillNode) {
        switch node.kind {
        case .branch:
            // A DISABLED branch does not open — it explains itself instead (the stills-only edit gate, which
            // disables the Light Table's Remove branch and its Face blur toggle; see
            // `StillOnlyEditAvailability`). Refusing here rather than hiding the chip is deliberate: the user
            // should learn the limit, not wonder where the tool went.
            guard node.isEnabled() else { return refuseDisabledChromeNode(node) }
            let next = PillComposition.exclusiveToggle(openID: openBranchID, tappedID: node.id)
            if let prev = openBranchID, prev != next {
                // AF27 option (b) — leaving `prev` (closing it or switching to another L1 branch): tear down any
                // drilled descendants that carry teardown side-effects (deepest first) BEFORE `drillPath` is
                // cleared below, then fire `prev`'s own close. No-op when opening a fresh branch (drillPath empty).
                fireDrilledBranchTeardowns()
                chrome.flatMap { PillComposition.find(id: prev, in: $0.nodes) }?.onBranchClose?()
            }
            if next == nil {
                chrome.flatMap { PillComposition.find(id: node.id, in: $0.nodes) }?.onBranchClose?()
                clearL2ExpandSession()
            } else if openBranchID != next {
                // New open (or switch): clear prior freeze so direction recomputes from current L1 seat.
                clearL2ExpandSession()
                node.onBranchOpen?()
            }
            openBranchID = next
            if next != nil {
                syncL2ExpandSession(openBranchID: next)
            }
            drillPath = []
            disarm()
            Haptics.tap()
        case .toggle:
            // Same refusal as the L2 toggle arm: a disabled toggle explains itself instead of flipping. Checked
            // BEFORE `collapseChromeBranch()` so a refused tap does not also shut an open menu.
            guard node.isEnabled() else { return refuseDisabledChromeNode(node) }
            // Any L1 toggle collapses an open L2/N first (not only branch re-tap).
            collapseChromeBranch()
            Haptics.tap()
            node.activate()
            showBarTransientText(node.statusLine())
        case .action:
            // Same refusal as the toggle arm above, checked BEFORE `collapseChromeBranch()` so a refused tap
            // does not also shut an open menu. Only hint-carrying disabled actions can reach here at all —
            // a hint-less one's button is SwiftUI-`disabled` (`PillComposition.disabledActionStaysInert`).
            guard node.isEnabled() else { return refuseDisabledChromeNode(node) }
            collapseChromeBranch()
            handleChromeAction(node, collapseOnFire: false)
        case .navigate:
            collapseChromeBranch()
            Haptics.tap()
            node.activate()
        }
    }

    /// Collapse open L2/N + fire onBranchClose. Used by scrim tap and non-branch L1 taps.
    private func collapseChromeBranch() {
        guard let prev = openBranchID else {
            drillPath = []
            disarm()
            clearL2ExpandSession()
            return
        }
        // AF27 option (b) — tear down any drilled child branches (deepest first) before the L1 branch closes.
        fireDrilledBranchTeardowns()
        chrome.flatMap { PillComposition.find(id: prev, in: $0.nodes) }?.onBranchClose?()
        openBranchID = nil
        drillPath = []
        disarm()
        clearL2ExpandSession()
    }

    private func handleChromeL2Tap(_ node: PillNode) {
        switch node.kind {
        case .branch:
            // Format sheet sections (Aspect / Quality) are labels only — never drill into them.
            if openBranchL2Chrome == .formatClouds || node.id.contains(".format.") {
                return
            }
            // Same refusal as L1 (see `handleChromeL1Tap`): a disabled branch never drills, it explains. This is
            // the arm that catches the Light Table's Remove tool, which sits at L2 under Edit.
            guard node.isEnabled() else { return refuseDisabledChromeNode(node) }
            Haptics.tap()
            drillPath = PillComposition.drill(path: drillPath, into: node.id, kind: .branch)
            disarm()
        case .toggle:
            // A DISABLED toggle must not flip. Before the stills-only edit gate, `isEnabled` was simply not
            // consulted here, so a toggle could arm a mode its own tool had already refused — which is how the
            // Erase brush stayed live under an open Remove menu when the photo underneath it changed to a Live
            // Photo or a video. Refuse and explain, exactly like a disabled branch. The Light Table's Face blur
            // toggle now rides the same arm.
            guard node.isEnabled() else { return refuseDisabledChromeNode(node) }
            Haptics.tap()
            node.activate()
            showBarTransientText(node.statusLine())
            // X32 — Refine focus (DoF): arming the brush retracts L2 so the whole plate can paint,
            // skipping `onBranchClose` (which would tear down the mode + disarm the brush just armed).
            // X64 — the Erase brush is the EXCEPTION: arming it must KEEP its L2 open, because the
            // "Apply brush" action lives inside that same L2 (it appears once a stroke is painted) and
            // has to stay visible + tappable. The dismiss scrim is already suppressed while a plate brush
            // is armed (`showsDismissScrim`), so the plate still paints with L2 open — only the small
            // panel footprint hugging the toolbar is non-paintable. Id defined in PillChromeBuilders'
            // Remove branch (`…l1.remove.eraseBrush`). Focus / Faces / Styles keep the X32 retract.
            let armsEraseBrush = node.id.contains(".remove.eraseBrush")
            if !armsEraseBrush,
               FloatingToolbarBrushChromePolicy.shouldRetractBranchKeepingMode(
                plateBrushArmedAfterToggle: plateBrushArmed()) {
                openBranchID = nil
                drillPath = []
                disarm()
                clearL2ExpandSession()
            }
        case .action:
            // Capture-mode / self-timer / Direction radio: select + collapse (or pop one drill level).
            // Format cloud chips: apply immediately and keep the Format sheet open.
            let isCaptureModeChild = node.id.contains(".captureMode.")
            let isSelfTimerChild = node.id.contains(".selfTimer.")
            let isDirectionChild = node.id.contains(".direction.")
            let isFormatChip = node.id.contains(".format.")
            handleChromeAction(
                node,
                collapseOnFire: (isCaptureModeChild || isSelfTimerChild || isDirectionChild) && !isFormatChip)
        case .navigate:
            Haptics.tap()
            node.activate()
        }
    }

    private func handleChromeAction(_ node: PillNode, collapseOnFire: Bool) {
        if !node.requiresConfirm {
            // A disabled action refuses and EXPLAINS, exactly as a disabled branch or toggle does. Only
            // hint-carrying disabled actions get this far — a hint-less one's button is SwiftUI-`disabled`
            // at the tile (`PillComposition.disabledActionStaysInert`), so the silent kind stays silent.
            guard node.isEnabled() else { return refuseDisabledChromeNode(node) }
            disarm()
            Haptics.tap()
            node.activate()
            if collapseOnFire { collapseOrPopAfterRadioFire() }
            return
        }
        let isThisArmed = (armedActionID == node.id)
        switch ActionGate.tap(isArmed: isThisArmed, isEnabled: node.isEnabled()) {
        case .ignore:
            // `.ignore` means DISABLED (the gate's only silent verdict) — same refusal float as above, so a
            // confirm-gated action's disabled reason (Apply brush on motion media) is reachable too.
            refuseDisabledChromeNode(node)
            return
        case .arm:
            armID(node.id)
        case .fire:
            disarm()
            Haptics.shutter()
            node.activate()
            if collapseOnFire { collapseOrPopAfterRadioFire() }
        }
    }

    /// AF19 + AF24 — resolve a collapse-on-fire radio pick WITHOUT dumping the user all the way out to L1.
    /// When the picked option was DRILLED (an L3 leaf under an L2 branch — e.g. Filters → Direction → In),
    /// `drillPath` is non-empty: pop EXACTLY one level (L3 → L2) so the branch stays open and the menu holds
    /// its place (AF24). When UN-DRILLED (the Viewfinder Capture-mode radio, whose options are the open
    /// branch's own direct L2 children), `drillPath` is empty: close the branch as before (the openBranchID
    /// change re-syncs the L2 expand session). Either way the scrim outside-tap (`collapseChromeBranch`) stays
    /// the ONLY full dismissal — so a Direction pick no longer randomly collapses the whole Filters menu (AF19).
    private func collapseOrPopAfterRadioFire() {
        if drillPath.isEmpty {
            openBranchID = nil
        } else {
            drillPath = PillComposition.drillBack(drillPath)
        }
    }

    /// A tap on a DISABLED chrome node — branch, toggle, or a hint-carrying ACTION. Nothing opens, nothing
    /// flips, nothing fires — instead the node's `disabledHint` floats in the SAME transient capsule a
    /// toggle's flip-time explanation uses (K38), so a refused tool teaches its limit rather than reading as a
    /// broken control. No haptic: nothing happened, and a confirming buzz on a refusal would say otherwise.
    /// A node with no hint refuses silently — in practice only a hint-less disabled action, whose button is
    /// SwiftUI-`disabled` at the tile anyway (`PillComposition.disabledActionStaysInert`); hint-carrying
    /// actions reach here through both `handleChromeAction` arms since the A-T91 repair, which is what finally
    /// made an action's disabled-reason copy reachable rather than written-and-dead.
    private func refuseDisabledChromeNode(_ node: PillNode) {
        guard let hint = node.disabledHint else { return }
        showBarTransientText(hint)
    }

    private func showBarTransientText(_ text: String) {
        guard !text.isEmpty, text != "On", text != "Off" else { return }
        let next = (barTransient?.id ?? 0) + 1
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            barTransient = BarTransientHint(id: next, text: text)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard barTransient?.id == next else { return }
            withAnimation(.easeIn(duration: 0.3)) { barTransient = nil }
        }
    }

    // MARK: the STREAM bar + card (legacy — only when chrome unset and streamChrome set)

    /// The Stream pill body — mirrors `barBody`: the compact bar at the resting centre (drag + persist reused),
    /// stepping aside when the card is open, and the `StreamPillCard` rising from the bottom on a tool-button tap.
    private var streamBarBody: some View {
        ZStack {
            streamToolbarBar
                .position(restingCentre)
                .opacity(cardOpen ? 0 : 1)
                .allowsHitTesting(!cardOpen)

            if cardOpen, let chrome = streamChrome {
                StreamPillCard(
                    chrome: chrome,
                    bottomInset: cardBottomInset,
                    armedActionID: armedActionID,
                    armProgress: armProgress,
                    reduceMotion: reduceMotion,
                    onCycleDirection: { chrome.cycleDirection() },
                    onSetSelectMode: { chrome.setSelectMode($0) },
                    onToggleClick: { chrome.toggleClick($0) },
                    onSetHeartFilter: { chrome.setHeartFilter($0) },
                    onSetShowHiddenPhotos: { chrome.setShowHiddenPhotos($0) },
                    onSetUnseenFilter: { chrome.setUnseenFilter($0) },
                    onDownloadTap: { handleStreamAction(id: Self.streamDownloadID, enabled: chrome.canDownload, fire: chrome.onDownload) },
                    onBatchDownloadTap: { handleStreamAction(id: Self.streamBatchDownloadID, enabled: chrome.canBatchDownload, fire: chrome.onBatchDownload) },
                    onRetractTap: { handleStreamAction(id: Self.streamRetractID, enabled: chrome.canRetract, fire: chrome.onRetract) },
                    onDismiss: { closeCard() }
                )
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: cardOpen)
    }

    static let streamDownloadID = "stream.download"
    static let streamBatchDownloadID = "stream.batchDownload"
    static let streamRetractID = "stream.retract"

    /// The Stream bar capsule — the Inbound|Outbound segment + the tool button, the grip outside. Mirrors
    /// `toolbarBar`'s capsule + grip composition (same paddings, background, drag attach), so the stream pill
    /// looks and drags exactly like the camera / Light Table pill.
    private var streamToolbarBar: some View {
        HStack(spacing: 0) {
            HStack(spacing: barSpacing) {
                if let chrome = streamChrome {
                    // DIRECTION (item 5) — the tri-state button, icon only on the bar. One tap cycles
                    // Both -> In -> Out -> Both.
                    StreamDirectionButton(glyph: chrome.directionGlyph, height: toggleChip) {
                        Haptics.tap()
                        chrome.cycleDirection()
                    }
                    // SELECT (item 5) — the toolbar toggle, icon only on the bar.
                    StreamSelectToggle(on: chrome.selectOn, height: toggleChip) { wantsOn in
                        Haptics.tap()
                        chrome.setSelectMode(wantsOn)
                    }
                    // HEART FILTER shortcut (item 5) — icon only on the bar; the worded toggle stays in the card.
                    StreamHeartFilterChip(on: chrome.heartFilterOn, height: toggleChip) { wantsOn in
                        Haptics.tap()
                        chrome.setHeartFilter(wantsOn)
                    }
                    StreamShowHiddenChip(on: chrome.showHiddenPhotos, height: toggleChip) { wantsOn in
                        Haptics.tap()
                        chrome.setShowHiddenPhotos(wantsOn)
                    }
                    StreamUnseenFilterChip(on: chrome.unseenFilterOn, count: chrome.unseenCount, height: toggleChip) { wantsOn in
                        Haptics.tap()
                        chrome.setUnseenFilter(wantsOn)
                    }
                }
                // ANCHOR SYSTEM CONTROLS (K36c) — the myClick + Settings buttons, pinned to the right anchor
                // immediately before the chevron tool button, EXACTLY as on the camera / Light Table pill. K36b
                // wired `systemControls` all the way from RingNavShell's Stream panel through StreamView into this
                // pill, but the Stream's own capsule body never RENDERED them — so they showed nowhere on the
                // Stream. This is the render that was missing. Same order + treatment as the non-stream anchor:
                // `[ …stream chips… ][ myClick ][ Settings ][ chevron ]`.
                if let sys = systemControls {
                    MyClickBarButton(controls: sys, width: myClickChipWidth, height: myClickChipHeight)
                    SettingsBarButton(onTap: sys.onSettings, size: systemControlSize)
                }
                toolButton
            }
            .padding(.leading, hPad)
            .padding(.trailing, cornerTuck)
            .frame(height: barHeight)
            .background(
                Capsule()
                    .fill(.black.opacity(0.62))
                    .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
            )

            gripOutline(for: legacyBarGripSilhouette)
                .highPriorityGesture(dragGesture)
        }
        .fixedSize()
        .floatingToolbarSwallowsTouches()
    }

    /// A Stream card ACTION tap (Download / Retract) — the SAME arm-confirm gate the toggle/action card uses,
    /// keyed by a stream id so it shares the pill's single-arm state (`armedActionID` + the countdown ring).
    private func handleStreamAction(id: String, enabled: Bool, fire: @escaping () -> Void) {
        let isThisArmed = (armedActionID == id)
        switch ActionGate.tap(isArmed: isThisArmed, isEnabled: enabled) {
        case .ignore:
            return
        case .arm:
            armID(id)
        case .fire:
            disarm()
            Haptics.shutter()
            fire()
            closeCard()
        }
    }

    private var barBody: some View {
        ZStack(alignment: .topLeading) {
            // TOP-LEADING anchored (not `.position`, which centres): the unified container's TOP edge is
            // pinned so the pill grows DOWNWARD as cascade rows unroll — the bar row stays exactly put
            // whether the cascade is open or closed, and the whole taller container drags together.
            barWithCascade
                .offset(x: barTopLeading.x, y: barTopLeading.y)
                .opacity(cardOpen ? 0 : 1)        // the card owns the screen while open; the bar steps aside
                .allowsHitTesting(!cardOpen)

            // K38 — the same flip-time hint the card shows, floated just above the BAR's own resting spot so
            // a direct toolbar tap explains itself exactly like the card does. A SIBLING of the container in the
            // ZStack (host coordinate space via `.position`), not an overlay on the now-offset container, so its
            // absolute placement is unaffected by the container's top-leading offset. Only shown while the card is
            // closed (the card owns its own copy of this hint via ToolCard's `transient`).
            if !cardOpen, let hint = barTransient {
                Text(hint.text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 230)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.black.opacity(0.92), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
                    // C24 — same rule as the chrome path's copy above: drawn chrome owns its taps even when it
                    // is inert to SwiftUI, or the loupe's window observer edits the photo underneath it.
                    .claimsChromeTouches("toolbar.bar.hint")
                    .position(x: restingCentre.x, y: restingCentre.y - barHeight / 2 - 28)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .id(hint.id)
                    .allowsHitTesting(false)
            }

            if cardOpen {
                ToolCard(
                    surface: surface,
                    tools: tools,
                    bottomInset: cardBottomInset,
                    armedActionID: armedActionID,
                    armProgress: armProgress,
                    reduceMotion: reduceMotion,
                    onToggleTap: { tool in handleCardToggleTap(tool) },
                    onActionTap: { tool in handleActionTap(tool) },
                    onDismiss: { closeCard() }
                )
            }
        }
        // Fill the host's layout frame so the `.topLeading` alignment + the container's `.offset` place the pill
        // in absolute host coordinates (matching the space `restingCentre` / `barTopLeading` are measured in).
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: cardOpen)
    }

    /// The full bar's TOP-LEADING corner in host coordinates. Single-row placement is unchanged; multi-row chrome
    /// now subtracts half the full measured height rather than only half the original 46pt row.
    private var barTopLeading: CGPoint {
        restingFrame.origin
    }

    // MARK: the bar

    /// The pill's SINGLE clip + background shape. A `RoundedRectangle` with a CONTINUOUS corner radius equal to
    /// half the bar-row height, so when the cascade is CLOSED (one row) it reads EXACTLY like the old capsule
    /// (a pill), and when the cascade is OPEN it grows taller with the SAME corner radius on its outermost
    /// corners only — one continuous surface, never a capsule-plus-panel. The whole container clips to this,
    /// so the cascade rows inherit the pill's background and its rounded outer corners with NO seam and NO
    /// protruding top corner between the bar row and the first cascade row.
    private var pillShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: barHeight / 2, style: .continuous)
    }

    /// The redesign chrome L1 capsule shape. CLOSED (or collapsed) it is the full capsule — the pill radius on
    /// all four corners, identical to `pillShape`. When an L2 branch is OPEN, the L2 panel hangs butted against
    /// L1 as a separate sibling layer (X35 float — L2 must not grow `restingFrame`); left as two fully-rounded
    /// pills their joined silhouette pinches into a bulbous six-cornered blob (X43). So the edge that BUTTS the
    /// hung panel is SQUARED: the L1 row and the L2 panel then present ONE rounded container with a single clean
    /// four-corner outline. South hang (panel below) squares L1's BOTTOM corners; north hang (panel above)
    /// squares L1's TOP corners. The L2 panel squares its matching seam edge in `chromeL2HangLayer`.
    private var chromeL1Shape: UnevenRoundedRectangle {
        let r = barHeight / 2
        guard openBranchID != nil, !isCollapsed else {
            return UnevenRoundedRectangle(
                topLeadingRadius: r, bottomLeadingRadius: r,
                bottomTrailingRadius: r, topTrailingRadius: r, style: .continuous)
        }
        let north = l2ExpandSession?.direction == .north
        return UnevenRoundedRectangle(
            topLeadingRadius: north ? 0 : r,
            bottomLeadingRadius: north ? r : 0,
            bottomTrailingRadius: north ? r : 0,
            topTrailingRadius: north ? 0 : r,
            style: .continuous)
    }

    /// THE UNIFIED PILL + CASCADE CONTAINER. The bar row and the cascade rows are ONE `VStack(spacing: 0)`
    /// wrapped in a SINGLE background + a SINGLE clip shape (`pillShape`), so the whole thing is one surface
    /// that simply grows TALLER when the picker opens — the toolbar unrolling a second (and third) ROW OF
    /// ITSELF, never a separate panel stuck onto it. The cascade rows carry NO background, NO corners, and NO
    /// top-corner treatment of their own (that styling was removed from `MultiLevelSelectBar`); they inherit
    /// this container's fill + clip. Only the OUTERMOST corners are rounded (the pill's radius at the very top,
    /// the same radius at the last row's bottom). The height change animates (~180ms) so it looks like the
    /// toolbar unrolling downward. The grip is a top-aligned SIBLING (see `barWithCascade`), outside this
    /// container, hugging the bar row's right cap exactly as before.
    private var unifiedContainer: some View {
        VStack(spacing: 0) {
            barRowInner
                .frame(height: barHeight)
            if let cascade {
                cascade
                    .allowsHitTesting(!cardOpen)
                    .accessibilityIdentifier("toolpill.cascade.\(surface.rawValue)")
            }
        }
        // One shared surface covers L1 and any open L2; the modifier clips first, then adds one outer shadow.
        .floatingToolsGlassChrome(pillShape, surface: .expandedToolbar)
        // The container's HEIGHT change (cascade rows unrolling / rolling up) animates like the toolbar growing
        // rows — the same feel as the old panel, now applied to the one continuous surface.
        .animation(.timingCurve(0.2, 0.9, 0.3, 1.02, duration: 0.18), value: cascade == nil)
    }

    /// The pill's bar row PLUS the grip, laid out with the grip TOP-ALIGNED against the bar row so the grip
    /// keeps hugging the bar row's right cap even when the container grows taller (the grip belongs to the bar
    /// row, not the cascade). The whole thing is `.fixedSize()` so it sizes to its content; the host offset
    /// (`barTopLeading`) pins its top-leading corner. When the cascade is nil the container is exactly the plain
    /// pill (one row) + grip — indistinguishable from the old closed pill.
    private var barWithCascade: some View {
        HStack(alignment: .top, spacing: 0) {
            unifiedContainer
            // THE GRIP — OUTSIDE the container, transparent (no fill behind it), tracing the bar ROW's capsule
            // silhouette (AH12). Top-aligned, and given only the bar row's own silhouette, so it always wraps the
            // bar row's cap and never stretches down the taller cascade body. (The cascade is the RETIRED legacy
            // UX; the chrome path's card gets a full silhouette trace instead — see `chromeDragGripLayer`.)
            gripOutline(for: legacyBarGripSilhouette)
                .highPriorityGesture(dragGesture)
        }
        .fixedSize()
        .floatingToolbarSwallowsTouches()
    }

    /// The bar ROW's inner content — the LEFT zone (toggles, then the temporary undo chip), the divider seam,
    /// the fixed RIGHT zone (the nav cluster + anchor system controls), and the tool button tucked TIGHT into
    /// the right corner (AH13). This carries NO background of its own now — the single `unifiedContainer`
    /// supplies the one shared fill + clip for the bar row and the cascade rows together. The navigation is
    /// RIGHT-anchored so it always nestles against the tool button, rather than being shoved about by however
    /// many toggles + the transient undo chip occupy the left zone.
    private var barRowInner: some View {
        HStack(spacing: barSpacing) {
                // LEFT ZONE — the surface's BAR toggle set, then the temporary undo chip. This run grows leftward
                // as items are added (it ends right against the divider).
                ForEach(toggleTools) { tool in
                    BarToggle(tool: tool, size: toggleChip) { handleBarToggle(tool) }
                }
                // THE TEMPORARY UNDO CHIP (part 4) — a dashed-ring chip shown only while an undo is available;
                // it disappears the instant there's nothing to undo. Tap-only, like the toggles. It is the
                // trailing member of the left zone, butted against the divider.
                if undoAvailable {
                    UndoChip(size: undoChipSize, badge: editUndoDepth) { handleBarUndo() }
                }
                // THE DIVIDER SEAM — shown ONLY when the LEFT zone has content (bar toggles OR the undo chip).
                // When the left zone is empty (the bare viewfinder: the in-handle is the nav, the mic is
                // card-only, no undo) NO divider is drawn, so the bar reads `[ in-handle ] [ tool button ]
                // [ grip ]`. The nav cluster lives on the RIGHT of this seam, so it never forces a divider.
                if hasLeftZone {
                    Rectangle()
                        .fill(.white.opacity(0.18))
                        .frame(width: 1, height: barHeight * 0.46)
                }
                // RIGHT ZONE — NAV CLUSTER: the loupe drill-OUT handle (loupe-only since F16) PLUS the three-dot
                // DEPTH BREADCRUMB (F15 — restored), RIGHT-anchored so they sit next to the tool button. Tap-only
                // (the drag rides the grip + tool button), so dragging the nav never moves the bar — same
                // discipline as the toggle chips. The handle mounts only on the loupe surfaces (the strip's power
                // out handle was removed in F16; the viewfinder drill-IN handle was removed in #12 — the Light
                // Table entry + count live on RingNavShell's right-edge handle). The breadcrumb mounts on ALL
                // three Light Table surfaces (table / loupeAtFit / loupeZoomed) — standalone on the strip, beside
                // the out-handle on the loupe. Model B refactor: no glyphRotation is threaded here — the UI
                // auto-rotates.
                if showsOutHandle, let h = outHandle {
                    OutHandleView(handle: h, size: outHandleSize)
                }
                if showsDepthBreadcrumb, let d = depth {
                    DepthBreadcrumbView(depth: d,
                                        dotSize: depthDotSize,
                                        dotGap: depthDotGap)
                }
                // FIXED ANCHOR SYSTEM CONTROLS (K36c) — the myClick (Clicks-hub) button then the Settings button,
                // PINNED to the right anchor immediately before the chevron-down tool button, so the fixed right
                // cluster is always `[ …nav… ][ myClick ][ Settings ][ chevron ]`. They live in the RIGHT zone (not
                // the far left) so no number of surface toggles / face-blur action buttons in the flexible left zone
                // can ever push or displace them — the reserved anchor width is baked into `barSize` (`sysW`), so the
                // left zone is what flexes. Ordered left-to-right: myClick, Settings, then the tool button. Tap-only,
                // like the toggles (the drag rides the grip + tool button), so dragging them never moves the bar.
                // Absent on any surface that leaves `systemControls` nil.
                if let sys = systemControls {
                    MyClickBarButton(controls: sys, width: myClickChipWidth, height: myClickChipHeight)
                    SettingsBarButton(onTap: sys.onSettings, size: systemControlSize)
                }
                toolButton
            }
            .padding(.leading, hPad)
            .padding(.trailing, cornerTuck)
            .frame(height: barHeight)
    }

    /// The tool button — the DOWNWARD CHEVRON anchor (K36): the glyph now signals "opens the card, which rises
    /// from the BOTTOM of the screen", replacing the old wrench-and-screwdriver Tools glyph. Its ACTION is
    /// unchanged (a TAP opens the same tool card). Tucked into the capsule's right corner. A DRAG starting here
    /// repositions the bar (AH24). The shared `dragGesture` rides the button via `.highPriorityGesture` with its
    /// `minimumDistance` threshold, so a stationary tap falls through to `openCard()` while a finger past the
    /// threshold drives the same free-float reposition as the grip — no duplicated math. `chevron.down` reads
    /// correctly in both orientations because the UI auto-rotates (Model B refactor), so no counter-rotation.
    private var toolButton: some View {
        Button { openCard() } label: {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.14))
                    .overlay(Circle().stroke(.white.opacity(0.30), lineWidth: 1))
                Image(systemName: PillIdentity.chevronGlyph)
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.white)
            }
            .frame(width: toolButtonSize, height: toolButtonSize)
        }
        .buttonStyle(.plain)
        .highPriorityGesture(dragGesture)
        .accessibilityIdentifier("toolpill.\(surface.rawValue)")
        .accessibilityLabel("Open tools")
    }

    /// The legacy (non-chrome) bars' silhouette — one plain capsule bar row. The Stream bar has nothing hung off
    /// it, and the cascade under `barWithCascade` is the retired UX whose grip has always belonged to the bar row
    /// alone, so neither traces anything but the capsule.
    private var legacyBarGripSilhouette: PillGripSilhouette {
        PillGripSilhouette(barHeight: barHeight, barCornerRadius: barHeight / 2)
    }

    /// THE DRAG HANDLE — two transparent outlines of the toolbar's own trailing silhouette, pushed out by
    /// `gripOutlineOffsets` (C8; AH12 drew the same two lines but only ever as arcs about a bar row's right cap).
    /// The dedicated drag handle (the tool button also drags, AH24); a generous hit slop makes it easy to grab.
    ///
    /// NO GESTURE IS ATTACHED HERE — each caller attaches its own, because they differ: the expanded chrome and
    /// the legacy bars reposition with `dragGesture`, while the collapsed pill hands the handle the very same
    /// `toolsCapsuleGesture` its capsule carries, so tapping the handle expands exactly like tapping the capsule.
    ///
    /// The frame starts at the toolbar's trailing edge (callers place it with zero spacing) and is `gripBandWidth`
    /// wide — the identical band `barSize` reserves — plus any width a wider card contributes.
    private func gripOutline(for silhouette: PillGripSilhouette) -> some View {
        PillGripOutline(silhouette: silhouette, offsets: gripOutlineOffsets, endInset: gripEndInset)
            .stroke(.white.opacity(0.62), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            .frame(width: gripBandWidth + silhouette.trailingOverhang, height: silhouette.height)
            .contentShape(Rectangle().inset(by: -12))
            .accessibilityLabel("Drag toolbar")
    }

    // MARK: gestures

    /// The bar DRAG: free-float reposition. Attached (via `.highPriorityGesture`) to BOTH the grip and the tool
    /// button (AH24), so it fires when the touch starts on either — toggle chips keep their taps, and a stationary
    /// tap on the tool button still falls through to `openCard()` (the gesture only engages past `minimumDistance`).
    /// Tracks the finger 1:1 (clamped on-screen), and on drop normalizes + persists the centre for this surface +
    /// orientation. One gesture instance, one set of math — both attach points share it.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(coordinateSpaceName))
            .onChanged { value in
                if dragCentre == nil {
                    dragStartBase = PillFloat.resolve(anchorUnit: restFor(surface, orientation).anchorUnit,
                                                      in: safeFrame, size: barSize, margin: dropMargin)
                }
                dragCentre = CGPoint(x: dragStartBase.x + value.translation.width,
                                     y: dragStartBase.y + value.translation.height)
            }
            .onEnded { value in
                let dropped = CGPoint(x: dragStartBase.x + value.translation.width,
                                      y: dragStartBase.y + value.translation.height)
                let clamped = PillFloat.clampCentre(dropped, in: safeFrame, size: barSize, margin: dropMargin)
                let unit = PillFloat.normalize(centre: clamped, in: safeFrame)
                onRestChanged(surface, orientation, PillRest(anchorUnit: unit, edge: .top))
                dragCentre = nil
            }
    }

    // MARK: card lifecycle

    private func openCard() {
        cardOpen = true
    }

    /// Close the card and DISARM any armed action.
    private func closeCard() {
        disarm()
        cardOpen = false
    }

    // MARK: tool dispatch

    /// A BAR toggle chip was tapped: flip it in place with a light haptic. Does NOT open the card (the chip IS
    /// the shortcut). Disarms nothing — no card is open.
    private func handleBarToggle(_ tool: PillTool) {
        guard PillTapDispatch.activatesOnTap(kind: tool.kind) else { return }
        Haptics.tap()
        tool.activate()
        showBarTransient(for: tool)   // K38 — mirror the card's flip-time explanation to the direct bar tap
    }

    /// K38 — float the toggle's `stateMeaning` (the SAME copy the card's flip-time hint reads) above the bar for
    /// ~2s, then fade. Mirrors `ToolCard.showTransient(for:)` exactly, one-for-one, so the two presentations never
    /// drift apart. The `id` counter makes a fresh toggle supersede an older one's auto-dismiss.
    private func showBarTransient(for tool: PillTool) {
        guard let hint = tool.stateMeaning, !hint.isEmpty else {
            withAnimation(.easeOut(duration: 0.18)) { barTransient = nil }
            return
        }
        let next = (barTransient?.id ?? 0) + 1
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            barTransient = BarTransientHint(id: next, text: hint)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard barTransient?.id == next else { return }
            withAnimation(.easeIn(duration: 0.3)) { barTransient = nil }
        }
    }

    /// The temporary BAR undo chip was tapped (part 4): take back the pending shred with a light haptic (shreds
    /// only — develop is one-way and never undoable). The same `onUndo` backs the card's gated Undo action —
    /// only the surface differs.
    private func handleBarUndo() {
        Haptics.tap()
        onUndo()
    }

    /// A CARD toggle tile was tapped: flip it LIVE and DISARM any armed action (the card stays open).
    private func handleCardToggleTap(_ tool: PillTool) {
        guard PillTapDispatch.activatesOnTap(kind: tool.kind) else { return }
        disarm()
        tool.activate()
    }

    /// A card ACTION tile was tapped. A non-confirm action (e.g. Import) fires on a single tap; destructive
    /// actions use the two-tap arm-confirm gate. Only one action is armed at a time.
    private func handleActionTap(_ tool: PillTool) {
        if !tool.requiresConfirm {
            guard tool.isEnabled() else { return }
            disarm()
            Haptics.keepLanded()
            tool.activate()
            closeCard()
            return
        }
        let isThisArmed = (armedActionID == tool.id)
        switch ActionGate.tap(isArmed: isThisArmed, isEnabled: tool.isEnabled()) {
        case .ignore:
            return
        case .arm:
            arm(tool)
        case .fire:
            disarm()
            Haptics.shutter()
            tool.activate()
            closeCard()
        }
    }

    /// ARM an action by tool. Thin wrapper over `armID` so the toggle/action card and the stream card share one
    /// countdown + single-arm state.
    private func arm(_ tool: PillTool) { armID(tool.id) }

    /// ARM an action by id: the single armed tile, a light haptic, the ring races a ~3s countdown. Under
    /// reduce-motion the ring is pinned FULL (static). The window elapsing auto-DISARMS — it fires nothing.
    private func armID(_ id: String) {
        disarm()
        armedActionID = id
        Haptics.tap()
        if reduceMotion {
            armProgress = 1
            armTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(ActionGate.armWindowSeconds))
                guard !Task.isCancelled else { return }
                disarm()
            }
            return
        }
        armProgress = 0
        armTask = Task { @MainActor in
            let steps = 60
            let total = ActionGate.armWindowSeconds
            let stepNanos = UInt64(total / Double(steps) * 1_000_000_000)
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: stepNanos)
                if Task.isCancelled { return }
                withAnimation(.linear(duration: total / Double(steps))) {
                    armProgress = CGFloat(i) / CGFloat(steps)
                }
            }
            if !Task.isCancelled { disarm() }
        }
    }

    /// Tear down the armed state + its timer (confirm / window elapsed / arming another / a toggle / closing).
    private func disarm() {
        armTask?.cancel()
        armTask = nil
        armedActionID = nil
        armProgress = 0
    }
}

/// THE DRILL-OUT HANDLE (part 3) — the single consistent back button on the loupe surfaces. A disc with a
/// BACK-CHEVRON glyph, tap-only. A SINGLE press steps back one rung within the loupe (the host's per-surface
/// route); a LONG press goes straight to the camera from any depth. Model B refactor: the UI auto-rotates, so
/// the glyph stays upright with no manual counter-rotation.
///
/// The handle is only ever mounted at the `photo` (loupe-at-fit) and `zoom` (loupe-zoomed) rungs, where a single
/// press steps back exactly ONE rung WITHIN the loupe (zoom -> fit -> strip) — always a back-chevron. The strip's
/// old power (drill-out) button was removed outright in F16: leaving the Light Table is the left/right surface
/// tabs' job now, so the handle is never at the `table` rung. The where-you-are gauge is now the THREE-DOT
/// DEPTH BREADCRUMB (`DepthBreadcrumbView`, F15 — restored), rendered as a sibling in the bar's nav cluster
/// rather than inside this view, so it can also mount STANDALONE on the strip (whose out handle F16 removed).
private struct OutHandleView: View {
    let handle: FloatingToolPill.OutHandle
    let size: CGFloat

    /// Set true when a LONG-press fires, so the button's tap action (which fires on the SAME touch's release)
    /// is suppressed — a held-then-released touch is ONE gesture (go to camera), never both. Reset on the next
    /// press-down via the long-press's pressing-changed callback.
    @State private var longPressFired = false

    /// The handle is loupe-only now (F16 removed the strip's power out handle), so every press steps back one
    /// rung WITHIN the loupe — always a back-chevron.
    private var glyphName: String { "chevron.backward" }

    /// The a11y label matches the back-chevron: the press steps back a rung within the loupe.
    private var a11yLabel: String { "Back one level" }

    var body: some View {
        // The out-handle disc. A single TAP routes one rung back within the loupe (`onSingle`); a LONG press
        // jumps straight to the camera (`onToCamera`). A Button carries the tap (proper button hit feel); a
        // SIMULTANEOUS long-press carries the held gesture. Neither is a drag, so the bar drag is never
        // started here.
        Button {
            // Suppress the tap that trails a long-press release — the long-press already acted (and already
            // fired its own nav cue), so bail before the haptic too.
            if longPressFired { longPressFired = false; return }
            // NAV cue at the press, before the host's pure-routing `onSingle` — stepping back a rung.
            Haptics.navTap()
            handle.onSingle()
        } label: {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.14))
                    .overlay(Circle().stroke(.white.opacity(0.30), lineWidth: 1))
                // The back-chevron (step back a rung within the loupe); the strip's old power glyph was
                // removed in F16. Monochrome white; upright via UI auto-rotation (Model B).
                Image(systemName: glyphName)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4)
                .onEnded { _ in
                    longPressFired = true
                    // NAV cue at the long-press fire, before the host's pure-routing `onToCamera` — the
                    // straight-to-camera accelerator gets the same sharp cue as a single press.
                    Haptics.navTap()
                    handle.onToCamera()
                }
        )
        .accessibilityIdentifier("toolbar.out.\(handle.depth.rawValue)")
        .accessibilityLabel(a11yLabel)
        .accessibilityHint("Long-press to go straight to the camera")
    }
}

/// THE THREE-DOT DEPTH BREADCRUMB (F15 — restored). The bar's where-you-are gauge: three dots, one per
/// `PillNavDepth` rung, with every dot UP TO AND INCLUDING the current depth FILLED (a depth gauge, not a
/// single marker) — so a glance reads "I am N rungs in":
///   - `.table` (L1) -> dot 1 filled  — the strip + streams (the default Light Table band)
///   - `.photo` (L2) -> dots 1 + 2    — the loupe at fit (double-tap to fit fullscreen)
///   - `.zoom`  (L3) -> all three     — the loupe zoomed past fit (pinch beyond fullscreen)
///
/// F15 ROOT CAUSE: the bar's depth gauge had been reading `LoupeZoomLevel` (the loupe's INTERNAL fit/medium/max
/// zoom rung — a single-active three-segment indicator), which is the WRONG gauge: it tracks the loupe's
/// continuous zoom ladder, not the drill-ladder depth. The fix restores the `PillNavDepth` breadcrumb with the
/// L1/L2/L3 semantics above. It mounts on ALL three Light Table surfaces (table / loupeAtFit / loupeZoomed) —
/// standalone on the strip (whose out handle F16 removed), beside the out-handle on the loupe. It is passive
/// chrome (no tap); upright via UI auto-rotation (Model B).
private struct DepthBreadcrumbView: View {
    /// The current drill depth — drives which dots are filled (every dot up to and including this one).
    let depth: PillNavDepth
    /// One dot's diameter, and the gap between the three. Passed in so the indicator matches the bar's width
    /// math exactly.
    let dotSize: CGFloat
    let dotGap: CGFloat

    var body: some View {
        HStack(spacing: dotGap) {
            ForEach(PillNavDepth.allCases, id: \.rawValue) { rung in
                Circle()
                    .fill(.white.opacity(rung.rawValue <= depth.rawValue ? 0.95 : 0.28))
                    .frame(width: dotSize, height: dotSize)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Depth")
        .accessibilityValue("\(depth.rawValue + 1) of \(PillNavDepth.allCases.count)")
    }
}

/// THE TEMPORARY UNDO CHIP (part 4) — shown on the bar only while an undo is available, gone the instant there
/// is nothing to take back. Visually DISTINCT from the permanent toggle chips: a DASHED ring marks it as the
/// transient member of the cluster. One tap takes back the pending shred (shreds only — develop is one-way).
/// Upright via UI auto-rotation (Model B refactor).
private struct UndoChip: View {
    let size: CGFloat
    var badge: Int = 0
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Circle()
                        .fill(.white.opacity(0.12))
                        .overlay(
                            Circle().stroke(.white.opacity(0.7),
                                            style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
                        )
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: size * 0.46, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: size, height: size)
                if badge > 0 {
                    Text("\(min(badge, 99))")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, badge > 9 ? 4 : 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.white))
                        .offset(x: 4, y: -4)
                        .accessibilityIdentifier("pill.undo.badge")
                }
            }
            .accessibilityLabel(badge > 0 ? "Undo, \(badge) edits" : "Undo")
            .accessibilityIdentifier("pill.undo")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.undo")
        .accessibilityLabel(badge > 0 ? "Undo, \(badge) edits" : "Undo")
    }
}

/// A clickable STATUS-TOGGLE chip on the merged bar — both the status indicator and the shortcut. Renders the
/// toggle's small SF Symbol (the rich card glyph stays on the card), inverted when on (white fill + dark glyph),
/// hollow when off. One tap flips it. Upright via UI auto-rotation (Model B refactor).
private struct BarToggle: View {
    let tool: PillTool
    let size: CGFloat
    let onTap: () -> Void

    var body: some View {
        let on = tool.isOn()
        // PANEL-OPEN toggles (accentWhenOn — the Styles rack) mark ON with the blue action accent;
        // every ordinary toggle keeps the monochrome white-fill rule.
        let accent = tool.spec?.accentWhenOn == true
        return Button(action: onTap) {
            ZStack {
                Circle()
                    .fill(on ? (accent ? Color.accentColor : Color.white) : Color.white.opacity(0.12))
                    .overlay(Circle().stroke(.white.opacity(on ? 0 : 0.35), lineWidth: 1))
                // Same rich custom icon as the card (AH4) when the toggle vends one, else its SF Symbol (mic).
                // Sized to nearly fill the chip so the white circle crops tightly around it (AH8).
                if let icon = tool.cardIcon {
                    ToolIconView(kind: icon, on: on, tint: on ? (accent ? .white : .black) : .white,
                                 size: size * 0.82)
                } else {
                    Image(systemName: tool.glyph)
                        .font(.system(size: size * 0.52, weight: .semibold))
                        .foregroundStyle(on ? (accent ? Color.white : Color.black) : Color.white)
                }
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.toggle.\(tool.id)")
        .accessibilityLabel("\(tool.label), \(on ? "on" : "off")")
    }
}

/// Reusable My Clicks Hub chip. In redesigned chrome it is the primary trailing L1 anchor immediately before
/// collapse; legacy bars can mount the same chip without duplicating its display logic. It preserves the
/// COUNT beside the glyph, the K14 OFFLINE indicator (the glyph becomes `wifi.slash` when offline), a tap that
/// opens the Clicks hub online / offers reconnect offline (the host branches in `onMyClick`), and the summed
/// owed-approvals badge riding the corner (white-on-red via the shared `CountBadge` — the one sanctioned
/// non-monochrome exception). Upright in both orientations via UI auto-rotation (Model B refactor).
private struct MyClickBarButton: View {
    let controls: PillSystemControls
    let width: CGFloat
    let height: CGFloat
    var onTap: (() -> Void)? = nil

    var body: some View {
        Button(action: onTap ?? controls.onMyClick) {
            HStack(spacing: 4) {
                Image(systemName: controls.isOffline ? "wifi.slash" : "person.line.dotted.person")
                    .font(.system(size: 14, weight: .medium))
                Text("\(controls.clicksCount)")
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                    // The 0-state reads MUTED (the calm everyone-blurred state), any positive count full white.
                    .foregroundStyle(controls.clicksIsEmpty ? .white.opacity(0.45) : .white)
            }
            .foregroundStyle(.white)
            .frame(width: width, height: height)
            .background(.white.opacity(0.12), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 1))
            // THE SUMMED OWED-APPROVALS BADGE — the grand total across admin Clicks, riding the top-trailing
            // corner. Hollow/greyed when last-known-stale (offline) so it never shows a false fresh zero.
            .overlay(alignment: .topTrailing) {
                CountBadge(count: controls.owedCount, isStale: controls.owedIsStale)
                    .offset(x: 6, y: -6)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.myClick")
        .accessibilityLabel(controls.myClickAccessibilityLabel)
        .accessibilityHint("Opens your Clicks — see who's recognised here, mute a Click, and handle anything waiting on you.")
    }
}

/// Legacy-bar Settings chip. Redesigned chrome exposes Settings under Misc L2; this remains only for reachable
/// non-chrome compatibility paths.
private struct SettingsBarButton: View {
    let onTap: () -> Void
    let size: CGFloat

    var body: some View {
        Button(action: onTap) {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.14))
                    .overlay(Circle().stroke(.white.opacity(0.30), lineWidth: 1))
                Image(systemName: "gearshape")
                    .font(.system(size: size * 0.5, weight: .medium))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.settings")
        .accessibilityLabel("Settings")
    }
}

/// THE DRAG HANDLE'S SHAPE — one stroked outline per entry in `offsets`, each an offset trace of the toolbar's
/// trailing silhouette (`PillGripSilhouette`). The silhouette's own origin — the BAR row's trailing-top corner —
/// is mapped to this shape's `(minX, minY)`, which is why every caller places the handle's frame flush against
/// the toolbar's trailing edge and at the silhouette's own top. All the geometry lives in the pure struct so the
/// per-state outlines can be pinned in tests; this is only the Path transcription.
private struct PillGripOutline: Shape {
    let silhouette: PillGripSilhouette
    let offsets: [CGFloat]
    let endInset: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let origin = CGPoint(x: rect.minX, y: rect.minY - silhouette.topY)
        for offset in offsets {
            var started = false
            for element in silhouette.outline(offset: offset, endInset: endInset) {
                switch element {
                case let .line(from, to):
                    let a = CGPoint(x: origin.x + from.x, y: origin.y + from.y)
                    let b = CGPoint(x: origin.x + to.x, y: origin.y + to.y)
                    if !started { p.move(to: a); started = true }
                    p.addLine(to: b)
                case let .arc(centre, radius, start, end):
                    let c = CGPoint(x: origin.x + centre.x, y: origin.y + centre.y)
                    if !started {
                        p.move(to: CGPoint(x: c.x + radius * cos(start), y: c.y + radius * sin(start)))
                        started = true
                    }
                    p.addArc(center: c, radius: radius,
                             startAngle: .radians(Double(start)), endAngle: .radians(Double(end)),
                             clockwise: false)
                }
            }
        }
        return p
    }
}

/// K38 — the bar's flip-time hint, carried with an incrementing `id` so a fresh toggle's pop-up supersedes an
/// older one's auto-dismiss timer (rapid toggling never clears the latest hint early). Mirrors `TransientHint`
/// in ToolCard.swift one-for-one; kept as a separate file-private type rather than shared because each owns its
/// own presentation surface (bar vs. card) — the COPY itself (`PillTool.stateMeaning`) is the single shared
/// source of truth, not this wrapper struct.
private struct BarTransientHint: Equatable {
    let id: Int
    let text: String
}

/// Preference key for the chrome capsule's measured L1 height (L2/L3 overlay is excluded — X35).
private struct ChromeCapsuleHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 46
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Preference key for the L2/L3 overlay panel height (X26 north hang offset).
private struct ChromeL2PanelHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
