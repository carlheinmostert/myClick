// MyClick/Review/LightTable/Pill/FloatingToolPill.swift
//
// THE FLOATING TOOL PILL — a reusable, draggable, edge-snapping, auto-dimming overlay (AssistiveTouch-style)
// that floats ABOVE a surface's content/zoom transform, so it looks and behaves identically whether the
// surface is zoomed out or zoomed in (it never zooms / pans with the content). One implementation, used on
// three Light Table surfaces (strip / loupe-at-fit / loupe-zoomed) AND the viewfinder.
//
// THE PILL IS A TRIGGER, NOT A TRAY. A TAP opens the TOOL CARD (`ToolCard`) — an Apple-Camera-style panel that
// rises from the bottom with labelled toggles + gated actions. A DRAG still repositions the pill (the existing
// snap / persist behaviour, unchanged). While the card is open the pill fades out and returns on close. The
// pill's glyph carries a subtle chevron-up to telegraph "tapping me opens a panel". This REPLACES the old
// fan-out tray (a cramped vertical stack of bare glyphs) and the per-tool hold-to-commit on the pill body.
//
// CONTRACTS THIS VIEW HOLDS (each load-bearing):
//   - RENDER GATE: `tools.isEmpty -> EmptyView`. A surface with no tools renders nothing (no empty chip).
//   - GESTURE INDEPENDENCE: the drag is a `.highPriorityGesture` whose FIRST line guards
//     `pillRect.contains(value.startLocation)`. The pill owns a touch only when it STARTED inside the tight
//     `.contentShape(Circle())`; otherwise it passes through to the host's gesture set (the loupe pinch/pan,
//     the strip pan, the viewfinder tap-to-focus/pinch). A two-finger pinch starting nearby reliably misses.
//   - TAP = OPEN, DRAG = MOVE: a tap on the pill opens the card; a drag past the threshold repositions + snaps.
//     The two never fight — the tap fires only `.onEnded` with no drag, the drag claims the touch past 8pt.
//   - ARM-CONFIRM IS THE ONLY DESTRUCTIVE PATH: a card ACTION (develop-all / delete-all) arms on a tap and
//     fires ONLY on a second tap within the ~3s window (`ActionGate`). Only ONE action is armed at a time;
//     arming another, tapping any toggle, or closing the card all disarm. The action NEVER fires on its own.
//   - DEVICE-TRUE GEOMETRY: snapping measures against the host's `safeFrame` (device-true, threaded from the
//     host root) in the host's NAMED coordinate space — never a nested GeometryReader (which lies on device).
//   - MONOCHROME: a single accent (white), no colour-coding. "On" / "armed" reads as a fill + ring, not a hue.

import SwiftUI

struct FloatingToolPill: View {
    /// Which surface this instance serves (drives the persisted rest key + the host's tool registration).
    let surface: PillSurface
    /// The tools this surface vends. EMPTY -> the pill renders nothing (the no-empty-viewfinder-pill contract).
    let tools: [PillTool]
    /// The DEVICE-TRUE safe frame, threaded from the host's root capture (never a nested-reader lie). The pill
    /// snaps + resolves its rest inside this rect, in `coordinateSpaceName`.
    let safeFrame: CGRect
    /// The host's NAMED coordinate space the pill measures its own rect + drag start against (the loupe's
    /// `loupeContainer`, the table's `tablePillSpace`, the viewfinder's `viewfinderPillSpace`).
    let coordinateSpaceName: String
    /// Read the persisted rest for a surface IN A GIVEN ORIENTATION (item 13) — the host wires this to
    /// `AppSettings`. Orientation is threaded so portrait + landscape keep independent positions.
    let restFor: (PillSurface, PillOrientation) -> PillRest
    /// Persist a new rest for a surface IN A GIVEN ORIENTATION after a snap (item 13) — the host wires this to
    /// `AppSettings`.
    let onRestChanged: (PillSurface, PillOrientation, PillRest) -> Void
    /// The device-orientation glyph counter-rotation, threaded into the card so its tile glyphs (and the pill's
    /// own chevron) stay upright in landscape. Defaults to none for callers that don't thread it (previews/rigs).
    var glyphRotation: Angle = .zero

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: feel constants (first pass — tunable on device)

    private let pillDiameter: CGFloat = 52
    private let snapMargin: CGFloat = 10
    private let dimDelay: Double = 2.0             // idle time before the snapped pill ghosts
    private let dimOpacity: Double = 0.34

    private var pillSize: CGSize { CGSize(width: pillDiameter, height: pillDiameter) }

    // MARK: drag / dim state

    @State private var dragging = false
    @State private var dragTranslation: CGSize = .zero
    @State private var dimmed = true                // AssistiveTouch ghost when snapped + idle
    @State private var dimTask: Task<Void, Never>?

    // MARK: card + arm-confirm state

