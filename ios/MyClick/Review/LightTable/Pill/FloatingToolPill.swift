// MyClick/Review/LightTable/Pill/FloatingToolPill.swift
//
// THE FLOATING TOOL PILL — a reusable, draggable, edge-snapping, auto-dimming overlay (AssistiveTouch-style)
// that floats ABOVE a surface's content/zoom transform, so it looks and behaves identically whether the
// surface is zoomed out or zoomed in (it never zooms / pans with the content). One implementation, used on
// three Light Table surfaces (strip / loupe-at-fit / loupe-zoomed) and component-ready for the viewfinder.
//
// CONTRACTS THIS VIEW HOLDS (each load-bearing):
//   - RENDER GATE: `tools.isEmpty -> EmptyView`. This is the structural answer to "no empty pill in the
//     viewfinder" — the viewfinder passes `[]` until a tool is registered, so nothing renders there today.
//   - GESTURE INDEPENDENCE: the drag is a `.highPriorityGesture` whose FIRST line guards
//     `pillRect.contains(value.startLocation)`. The pill owns a touch only when it STARTED inside the tight
//     `.contentShape(Circle())`; otherwise it passes through to the host's gesture set (the loupe pinch/pan,
//     the strip pan, the viewfinder tap-to-focus/pinch). A two-finger pinch starting nearby reliably misses.
//   - HOLD = DESTRUCTIVE ONLY: a single TAP can only flip a `.toggle`; a `.holdToCommit` finalizer commits
//     ONLY when the ring sweep reaches full (`HoldCommit.committed`). Release-early cancels; a surface change
//     mid-hold remints the pill (`.id(surface)` at the host) and resets the gesture (no action).
//   - DEVICE-TRUE GEOMETRY: snapping measures against the host's `safeFrame` (device-true, threaded from the
//     viewfinder root) in the host's NAMED coordinate space — never a nested GeometryReader (which lies on
//     device). The host reads/writes the persisted rest via the `restFor` / `onRestChanged` closures.
//   - MONOCHROME: a single accent (the app's `.tint`/white), no colour-coding. The on/off state cue is a
//     fill-vs-hollow ring, not a hue.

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
    /// Read the persisted rest for a surface (the host wires this to `AppSettings`).
    let restFor: (PillSurface) -> PillRest
    /// Persist a new rest for a surface after a snap (the host wires this to `AppSettings`).
    let onRestChanged: (PillSurface, PillRest) -> Void

    // MARK: feel constants (first pass — tunable on device)

    private let pillDiameter: CGFloat = 52
    private let snapMargin: CGFloat = 10
    private let holdCommitDuration: Double = 0.9   // press-and-hold time for a destructive finalizer
    private let dimDelay: Double = 2.0             // idle time before the snapped pill ghosts
    private let dimOpacity: Double = 0.34
    private let fanLongPressDuration: Double = 0.4

    private var pillSize: CGSize { CGSize(width: pillDiameter, height: pillDiameter) }

    // MARK: drag / dim state

    @State private var dragging = false
    @State private var dragTranslation: CGSize = .zero
    @State private var dimmed = true                // AssistiveTouch ghost when snapped + idle
    @State private var dimTask: Task<Void, Never>?

    // MARK: hold-to-commit state

    @State private var holdingToolID: String?
    @State private var holdProgress: CGFloat = 0
    @State private var holdTask: Task<Void, Never>?

    // MARK: fan-out tray state

    @State private var fanned = false
    @State private var fanCollapseTask: Task<Void, Never>?

    /// The pill's CENTRE in the host's coordinate space: the persisted rest resolved against the safe frame,
    /// plus the live drag translation. Pure resolution — the rest's pinned axis is recomputed from the edge.
    private var restingCenter: CGPoint {
        let base = PillSnap.resolve(restFor(surface), in: safeFrame, pillSize: pillSize, margin: snapMargin)
        return CGPoint(x: base.x + dragTranslation.width, y: base.y + dragTranslation.height)
    }

    /// The pill's CURRENT rect in the host's coordinate space — used by the drag's start-inside guard so the
    /// pill owns a touch only when it started inside this tight circle.
    private var pillRect: CGRect {
        let c = restingCenter
        return CGRect(x: c.x - pillDiameter / 2, y: c.y - pillDiameter / 2, width: pillDiameter, height: pillDiameter)
    }

    /// The single primary tool a tap flips (toggle) or a hold commits (finalizer) when the pill is NOT fanned.
    /// The first tool registered is the primary; the rest live in the fan-out tray.
    private var primaryTool: PillTool? { tools.first }

    var body: some View {
        // THE RENDER GATE: surfaces with no tools render nothing at all (no empty chip). This is what keeps
        // the viewfinder pill invisible until a tool is registered there — a one-line future change.
        if tools.isEmpty {
            EmptyView()
        } else {
            pillBody
        }
    }

    private var pillBody: some View {
        ZStack {
            if fanned, tools.count > 1 {
                fanTray
            }
            pillButton
                .position(restingCenter)
        }
        // The whole overlay never blocks the host where the pill is not — only the pill's own circle (and the
        // tray slots) take touches; everything else falls through. `allowsHitTesting` stays true so the pill's
        // own gestures fire, but the pill is a small circle so the rest of the surface is untouched.
        .onAppear { scheduleDim() }
        .onChange(of: surface) { _, _ in
            // A surface change remints this view at the host (`.id(surface)`), but guard anyway: reset any
            // in-flight hold / fan and re-arm the dim for the new surface's restored rest.
            cancelHold()
            collapseFan()
            dragTranslation = .zero
            dimmed = true
            scheduleDim()
        }
    }

    // MARK: the pill button (identity + state cue + ring + gestures)

    private var pillButton: some View {
        ZStack {
            // The resting body: a translucent dark disc with the sliders identity glyph, monochrome.
            Circle()
                .fill(.black.opacity(0.55))
                .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))

            // The hold-to-commit RING sweep (single accent, no colour-coding). Trims 0 -> 1 as the hold fills;
            // releasing before full cancels and the ring resets.
            if holdingToolID != nil {
                Circle()
                    .trim(from: 0, to: holdProgress)
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(2)
            }

            // The identity + the primary tool's swipe glyph + the on/off state cue.
            VStack(spacing: 1) {
                Image(systemName: PillIdentity.glyph)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white)
                if let swipe = primaryTool?.swipeGlyph {
                    // The up/down swipe indicator next to SHRED (up = discard) / DEVELOP (down = finish). Only
                    // these two carry it; toggles pass `swipeGlyph == nil` so nothing is drawn.
                    Image(systemName: swipe)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            // The toggle STATE CUE: a small dot, FILLED when the primary toggle is ON, hollow when OFF. A
            // monochrome on/off cue layered on the stable sliders identity — never a colour change.
            .overlay(alignment: .topTrailing) { stateCue }

            // The hold cue ("shred 7?" / "develop 3?") floats just inside the pill while a finalizer is held.
            if let id = holdingToolID, let cue = tools.first(where: { $0.id == id })?.holdCue {
                Text(cue)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: Capsule())
                    .offset(y: pillDiameter / 2 + 12)
                    .fixedSize()
            }
        }
        .frame(width: pillDiameter, height: pillDiameter)
        .contentShape(Circle())          // TIGHT hit shape — a pinch starting nearby misses the pill
        .opacity(dimmed && !dragging ? dimOpacity : 1)
        .modifier(PrimaryGestureModifier(
            kind: (fanned ? nil : primaryTool?.kind),
            tool: primaryTool,
            dimmed: dimmed,
            onWake: { wake() },
            onToggle: { tool in
                guard PillTapDispatch.activatesOnTap(kind: tool.kind) else { return }
                tool.activate(); scheduleDim()
            },
            onHoldChanged: { tool in
                if dimmed { wake(); return }
                guard holdingToolID == nil else { return }
                startHold(tool)
            },
            onHoldEnded: { tool in finishHold(tool) }
        ))
        .highPriorityGesture(dragGesture)
        .simultaneousGesture(fanGesture)
        .animation(.easeOut(duration: 0.18), value: dimmed)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: restingCenter)
    }

    @ViewBuilder private var stateCue: some View {
        if let primary = primaryTool, primary.kind == .toggle {
            Circle()
                .fill(primary.isOn() ? Color.white : Color.clear)
                .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1))
                .frame(width: 9, height: 9)
                .offset(x: 2, y: -2)
        }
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
                onRestChanged(surface, rest)
                // The resolved rest now equals the snapped point, so clear the live translation (no jump).
                dragTranslation = .zero
                scheduleDim()
            }
    }

    /// LONG-PRESS to fan out the tray (only when there is more than one tool). A simultaneous gesture so it
    /// doesn't fight the tap / hold; it sets `fanned` and arms an auto-collapse.
    private var fanGesture: some Gesture {
        LongPressGesture(minimumDuration: fanLongPressDuration)
            .onEnded { _ in
                guard tools.count > 1 else { return }
                if dimmed { wake() }
                fanned = true
                scheduleFanCollapse()
            }
    }

    // MARK: the fan-out tray

    /// A small vertical tray of the tools, laid out from the pill toward screen-centre (away from the snapped
    /// edge). Each slot shows the tool's glyph; tapping a toggle flips it, pressing-and-holding a finalizer
    /// commits it. The primary still flips on a plain tap of the pill when collapsed.
    private var fanTray: some View {
        let edge = restFor(surface).edge
        let c = restingCenter
        // Lay the tray out perpendicular-to / away-from the snapped edge so it never spills off-screen.
        return VStack(spacing: 8) {
            ForEach(tools) { tool in
                traySlot(tool)
            }
        }
        .padding(8)
        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 18))
        .position(trayPosition(center: c, edge: edge))
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }

    private func trayPosition(center c: CGPoint, edge: PillEdge) -> CGPoint {
        let offset: CGFloat = 86
        switch edge {
        case .leading:  return CGPoint(x: c.x + offset, y: c.y)
        case .trailing: return CGPoint(x: c.x - offset, y: c.y)
        case .top:      return CGPoint(x: c.x, y: c.y + offset)
        case .bottom:   return CGPoint(x: c.x, y: c.y - offset)
        }
    }

    private func traySlot(_ tool: PillTool) -> some View {
        ZStack {
            Circle().fill(.black.opacity(0.6))
                .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))
            Image(systemName: tool.glyph)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white)
            if tool.kind == .holdToCommit, holdingToolID == tool.id {
                Circle()
                    .trim(from: 0, to: holdProgress)
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(2)
            }
        }
        .frame(width: 42, height: 42)
        .overlay(alignment: .topTrailing) {
            if tool.kind == .toggle {
                Circle().fill(tool.isOn() ? Color.white : Color.clear)
                    .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1))
                    .frame(width: 8, height: 8).offset(x: 1, y: -1)
            }
        }
        .contentShape(Circle())
        .modifier(PrimaryGestureModifier(
            kind: tool.kind,
            tool: tool,
            dimmed: false,                  // tray slots are always awake (the fan undimmed the pill)
            onWake: {},
            onToggle: { t in t.activate(); scheduleFanCollapse() },
            onHoldChanged: { t in
                guard holdingToolID == nil else { return }
                startHold(t)
            },
            onHoldEnded: { t in finishHold(t); scheduleFanCollapse() }
        ))
    }

    // MARK: hold lifecycle

    private func startHold(_ tool: PillTool) {
        holdingToolID = tool.id
        holdProgress = 0
        cancelDim()
        holdTask?.cancel()
        holdTask = Task { @MainActor in
            let steps = 30
            let stepNanos = UInt64(holdCommitDuration / Double(steps) * 1_000_000_000)
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: stepNanos)
                if Task.isCancelled { return }
                withAnimation(.linear(duration: holdCommitDuration / Double(steps))) {
                    holdProgress = CGFloat(i) / CGFloat(steps)
                }
            }
        }
    }

    /// Release: commit ONLY if the ring reached full (`HoldCommit.committed`); otherwise cancel. Either way
    /// the hold state is torn down.
    private func finishHold(_ tool: PillTool) {
        let committed = HoldCommit.committed(progress: holdProgress)
        cancelHold()
        if committed { tool.activate() }
        scheduleDim()
    }

    private func cancelHold() {
        holdTask?.cancel()
        holdTask = nil
        holdingToolID = nil
        holdProgress = 0
    }

    // MARK: dim + fan lifecycle

    private func wake() {
        dimmed = false
        scheduleDim()
    }

    private func scheduleDim() {
        cancelDim()
        dimTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(dimDelay * 1_000_000_000))
            if Task.isCancelled { return }
            guard !dragging, holdingToolID == nil, !fanned else { return }
            withAnimation { dimmed = true }
        }
    }

    private func cancelDim() {
        dimTask?.cancel()
        dimTask = nil
    }

    private func scheduleFanCollapse() {
        fanCollapseTask?.cancel()
        fanCollapseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if Task.isCancelled { return }
            collapseFan()
        }
    }

    private func collapseFan() {
        fanCollapseTask?.cancel()
        fanCollapseTask = nil
        withAnimation { fanned = false }
        scheduleDim()
    }
}

