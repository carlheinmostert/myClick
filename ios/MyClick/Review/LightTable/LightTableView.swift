import SwiftUI

/// The Light Table surface: a film-frame plate floating over a frosted live viewfinder, with 2-axis
/// keep/cut/page gestures, a light-switch that persists the table, a Develop action that prints the
/// keepers, and a shred-undo window.
///
/// SLICE 2 — motion choreography (first pass). The surface warms up in place (the outer cross-dissolve in
/// ViewfinderView dissolves the live feed into this surface like a bulb coming up to temperature; the
/// backlit glass warms in and the plate forms — fade + scale, no bottom-up slide), then plays the cut +
/// 16-strip shred (clipped to the plate edge), the grease-pencil keep mark drawing on, a paging slide, and
/// the switch-off warm-down. All physics gate behind Reduce Motion (cross-fade fallbacks). The model
/// (`LightTableSession`) is still the source of truth; this view owns only the ephemeral animation /
/// gesture / undo-timer state.
///
/// PLATE vs INSPECT. At rest the plate renders a STATIC `Image`, so the SwiftUI 2-axis drag (page /
/// keep / cut) owns the gesture cleanly — a full-screen `ZoomableImageView` (a `UIScrollView` with an
/// always-on triage pan) would otherwise swallow those drags. A pinch or double-tap on the plate enters
/// a full-screen INSPECT + manual face-fix overlay (`LightTableInspectEditor`) backed by the real
/// `ZoomableImageView` — native pinch/pan/double-tap, the trim drop, AND interactive marker editing
/// (add / select / move / resize / delete + reverse-detect-on-tap) re-obscured against the frame's
/// decrypted original and persisted via `session.applyFaceFix` on close. A Done control returns to the
/// table. This keeps both surfaces correct without the two gesture systems fighting.
struct LightTableView: View {
    @ObservedObject var session: LightTableSession
    let liveFrame: CGImage?                 // ViewfinderModel.displayImage, for the frosted backdrop
    let saver: PhotoSaving
    var onPowerOff: () -> Void              // the light switch: dismiss; the table persists

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    /// The frame currently open in the full-screen inspect overlay; nil at rest (on the table).
    @State private var inspecting: LightTableFrame?
    @State private var drag: CGSize = .zero
    /// The axis the current table drag is locked to. Once the dominant direction is clear (past a small
    /// threshold) the gesture commits to ONE straight axis for the rest of the drag — pure vertical
    /// (keep/shred) OR pure horizontal (page), never diagonal. Reset to `.none` on gesture end.
    @State private var dragAxis: DragAxis = .none
    @State private var pendingUndo: UUID?
    @State private var undoTask: Task<Void, Never>?

    private enum DragAxis { case none, horizontal, vertical }

    // Choreography state.
    @State private var activated = false            // beat 1: backlight + plate lift
    @State private var pageOffset: CGFloat = 0       // beat 4: paging slide
    @State private var shred: ShredState?            // beat 2: cut + 16-strip shred in flight
    @State private var keepProgress: Double = 0      // beat 3: grease-pencil draw-on
    @State private var keptFrameID: UUID?            // which frame keepProgress belongs to
    @State private var switchingOff = false          // beat 5: reverse-then-dismiss guard

    private let plateSize = CGSize(width: 320, height: 444)

    /// An in-flight shred: the frame being torn, its render, the 16 precomputed column crops, and the
    /// animated progress (0 → 1). `strips` is cropped once when the shred starts, not per animation tick.
    private struct ShredState: Equatable {
        let id: UUID
        let render: CGImage
        let strips: [CGImage?]
        var progress: Double
    }

    private var current: LightTableFrame? { frame(at: session.currentIndex) }

    /// A frame at an absolute index in the visible strip, or nil when out of range (so the filmstrip can
    /// ask for prev/next and get nothing past the ends — no neighbour peeks there).
    private func frame(at index: Int) -> LightTableFrame? {
        let f = session.visibleFrames
        guard index >= 0, index < f.count else { return nil }
        return f[index]
    }

    /// The width of the black film-line between negatives, and the centre-to-centre step between plates.
    /// The plate stays ~320pt wide so the neighbours peek at the wider screen edges (issue #153).
    private let filmGap: CGFloat = 10
    private var pageStep: CGFloat { plateSize.width + filmGap }

