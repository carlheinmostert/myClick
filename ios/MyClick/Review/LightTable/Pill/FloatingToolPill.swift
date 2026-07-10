// MyClick/Review/LightTable/Pill/FloatingToolPill.swift
//
// THE MERGED TOOLBAR (item A) — the old always-on status HUD and the lone draggable tool pill, fused into ONE
// free-floating horizontal bar used identically on the viewfinder and all three Light Table surfaces.
//
// LAYOUT, left to right:
//   [ status toggles ] [ undo chip ] | [ nav cluster ] [ myClick ] [ Settings ] [ tool button ] [ drag grip ]
//   The DIVIDER is the seam: a VARIABLE left zone (toggles, then the temporary undo chip — growing leftward as
//   items are added) and a FIXED right zone (the nav cluster, then the PINNED myClick + Settings anchor controls
//   (K36c), the tool button, then the grip outside the capsule). Anchoring both the navigation AND the
//   myClick/Settings controls on the RIGHT keeps them nestled against the chevron tool button at a stable
//   position — a crowded left zone (many toggles / face action buttons) can never push or displace them.
//   Anchoring the navigation on the RIGHT keeps the drill in/out handle nestled against the tool
//   button at a stable position, instead of being shoved around by however many toggles + the transient undo
//   chip happen to be present.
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
//   - DRAG GRIP (far right): two short bowed bars echoing the round tool button's curve — the dedicated drag
//     handle. Dragging the toggles / nav handle never moves the bar (they're tap-only); the grip AND the tool
//     button both reposition it.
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
//     within the ~3s window (`ActionGate`); a SAFE action (Keep all) fires on one tap. Only one action is armed
//     at a time; arming another, tapping a toggle, or closing the card all disarm.
//   - MONOCHROME: a single accent (white), no colour-coding. "On" / "armed" reads as a fill + ring, not a hue.