    /// Whether the tool card is open. A tap on the pill opens it; the scrim / handle / a fired-or-cancelled
    /// action closes it. While open the pill fades out (`cardOpen` drives the opacity) and returns on close.
    @State private var cardOpen = false
    /// The single currently-armed action's id, or nil. The arm-confirm gate's single-arm rule lives here: only
    /// one tile is ever armed; arming another, tapping a toggle, or closing the card clears it (`disarm`).
    @State private var armedActionID: String?
    /// The armed action's countdown ring fraction (0 -> 1). Driven by `armTask` over `ActionGate.armWindowSeconds`;
    /// pinned to 1 immediately under reduce-motion (a static full ring). 0 at rest.
    @State private var armProgress: CGFloat = 0
    @State private var armTask: Task<Void, Never>?

    /// The CURRENT device orientation (item 13), derived purely from the device-true `safeFrame` shape (never
    /// `UIDevice.orientation`, which lies during transitions / face-up). Drives which per-orientation rest the
    /// pill reads + writes, so portrait and landscape positions stay independent.
    private var orientation: PillOrientation { PillOrientation.from(safeFrame: safeFrame) }

    /// The pill's CENTRE in the host's coordinate space: the persisted rest (for this surface AND orientation)
    /// resolved against the safe frame, plus the live drag translation. Pure resolution — the rest's pinned axis
    /// is recomputed from the edge.
    private var restingCenter: CGPoint {
        let base = PillSnap.resolve(restFor(surface, orientation), in: safeFrame, pillSize: pillSize, margin: snapMargin)
        return CGPoint(x: base.x + dragTranslation.width, y: base.y + dragTranslation.height)
    }

    /// The pill's CURRENT rect in the host's coordinate space — used by the drag's start-inside guard so the
    /// pill owns a touch only when it started inside this tight circle.
    private var pillRect: CGRect {
        let c = restingCenter
        return CGRect(x: c.x - pillDiameter / 2, y: c.y - pillDiameter / 2, width: pillDiameter, height: pillDiameter)
    }

    var body: some View {
        // THE RENDER GATE: surfaces with no tools render nothing at all (no empty chip).
        if tools.isEmpty {
            EmptyView()
        } else {
            pillBody
        }
    }

