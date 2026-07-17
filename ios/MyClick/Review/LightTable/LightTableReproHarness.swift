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

    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-LightTableRepro")
            || ProcessInfo.processInfo.arguments.contains("-MultiLevelToolbarRepro")
            || ProcessInfo.processInfo.arguments.contains("-StyleWheelRepro")
            || publishReproActive
    }

    /// Build 907: the REAL-STRIP publish repro. Seeds SEVERAL frames (real neighbours + real cover-flow
    /// centering) with a contributing Click, mounts the REAL `LightTableView`, and (via the auto-fire block in
    /// `LightTableView.onAppear`) arms two lanes + drives the REAL `publishCurrentFromStrip`, so the held-open
    /// slot + drain + drain-end heal + cover-flow re-centering all run on production code. The mock
    /// `TeleportSimRig` did NOT exercise any of that — this is the faithful repro that catches the device break.
    static var publishReproActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-LightTablePublishRepro")
            || stallDelivery
            || quietPublishRepro
    }

    /// Chip-polish rig (2026-07-08): same seeded frames + publish context as `-LightTablePublishRepro`,
    /// but WITHOUT the auto-fired flick — the table just sits there with the destination chips + corner
    /// lens label mounted, so the two-section chips (neutral / armed-red / glass-lens), the "Lens: As
    /// Taken" label, and the contributing-Clicks popover can be screenshotted + real-tapped on the sim.
    /// (Suffix must stay "…Repro" — `MyClickApp.debugRigActive` suppresses the sign-in gate by suffix.)
    static var quietPublishRepro: Bool {
        ProcessInfo.processInfo.arguments.contains("-LightTablePublishQuietRepro")
    }

    /// Build 907: stall the My Photos delivery so the publish outcome NEVER fires — reproduces the device's
    /// stalled-live-upload condition (the case build 906's drain-end heal collapsed under).
    static var stallDelivery: Bool {
        ProcessInfo.processInfo.arguments.contains("-LightTablePublishReproStall")
    }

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
                            // Build 907: `-LightTablePublishReproStall` wires a HANGING saver so the My Photos
                            // delivery outcome NEVER fires — the device's worst case (a stalled live upload, where
                            // `onPublishOutcome` lands long after / never relative to the ~1s drain). That is the
                            // exact condition build 906's bare drain-end `requestShred` collapsed under. The 907
                            // flick-time animation-free swap must heal the strip cleanly regardless.
                            saver: LightTableReproHarness.stallDelivery ? StallingPhotoSaver() : NoOpPhotoSaver(),
                            // Build 907: under the publish repro, wire a MOCK publish context so the band rack
                            // resolves the seeded Click's name and `publishCurrentFromStrip` runs the full path.
                            publishContext: model.publishContext,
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

/// Build 907: a `PhotoSaving` that HANGS forever — so the My Photos publish destination never resolves and the
/// aggregate `onPublishOutcome` never fires (the device's stalled-upload worst case). Used only under
/// `-LightTablePublishReproStall` to prove the strip heals at flick regardless of delivery timing.
private struct StallingPhotoSaver: PhotoSaving {
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws {
        try? await Task.sleep(nanoseconds: .max)   // never returns
    }
}

@MainActor
private final class LightTableReproModel: ObservableObject {
    @Published var session: LightTableSession?
    @Published var frame: LightTableFrame?
    private var store: EncryptedPocketStore?

    /// Build 907: a fixed Click id seeded onto the repro frames so the band rack shows a Click lane (publishable)
    /// in addition to My Photos — two armable lanes for the real-strip publish repro.
    static let reproClickID = UUID(uuidString: "0000C71C-0000-0000-0000-0000000000C2")!

    /// Build 907: a MOCK publish context (only used under `-LightTablePublishRepro`), so the band rack resolves
    /// the seeded Click's name and a flick runs the full publish path without the live Supabase relay.
    var publishContext: PublishContext? {
        guard LightTableReproHarness.publishReproActive else { return nil }
        let mock = MockStreamRelayApiClient()
        return PublishContext(relay: mock,
                              clickName: { _ in "MostertVille" },
                              streamingClickIDs: [Self.reproClickID])
    }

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
            // Build 907: under the publish repro, seed FIVE frames each carrying the repro Click — real strip
            // neighbours so the cover-flow centering is exercised, and a publishable Click lane on the centre
            // frame. The first frame keeps the centred blurred stranger; the rest are clean.
            let publishRepro = LightTableReproHarness.publishReproActive
            let clickRefs: [UUID]? = publishRepro ? [Self.reproClickID] : nil
            let frameCount = publishRepro ? 5 : 2

            // Frame 1 — one centred blurred detected stranger (the detected-toggle path under a centre tap).
            let side = min(w, h) * 0.4
            let faceRect = CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)
            let faces = [FaceRecord(rect: faceRect, isMatch: true, isHidden: true,   // TEMPSIM AI4 verify
                                    source: "detected", shape: "rect",
                                    name: "Mary Anne", similarity: 0.46)]            // TEMPSIM AI4 verify
            let render1 = obscurer.obscure(original, blurring: [faceRect]) ?? original
            _ = try store.putUndecided(original: original, render: render1, faces: faces, clickRefs: clickRefs)

            // Remaining frames — clean photos, so the strip has real neighbours and Keep/Shred/Publish act on them.
            let cleanRender = obscurer.obscure(original, blurring: []) ?? original
            for _ in 1..<frameCount {
                _ = try store.putUndecided(original: original, render: cleanRender, faces: [], clickRefs: clickRefs)
            }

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
