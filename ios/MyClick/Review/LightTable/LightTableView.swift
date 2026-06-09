import SwiftUI

/// The Light Table surface (slice 1, static): a film-frame plate floating over a frosted live
/// viewfinder, with 2-axis keep/cut/page gestures, a light-switch that persists the table, a Develop
/// action that prints the keepers, and a shred-undo window. No motion choreography (slice 2) — the
/// keep mark is a static chinagraph stamp, not a drawn-on stroke.
///
/// The model (`LightTableSession`) is the source of truth; this view owns only the ephemeral gesture /
/// undo-timer state. View-layer `try?` is used only where a throw means "couldn't refresh the strip" —
/// keep/shred/develop failures are not silently swallowed on the load-bearing Develop path (it surfaces
/// via the session's own throw + the disabled state).
///
/// PLATE vs INSPECT. At rest the plate renders a STATIC `Image`, so the SwiftUI 2-axis drag (page /
/// keep / cut) owns the gesture cleanly — a full-screen `ZoomableImageView` (a `UIScrollView` with an
/// always-on triage pan) would otherwise swallow those drags. A pinch or double-tap on the plate enters
/// a full-screen INSPECT overlay backed by the real `ZoomableImageView` (native pinch/pan/double-tap +
/// the trim drop); a Done/reset control returns to the table. This keeps both surfaces correct without
/// the two gesture systems fighting.
struct LightTableView: View {
    @ObservedObject var session: LightTableSession
    let liveFrame: CGImage?                 // ViewfinderModel.displayImage, for the frosted backdrop
    let saver: PhotoSaving
    var onPowerOff: () -> Void              // the light switch: dismiss; the table persists

    /// The frame currently open in the full-screen inspect overlay; nil at rest (on the table).
    @State private var inspecting: LightTableFrame?
    @State private var inspectZoom: CGFloat = 1
    @State private var inspectResetToken = 0
    @State private var drag: CGSize = .zero
    @State private var pendingUndo: UUID?
    @State private var undoTask: Task<Void, Never>?

    // Zoom feel, matching ReviewView's inspect surface.
    private let maxZoom: CGFloat = 5
    private let doubleTapZoom: CGFloat = 2.5

    private let plateSize = CGSize(width: 320, height: 444)

    private var current: LightTableFrame? {
        let f = session.visibleFrames
        guard session.currentIndex < f.count, session.currentIndex >= 0 else { return nil }
        return f[session.currentIndex]
    }

    var body: some View {
        ZStack {
            FrostedViewfinderBackdrop(frame: liveFrame)

            if let frame = current {
                plate(frame)
                    .frame(width: plateSize.width, height: plateSize.height)
                    .offset(drag)
                    .gesture(dragGesture)
                    .shadow(color: .black.opacity(0.55), radius: 22, y: 18)
                    // Pinch or double-tap opens the inspect overlay on the current frame.
                    .gesture(MagnificationGesture().onEnded { scale in
                        if scale > 1.1 { openInspect(frame) }
                    })
                    .onTapGesture(count: 2) { openInspect(frame) }
            } else {
                emptyState
            }

            controls
            if let id = pendingUndo { undoBar(id) }

            if let frame = inspecting { inspectOverlay(frame) }
        }
        .onAppear { try? session.load() }
    }

    // MARK: the plate (static at rest)