import SwiftUI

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

    /// THE ANCHOR SYSTEM CONTROLS (K36 / K36c) — RETIRED as L1 durable nav in model v14.
    /// Hosts still pass this so chrome builders can place myClick + Settings under Misc L2, and so the
    /// legacy (non-chrome) bar path can keep rendering them. Chrome L1 trailing slot is collapse only.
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
    /// Video recording cue for Capture mode shutter glyphs (viewfinder). Ignored elsewhere.
    var isRecording: Bool = false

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
    private let gripReach: CGFloat = 13     // how far the grip arcs extend past the capsule's right cap (AH12)
    private let gripGap: CGFloat = 1        // the grip butts against the capsule, hugging the cap
    private let cornerTuck: CGFloat = 3     // tight trailing pad so the tool button nestles in the right cap (AH13)
    private let barSpacing: CGFloat = 7
    private let hPad: CGFloat = 10
    private let dropMargin: CGFloat = 4    // small, so the bar can sit nearly flush to any screen edge (AH3)
    // NAV CLUSTER + UNDO CHIP feel (this wave — first pass, tunable on device).
    private let outHandleSize: CGFloat = 34   // the loupe drill-OUT handle (a back-chevron; loupe-only since F16)
    private let depthDotSize: CGFloat = 5     // one depth-breadcrumb dot diameter (F15 three-dot depth gauge)
    private let depthDotGap: CGFloat = 4      // spacing between the three depth dots
    private let undoChipSize: CGFloat = 34    // the temporary undo chip (matches a toggle chip)
    // LEADING SYSTEM CONTROLS (K36) — the myClick (Clicks-hub) + Settings buttons on the far left.
    private let systemControlSize: CGFloat = 34   // Settings chip (circular, matches a toggle chip)
    private let myClickChipHeight: CGFloat = 34   // the myClick capsule's height (a glyph + count)
    private let myClickChipWidth: CGFloat = 52    // the myClick capsule's width (glyph + a 1-2 digit count)
    private let collapseHandleSize: CGFloat = 34  // trailing collapse chip (matches L1 discs)
    private let toolsCapsuleHeight: CGFloat = 40  // collapsed Tools Capsule
    private let toolsCapsuleWidth: CGFloat = 108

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
        var w: CGFloat = 0
        if showsOutHandle { w += outHandleSize }
        if showsDepthBreadcrumb {
            if w > 0 { w += barSpacing }
            w += depthBreadcrumbWidth
        }
        return w
    }

    /// Whether the bar's LEFT zone (left of the divider) has any content right now: chrome L1 chips, OR legacy
    /// bar toggle chips / temporary undo chip. Drives the DIVIDER gate and the bar width math.
    private var hasLeftZone: Bool {
        if usesChrome { return !chromeL1.isEmpty || (undoAvailable && !chromeL1.contains { $0.id.contains(".undo") }) }
        return !toggleTools.isEmpty || undoAvailable
    }

    /// Whether the ANCHOR SYSTEM CONTROLS render on the LEGACY (non-chrome) bar. Chrome path never mounts
    /// them on L1 — myClick + Settings live under Misc (settings-to-misc).
    private var showsSystemControls: Bool { !usesChrome && systemControls != nil }

    /// Trailing collapse control on chrome L1 (handle-collapse). Always present when chrome is active + expanded.
    private var showsCollapseHandle: Bool { usesChrome && !isCollapsed }

    /// The drawn width of the ANCHOR system-controls cluster (myClick capsule + Settings chip), 0 when absent.
    private var systemControlsWidth: CGFloat {
        guard showsSystemControls else { return 0 }
        return myClickChipWidth + systemControlSize
    }

    /// L1 capsule width (no grip). L2 is capped to this — never widens the FT (`l2-no-widen`).
    private var l1CapsuleWidth: CGFloat {
        let n = CGFloat(chromeL1.count)
        let chipsW = n * toggleChip
        let collapseW: CGFloat = showsCollapseHandle ? collapseHandleSize : 0
        let sysW: CGFloat = showsSystemControls ? systemControlsWidth : 0
        let navW: CGFloat = showsNavCluster ? navClusterWidth : 0
        let dividerW: CGFloat = hasLeftZone && (showsNavCluster || showsSystemControls || showsCollapseHandle) ? 1 : 0
        var children = Int(n)
        if showsCollapseHandle { children += 1 }
        if showsSystemControls { children += 2 }
        if showsNavCluster { children += 1 }
        if dividerW > 0 { children += 1 }
        let interChildSpacing = CGFloat(max(0, children - 1)) * barSpacing
        return max(hPad + chipsW + collapseW + sysW + navW + dividerW + interChildSpacing + cornerTuck, 100)
    }

    /// L2 chrome for the currently open branch (captionStatus default; multiSelectCloud for Clicks).
    private var openBranchL2Chrome: PillL2Chrome {
        guard let id = openBranchID,
              let node = chrome.flatMap({ PillComposition.find(id: id, in: $0.nodes) }) else {
            return .captionStatus
        }
        return node.l2Chrome
    }

    /// The bar's on-screen size — width locked to L1; height grows when L2 wraps vertically.
    /// Collapsed chrome → Tools Capsule only (no grip).
    private var barSize: CGSize {
        if usesChrome {
            if isCollapsed {
                return CGSize(width: toolsCapsuleWidth, height: toolsCapsuleHeight)
            }
            let w = l1CapsuleWidth + gripGap + gripReach
            let h = max(barHeight, measuredChromeHeight)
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
            return CGSize(width: capsuleW + gripGap + gripReach, height: barHeight)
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
        let w = capsuleW + gripGap + gripReach
        return CGSize(width: w, height: barHeight)
    }

    /// The bar's centre in the host's coordinate space: the live drag centre (clamped on-screen) while dragging,
    /// else the persisted rest resolved against the safe frame.
    private var restingCentre: CGPoint {
        if let dc = dragCentre {
            return PillFloat.clampCentre(dc, in: safeFrame, size: barSize, margin: dropMargin)
        }
        return PillFloat.resolve(anchorUnit: restFor(surface, orientation).anchorUnit,
                                 in: safeFrame, size: barSize, margin: dropMargin)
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
            // Not shown while collapsed (no L2 possible).
            if openBranchID != nil && !isCollapsed {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { collapseChromeBranch() }
                    .accessibilityIdentifier("toolbar.chrome.scrim")
                    .accessibilityLabel("Dismiss tools")
            }

            Group {
                if isCollapsed {
                    toolsCapsule
                } else {
                    chromeBarWithGrip
                }
            }
            .offset(x: barTopLeading.x, y: barTopLeading.y)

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
        .onPreferenceChange(ChromeCapsuleHeightKey.self) { measuredChromeHeight = $0 }
        .onAppear { syncCollapsedFromStore() }
        .onChange(of: surface) { _, _ in syncCollapsedFromStore() }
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

    /// Collapsed affordance — Tools Capsule (v15 lock): frosted glass, "Tools" + chevron, no grip dots.
    /// Whole surface draggable; whole surface tap-to-expand.
    private var toolsCapsule: some View {
        HStack(spacing: 8) {
            Text("Tools")
                .font(.system(size: 12, weight: .semibold))
                .tracking(0.7)
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.92))
            Image(systemName: "chevron.up")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
        }
        .padding(.horizontal, 16)
        .frame(width: toolsCapsuleWidth, height: toolsCapsuleHeight)
        .background { toolsGlassChrome(Capsule(), shadowRadius: 18, shadowY: 8) }
        .contentShape(Capsule())
        .highPriorityGesture(toolsCapsuleGesture)
        .accessibilityIdentifier("toolbar.toolsCapsule")
        .accessibilityLabel("Tools")
        .accessibilityHint("Expands the floating toolbar")
        .accessibilityAddTraits(.isButton)
    }

    /// Shared frosted-glass chrome for Tools Capsule + expanded collapse handle (visual parity).
    @ViewBuilder
    private func toolsGlassChrome<S: InsettableShape>(_ shape: S, shadowRadius: CGFloat, shadowY: CGFloat) -> some View {
        shape
            .fill(.ultraThinMaterial)
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.22),
                            Color.white.opacity(0.06),
                            Color.black.opacity(0.28)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            )
            .overlay(shape.stroke(Color.white.opacity(0.32), lineWidth: 1))
            .shadow(color: .black.opacity(0.38), radius: shadowRadius, y: shadowY)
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

    private var chromeBarWithGrip: some View {
        HStack(alignment: .top, spacing: gripGap) {
            VStack(spacing: 0) {
                chromeL1Row
                    .frame(width: l1CapsuleWidth, height: barHeight)
                if let l2 = chromeL2, openBranchID != nil {
                    PillL2Row(
                        nodes: l2.nodes,
                        canGoBack: l2.canGoBack,
                        chrome: openBranchL2Chrome,
                        maxWidth: l1CapsuleWidth,
                        armedActionID: armedActionID,
                        armProgress: armProgress,
                        isRecording: isRecording,
                        onBack: { drillPath = PillComposition.drillBack(drillPath); disarm() },
                        onTap: { handleChromeL2Tap($0) }
                    )
                }
            }
            .frame(width: l1CapsuleWidth)
            .background(pillShape.fill(.black.opacity(0.62)))
            .overlay(pillShape.stroke(.white.opacity(0.18), lineWidth: 1))
            .clipShape(pillShape)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: ChromeCapsuleHeightKey.self, value: geo.size.height)
                }
            )
            .animation(.timingCurve(0.2, 0.9, 0.3, 1.02, duration: 0.18), value: openBranchID)

            dragGrip
        }
        .fixedSize()
    }

    private var chromeL1Row: some View {
        HStack(spacing: barSpacing) {
            ForEach(chromeL1) { node in
                PillL1Chip(
                    node: node,
                    size: toggleChip,
                    branchOpen: openBranchID == node.id,
                    isRecording: isRecording,
                    onTap: { handleChromeL1Tap(node) }
                )
            }
            if hasLeftZone && (showsNavCluster || showsCollapseHandle) {
                Rectangle()
                    .fill(.white.opacity(0.18))
                    .frame(width: 1, height: barHeight * 0.46)
            }
            if showsOutHandle, let h = outHandle {
                OutHandleView(handle: h, size: outHandleSize)
            }
            if showsDepthBreadcrumb, let d = depth {
                DepthBreadcrumbView(depth: d, dotSize: depthDotSize, dotGap: depthDotGap)
            }
            // Trailing = collapse only (handle-collapse). myClick + Settings are under Misc L2.
            if showsCollapseHandle {
                collapseHandleChip
            }
        }
        .padding(.leading, hPad)
        .padding(.trailing, cornerTuck)
        .frame(height: barHeight)
    }

    /// Trailing L1 collapse control — frosted-glass chevron-down disc (same chrome as Tools Capsule).
    /// Tap collapses; drag repositions the bar.
    private var collapseHandleChip: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: collapseHandleSize * 0.42, weight: .semibold))
            .foregroundStyle(.white.opacity(0.92))
            .frame(width: collapseHandleSize, height: collapseHandleSize)
            .background { toolsGlassChrome(Circle(), shadowRadius: 10, shadowY: 4) }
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

    private func handleChromeL1Tap(_ node: PillNode) {
        switch node.kind {
        case .branch:
            let next = PillComposition.exclusiveToggle(openID: openBranchID, tappedID: node.id)
            if let prev = openBranchID, prev != next,
               let prevNode = chrome.flatMap({ PillComposition.find(id: prev, in: $0.nodes) }) {
                prevNode.onBranchClose?()
            }
            if next == nil {
                chrome.flatMap { PillComposition.find(id: node.id, in: $0.nodes) }?.onBranchClose?()
            } else {
                node.onBranchOpen?()
            }
            openBranchID = next
            drillPath = []
            disarm()
            Haptics.tap()
        case .toggle:
            // Any L1 toggle collapses an open L2/N first (not only branch re-tap).
            collapseChromeBranch()
            Haptics.tap()
            node.activate()
            showBarTransientText(node.statusLine())
        case .action:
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
            return
        }
        chrome.flatMap { PillComposition.find(id: prev, in: $0.nodes) }?.onBranchClose?()
        openBranchID = nil
        drillPath = []
        disarm()
    }

    private func handleChromeL2Tap(_ node: PillNode) {
        switch node.kind {
        case .branch:
            Haptics.tap()
            drillPath = PillComposition.drill(path: drillPath, into: node.id, kind: .branch)
            disarm()
        case .toggle:
            Haptics.tap()
            node.activate()
            showBarTransientText(node.statusLine())
        case .action:
            // Capture-mode radio: select + collapse L1 branch.
            let isCaptureModeChild = node.id.contains(".captureMode.")
            let isDirectionChild = node.id.contains(".direction.")
            handleChromeAction(node, collapseOnFire: isCaptureModeChild || isDirectionChild)
        case .navigate:
            Haptics.tap()
            node.activate()
        }
    }

    private func handleChromeAction(_ node: PillNode, collapseOnFire: Bool) {
        if !node.requiresConfirm {
            guard node.isEnabled() else { return }
            disarm()
            Haptics.tap()
            node.activate()
            if collapseOnFire {
                openBranchID = nil
                drillPath = []
            }
            return
        }
        let isThisArmed = (armedActionID == node.id)
        switch ActionGate.tap(isArmed: isThisArmed, isEnabled: node.isEnabled()) {
        case .ignore:
            return
        case .arm:
            armID(node.id)
        case .fire:
            disarm()
            Haptics.shutter()
            node.activate()
            if collapseOnFire {
                openBranchID = nil
                drillPath = []
            }
        }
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
        HStack(spacing: gripGap) {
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

            dragGrip
        }
        .fixedSize()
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

    /// The unified container's TOP-LEADING corner in the host's coordinate space: the bar row's resting centre
    /// stepped left by half the bar width and up by half the bar height. The container is `.fixedSize()` and
    /// top-anchored, so pinning its top-leading keeps the bar row exactly where it rested while the cascade rows
    /// unroll DOWNWARD below it (the top edge never moves when the picker opens).
    private var barTopLeading: CGPoint {
        CGPoint(x: restingCentre.x - barSize.width / 2,
                y: restingCentre.y - barHeight / 2)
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
        .background(pillShape.fill(.black.opacity(0.62)))
        .overlay(pillShape.stroke(.white.opacity(0.18), lineWidth: 1))
        .clipShape(pillShape)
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
        HStack(alignment: .top, spacing: gripGap) {
            unifiedContainer
            // THE GRIP — OUTSIDE the container, transparent (no fill behind it), its two arcs concentric with the
            // bar row's rounded right cap (AH12). Top-aligned (its own frame is `barHeight` tall) so it always
            // wraps the bar row's cap and never stretches down the taller cascade body.
            dragGrip
        }
        .fixedSize()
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

    /// The drag grip — two concentric arcs hugging the capsule's right cap (AH12), transparent. The dedicated
    /// drag handle (the tool button also drags, AH24); a generous hit slop makes it easy to grab.
    private var dragGrip: some View {
        GripBars(barHeight: barHeight)
            .stroke(.white.opacity(0.62), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            .frame(width: gripReach, height: barHeight)
            .contentShape(Rectangle().inset(by: -12))
            .highPriorityGesture(dragGesture)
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

    /// A card ACTION tile was tapped. A SAFE, reversible action (Keep all) fires on a single tap; a destructive
    /// one runs the two-tap arm-confirm gate. Only one action is armed at a time.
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

/// THE myCLICK BAR BUTTON (K36) — the Clicks-hub control moved off the viewfinder's old top menu onto the far
/// LEFT of the floating toolbar. It preserves ALL of the viewfinder button's behaviour: the member/contributing
/// COUNT beside the glyph, the K14 OFFLINE indicator (the glyph becomes `wifi.slash` when offline), a tap that
/// opens the Clicks hub online / offers reconnect offline (the host branches in `onMyClick`), and the summed
/// owed-approvals badge riding the corner (white-on-red via the shared `CountBadge` — the one sanctioned
/// non-monochrome exception). Upright in both orientations via UI auto-rotation (Model B refactor).
private struct MyClickBarButton: View {
    let controls: PillSystemControls
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        Button(action: controls.onMyClick) {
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

/// THE SETTINGS BAR BUTTON (K36) — the gear moved off the viewfinder's old top menu onto the toolbar, to the
/// LEFT of the chevron-down anchor and to the RIGHT of the myClick button. A circular translucent chip matching
/// the toggle chips; one tap opens Settings (the host wires `onTap`). Upright via UI auto-rotation (Model B).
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

/// The drag grip — two arcs CONCENTRIC with the capsule's rounded right cap (AH12). The cap's centre sits one
/// cap-radius (`barHeight/2`) to the LEFT of this grip's frame (the grip butts against the capsule), so both
/// arcs share that centre and curve the same way as the cap, hugging it. They run from the flat top to the flat
/// bottom, clamped just inside so the round line-caps never poke past the capsule's horizontal edges.
private struct GripBars: Shape {
    let barHeight: CGFloat
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let capR = barHeight / 2
        let centre = CGPoint(x: rect.minX - capR, y: rect.midY)
        let topY = rect.minY + 2
        let botY = rect.maxY - 2
        let dy = rect.midY - topY                    // symmetric magnitude for the top and bottom endpoints
        for dr in [2.5, 6.0] as [CGFloat] {
            let r = capR + dr
            guard r > dy else { continue }
            let dx = (r * r - dy * dy).squareRoot()
            let sx = centre.x + dx
            p.move(to: CGPoint(x: sx, y: topY))
            p.addArc(center: centre, radius: r,
                     startAngle: .radians(atan2(Double(topY - centre.y), Double(dx))),
                     endAngle: .radians(atan2(Double(botY - centre.y), Double(dx))),
                     clockwise: false)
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

/// Preference key for the chrome capsule's measured height (L1 + wrapped L2).
private struct ChromeCapsuleHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 46
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
