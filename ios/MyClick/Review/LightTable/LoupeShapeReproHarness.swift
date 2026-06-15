#if DEBUG
import SwiftUI
import CoreImage
import CoreGraphics

/// DEV-ONLY visual rig for the loupe's picture-aperture SHAPE — the permanent sim-visible seed for the
/// horizontal-fit / fill-crop class of bug (issue #153 item 22, build-393 device feedback).
///
/// WHY THIS EXISTS. On device a normal PORTRAIT capture rendered aspect-FIT in the strip plate but aspect-FILL
/// (left/right flanks cropped, ~1.5x the fit scale) in the loupe at rest. The wave-5 rig seeded a synthetic
/// near-square image and measured the loupe as correctly FIT, so the divergence tracked the photo's PROVENANCE
/// — the rig never seeded what the DEVICE persists. THE FIX FOR THE RIG, kept here permanently: seed the pocket
/// through the REAL `EncryptedPocketStore` with a DEVICE-SHAPED image (a wide sensor frame oriented `.right` to
/// portrait — the exact `CameraSession.cgImage(from photo:)` materialisation), then mount the REAL
/// `LightTableInspectEditor`. The seeded scene paints full-width sensor stripes that map to portrait LEFT/RIGHT
/// flanks, so a fit (flanks fully visible, letterboxed top/bottom) vs a fill (flanks cropped, edge-to-edge) is
/// unmistakable in a single screenshot — the divergence is sim-visible for any future loupe-shape regression.
///
/// Gated behind the `-LoupeShapeRepro` launch argument and `#if DEBUG`, so it is absent from release and only
/// shows when explicitly asked for. Pure visual rig — no production code path touches it.
///
/// Launch args:
///   `-LoupeShapeRepro`  show this rig instead of the camera.
///   `-WithFace`         seed a detected-face box on the centre subject (proves the marker lands ON the subject
///                       after the fix — it drifted off under the pre-fix fill).
///   `-StripCompare`     overlay a thumbnail of the STRIP plate render so the fit (strip) vs the loupe show
///                       side by side in one capture.
struct LoupeShapeReproHarness: View {
    @StateObject private var model = ReproModel()

    private var stripCompare: Bool { ProcessInfo.processInfo.arguments.contains("-StripCompare") }

    var body: some View {
        Group {
            if let session = model.session, let frame = model.frame {
                GeometryReader { geo in
                    ZStack {
                        Color.black.ignoresSafeArea()
                        LightTableInspectEditor(
                            session: session,
                            initialFrame: frame,
                            frameNumberFor: { _ in "01" },
                            positionLabelFor: { _ in "1 / 1" },
                            liveFrame: nil,
                            safeArea: geo.safeAreaInsets,
                            onClose: {}
                        )
                        if stripCompare {
                            VStack {
                                HStack {
                                    ReproStripThumbnail(render: frame.displayRender)
                                        .frame(width: 96, height: 150)
                                        .border(.white.opacity(0.4))
                                    Spacer()
                                }
                                Spacer()
                            }
                            .padding(.top, 56)
                            .padding(.leading, 8)
                            .allowsHitTesting(false)
                        }
                    }
                }
            } else {
                Color.black.ignoresSafeArea()
                    .overlay(Text("seeding…").foregroundStyle(.white))
            }
        }
        .task { model.seed() }
    }
}

/// The strip plate exactly as `LightTableView.plate` draws it: a `NegativeTrimFrame` wrapping the render with
/// `.scaledToFill()`. The strip is Carl-correct (fit), so it is the visual baseline the loupe must match.
private struct ReproStripThumbnail: View {
    let render: CGImage
    var body: some View {
        NegativeTrimFrame(frameNumber: "01", positionLabel: "1 / 1") {
            Image(decorative: render, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
        }
    }
}

@MainActor
private final class ReproModel: ObservableObject {
    @Published var session: LightTableSession?
    @Published var frame: LightTableFrame?
    private var store: EncryptedPocketStore?

    func seed() {
        guard session == nil else { return }
        do {
            // A throwaway store in a temp dir, real crypto, real codec — the DEVICE persist path.
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("loupe-repro-\(UUID().uuidString)", isDirectory: true)
            let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
            self.store = store

            // DEVICE-SHAPED ORIGINAL. The device's photo path produces a SENSOR-NATIVE wide frame, then applies
            // `.oriented(uprightOrientation())` (= `.right` in portrait) and `createCGImage(from: ci.extent)`.
            // We reproduce that EXACTLY so the persisted pixels are a TALL portrait (3024x4032).
            let original = DeviceShapedImage.portrait()

            // Optionally seed a DETECTED face box centred on the bright "subject" (image-pixel coords, top-left
            // origin) so the screenshot proves the marker lands ON the subject after the fix (it drifted off
            // under the pre-fix fill). The subject occupies the central third of the portrait.
            var faces: [FaceRecord] = []
            if ProcessInfo.processInfo.arguments.contains("-WithFace") {
                let w = CGFloat(original.width), h = CGFloat(original.height)
                let side: CGFloat = w * 0.33
                faces = [FaceRecord(rect: CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side),
                                    isMatch: false, isHidden: false, source: "detected", shape: "rect")]
            }
            // Persist through the real store: PNG original + JPEG render (here render == original, no blur — the
            // normal-portrait-no-faces case Carl filmed). putUndecided encodes both and journals the record.
            let id = try store.putUndecided(original: original, render: original, faces: faces)

            let s = LightTableSession(store: store)
            try s.load()
            s.currentIndex = 0
            self.session = s
            self.frame = s.negativeFrames.first(where: { $0.id == id }) ?? s.negativeFrames.first
        } catch {
            print("[LoupeShapeRepro] seed failed: \(error)")
        }
    }
}
#endif