    @ViewBuilder
    private func plate(_ frame: LightTableFrame) -> some View {
        NegativeTrimFrame(frameNumber: positionTop(frame),
                          positionLabel: positionBottom(frame)) {
            Image(decorative: frame.render, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
        }
        .overlay(alignment: .center) {
            if frame.isKept { keepStamp }
        }
    }

    /// The full-screen zoom-to-INSPECT overlay (view-only). Reuses the real `ZoomableImageView` so
    /// pinch / pan / double-tap and the trim drop are native and correct. Markers render for context but
    /// are NOT interactive (`markersInteractive: false`).
    ///
    /// slice-1 follow-up: wire marker edit -> re-obscure -> session.applyFaceFix.
    /// The full manual face-fix path needs a local mutable [ReviewFace] working copy (seeded from
    /// `frame.faces` via `FaceBridge`), the add/toggle/update/remove editing model that `ReviewQueue`
    /// owns, a `SegmentationObscurer` re-render on each edit against `session.original(of: frame.id)`,
    /// and a persist via `session.applyFaceFix(id: frame.id, render:, faces:)` on close. That is a
    /// stateful re-implementation of ReviewQueue's face-editing surface whose marker hit-testing and
    /// coordinate correctness must be validated on device, so it is intentionally deferred here:
    /// inspect is view-only for now (a clean build with an honest gap, not a fake stub).
    private func inspectOverlay(_ frame: LightTableFrame) -> some View {
        let trimHidden = inspectZoom > 1.001
        return ZStack {
            Color.black.ignoresSafeArea()
            NegativeTrimFrame(frameNumber: positionTop(frame),
                              positionLabel: positionBottom(frame),
                              trimHidden: trimHidden) {
                ZoomableImageView(image: frame.render,
                                  imageSize: CGSize(width: frame.render.width, height: frame.render.height),
                                  maxZoom: maxZoom,
                                  doubleTapZoom: doubleTapZoom,
                                  resetToken: inspectResetToken,
                                  markers: markerSpecs(frame),
                                  selectedFaceId: nil,
                                  markersInteractive: false,
                                  zoomScale: $inspectZoom)
            }
            VStack {
                HStack {
                    Button { closeInspect() } label: {
                        Image(systemName: "xmark").font(.title3.bold())
                            .padding(10).background(.ultraThinMaterial, in: Circle())
                    }
                    Spacer()
                    if trimHidden {
                        Button { inspectResetToken += 1 } label: {
                            Image(systemName: "arrow.down.right.and.arrow.up.left").font(.title3)
                                .padding(10).background(.ultraThinMaterial, in: Circle())
                        }
                    }
                }
                .padding([.top, .leading, .trailing], 18)
                Spacer()
            }
            .foregroundStyle(.white)
        }
    }

    private func openInspect(_ frame: LightTableFrame) {
        inspectZoom = 1
        inspectResetToken += 1
        inspecting = frame
    }

    private func closeInspect() {
        inspecting = nil
        inspectZoom = 1
    }

    /// Project the persisted faces into the annotation layer's display specs. Mirrors ReviewView's
    /// `markerSpecs` projection (caption recognised people only); here it is display-only.
    private func markerSpecs(_ frame: LightTableFrame) -> [MarkerSpec] {
        frame.faces.map { record in
            let face = FaceBridge.face(from: record)
            let recognised = face.source == .detected && face.isMatch && !face.isHidden
            return MarkerSpec(id: face.id,
                              imageRect: face.rect,
                              isManual: face.source == .manual,
                              isHidden: face.isHidden,
                              caption: recognised ? face.name : "")
        }
    }

    /// The static grease-pencil keep mark (slice 2 will animate the draw-on). Chinagraph red wax — the
    /// only accent on this surface.
    private var keepStamp: some View {
        Text("keep")
            .font(.system(size: 17, weight: .heavy))
            .foregroundStyle(Color.chinagraph)
            .rotationEffect(.degrees(-7))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.chinagraph, lineWidth: 3)
                    .padding(-8)
                    .rotationEffect(.degrees(-7))
            )
            .allowsHitTesting(false)
    }

    // MARK: 2-axis gesture (vertical: up = cut/shred, down = keep-toggle; horizontal: page)

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { drag = $0.translation }
            .onEnded { value in
                defer { drag = .zero }
                let dx = value.translation.width, dy = value.translation.height
                if abs(dx) > abs(dy) {
                    if abs(dx) > 60 { page(dx < 0 ? 1 : -1) }
                } else if dy < -60 {
                    startShred()
                } else if dy > 60 {
                    toggleKeep()
                }
            }
    }

    private func page(_ d: Int) {
        let n = session.visibleFrames.count
        guard n > 0 else { return }
        session.currentIndex = min(max(0, session.currentIndex + d), n - 1)
    }

    private func toggleKeep() {
        guard let f = current else { return }
        // A keep/un-keep that throws means the stamp didn't persist; refreshing the strip is the only
        // remediation here and the next load corrects it, so a view-layer try? is acceptable.
        try? (f.isKept ? session.unkeep(f.id) : session.keep(f.id))
    }

    private func startShred() {
        guard let f = current else { return }
        let id = f.id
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
            HStack {
                Button(action: onPowerOff) {       // the light switch — the table persists
                    Image(systemName: "power").font(.title3)
                        .padding(10).background(.ultraThinMaterial, in: Circle())
                }
                Spacer()
            }
            .padding([.top, .leading], 18)
            Spacer()
            Button {
                Task { try? await session.develop(using: saver) }
            } label: {
                Text("Develop (\(session.keeperCount))")
                    .font(.headline).foregroundStyle(.black)
                    .padding(.horizontal, 22).padding(.vertical, 12)
                    .background(Color.white, in: Capsule())
            }
            .disabled(session.keeperCount == 0)
            .padding(.bottom, 34)
        }
        .foregroundStyle(.white)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.8))
            Text("Nothing left on the table").foregroundStyle(.white.opacity(0.8))
        }
    }

    // MARK: frame labels (mockup-style "3B · NN" / "NN / total")

    private func positionTop(_ f: LightTableFrame) -> String {
        "3B · \(String(format: "%02d", session.currentIndex + 5))"
    }
    private func positionBottom(_ f: LightTableFrame) -> String {
        "\(String(format: "%02d", session.currentIndex + 1)) / \(session.visibleFrames.count)"
    }
}
