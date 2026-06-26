// MyClick/Review/LightTable/Pill/FloatingToolPill.swift
//
// THE MERGED TOOLBAR (item A) — the old always-on status HUD and the lone draggable tool pill, fused into ONE
// free-floating horizontal bar used identically on the viewfinder and all three Light Table surfaces.
//
// LAYOUT, left to right:
//   [ status toggles ] [ undo chip ] | [ nav cluster ] [ tool button ] [ drag grip ]
//   The DIVIDER is the seam: a VARIABLE left zone (toggles, then the temporary undo chip — growing leftward as
//   items are added) and a FIXED right zone (the nav cluster, the tool button, then the grip outside the
//   capsule). Anchoring the navigation on the RIGHT keeps the drill in/out handle nestled against the tool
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
//   - NAV CLUSTER (right zone, leading — the drill in/out, this wave): ONE handle plus, on the Light Table, a
//     depth breadcrumb. On the VIEWFINDER it is the drill-IN handle (the obscured last-shot thumbnail + an
//     INLINE photo count + a determinate processing ring); a tap opens the Light Table. It only appears when
//     there is something to review. On the Light Table it is the drill-OUT handle (a depth-reading glyph — a
//     POWER mark at the strip, where pressing out LEAVES the table; a back chevron deeper in, where it steps
//     back a rung — plus a four-dot depth breadcrumb): one press steps back a rung (zoom -> fit -> strip ->
//     camera), a long-press jumps straight to the camera. This replaces the three old scattered back affordances
//     (the strip power icon, the loupe xmark, the loupe zoom-out) with one consistent button — the gestures
//     (double-tap, pinch, tap-a-print) stay as the fast path. The breadcrumb stays attached to the out-handle
//     and rides with it into the right cluster. NAVIGATION is bar-only: the in/out handles are never duplicated
//     into the card.
//   - TOOL BUTTON (right zone, trailing): the sliders glyph — a TAP opens the TOOL CARD (the "teacher": the same
//     labelled toggles WITH descriptions, plus the gated Keep-all / Develop / Shred-all / Undo actions). The bar
//     is the shortcut; the card is the instructive long form. Not redundancy. A DRAG starting on the tool button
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
    /// The device-orientation glyph counter-rotation, threaded so the chips / glyphs stay upright in landscape.
    var glyphRotation: Angle = .zero
    /// How far to lift the TOOL CARD's content off the pill frame's bottom (AH15). The pill's frame is sized to
    /// the device-true screen, which can be TALLER than the visible area it's anchored in, so its bottom (and a
    /// card bottom-anchored to it) hangs off-screen. The host passes the overhang here; the card adds it to its
    /// bottom padding so its bottom row lands on the visible bottom. Only the card moves — the bar stays put.
    var cardBottomInset: CGFloat = 0

    /// THE DRILL-IN HANDLE state (viewfinder leading slot, part 2). nil on every Light Table surface (those
    /// drill OUT, not in). When present the bar's leading slot becomes the Light-Table entry handle — the
    /// obscured last-introduced thumbnail, an INLINE photo count, and a determinate processing ring — and a tap
    /// runs `onOpen` (the same warm-up cross-dissolve the old corner reviewPill triggered). On the viewfinder
    /// the handle is ALWAYS visible (#329): it sets `alwaysVisible`, so the Light Table icon is discoverable
    /// even with an empty table (the default Light Table glyph, no count), and previews state at a glance once
    /// photos arrive (count + last-photo thumbnail). A caller that does NOT opt into `alwaysVisible` keeps the
    /// old behaviour — the slot is empty until there is something to review.
    var inHandle: InHandle? = nil

    /// THE DRILL-OUT HANDLE (Light Table surfaces, part 3). nil on the viewfinder (which drills in, above). When
    /// present the bar's leading slot is the single back handle + a four-dot depth breadcrumb. A SINGLE press
    /// runs `onSingle` (the host's per-surface route: close the table / loupe-to-strip / loupe-zoom-to-fit); a
    /// LONG press runs `onToCamera` (straight to the camera from any depth). The `depth` lights the breadcrumb.
    var outHandle: OutHandle? = nil

    /// Whether a temporary UNDO chip is shown on the bar right now (part 4) — true while a just-shredded batch
    /// can be taken back, false the instant there is nothing to undo. (Undo covers SHREDS only — develop is the
    /// one-way leak boundary and is never undoable.) The chip wears a dashed ring (the transient member of the
    /// cluster). nil-safe: a surface that never offers undo leaves this false.
    var undoAvailable: Bool = false
    /// Take back the pending shred (part 4). Wired by the host to its existing undo logic; the bar's temporary
    /// chip and the card's gated Undo action BOTH call this (the same state backs them). Shreds only — a
    /// developed print has left the device and cannot be reached.
    var onUndo: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// THE DRILL-IN HANDLE inputs (part 2) — the viewfinder's Light-Table entry, formerly the bottom-right
    /// corner reviewPill. Carries everything the handle paints + the open action, so the host hands one value.
    struct InHandle {
        /// The obscured last-shot thumbnail (NEVER the raw original), or nil until the first capture resolves.
        let thumbnail: CGImage?
        /// The SHARED on-table total (persistent pocket + still-processing placeholders) — the inline count.
        let count: Int
        /// The done-fraction of the current processing batch (0…1); the determinate ring fills to this.
        let processingFraction: Double
        /// Whether a batch is processing right now (drives whether the ring is drawn at all).
        let isProcessing: Bool
        /// Open the Light Table (the warm-up cross-dissolve). Run on a tap of the handle.
        let onOpen: () -> Void
        /// ALWAYS PAINT the handle, even with an empty table (#329). The Light Table icon is a first-class,
        /// always-discoverable affordance on the viewfinder: present before any photo exists so the entry point
        /// (and the import / empty-state CTAs behind it) is always one tap away, and a glance reads the table's
        /// state at a glance once photos arrive (count + last-photo thumbnail). When true the handle always
        /// paints — empty it shows the neutral Light Table glyph (the `rectangle.stack` disc, no count badge);
        /// non-empty it shows the last-introduced obscured thumbnail + the on-table count. Default false
        /// preserves the old "no stray entry handle when there's nothing to review" behaviour for any caller
        /// that doesn't opt in (e.g. a future surface that should hide the handle when idle).
        var alwaysVisible: Bool = false
        /// The handle paints when it is set ALWAYS-VISIBLE (#329 — the viewfinder case), OR when there is
        /// SOMETHING to review (a worn thumbnail, an on-table count, or a batch still processing). Otherwise the
        /// leading slot is empty (no stray entry handle).
        var hasContent: Bool { alwaysVisible || thumbnail != nil || count > 0 || isProcessing }
    }

    /// THE DRILL-OUT HANDLE inputs (part 3) — the single consistent back button on the Light Table surfaces.
    struct OutHandle {
        /// The current drill depth (drives the four-dot breadcrumb fill).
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
    private let inHandleSize: CGFloat = 36   // the viewfinder drill-IN handle (thumbnail disc) — chip-sized
    private let outHandleSize: CGFloat = 34   // the Light Table drill-OUT handle (power at the strip, chevron deeper)
    private let breadcrumbDot: CGFloat = 5    // one depth-breadcrumb dot
    private let breadcrumbGap: CGFloat = 4    // spacing between breadcrumb dots
    private let undoChipSize: CGFloat = 34    // the temporary undo chip (matches a toggle chip)

    // MARK: drag + card state

    /// The bar's absolute centre WHILE dragging (nil at rest). Set on the grip drag; cleared + persisted on drop.
    @State private var dragCentre: CGPoint?
    /// The resolved centre captured on the drag's first tick, so each tick applies the cumulative translation
    /// to a fixed base (no per-tick compounding).
    @State private var dragStartBase: CGPoint = .zero

    /// Whether the tool card is open. The tool button opens it; the scrim / handle / a fired action closes it.
    @State private var cardOpen = false
    /// The id of the currently-OPEN dropdown panel (item 2b), or nil. Tapping the dropdown chip toggles it; a
    /// second tap (or a tap outside / a re-tap) closes it. Only one panel is open at a time.
    @State private var openDropdownID: String?
    /// The single currently-armed action's id, or nil (single-arm lives here).
    @State private var armedActionID: String?
    /// The armed action's countdown ring fraction (0 -> 1); pinned to 1 under reduce-motion. 0 at rest.
    @State private var armProgress: CGFloat = 0
    @State private var armTask: Task<Void, Never>?

    /// The toggles the BAR renders as chips — the card's toggles MINUS any card-only tool (the mic, this wave).
    /// The card still renders every toggle; this is the bar's stricter subset (`barToggles`).
    private var toggleTools: [PillTool] { ToolCardSections.barToggles(tools) }

    /// The CURRENT device orientation, derived purely from the device-true `safeFrame` shape.
    private var orientation: PillOrientation { PillOrientation.from(safeFrame: safeFrame) }

    /// Whether the bar shows a leading NAV cluster right now (part 2 / 3): a viewfinder in-handle WITH content,
    /// or a Light Table out-handle. Drives the render gate (an otherwise-empty bar may still need to mount for
    /// the nav) and the bar width math (`barSize`).
    private var showsInHandle: Bool { (inHandle?.hasContent ?? false) }
    private var showsOutHandle: Bool { outHandle != nil }
    private var showsNavCluster: Bool { showsInHandle || showsOutHandle }

    /// The breadcrumb's drawn width (four dots + their gaps), 0 when no out handle (no breadcrumb without it).
    private var breadcrumbWidth: CGFloat {
        guard showsOutHandle else { return 0 }
        let dots = CGFloat(PillNavDepth.allCases.count)
        return dots * breadcrumbDot + max(0, dots - 1) * breadcrumbGap
    }

    /// The leading NAV cluster's drawn width (part 2 / 3): the in-handle disc, OR the out-handle chevron + its
    /// depth breadcrumb. 0 when no cluster is shown, so the bar shrinks back to just its toggles + tool button.
    private var navClusterWidth: CGFloat {
        if showsInHandle { return inHandleSize }
        if showsOutHandle { return outHandleSize + barSpacing + breadcrumbWidth }
        return 0
    }

    /// Whether the bar's LEFT zone (left of the divider) has any content right now: the bar toggle chips OR the
    /// temporary undo chip. Drives the DIVIDER gate (no seam without a left zone) and the bar width math
    /// (`barSize`). The nav cluster lives in the RIGHT zone now, so it deliberately does NOT count here.
    private var hasLeftZone: Bool { !toggleTools.isEmpty || undoAvailable }

    /// The bar's on-screen size — its width grows with the number of bar toggle chips and the temporary undo
    /// chip in the LEFT zone, plus the nav cluster in the fixed RIGHT zone, so snapping/clamping measure the real
    /// footprint. The composition mirrors the `toolbarBar` HStack exactly, in render order:
    ///   leading pad + toggles + undo + divider + nav + tool button + tight corner tuck, then the grip OUTSIDE.
    /// The single `HStack(spacing: barSpacing)` puts ONE `barSpacing` BETWEEN each adjacent pair of children and
    /// none before the first, so we sum the bare segment widths and add `barSpacing * (childCount - 1)` rather
    /// than baking a fixed leading spacer into each optional term — the order of optional segments (and which one
    /// happens to be first) then can't drift the total. The tool button is the one always-present child.
    private var barSize: CGSize {
        let n = CGFloat(toggleTools.count)
        // The toggle chips are ONE laid-out child each (the divider/undo/nav sit beside the run as peers), so
        // their internal gaps are counted in the child-gap sum below — here we take just their bare widths.
        let togglesW = n * toggleChip
        let undoW: CGFloat = undoAvailable ? undoChipSize : 0
        // The divider hairline (1pt), drawn ONLY when the LEFT zone has content (toggles OR undo). The nav
        // cluster on the right never forces it.
        let dividerW: CGFloat = hasLeftZone ? 1 : 0
        // The fixed RIGHT zone's leading nav cluster (in/out handle, + the out-handle's breadcrumb), when shown.
        let navW: CGFloat = showsNavCluster ? navClusterWidth : 0

        // Count the laid-out CHILDREN so the inter-child spacing is exact: each toggle chip, the undo chip, the
        // divider, the nav cluster, and the always-present tool button. `barSpacing` sits between each pair.
        var children = Int(n) + 1   // toggles + the tool button
        if undoAvailable { children += 1 }
        if hasLeftZone { children += 1 }    // the divider rectangle
        if showsNavCluster { children += 1 }
        let interChildSpacing = CGFloat(max(0, children - 1)) * barSpacing

        // capsule = leading pad + toggles + undo + divider + nav + tool button + tight corner tuck, with one
        // `barSpacing` between every adjacent child; then the grip sits OUTSIDE it (a small gap + its reach).
        let capsuleW = hPad + togglesW + undoW + dividerW + navW + toolButtonSize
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
        // RENDER GATE: a surface with NO tools AND no nav cluster shows nothing. The nav cluster is enough on
        // its own to mount the bar (the viewfinder's entry handle lives here even when the mic is the only tool,
        // and a future toolless surface could still need the drill-out), so the gate is "tools AND nav empty".
        if tools.isEmpty && !showsNavCluster {
            EmptyView()
        } else {
            barBody
        }
    }

    private var barBody: some View {
        ZStack {
            toolbarBar
                .position(restingCentre)
                .opacity(cardOpen ? 0 : 1)        // the card owns the screen while open; the bar steps aside
                .allowsHitTesting(!cardOpen)

            // THE DROPDOWN PANEL (item 2b) — a temporary multi-select panel anchored to the bar, opening TOWARD
            // AVAILABLE SPACE: down when the pill rests in the top half of the safe frame, up when it rests in
            // the bottom half. Driven by the pure `DropdownDirection`, fed the bar's resting centre + the safe
            // frame. Only shown while a dropdown chip is open and the card is closed.
            if !cardOpen, let id = openDropdownID, let tool = tools.first(where: { $0.id == id }),
               tool.kind == .dropdown {
                DropdownPanel(tool: tool,
                              direction: DropdownDirection.resolve(restingCentreY: restingCentre.y, in: safeFrame),
                              barCentre: restingCentre,
                              barSize: barSize,
                              glyphRotation: glyphRotation,
                              onClose: { openDropdownID = nil })
                    .transition(.opacity)
            }

            if cardOpen {
                ToolCard(
                    surface: surface,
                    tools: tools,
                    glyphRotation: glyphRotation,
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
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: cardOpen)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: openDropdownID)
    }

    // MARK: the bar

    private var toolbarBar: some View {
        HStack(spacing: gripGap) {
            // THE CAPSULE — the LEFT zone (toggles, then the temporary undo chip), the divider seam, the fixed
            // RIGHT zone (the nav cluster), and the tool button tucked TIGHT into the right corner (AH13). The
            // navigation is RIGHT-anchored so it always nestles against the tool button, rather than being shoved
            // about by however many toggles + the transient undo chip occupy the left zone.
            HStack(spacing: barSpacing) {
                // LEFT ZONE — the surface's BAR toggle set, then the temporary undo chip. This run grows leftward
                // as items are added (it ends right against the divider). Each chip renders by KIND: a binary
                // toggle flips, a multi-state toggle cycles (item 2a), a dropdown opens its panel (item 2b).
                ForEach(toggleTools) { tool in
                    switch tool.kind {
                    case .multiToggle:
                        BarMultiToggle(tool: tool, size: toggleChip, glyphRotation: glyphRotation) {
                            handleBarMultiToggle(tool)
                        }
                    case .dropdown:
                        BarDropdown(tool: tool, size: toggleChip, glyphRotation: glyphRotation,
                                    isOpen: openDropdownID == tool.id) { handleBarDropdown(tool) }
                    default:
                        BarToggle(tool: tool, size: toggleChip, glyphRotation: glyphRotation) { handleBarToggle(tool) }
                    }
                }
                // THE TEMPORARY UNDO CHIP (part 4) — a dashed-ring chip shown only while an undo is available;
                // it disappears the instant there's nothing to undo. Tap-only, like the toggles. It is the
                // trailing member of the left zone, butted against the divider.
                if undoAvailable {
                    UndoChip(size: undoChipSize, glyphRotation: glyphRotation) { handleBarUndo() }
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
                // RIGHT ZONE — NAV CLUSTER (this wave): the viewfinder drill-IN handle OR the Light Table
                // drill-OUT handle + depth breadcrumb, RIGHT-anchored so it sits next to the tool button. Tap-only
                // (the drag rides the grip + tool button), so dragging the nav never moves the bar — same
                // discipline as the toggle chips. The breadcrumb stays attached to the out-handle and rides here.
                if showsInHandle, let h = inHandle {
                    InHandleView(handle: h, size: inHandleSize, glyphRotation: glyphRotation)
                } else if showsOutHandle, let h = outHandle {
                    OutHandleView(handle: h, size: outHandleSize, dotSize: breadcrumbDot,
                                  dotGap: breadcrumbGap, glyphRotation: glyphRotation)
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

            // THE GRIP — OUTSIDE the capsule, transparent (no fill behind it), its two arcs concentric with the
            // capsule's rounded right cap (AH12). Drawn at full bar height so the arcs wrap from the flat top to
            // the flat bottom without poking past them.
            dragGrip
        }
        .fixedSize()
    }

    /// The tool button — the sliders glyph (no chevron, AH14: a larger, more-present glyph), tucked into the
    /// capsule's right corner. A TAP opens the card; a DRAG starting here repositions the bar (AH24). The shared
    /// `dragGesture` rides the button via `.highPriorityGesture` with its `minimumDistance` threshold, so a
    /// stationary tap falls through to `openCard()` while a finger past the threshold drives the same free-float
    /// reposition as the grip — no duplicated math.
    private var toolButton: some View {
        Button { openCard() } label: {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.14))
                    .overlay(Circle().stroke(.white.opacity(0.30), lineWidth: 1))
                Image(systemName: PillIdentity.glyph)
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.white)
                    .rotationEffect(glyphRotation)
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
        openDropdownID = nil   // a dropdown panel and the card never stack — opening the card closes any panel.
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
    }

    /// A BAR multi-state toggle chip was tapped (item 2a): CYCLE it to its next state in place. `activate`
    /// advances the index (the host wraps it). Light haptic, no card.
    private func handleBarMultiToggle(_ tool: PillTool) {
        guard tool.kind == .multiToggle else { return }
        Haptics.tap()
        tool.activate()
    }

    /// A BAR dropdown chip was tapped (item 2b): open its multi-select panel, or close it if it is already open
    /// (a re-tap reopens/closes). Only one panel open at a time. Light haptic.
    private func handleBarDropdown(_ tool: PillTool) {
        guard tool.kind == .dropdown else { return }
        Haptics.tap()
        openDropdownID = (openDropdownID == tool.id) ? nil : tool.id
    }

    /// The temporary BAR undo chip was tapped (part 4): take back the pending shred with a light haptic (shreds
    /// only — develop is one-way and never undoable). The same `onUndo` backs the card's gated Undo action —
    /// only the surface differs.
    private func handleBarUndo() {
        Haptics.tap()
        onUndo()
    }

    /// A CARD toggle tile was tapped. A binary toggle flips LIVE; a multi-state toggle cycles (item 2a); a
    /// dropdown (item 2b) CLOSES the card and opens its panel against the bar (the card and the panel never
    /// stack). All disarm any armed action.
    private func handleCardToggleTap(_ tool: PillTool) {
        guard PillTapDispatch.activatesOnTap(kind: tool.kind) else { return }
        disarm()
        if tool.kind == .dropdown {
            cardOpen = false
            openDropdownID = tool.id
            return
        }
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

    /// ARM an action: the single armed tile, a light haptic, the ring races a ~3s countdown. Under reduce-motion
    /// the ring is pinned FULL (static). The window elapsing auto-DISARMS — it fires nothing.
    private func arm(_ tool: PillTool) {
        disarm()
        armedActionID = tool.id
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

/// THE DRILL-IN HANDLE (part 2) — the viewfinder's Light-Table entry, moved off the old bottom-right corner
/// reviewPill ONTO the bar's leading slot. A circular obscured-thumbnail disc (NEVER the raw original) with an
/// INLINE photo count baked into the disc (not the corner-offset badge the old pill wore) and a determinate
/// processing ring while a batch is in flight. A tap opens the Light Table (the warm-up cross-dissolve). The
/// thumbnail counter-rotates so the captured scene stays upright in landscape; the ring is a full circle (so
/// it is orientation-agnostic) and the inline count is text (text never rotates).
private struct InHandleView: View {
    let handle: FloatingToolPill.InHandle
    let size: CGFloat
    let glyphRotation: Angle

    var body: some View {
        // NAV cue fired at the press, before the host's pure-routing `onOpen` — drilling IN to the Light Table.
        Button { Haptics.navTap(); handle.onOpen() } label: {
            ZStack {
                // The obscured thumbnail (or a neutral glyph until the first capture resolves), clipped to the
                // disc. The PICTURE rolls with the phone (counter-rotated); the round frame stays fixed.
                Group {
                    if let thumb = handle.thumbnail {
                        Image(decorative: thumb, scale: 1, orientation: .up)
                            .resizable()
                            .scaledToFill()
                    } else {
                        // EMPTY LIGHT TABLE (#329) — the default, always-visible Light Table glyph: a stack of
                        // negatives on a neutral dark disc, so the affordance reads as "the Light Table" before
                        // any photo exists. No count badge is drawn at 0 (see the `count > 0` gate below).
                        ZStack {
                            Color.black.opacity(0.55)
                            Image(systemName: "rectangle.stack")
                                .font(.system(size: size * 0.42, weight: .medium))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .rotationEffect(glyphRotation)
                .frame(width: size, height: size)
                .clipShape(Circle())
                // A thin white rim so the disc reads against any scene (matches the old pill rim).
                Circle().stroke(.white.opacity(0.9), lineWidth: 1.5).frame(width: size, height: size)

                // The determinate processing ring — only while a batch is processing. Anchored at the top,
                // fills clockwise to the done-fraction; monochrome (no colour-code).
                if handle.isProcessing {
                    Circle()
                        .trim(from: 0, to: handle.processingFraction)
                        .stroke(.white, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        .frame(width: size + 5, height: size + 5)
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 0.25), value: handle.processingFraction)
                        .transition(.opacity)
                }

                // THE INLINE COUNT (part 2) — baked into the disc, NOT the corner-offset badge the corner pill
                // wore. White-on-red via the SHARED CountBadge (#362b): the platform "waiting on you"
                // convention, the one sanctioned non-monochrome exception (actionable counts only). Pushed
                // FURTHER SOUTH-WEST (item 4) so it rides mostly OUTSIDE the Light Table glyph instead of
                // overlapping it — the earlier `.offset(y: size * 0.32)` parked it dead-bottom-centre over the
                // negatives-stack icon, and `0.36` still grazed it. The bigger leading + downward offset lands
                // the badge at the bottom-left corner of the disc, clear of the glyph, still inside the pill
                // bounds. It stays UPRIGHT (OUTSIDE the `glyphRotation` group; build-56 rule: count labels don't
                // counter-rotate, only glyphs spin), and CountBadge self-guards at <= 0 so it is hidden when
                // there is nothing waiting.
                CountBadge(count: handle.count)
                    .offset(x: -size * 0.5, y: size * 0.5)
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.in.\(handle.count)")
        .accessibilityLabel("Open Light Table")
        .accessibilityValue(handle.isProcessing
            ? "\(handle.count) to review, still processing"
            : "\(handle.count) to review")
    }
}

/// THE DRILL-OUT HANDLE (part 3) — the single consistent back button on the Light Table surfaces, replacing
/// the three old scattered back affordances. A disc whose GLYPH reads the current depth, tap-only, with a
/// four-dot DEPTH BREADCRUMB (camera · table · photo · zoom) beside it, the dots up to the current depth
/// FILLED. A SINGLE press steps back one rung (the host's per-surface route); a LONG press goes straight to
/// the camera from any depth. The glyph + the dots counter-rotate so they stay upright in landscape.
///
/// WHY THE GLYPH DEPENDS ON DEPTH: the out-handle does two semantically different things depending on where
/// you stand on the ladder, so it should LOOK different to match.
///   - At the `table` rung (the top of the Light Table stack — there is no rung above it but the camera), a
///     single press LEAVES the Light Table entirely, back to the live viewfinder. Leaving the surface reads as
///     a POWER glyph (the shut-down mark): you are switching the table off, not stepping back within it. (It is
///     PURELY the visual for "leave" — the press still runs the SAME no-develop dismiss wired today; nothing is
///     developed or published.)
///   - At the `photo` (loupe-at-fit) and `zoom` (loupe-zoomed) rungs, a single press steps back exactly ONE
///     rung WITHIN the table (zoom -> fit -> strip). Stepping back a rung reads as a BACK-CHEVRON, unchanged.
/// The glyph is the only thing depth changes here — the routing (`onSingle` / `onToCamera`) is untouched.
private struct OutHandleView: View {
    let handle: FloatingToolPill.OutHandle
    let size: CGFloat
    let dotSize: CGFloat
    let dotGap: CGFloat
    let glyphRotation: Angle

    /// Set true when a LONG-press fires, so the button's tap action (which fires on the SAME touch's release)
    /// is suppressed — a held-then-released touch is ONE gesture (go to camera), never both. Reset on the next
    /// press-down via the long-press's pressing-changed callback.
    @State private var longPressFired = false

    /// At the table rung the press LEAVES the surface, so the glyph is `power` (shut the table off); at the
    /// loupe rungs the press steps back one rung WITHIN the table, so the glyph stays the back-chevron. Glyph
    /// only — same routing either way.
    private var glyphName: String { handle.depth == .table ? "power" : "chevron.backward" }

    /// The a11y label tracks the glyph by depth so a screen reader matches what is drawn: "leave the Light
    /// Table" at the table rung, "step back a rung" at the loupe rungs.
    private var a11yLabel: String { handle.depth == .table ? "Power off, leave Light Table" : "Back one level" }

    var body: some View {
        HStack(spacing: 6) {
            // The out-handle disc. A single TAP routes one rung back (`onSingle`) — or, at the table rung,
            // LEAVES the Light Table via the same no-develop dismiss; a LONG press jumps straight to the camera
            // (`onToCamera`). A Button carries the tap (proper button hit feel); a SIMULTANEOUS long-press
            // carries the held gesture. Neither is a drag, so the bar drag is never started here.
            Button {
                // Suppress the tap that trails a long-press release — the long-press already acted (and already
                // fired its own nav cue), so bail before the haptic too.
                if longPressFired { longPressFired = false; return }
                // NAV cue at the press, before the host's pure-routing `onSingle` — stepping back a rung / leaving.
                Haptics.navTap()
                handle.onSingle()
            } label: {
                ZStack {
                    Circle()
                        .fill(.white.opacity(0.14))
                        .overlay(Circle().stroke(.white.opacity(0.30), lineWidth: 1))
                    // GLYPH-ONLY depth read: `power` (leave the surface) at the table rung, `chevron.backward`
                    // (step back a rung) deeper in. Monochrome white, counter-rotated upright in landscape.
                    Image(systemName: glyphName)
                        .font(.system(size: size * 0.46, weight: .semibold))
                        .foregroundStyle(.white)
                        .rotationEffect(glyphRotation)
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

            // THE DEPTH BREADCRUMB — four dots, filled up to and including the current depth (a depth gauge).
            // Counter-rotated as one row so it reads upright in landscape. Passive chrome (not a control).
            HStack(spacing: dotGap) {
                ForEach(PillNavDepth.allCases, id: \.rawValue) { d in
                    Circle()
                        .fill(.white.opacity(d.rawValue <= handle.depth.rawValue ? 0.95 : 0.28))
                        .frame(width: dotSize, height: dotSize)
                }
            }
            .rotationEffect(glyphRotation)
            .accessibilityElement()
            .accessibilityLabel("Depth")
            .accessibilityValue("\(handle.depth.rawValue + 1) of \(PillNavDepth.allCases.count)")
        }
    }
}

/// THE TEMPORARY UNDO CHIP (part 4) — shown on the bar only while an undo is available, gone the instant there
/// is nothing to take back. Visually DISTINCT from the permanent toggle chips: a DASHED ring marks it as the
/// transient member of the cluster. One tap takes back the pending shred (shreds only — develop is one-way).
/// Counter-rotated upright.
private struct UndoChip: View {
    let size: CGFloat
    let glyphRotation: Angle
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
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
                    .rotationEffect(glyphRotation)
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.undo")
        .accessibilityLabel("Undo")
    }
}

/// A clickable STATUS-TOGGLE chip on the merged bar — both the status indicator and the shortcut. Renders the
/// toggle's small SF Symbol (the rich card glyph stays on the card), inverted when on (white fill + dark glyph),
/// hollow when off. One tap flips it. Counter-rotated so the glyph stays upright in landscape.
private struct BarToggle: View {
    let tool: PillTool
    let size: CGFloat
    let glyphRotation: Angle
    let onTap: () -> Void

    var body: some View {
        let on = tool.isOn()
        return Button(action: onTap) {
            ZStack {
                Circle()
                    .fill(on ? Color.white : Color.white.opacity(0.12))
                    .overlay(Circle().stroke(.white.opacity(on ? 0 : 0.35), lineWidth: 1))
                // Same rich custom icon as the card (AH4) when the toggle vends one, else its SF Symbol (mic).
                // Sized to nearly fill the chip so the white circle crops tightly around it (AH8).
                if let icon = tool.cardIcon {
                    ToolIconView(kind: icon, on: on, tint: on ? .black : .white, size: size * 0.82)
                        .rotationEffect(glyphRotation)
                } else {
                    Image(systemName: tool.glyph)
                        .font(.system(size: size * 0.52, weight: .semibold))
                        .foregroundStyle(on ? Color.black : Color.white)
                        .rotationEffect(glyphRotation)
                }
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.toggle.\(tool.id)")
        .accessibilityLabel("\(tool.label), \(on ? "on" : "off")")
    }
}

/// A MULTI-STATE toggle chip on the merged bar (item 2a) — like `BarToggle`, but it CYCLES through N states on
/// tap rather than flipping on/off. The chip draws the CURRENT state's constant glyph on a NEUTRAL chip (no
/// fill inversion — every state is "selected", so the glyph + the card's meaning line carry the state, never a
/// fill or a hue: the monochrome multi-state discipline). Counter-rotated upright in landscape.
private struct BarMultiToggle: View {
    let tool: PillTool
    let size: CGFloat
    let glyphRotation: Angle
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.12))
                    .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
                Image(systemName: tool.glyph)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .rotationEffect(glyphRotation)
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.multi.\(tool.id)")
        .accessibilityLabel("\(tool.label), \(tool.statusLabel ?? "")")
    }
}

/// A DROPDOWN chip on the merged bar (item 2b) — a single glyph plus a summary: the word "All" when every
/// option is selected, or a COUNT (via the shared `CountBadge`) when a subset is. A tap opens the multi-select
/// panel. The chip reads SLIGHTLY wider than a round toggle to seat its summary; while open it inverts (white
/// fill) so the bar shows which panel is up. Monochrome; counter-rotated upright.
private struct BarDropdown: View {
    let tool: PillTool
    let size: CGFloat
    let glyphRotation: Angle
    let isOpen: Bool
    let onTap: () -> Void

    var body: some View {
        let allSelected = tool.dropdownIsAllSelected ?? true
        let count = tool.dropdownSelectedCount ?? 0
        return Button(action: onTap) {
            ZStack {
                Circle()
                    .fill(isOpen ? Color.white : Color.white.opacity(0.12))
                    .overlay(Circle().stroke(.white.opacity(isOpen ? 0 : 0.35), lineWidth: 1))
                Image(systemName: tool.glyph)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(isOpen ? Color.black : Color.white)
                    .rotationEffect(glyphRotation)
                // SUMMARY: "All" reads as no badge (the chip alone means "every Click"); a SUBSET shows the
                // selected COUNT via the shared CountBadge (the same count affordance the in-handle uses), parked
                // at the bottom-left corner, upright (counts never counter-rotate, build-56 rule).
                if !allSelected {
                    CountBadge(count: count)
                        .offset(x: -size * 0.5, y: size * 0.5)
                }
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.dropdown.\(tool.id)")
        .accessibilityLabel("\(tool.label), \(allSelected ? "all selected" : "\(count) selected")")
    }
}

/// THE DROPDOWN PANEL (item 2b) — the temporary multi-select sheet a dropdown chip opens. It lists each option
/// as an independent on/off row (default all on); tapping a row flips that option live (the Stream's
/// `toggleHidden`). It OPENS TOWARD AVAILABLE SPACE: anchored just below the bar when the pill rests in the top
/// half (`.down`), just above it when the pill rests in the bottom half (`.up`) — the pure `DropdownDirection`
/// decides, fed the bar's resting centre + the safe frame. A full-surface scrim behind it dismisses on an
/// outside tap. Monochrome (selected = filled check, deselected = hollow), counter-rotated upright.
private struct DropdownPanel: View {
    let tool: PillTool
    let direction: DropdownDirection
    let barCentre: CGPoint
    let barSize: CGSize
    let glyphRotation: Angle
    let onClose: () -> Void

    private let panelWidth: CGFloat = 220
    private let rowHeight: CGFloat = 40
    private let vGap: CGFloat = 8        // gap between the bar edge and the panel

    var body: some View {
        let options = tool.dropdownOptions()
        return ZStack(alignment: .topLeading) {
            // Dismiss scrim — a tap anywhere outside the panel closes it. Transparent (the panel is the focus).
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { onClose() }

            panel(options: options)
                .frame(width: panelWidth)
                .position(panelCentre(rowCount: options.count))
        }
    }

    private func panel(options: [DropdownSpec.Option]) -> some View {
        VStack(spacing: 0) {
            // Header — the dropdown's name (e.g. "Clicks").
            HStack {
                Text(tool.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .rotationEffect(glyphRotation)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 6)

            if options.isEmpty {
                Text("No Clicks yet")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.vertical, 14)
            } else {
                ForEach(options) { opt in
                    DropdownRow(label: opt.label,
                                on: tool.dropdownIsOn(opt.id),
                                height: rowHeight,
                                glyphRotation: glyphRotation) {
                        Haptics.tap()
                        tool.dropdownToggle(opt.id)
                    }
                }
            }
        }
        .padding(.bottom, 8)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.black.opacity(0.9))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(.white.opacity(0.16), lineWidth: 1))
        )
        .accessibilityIdentifier("toolbar.dropdown.panel.\(tool.id)")
    }

    /// The panel's CENTRE, anchored to the bar and opening toward available space. Down: the panel's top sits a
    /// `vGap` below the bar's bottom. Up: the panel's bottom sits a `vGap` above the bar's top. Horizontally it
    /// tracks the bar's centre (clamped to keep the panel on-screen would need the safe frame; the host's
    /// `DropdownDirection` already only fires this within a sane layout, so a centre-track reads correctly).
    private func panelCentre(rowCount: Int) -> CGPoint {
        let headerH: CGFloat = 32
        let bodyH = CGFloat(max(1, rowCount)) * rowHeight
        let panelH = headerH + bodyH + 8
        let halfPanel = panelH / 2
        let halfBar = barSize.height / 2
        switch direction {
        case .down:
            return CGPoint(x: barCentre.x, y: barCentre.y + halfBar + vGap + halfPanel)
        case .up:
            return CGPoint(x: barCentre.x, y: barCentre.y - halfBar - vGap - halfPanel)
        }
    }
}

/// One option row in the dropdown panel (item 2b) — a label + an on/off check. Monochrome: ON draws a filled
/// check disc, OFF a hollow ring (no hue). One tap flips it.
private struct DropdownRow: View {
    let label: String
    let on: Bool
    let height: CGFloat
    let glyphRotation: Angle
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(on ? Color.white : Color.white.opacity(0.10))
                        .overlay(Circle().stroke(.white.opacity(on ? 0 : 0.4), lineWidth: 1))
                    if on {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .rotationEffect(glyphRotation)
                    }
                }
                .frame(width: 22, height: 22)
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(on ? 0.92 : 0.55))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.dropdown.row")
        .accessibilityLabel("\(label), \(on ? "shown" : "hidden")")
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
