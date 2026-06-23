#if DEBUG
import SwiftUI
import CoreGraphics

/// DEV-ONLY visual rig for the merged TOOLBAR + TOOL CARD + the loupe's manual-mask affordances (the AH feedback
/// round). Mounts the REAL `LightTableView` from a seeded pocket on the camera-less simulator, so the whole
/// surface — the floating toolbar (drag, icons, grip, chevron), the tool card (does it fit BOTH rows?), and the
/// loupe (does a placed manual mask show its dashed outline + move/resize/delete handles?) — can be
/// screenshotted and real-tapped without the camera.
///
/// It seeds through the REAL `EncryptedPocketStore` (throwaway temp dir, real crypto + codec — the device
/// persist path) with TWO device-shaped originals: the first carries one centred blurred detected stranger
/// (so an aperture-centre tap exercises the detected-toggle path), the second is clean. `manualObscureMode` is
/// turned ON so a tap on empty photo in the loupe places a manual mask — the exact AH5 reproduction.
///
/// DEBUG + rig only — the whole file is `#if DEBUG`, gated behind `-LightTableRepro`, and mints its own store.
struct LightTableReproHarness: View {
    @StateObject private var model = LightTableReproModel()

    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains("-LightTableRepro") }

    /// `-LoupeStart` lands straight in the loupe (the editor) so a manual mask can be placed without the pinch
    /// gesture the camera-less sim can't synthesize.
    private var loupeStart: Bool { ProcessInfo.processInfo.arguments.contains("-LoupeStart") }
    /// `-FakeOverhang` forces the device-style overhang on the sim (which doesn't reproduce the natural
    /// safe-area divergence): it reports a device-true screen TALLER than the visible container, so the pill's
    /// frame overhangs the bottom and the tool card's second row falls off — exactly the device condition (AH15).
    private var fakeOverhang: Bool { ProcessInfo.processInfo.arguments.contains("-FakeOverhang") }

    @State private var capSize: CGSize = .zero
    @State private var capInsets: EdgeInsets = EdgeInsets()

    var body: some View {
        Group {
            if let session = model.session, let frame = model.frame {
                if loupeStart {
                    GeometryReader { geo in
                        ZStack {
                            Color.black.ignoresSafeArea()
                            LightTableInspectEditor(
                                session: session,
                                initialFrame: frame,
                                frameNumberFor: { _ in "01" },
                                positionLabelFor: { _ in "1 / 2" },
                                liveFrame: nil,
                                safeArea: geo.safeAreaInsets,
                                onClose: {}
                            )
                        }
                    }
                } else {
                    // Mirror ViewfinderView EXACTLY: capture the device-true size + insets at an ignoresSafeArea
                    // root, then present LightTableView as a plain (safe-area-respecting) overlay — so the table's
                    // own reader sees what it sees in the real app. `-FakeOverhang` inflates the reported screen
                    // height to force the device's card-clip on the sim.
                    ZStack {
                        Color.black.ignoresSafeArea()
                            .background(
                                GeometryReader { proxy in
                                    Color.clear.onAppear {
                                        capInsets = proxy.safeAreaInsets
                                        capSize = fakeOverhang
                                            ? CGSize(width: proxy.size.width, height: proxy.size.height + 150)
                                            : proxy.size
                                    }
                                }
                                .ignoresSafeArea()
                            )
                    }
                    .overlay {
                        LightTableView(
                            session: session,
                            liveFrame: nil,
                            saver: NoOpPhotoSaver(),
                            deviceSafeArea: capInsets,
                            deviceScreenSize: capSize,
                            onPowerOff: {}
                        )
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

/// A no-op `PhotoSaving` for the rig — develop is never exercised here (and the sim has no Photos entitlement).
private struct NoOpPhotoSaver: PhotoSaving {
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws {}
}

@MainActor
private final class LightTableReproModel: ObservableObject {
    @Published var session: LightTableSession?
    @Published var frame: LightTableFrame?
    private var store: EncryptedPocketStore?

    func seed() {
        guard session == nil else { return }
        do {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("lt-repro-\(UUID().uuidString)", isDirectory: true)
            let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
            self.store = store

            let original = DeviceShapedImage.portrait()        // 3024 x 4032 portrait, the camera's persist shape
            let w = CGFloat(original.width), h = CGFloat(original.height)
            let obscurer: ImageObscuring = SegmentationObscurer()

            // Frame 1 — one centred blurred detected stranger (the detected-toggle path under a centre tap).
            let side = min(w, h) * 0.4
            let faceRect = CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)
            let faces = [FaceRecord(rect: faceRect, isMatch: false, isHidden: true,
                                    source: "detected", shape: "rect")]
            let render1 = obscurer.obscure(original, blurring: [faceRect]) ?? original
            _ = try store.putUndecided(original: original, render: render1, faces: faces)

            // Frame 2 — a clean photo, so the strip has more than one and Keep/Shred have something to act on.
            let render2 = obscurer.obscure(original, blurring: []) ?? original
            _ = try store.putUndecided(original: original, render: render2, faces: [])

            let s = LightTableSession(store: store)
            try s.load()
            s.currentIndex = 0
            s.manualObscureMode = true     // a tap in the loupe places a manual mask (AH5 reproduction)
            self.session = s
            self.frame = s.negativeFrames.first
        } catch {
            print("[LightTableRepro] seed failed: \(error)")
        }
    }
}
#endif
