// MyClick/Review/LightTable/Pill/FloatingToolPill.swift
//
// THE MERGED TOOLBAR (item A) — the old always-on status HUD and the lone draggable tool pill, fused into ONE
// free-floating horizontal bar used identically on the viewfinder and all three Light Table surfaces.
//
// LAYOUT, left to right:
//   [ status toggles ] | [ tool button ] [ drag grip ]
//   - STATUS TOGGLES (left): the surface's toggle set (mic / manual-obscure / face-markers), each a small chip
//     that is now CLICKABLE — a tap flips it IN PLACE (no card needed). They are BOTH the status indicators
//     (the old HUD's job) AND the quick shortcuts. They render the toggle's small SF Symbol (the rich custom
//     glyph stays on the card), inverted when on (the monochrome on/off rule), counter-rotated in landscape.
//   - TOOL BUTTON (right): the sliders glyph with a chevron-up — a tap opens the TOOL CARD (the "teacher": the
//     same labelled toggles WITH descriptions, plus the gated Keep-all / Shred-all actions). The bar is the
//     shortcut; the card is the instructive long form. Not redundancy.
//   - DRAG GRIP (far right): two short bowed bars echoing the round tool button's curve — the ONLY draggable
//     part of the bar. Dragging the toggles or the tool button never moves the bar (they're tap targets); only
//     the grip repositions it.
//
// FREE FLOAT (Carl): the bar drops wherever you leave it — it does NOT edge-snap any more — clamped only so it
// stays fully on-screen, and kept clear of the shutter / power bands by the host's `safeFrame` (already inset).
// It DEFAULTS to top-centre and remembers its position PER SURFACE and PER ORIENTATION (portrait + landscape
// keep independent rests). The geometry is the pure `PillFloat` round-trip; positions are measured against the
// host's DEVICE-TRUE `safeFrame` in the host's named coordinate space (never a nested-reader lie).
//
// CONTRACTS (each load-bearing):
//   - RENDER GATE: `tools.isEmpty -> EmptyView` (a surface with no tools shows nothing).
//   - TAP = TOGGLE / OPEN, DRAG = MOVE: toggle chips flip on tap; the tool button opens the card; only the grip
//     drags. The drag gesture lives on the grip view, so it can never steal a toggle/tool tap.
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: feel constants (first pass — tunable on device)

    private let barHeight: CGFloat = 46
    private let toggleChip: CGFloat = 34
    private let toolButtonSize: CGFloat = 40
    private let gripWidth: CGFloat = 20
    private let barSpacing: CGFloat = 7
    private let hPad: CGFloat = 10
    private let dropMargin: CGFloat = 4    // small, so the bar can sit nearly flush to any screen edge (AH3)

    // MARK: drag + card state

    /// The bar's absolute centre WHILE dragging (nil at rest). Set on the grip drag; cleared + persisted on drop.
    @State private var dragCentre: CGPoint?
    /// The resolved centre captured on the drag's first tick, so each tick applies the cumulative translation
    /// to a fixed base (no per-tick compounding).
    @State private var dragStartBase: CGPoint = .zero

    /// Whether the tool card is open. The tool button opens it; the scrim / handle / a fired action closes it.
    @State private var cardOpen = false
    /// The single currently-armed action's id, or nil (single-arm lives here).
    @State private var armedActionID: String?
    /// The armed action's countdown ring fraction (0 -> 1); pinned to 1 under reduce-motion. 0 at rest.
    @State private var armProgress: CGFloat = 0
    @State private var armTask: Task<Void, Never>?

    private var toggleTools: [PillTool] { ToolCardSections.toggles(tools) }

    /// The CURRENT device orientation, derived purely from the device-true `safeFrame` shape.
    private var orientation: PillOrientation { PillOrientation.from(safeFrame: safeFrame) }

    /// The bar's on-screen size — its width grows with the number of toggle chips (1 on the viewfinder, 3 on the
    /// Light Table), so snapping/clamping measure the real footprint.
    private var barSize: CGSize {
        let n = CGFloat(toggleTools.count)
        let togglesW = n * toggleChip + max(0, n - 1) * barSpacing
        let dividerW: CGFloat = toggleTools.isEmpty ? 0 : (barSpacing + 1)
        let w = hPad + togglesW + dividerW + barSpacing + toolButtonSize + barSpacing + gripWidth + hPad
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
        if tools.isEmpty {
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
    }

    // MARK: the bar

    private var toolbarBar: some View {
        HStack(spacing: barSpacing) {
            ForEach(toggleTools) { tool in
                BarToggle(tool: tool, size: toggleChip, glyphRotation: glyphRotation) { handleBarToggle(tool) }
            }
            if !toggleTools.isEmpty {
                Rectangle()
                    .fill(.white.opacity(0.18))
                    .frame(width: 1, height: barHeight * 0.46)
            }
            toolButton
            dragGrip
        }
        .padding(.horizontal, hPad)
        .frame(height: barHeight)
        .background(
            Capsule()
                .fill(.black.opacity(0.62))
                .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
        )
        .fixedSize()
    }

    /// The tool button — the sliders glyph with a chevron-up telegraphing "opens a panel". A tap opens the card.
    private var toolButton: some View {
        Button { openCard() } label: {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.14))
                    .overlay(Circle().stroke(.white.opacity(0.30), lineWidth: 1))
                VStack(spacing: 0) {
                    Image(systemName: PillIdentity.glyph)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white)
                    Image(systemName: PillIdentity.chevronGlyph)   // points DOWN, below the glyph (AH2)
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .rotationEffect(glyphRotation)
            }
            .frame(width: toolButtonSize, height: toolButtonSize)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolpill.\(surface.rawValue)")
        .accessibilityLabel("Open tools")
    }

    /// The drag grip — two short bowed bars echoing the round tool button's curve (Carl's curvature motif). The
    /// ONLY draggable part of the bar; a generous hit slop makes it easy to grab.
    private var dragGrip: some View {
        GripBars()
            .stroke(.white.opacity(0.55), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            .frame(width: gripWidth, height: barHeight * 0.5)
            .rotationEffect(glyphRotation)
            .contentShape(Rectangle().inset(by: -10))
            .highPriorityGesture(dragGesture)
            .accessibilityLabel("Drag toolbar")
    }

    // MARK: gestures

    /// The grip DRAG: free-float reposition. Attached to the grip view, so it only fires when the touch starts
    /// on the grip — toggle chips + the tool button keep their taps. Tracks the finger 1:1 (clamped on-screen),
    /// and on drop normalizes + persists the centre for this surface + orientation.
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

/// Two short bowed bars — the drag grip — echoing the round tool button beside them (Carl's curvature motif).
/// Each bar bows toward the button on its left, so the grip reads as part of the same rounded family.
private struct GripBars: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let bow = rect.width * 0.26
        // The bars bow so their concave side faces LEFT, toward the round tool button beside them (AH2/AH1):
        // they read as ")) " hugging the button, not "(( " opening away from it. Ends on the left, control to
        // the right.
        for x in [rect.midX - 3.5, rect.midX + 3.5] {
            p.move(to: CGPoint(x: x - bow, y: rect.minY))
            p.addQuadCurve(to: CGPoint(x: x - bow, y: rect.maxY),
                           control: CGPoint(x: x + bow, y: rect.midY))
        }
        return p
    }
}
