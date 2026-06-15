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
//   - FAN vs COMMIT ARE MUTUALLY EXCLUSIVE (the collapsed pill never does both at once):
//       * MULTI-TOOL surface (`tools.count > 1`): the COLLAPSED pill's only action is the FAN (press/long-press
//         opens the tray). Toggles then flip on a tap of a TRAY ITEM and finalizers commit by holding a TRAY
//         ITEM — so a hold-to-commit can never be interrupted by the fan long-press (the collapsed pill carries
//         no hold gesture; only the tray slot does).
//       * SINGLE-TOOL surface (`tools.count == 1`): the pill IS the tool directly — tap-flip a toggle or
//         hold-to-commit a finalizer ON THE PILL, with NO fan gesture attached (nothing to fan to).
//     Either way a TAP can never fire a finalizer (the destructive guard holds on both the pill and the tray).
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

    /// A SINGLE-tool surface: the pill IS that tool directly (tap-flip / hold-to-commit on the pill itself) with
    /// NO fan. A MULTI-tool surface fans instead (the collapsed pill only opens the tray; the tools live there).
    /// This is the structural split that makes FAN and COMMIT mutually exclusive on the collapsed pill — a
    /// multi-tool pill carries no hold gesture to be interrupted by the fan, and a single-tool pill has no fan.
    private var isSingleTool: Bool { tools.count == 1 }

    /// The kind the COLLAPSED pill's primary gesture drives, or nil for "no primary gesture on the pill". Only a
    /// single-tool surface drives a tool from the pill itself (and only while not fanned — it can't fan anyway);
    /// a multi-tool surface returns nil so the collapsed pill carries no tap/hold (the FAN owns its press). This
    /// is what stops the fan long-press from interrupting a hold-to-commit: on a multi-tool pill there is no hold
    /// on the collapsed body to interrupt; the hold lives on the fanned tray slot.
    private var collapsedPrimaryKind: PillTool.Kind? {
        guard isSingleTool, !fanned else { return nil }
        return primaryTool?.kind
    }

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
        //
        // NO `onChange(of: surface)` reset here (removed — Fix 4b): the host mounts this view with `.id(surface)`,
        // so a surface change REMINTS a fresh `FloatingToolPill` (all `@State` reinitialised: no in-flight hold,
        // no fan, `dimmed = true`) rather than mutating this instance. A stored-property change to `surface`
        // therefore never occurs on a live instance, so the old reset handler could never fire — `.onAppear`
        // below re-arms the dim for the new surface's restored rest, which is the only thing that was needed.
        .onAppear { scheduleDim() }
    }

    // MARK: the pill button (identity + state cue + ring + gestures)

    private var pillButton: some View {
        ZStack {
            // The resting body: a translucent dark disc with the sliders identity glyph, monochrome.
            Circle()
                .fill(.black.opacity(0.55))
                .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))

            // The hold-to-commit RING sweep (single accent, no colour-coding). Trims 0 -> 1 as the hold fills;
            // releasing before full cancels and the ring resets. ONLY on a SINGLE-tool pill — a multi-tool hold
            // happens on the FANNED TRAY SLOT, which draws its own ring (so the collapsed pill stays a plain
            // fan handle and the ring never double-renders).
            if isSingleTool, holdingToolID != nil {
                Circle()
                    .trim(from: 0, to: holdProgress)
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(2)
            }

            // The identity + (single-tool only) the primary tool's swipe glyph + the on/off state cue. On a
            // multi-tool surface the collapsed pill is just the fan handle (the stable sliders identity), so the
            // per-tool swipe glyph / state cue belong to the TRAY SLOTS, not the pill.
            VStack(spacing: 1) {
                Image(systemName: PillIdentity.glyph)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white)
                if isSingleTool, let swipe = primaryTool?.swipeGlyph {
                    // The up/down swipe indicator next to SHRED (up = discard) / DEVELOP (down = finish). Only
                    // these two carry it; toggles pass `swipeGlyph == nil` so nothing is drawn.
                    Image(systemName: swipe)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            // The toggle STATE CUE: a small dot, FILLED when the primary toggle is ON, hollow when OFF. A
            // monochrome on/off cue layered on the stable sliders identity — never a colour change. Single-tool
            // only (a multi-tool pill's per-tool state lives on the tray slots).
            .overlay(alignment: .topTrailing) { stateCue }

            // The hold cue ("shred 7?" / "develop 3?") floats just inside the pill while a finalizer is held.
            // Single-tool only (the multi-tool hold + its cue live on the tray slot).
            if isSingleTool, let id = holdingToolID, let cue = tools.first(where: { $0.id == id })?.holdCue {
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
        // PRIMARY GESTURE on the COLLAPSED pill — ONLY on a SINGLE-tool surface (`collapsedPrimaryKind` is nil
        // for a multi-tool surface, which attaches nothing here so the FAN below owns the press). This is the
        // structural half of FAN-vs-COMMIT exclusivity: a multi-tool pill carries no hold to be interrupted.
        .modifier(PrimaryGestureModifier(
            kind: collapsedPrimaryKind,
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
        // FAN long-press — ONLY on a MULTI-tool surface (single-tool has nothing to fan to, and attaching the
        // fan there would fight the pill's own tap/hold). The OTHER half of FAN-vs-COMMIT exclusivity: the
        // collapsed multi-tool pill has no hold gesture for this long-press to pop the tray during.
        .simultaneousGesture(fanGesture, including: isSingleTool ? .subviews : .all)
        .animation(.easeOut(duration: 0.18), value: dimmed)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: restingCenter)
    }

    @ViewBuilder private var stateCue: some View {
        // Single-tool only: the collapsed multi-tool pill is a fan handle, so per-tool state lives on the tray.
        if isSingleTool, let primary = primaryTool, primary.kind == .toggle {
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

    /// PRESS or LONG-PRESS to fan out the tray — ONLY on a MULTI-tool surface (the host attaches this gesture
    /// only then, via `including:` above; the inner guard is belt-and-braces). On a multi-tool collapsed pill
    /// this is the pill's ONLY action: a quick tap OR a long-press opens the tray, and the tools (toggles +
    /// finalizers) live as tray slots that own their own tap/hold. Because the collapsed pill carries no hold
    /// gesture here, this can never interrupt a hold-to-commit (the commit happens on a tray slot, away from the
    /// pill body). A surface change / re-snap collapses it again. When already fanned a press is a no-op fan-keep
    /// (the tray slots, positioned away from the pill, take the real taps), and it re-arms the auto-collapse.
    private var fanGesture: some Gesture {
        let tapToFan = TapGesture().onEnded { fan() }
        let holdToFan = LongPressGesture(minimumDuration: fanLongPressDuration).onEnded { _ in fan() }
        return tapToFan.exclusively(before: holdToFan)
    }

    /// Open the fan tray (multi-tool surfaces only). Wakes a dimmed pill, sets `fanned`, and arms the
    /// auto-collapse. No-op on a single-tool surface (which never attaches `fanGesture`).
    private func fan() {
        guard tools.count > 1 else { return }
        if dimmed { wake() }
        fanned = true
        scheduleFanCollapse()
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
        // INERT FINALIZER cue (Fix 4a): a finalizer with nothing to act on (no kept frames / no undecided
        // negatives) reads DIMMED, and its hold no-ops in `startHold` — so the slot looks and behaves inert.
        let inert = (tool.kind == .holdToCommit) && !tool.isEnabled()
        return ZStack {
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
        .opacity(inert ? 0.35 : 1)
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
        // INERT FINALIZER (Fix 4a): a disabled finalizer (nothing to develop / no undecided to shred) starts no
        // hold at all — no ring fills, no cue shows, and a release can therefore never reach `HoldCommit` full.
        // The destructive commit is structurally unreachable when there's nothing to act on.
        guard tool.isEnabled() else { return }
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