/// Attaches the right gesture to a pill / tray-slot body based on a tool's `Kind`, chosen at the modifier
/// level so no gesture type-erasure is needed. A `.toggle` gets a wake-or-flip TAP; a `.holdToCommit` gets a
/// press-and-hold that drives the ring and commits ONLY at full (release-early cancels). A `nil` kind (the
/// pill is fanned, or there is no primary) attaches nothing — the tray slots own their own gestures then.
///
/// HOLD = DESTRUCTIVE ONLY is enforced here structurally: only `.holdToCommit` reaches the hold path, and the
/// commit fires only from `onHoldEnded` at full ring; a `.toggle` can never start a hold.
private struct PrimaryGestureModifier: ViewModifier {
    let kind: PillTool.Kind?
    let tool: PillTool?
    let dimmed: Bool
    let onWake: () -> Void
    let onToggle: (PillTool) -> Void
    let onHoldChanged: (PillTool) -> Void
    let onHoldEnded: (PillTool) -> Void

    func body(content: Content) -> some View {
        switch kind {
        case .toggle:
            content.gesture(TapGesture().onEnded {
                guard let tool else { return }
                if dimmed { onWake(); return }
                onToggle(tool)
            })
        case .holdToCommit:
            content.gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard let tool else { return }
                    if dimmed { onWake(); return }
                    onHoldChanged(tool)
                }
                .onEnded { _ in
                    guard let tool else { return }
                    onHoldEnded(tool)
                })
        case .none:
            content
        }
    }
}