    /// The live horizontal offset of the whole strip: the committed inter-page slide (`pageOffset`) plus
    /// the in-flight horizontal drag. Vertical drag never moves the strip — only the centred frame.
    private var stripOffsetX: CGFloat {
        pageOffset + (dragAxis == .horizontal ? drag.width : 0)
    }

    var body: some View {
        ZStack {
            FrostedViewfinderBackdrop(frame: liveFrame)
                // Beat 1 + 5: the backlit glass ramps in first / dims on switch-off. A subtle warm bloom
                // (extra brightness as it forms, settling back) reads as the bulb coming up to temperature.
                .opacity(activated ? 1 : 0)
                .brightness(activated ? 0 : 0.12)

            if current != nil {
                filmstrip
                    // The outer cross-dissolve (ViewfinderView) IS the warm-up now; the strip just FORMS in
                    // place — a gentle fade + scale settle, with NO vertical "lift from the bottom" slide.
                    .scaleEffect(activated ? 1 : 0.92)
                    .opacity(activated ? 1 : 0)
                    .gesture(dragGesture)
            } else {
                emptyState
            }

            controls
            if let id = pendingUndo { undoBar(id) }
            if let message = session.lastError { errorBanner(message) }

            if let frame = inspecting { inspectOverlay(frame) }
        }
        .onAppear {
            try? session.load()
            playActivation()
        }
        // Persist a deferred (undo-window) shred before the app backgrounds — otherwise a quick kill
        // loses the crypto-shred and the photo reappears on relaunch.
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { commitPendingShred() }
        }
        // The light switch — icon only, pinned in the safe area at top-left so it can never tuck behind
        // the status bar / Dynamic Island. Tapping it switches off; the table persists.
        .safeAreaInset(edge: .top, alignment: .leading, spacing: 0) {
            Button(action: switchOff) {
                Image(systemName: "power")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(.black.opacity(0.5), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1))
            }
            .padding(.leading, 18)
            .padding(.top, 6)
            .opacity(activated ? 1 : 0)
        }
    }

    // MARK: the filmstrip (a continuous strip of negatives — prev / current / next peek at the edges)

    /// The strip reads as one continuous reel: the centred plate plus its neighbours, separated by black
    /// film-lines, so the edge of the prev/next negative peeks in at the screen margins and it's obviously
    /// scrollable (issue #153). Three plates in an HStack offset by the horizontal paging drag; the centred
    /// plate alone carries the vertical keep/shred drag, the shred animation, the grease-pencil keep mark,
    /// and the inspect tap. Paging recentres quickly (`page(_:)`).
    @ViewBuilder
    private var filmstrip: some View {
        let idx = session.currentIndex
        HStack(spacing: filmGap) {
            neighbourPlate(at: idx - 1)
            centeredPlate
            neighbourPlate(at: idx + 1)
        }
        // The black reel behind the gaps IS the film-line between negatives (matches the negative-trim
        // aesthetic). It extends past the visible plates so the neighbours read as cut from the same strip.
        .background(Color.black)
        // Slide the whole reel by the committed page slide + the in-flight horizontal drag.
        .offset(x: stripOffsetX)
        // The strip is wider than the screen (neighbours hang off both edges); let them spill, don't clip.
        .shadow(color: .black.opacity(activated ? 0.55 : 0), radius: 22, y: activated ? 18 : 0)
    }

    /// The centred, fully-interactive plate: vertical keep/shred drag offset, the shred strips, the keep
    /// mark, and the pinch / double-tap to inspect. Only the vertical component of `drag` reaches it (the
    /// horizontal component moves the whole strip), so a sideways swipe pages without nudging it up/down.
    @ViewBuilder
    private var centeredPlate: some View {
        if let frame = current {
            plate(frame, at: session.currentIndex)
                .frame(width: plateSize.width, height: plateSize.height)
                .overlay { shredOverlay(frame) }
                // Vertical drag only — horizontal lives in the strip offset.
                .offset(y: dragAxis == .vertical ? drag.height : 0)
                .gesture(MagnificationGesture().onEnded { scale in
                    if scale > 1.1 { openInspect(frame) }
                })
                .onTapGesture(count: 2) { openInspect(frame) }
        } else {
            Color.clear.frame(width: plateSize.width, height: plateSize.height)
        }
    }

    /// A neighbour negative (prev/next) — a static plate, no gestures/overlays. nil index (past an end)
    /// renders an empty slot so nothing peeks there (graceful end-handling, no phantom frame).
    @ViewBuilder
    private func neighbourPlate(at index: Int) -> some View {
        if let frame = frame(at: index) {
            plate(frame, at: index)
                .frame(width: plateSize.width, height: plateSize.height)
        } else {
            Color.clear.frame(width: plateSize.width, height: plateSize.height)
        }
    }

    // MARK: error banner (a quiet, on-theme surface for a failed action — currently Develop only)

    /// A frosted capsule at the top that names what went wrong in plain language. Auto-dismisses after a
    /// few seconds, or on tap — both just clear `session.lastError`.
    private func errorBanner(_ message: String) -> some View {
        VStack {
            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 24)
                .padding(.top, 60)
                .onTapGesture { session.lastError = nil }
                .task {
                    try? await Task.sleep(for: .seconds(4))
                    session.lastError = nil
                }
            Spacer()
        }
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: the plate (static at rest; render hidden while its own strips shred)

    @ViewBuilder
    private func plate(_ frame: LightTableFrame, at index: Int) -> some View {
        NegativeTrimFrame(frameNumber: positionTop(at: index),
                          positionLabel: positionBottom(at: index)) {
            Image(decorative: frame.render, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
                // While THIS frame is shredding, hide the intact render — the strips stand in for it.
                .opacity(shred?.id == frame.id ? 0 : 1)
        }
        .overlay(alignment: .center) {
            if frame.isKept || (keptFrameID == frame.id && keepProgress > 0) {
                KeepMark(progress: keptFrameID == frame.id ? keepProgress : 1,
                         reduceMotion: reduceMotion)
            }
        }
    }

    /// Beat 2: the cut + shred layer, sized and clipped to the plate. Only present while this frame is
    /// the one being torn.
    @ViewBuilder
    private func shredOverlay(_ frame: LightTableFrame) -> some View {
        if let shred, shred.id == frame.id {
            ShredStrips(strips: shred.strips,
                        image: shred.render,
                        plateSize: plateSize,
                        progress: shred.progress,
                        reduceMotion: reduceMotion)
        }
    }

    /// The full-screen INSPECT + manual face-fix overlay. Presents `LightTableInspectEditor`, which owns
    /// the mutable working faces, the on-demand decrypt of the original, the per-edit re-obscure, the
    /// interactive markers, and the persist-on-close via `session.applyFaceFix`. The Light Table view
    /// stays the host for the gesture-system separation (plate drag vs scroll-view pan); the editor is a
    /// self-contained subview so this file stays about the table.
    @ViewBuilder
    private func inspectOverlay(_ frame: LightTableFrame) -> some View {
        // The editor can page between photos in focus mode (issue #153). It resolves the live frame from
        // the session index itself; `frame` here is just the one it opens on. The label builders read
        // `session.currentIndex` (which paging advances), so "3B · NN" / "NN / total" stay correct.
        LightTableInspectEditor(session: session,
                                initialFrame: frame,
                                frameNumberFor: { positionTop($0) },
                                positionLabelFor: { positionBottom($0) },
                                onClose: { closeInspect() })
    }

    private func openInspect(_ frame: LightTableFrame) {
        inspecting = frame
    }

    private func closeInspect() {
        inspecting = nil
    }

    // MARK: beat 1 — activation (and beat 5 — switch-off reverse)

    /// Play the light-table setup: the backlit glass warms in and the plate forms in place (fade + scale
    /// settle, no vertical slide — the outer cross-dissolve owns the warm-up). With Reduce Motion, a
    /// single quick cross-fade stands in for the staggered form.
    private func playActivation() {
        guard !activated else { return }
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.25)) { activated = true }
            return
        }
        // Warm in over ~0.5s, eased like the mockup's cubic-bezier(.22,.61,.36,1).
        let ease = Animation.timingCurve(0.22, 0.61, 0.36, 1, duration: 0.48)
        withAnimation(ease) { activated = true }
    }

    /// Commit a deferred (undo-window) shred now — called before a new shred, switch-off, develop, or the
    /// app backgrounding — so the crypto-shred actually persists instead of being lost when the 4s window
    /// never fires (a quick app-kill, or a second shred overwriting the single undo slot).
    private func commitPendingShred() {
        undoTask?.cancel()
        guard let id = pendingUndo else { return }
        pendingUndo = nil
        try? session.confirmShred(id)
    }

    /// Beat 5: reverse of activation (plate lowers, backlight dims), then dismiss.
    private func switchOff() {
        guard !switchingOff else { return }
        switchingOff = true
        commitPendingShred()         // persist a deferred shred before leaving the table
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.2)) { activated = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { onPowerOff() }
            return
        }
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: 0.34)) { activated = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { onPowerOff() }
    }

    // MARK: 2-axis gesture (vertical: up = cut/shred, down = keep-toggle; horizontal: page)

    /// Axis-locked so the drag follows ONE straight line — never a diagonal. Once movement passes a small
    /// threshold the dominant direction wins and the off-axis component is zeroed for the rest of the drag,
    /// cleanly separating vertical (keep/shred) from horizontal (page).
    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                let t = value.translation
                // Lock the axis the first time the finger has moved enough to disambiguate.
                if dragAxis == .none, abs(t.width) > 6 || abs(t.height) > 6 {
                    dragAxis = abs(t.width) > abs(t.height) ? .horizontal : .vertical
                }
                switch dragAxis {
                case .horizontal: drag = CGSize(width: t.width, height: 0)
                case .vertical:   drag = CGSize(width: 0, height: t.height)
                case .none:       drag = .zero
                }
            }
            .onEnded { value in
                let dx = value.translation.width, dy = value.translation.height
                // Commit along the LOCKED axis only, so a near-diagonal release can't trip the wrong action.
                switch dragAxis {
                case .horizontal:
                    // Hand the live drag offset to `pageOffset` so the snap continues from where the finger
                    // let go (no jump), then reset `drag`. `page` snaps from there.
                    pageOffset = drag.width
                    drag = .zero
                    dragAxis = .none
                    if abs(dx) > 60 { page(dx < 0 ? 1 : -1) }
                    else { snapBack() }     // not far enough — rubber-band back to centre
                case .vertical:
                    drag = .zero; dragAxis = .none
                    if dy < -60 { startShred() }
                    else if dy > 60 { toggleKeep() }
                case .none:
                    drag = .zero; dragAxis = .none
                }
            }
    }

    /// Spring the strip back to centre when a horizontal drag didn't travel far enough to page (or hit an
    /// end). Snappy, almost immediate.
    private func snapBack() {
        if reduceMotion { pageOffset = 0; return }
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: 0.18)) { pageOffset = 0 }
    }

    /// Page the filmstrip: slide the reel one step in the swipe direction, then swap the centred index and
    /// snap `pageOffset` back to 0 — because the strip re-renders centred on the new frame, the reset is
    /// invisible (the new centre frame is exactly where the neighbour just slid to). Snappy / near-immediate.
    private func page(_ d: Int) {
        let n = session.visibleFrames.count
        guard n > 0 else { return }
        let next = min(max(0, session.currentIndex + d), n - 1)
        guard next != session.currentIndex else { snapBack(); return }   // at an end: rubber-band back
        if reduceMotion {
            pageOffset = 0
            session.currentIndex = next
            return
        }
        // Snappy: slide the reel one full step toward the new frame, ~0.18s.
        let duration = 0.18
        let ease = Animation.timingCurve(0.22, 0.61, 0.36, 1, duration: duration)
        withAnimation(ease) { pageOffset = -CGFloat(d) * pageStep }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            session.currentIndex = next
            // The new centre frame now sits where the slid-to neighbour was; zeroing the offset recentres
            // with no visible jump.
            pageOffset = 0
        }
    }

    private func toggleKeep() {
        guard let f = current else { return }
        let willKeep = !f.isKept
        // A keep/un-keep that throws means the stamp didn't persist; refreshing the strip is the only
        // remediation here and the next load corrects it, so a view-layer try? is acceptable.
        try? (f.isKept ? session.unkeep(f.id) : session.keep(f.id))
        // Beat 3: drive the grease-pencil draw-on (keep) or fade-out (un-keep).
        keptFrameID = f.id
        if willKeep {
            keepProgress = 0
            withAnimation(reduceMotion ? .easeInOut(duration: 0.2)
                                       : .timingCurve(0.22, 0.61, 0.36, 1, duration: 0.5)) {
                keepProgress = 1
            }
        } else {
            withAnimation(.easeOut(duration: 0.2)) { keepProgress = 0 }
        }
    }

    /// Beat 2: play the cut + 16-strip shred, THEN run the existing undo-window flow. The shred animation
    /// is presentation only; once it completes we call `session.requestShred` exactly as before, so the
    /// 4s undo window / `confirmShred` / `cancelShred` behaviour is unchanged.
    private func startShred() {
        guard let f = current, shred == nil else { return }
        commitPendingShred()         // a previous deferred shred persists now (single undo slot)
        let id = f.id
        let render = f.render

        // Reduce Motion: skip the strip physics, do a quick cross-fade then hand off.
        let shredDuration = reduceMotion ? 0.25 : 0.62

        // Crop the 16 columns ONCE here; the in-flight ShredStrips reuses them every animation tick.
        let strips = ShredStrips.columns(of: render, count: 16)
        shred = ShredState(id: id, render: render, strips: strips, progress: 0)
        withAnimation(reduceMotion ? .easeInOut(duration: shredDuration)
                                   : .timingCurve(0.22, 0.61, 0.36, 1, duration: shredDuration)) {
            shred?.progress = 1
        }

        // After the shred plays, the frame leaves via the session + the existing undo window runs.
        DispatchQueue.main.asyncAfter(deadline: .now() + shredDuration) {
            shred = nil
            session.requestShred(id)
            pendingUndo = id
            undoTask?.cancel()
            undoTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, pendingUndo == id else { return }
                // The window elapsed: make the crypto-shred permanent. A throw here would mean the shred
                // didn't land — reloading the strip on the next interaction reconciles it.
                try? session.confirmShred(id)
                pendingUndo = nil
            }
        }
    }

    private func undoBar(_ id: UUID) -> some View {
        VStack {
            Spacer()
            Button {
                undoTask?.cancel()
                session.cancelShred(id)
                pendingUndo = nil
            } label: {
                Label("shredded — undo", systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(.bottom, 90)
        }
        .foregroundStyle(.white)
    }

    // MARK: controls (light switch + Develop)

    private var controls: some View {
        VStack {
            Spacer()
            Button {
                commitPendingShred()      // persist a deferred shred before files leave for Photos
                Task {
                    do { try await session.develop(using: saver) }
                    catch {
                        session.lastError = "Couldn't develop your keepers to Photos. They're still on the table — try again."
                    }
                }
            } label: {
                Text("Develop (\(session.keeperCount))")
                    .font(.headline).foregroundStyle(.black)
                    .padding(.horizontal, 22).padding(.vertical, 12)
                    .background(Color.white, in: Capsule())
            }
            .disabled(session.keeperCount == 0)
            .padding(.bottom, 34)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .opacity(activated ? 1 : 0)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.8))
            Text("Nothing left on the table").foregroundStyle(.white.opacity(0.8))
        }
        .opacity(activated ? 1 : 0)
    }

    // MARK: frame labels (mockup-style "3B · NN" / "NN / total")

    // Index-based so each plate in the filmstrip (prev / current / next) carries its OWN label, not the
    // centred frame's. The frame-based wrappers resolve the frame's index in the visible strip.
    private func positionTop(at index: Int) -> String {
        "3B · \(String(format: "%02d", index + 5))"
    }
    private func positionBottom(at index: Int) -> String {
        "\(String(format: "%02d", index + 1)) / \(session.visibleFrames.count)"
    }
    private func positionTop(_ f: LightTableFrame) -> String {
        positionTop(at: session.visibleFrames.firstIndex(where: { $0.id == f.id }) ?? session.currentIndex)
    }
    private func positionBottom(_ f: LightTableFrame) -> String {
        positionBottom(at: session.visibleFrames.firstIndex(where: { $0.id == f.id }) ?? session.currentIndex)
    }
}