    private var pillBody: some View {
        ZStack {
            pillButton
                .position(restingCenter)
                // The pill fades out while the card is open and returns on close. It also still ghost-dims when
                // snapped + idle (the AssistiveTouch behaviour); the card-open fade wins (lower opacity) so the
                // pill never peeks through its own card.
                .opacity(cardOpen ? 0 : (dimmed && !dragging ? dimOpacity : 1))
                .allowsHitTesting(!cardOpen)        // while the card owns the screen, the pill takes no touches

            // THE TOOL CARD — rises from the bottom on a pill tap. Covers the whole surface (its scrim dims the
            // rest); dismissing it closes the card and disarms any armed action. One card, both surfaces.
            if cardOpen {
                ToolCard(
                    surface: surface,
                    tools: tools,
                    glyphRotation: glyphRotation,
                    armedActionID: armedActionID,
                    armProgress: armProgress,
                    reduceMotion: reduceMotion,
                    onToggleTap: { tool in handleToggleTap(tool) },
                    onActionTap: { tool in handleActionTap(tool) },
                    onDismiss: { closeCard() }
                )
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: cardOpen)
        // NO `onChange(of: surface)` reset: the host mounts this view with `.id(surface)`, so a surface change
        // REMINTS a fresh `FloatingToolPill` (all `@State` reinitialised). `.onAppear` re-arms the dim.
        .onAppear { scheduleDim() }
    }

    // MARK: the pill button (identity + chevron-up + gestures)

    private var pillButton: some View {
        ZStack {
            // The resting body: a translucent dark disc, monochrome.
            Circle()
                .fill(.black.opacity(0.55))
                .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))

            // The identity glyph (sliders / adjustments) with a subtle CHEVRON-UP above it telegraphing "opens
            // a panel". Both counter-rotate by `glyphRotation` so they stay upright in landscape, like the HUD.
            VStack(spacing: 0) {
                Image(systemName: PillIdentity.chevronGlyph)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.bottom, 1)
                Image(systemName: PillIdentity.glyph)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
            }
            .rotationEffect(glyphRotation)
            .animation(.easeInOut(duration: 0.25), value: glyphRotation)
        }
        .frame(width: pillDiameter, height: pillDiameter)
        .contentShape(Circle())          // TIGHT hit shape — a pinch starting nearby misses the pill
        // A TAP opens the card — ALWAYS, even from the dimmed/ghost rest (item 2: no wake-step, one tap opens).
        // The drag below claims the touch past 8pt, so a deliberate reposition never trips this tap.
        .onTapGesture { handlePillTap() }
        .highPriorityGesture(dragGesture)
        .animation(.easeOut(duration: 0.18), value: dimmed)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: restingCenter)
        .accessibilityIdentifier("toolpill.\(surface.rawValue)")
        .accessibilityLabel("Open tools")
    }

    // MARK: gestures

    /// The DRAG: reposition + edge-snap + re-dim. `.highPriorityGesture`, but its FIRST line guards that the
    /// drag STARTED inside the pill — otherwise it returns and the touch falls through to the host (loupe pinch
    /// / strip pan / viewfinder focus). This geometric gate, not gesture priority alone, is what keeps the pill
    /// from starving the surface's own gestures.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(coordinateSpaceName))
            .onChanged { value in
                guard dragging || pillRect.contains(value.startLocation) else { return }
                dragging = true
                dimmed = false
                cancelDim()
                dragTranslation = value.translation
            }
            .onEnded { value in
                guard dragging else { return }
                dragging = false
                let released = CGPoint(x: value.startLocation.x + value.translation.width,
                                       y: value.startLocation.y + value.translation.height)
                let snapped = PillSnap.snap(point: released, in: safeFrame, pillSize: pillSize, margin: snapMargin)
                let rest = PillSnap.normalize(point: snapped.point, edge: snapped.edge, in: safeFrame)
                onRestChanged(surface, orientation, rest)
                // The resolved rest now equals the snapped point, so clear the live translation (no jump).
                dragTranslation = .zero
                scheduleDim()
            }
    }

    // MARK: card lifecycle

    /// A tap on the pill ALWAYS opens the card (item 2 — the wake-step is killed). The pill still auto-dims to a
    /// ghost when idle, but the dim is now PURELY COSMETIC: a single tap opens the card regardless of the dim
    /// state, so the user never pays a tap just to un-ghost it. (Previously a dimmed pill ate the first tap to
    /// "wake"; that two-tap-to-open behaviour is gone.)
    private func handlePillTap() {
        openCard()
    }

    private func openCard() {
        cancelDim()
        cardOpen = true
    }

    /// Close the card and DISARM any armed action (closing the card is one of the three disarm triggers).
    private func closeCard() {
        disarm()
        cardOpen = false
        scheduleDim()
    }

    // MARK: card tool dispatch

    /// A toggle tile was tapped: flip it LIVE and DISARM any armed action (tapping a toggle is a disarm trigger
    /// — the spec). The card stays open so the user can flip several toggles in a row.
    private func handleToggleTap(_ tool: PillTool) {
        guard PillTapDispatch.activatesOnTap(kind: tool.kind) else { return }
        disarm()
        tool.activate()
    }

    /// An action tile was tapped: run the pure arm-confirm gate. First tap ARMS (with a light haptic + a racing
    /// ring); a second tap on the SAME armed tile CONFIRMS (firm haptic, runs the action, closes the card); a
    /// tap on a DIFFERENT action arms it instead (single-arm — the prior one disarms). A disabled action is inert.
    private func handleActionTap(_ tool: PillTool) {
        // A SAFE, reversible action (Keep all — moves prints onto the on-device drying line, undoable, never a
        // leak) fires on a SINGLE tap with no arm step. Only destructive / leak-crossing actions earn the gate.
        if !tool.requiresConfirm {
            guard tool.isEnabled() else { return }
            disarm()                    // tapping any action also clears a different armed tile
            Haptics.keepLanded()        // the soft "kept" haptic, not the firm destructive confirm
            tool.activate()
            closeCard()                 // the bulk keep ran; fold the card away so the table shows the result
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
            Haptics.shutter()           // the firmer "it ran" confirm haptic (the app's existing seam)
            tool.activate()
            closeCard()                 // the action ran; fold the card away
        }
    }

    /// ARM an action: it becomes the single armed tile, a light haptic fires, and the ring races a ~3s
    /// countdown. Under reduce-motion the ring is pinned FULL (static, no sweep) — the fill + hint carry the
    /// signal. The window elapsing auto-DISARMS (it fires NOTHING — only the confirm tap fires).
    private func arm(_ tool: PillTool) {
        disarm()                        // single-arm: clear any prior armed tile + its timer
        armedActionID = tool.id
        Haptics.tap()                   // the light "armed" haptic (the app's existing seam)
        if reduceMotion {
            // Reduce-motion: no sweep — show the ring static-full and just run the disarm timeout silently.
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
            // The window elapsed with no confirm tap: auto-disarm. Fires nothing.
            if !Task.isCancelled { disarm() }
        }
    }

    /// Tear down the armed state + its timer. Called on confirm, on the window elapsing, on arming another, on
    /// a toggle tap, and on closing the card — every disarm trigger routes here.
    private func disarm() {
        armTask?.cancel()
        armTask = nil
        armedActionID = nil
        armProgress = 0
    }

    // MARK: dim lifecycle

    private func scheduleDim() {
        cancelDim()
        dimTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(dimDelay * 1_000_000_000))
            if Task.isCancelled { return }
            guard !dragging, !cardOpen else { return }
            withAnimation { dimmed = true }
        }
    }

    private func cancelDim() {
        dimTask?.cancel()
        dimTask = nil
    }
}
