#if DEBUG
import SwiftUI
import CoreGraphics

/// DEV-ONLY rig that reproduces the LOUPE CHROME + DELETE-HANDLE bugs (issue #153 items 12 + 14) the way the
/// PRODUCTION HOST mounts the loupe — the divergence the wave-5 `LoupeShapeReproHarness` masked.
///
/// WHY THIS EXISTS, AND WHY IT DIFFERS FROM THE SHAPE RIG. `LoupeShapeReproHarness` mounts the editor inside a
/// `Color.black.ignoresSafeArea()` GeometryReader and passes THAT reader's `safeAreaInsets`. A GeometryReader
/// whose content ignores the safe area reports the REAL device insets — so the shape rig always saw correct
/// insets and the chrome looked fine, masking the device bug. The PRODUCTION host (`ViewfinderView`) mounts
/// `LightTableView` as a `.overlay` that RESPECTS the safe area (no `.ignoresSafeArea` on the overlay), and the
/// table's own top-level GeometryReader — the one whose `safeAreaInsets` is threaded into the loupe as
/// `safeArea` — sits INSIDE that safe-area-respecting overlay. On a real device that reader reports
/// `safeAreaInsets == .zero`, so the loupe's chrome (`.padding(.top, safeArea.top + margin)`) collapses to the
/// very top of the glass, UNDER the Dynamic Island — the exit xmark and the frame chip vanish (item 12). The
/// handles are mis-placed by the same collapse (item 14).
///
/// This rig replicates THAT mount exactly: a safe-area-respecting `.overlay` wrapping the editor, threaded with
/// the wrapper's own `geo.safeAreaInsets`. It also paints a measurement HUD of the threaded `safeArea.top` so a
/// screenshot states the value in one read, and seeds a MANUAL face so a real tap selects it and the
/// move/resize/delete handle row renders — the real touch path for the delete-crash repro (no direct
/// `deleteSelected()` call; the wave-5 rig's blind spot).
///
/// Launch arg: `-LoupeChromeRepro`.
struct LoupeChromeReproHarness: View {
    @StateObject private var model = ChromeReproModel()

    var body: some View {
        ZStack {
            // A neutral under-surface so the rig is obviously "the camera replaced", like the shape rig.
            Color(white: 0.12).ignoresSafeArea()

            Text("loupe chrome repro")
                .foregroundStyle(.white.opacity(0.4))
        }
        // THE PRODUCTION MOUNT, FAITHFULLY. `ViewfinderView` presents `LightTableView` as a `.overlay` with NO
        // `.ignoresSafeArea` (so the surface respects the safe area). We reproduce that wrapper here and put the
        // editor + its own measuring GeometryReader inside it, threading THAT reader's insets — exactly the host
        // chain (`LightTableView`'s body GeometryReader -> `inspectOverlay(safeArea: geo.safeAreaInsets)`).
        .overlay {
            if let session = model.session, let frame = model.frame {
                GeometryReader { geo in
                    // `-ZeroInsets` FORCES `safeArea == .zero`, reproducing what the production host's
                    // GeometryReader threads into the loupe ON DEVICE (where a safe-area-respecting overlay's
                    // nested reader reports zeros) — the sim's reader reports REAL insets, so this is the only
                    // way to surface the device chrome-collapse + handle-misplacement on the sim.
                    let zeroInsets = ProcessInfo.processInfo.arguments.contains("-ZeroInsets")
                    let threaded = zeroInsets ? EdgeInsets() : geo.safeAreaInsets
                    ZStack {
                        LightTableInspectEditor(
                            session: session,
                            initialFrame: frame,
                            frameNumberFor: { _ in "01" },
                            positionLabelFor: { _ in "1 / 1" },
                            liveFrame: nil,
                            safeArea: threaded,
                            onClose: {},
                            // THE LENS/PROVENANCE BAND. The rig used to leave this at its EmptyView default, so
                            // the loupe's other bottom-chrome row never rendered here and the rig could not show
                            // where the two rows land relative to the picture — the very thing it is named for.
                            // Mount the REAL `LightTableControlBand` with the same 22pt content inset the
                            // production host uses, so the rig's band has production height, width and scrim.
                            // Since C5 the band takes no playback argument at all — it is one row on every
                            // surface for every media type; since the screen-bottom stack it hangs off the
                            // SCREEN's floor with the transport stacked above it, which is what this rig now
                            // photographs.
                            //
                            // PASS THE SCRIM EXTENT THROUGH, exactly as the production host does. It is the
                            // number that decides whether the gradient paints at all, and the rig exists to show
                            // where the scrim lands over each seeded shape — hard-coding `.full` here would
                            // photograph a picture-anchored scrim the app never draws.
                            bottomBandRack: { f, scrim in
                                AnyView(LightTableControlBand(
                                    lens: (label: LensCornerLabel(activeLensName: nil),
                                           context: ContributingClicksContext(contributingClickIDs: [],
                                                                              resolveName: { _ in "" })),
                                    provenance: nil,
                                    statusCounter: "1 / 1",
                                    statusMode: CaptureMode.forLightTableMedia(isVideo: f.isVideo,
                                                                               isLivePhoto: f.isLivePhoto),
                                    statusDot: LightTableStatusDot.resolve(isKept: f.isKept),
                                    contentInset: 22,
                                    scrim: scrim))
                            }
                        )
                        // MEASUREMENT HUD — the threaded inset the loupe actually receives, stated in points so a
                        // single screenshot says whether the host chain delivered real insets or zeros. Centred,
                        // non-interactive, accessibility-id'd so the sim rig can read it without OCR.
                        Text(String(format: "safeTop=%.0f safeBottom=%.0f",
                                    threaded.top, threaded.bottom))
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundStyle(.yellow)
                            .padding(8)
                            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                            .accessibilityIdentifier("chromeReproSafeAreaHUD")
                            .allowsHitTesting(false)
                    }
                }
                // NO `.ignoresSafeArea()` — the host's overlay respects the safe area (see the type comment), so
                // the wrapper's GeometryReader sees what the device's real layout gives it, just like production.
            } else {
                Color.black.ignoresSafeArea()
                    .overlay(Text("seeding…").foregroundStyle(.white))
            }
        }
        .task { model.seed() }
    }
}

@MainActor
private final class ChromeReproModel: ObservableObject {
    @Published var session: LightTableSession?
    @Published var frame: LightTableFrame?
    private var store: EncryptedPocketStore?

    func seed() {
        guard session == nil else { return }
        do {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("loupe-chrome-repro-\(UUID().uuidString)", isDirectory: true)
            let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
            self.store = store

            let args = ProcessInfo.processInfo.arguments
            // A device-shaped portrait original, identical provenance to the shape rig — unless
            // `-LoupeChromeLandscape` asks for the 16:9 shape. A landscape photo LETTERBOXES in the portrait
            // aperture, so the picture's bottom edge sits well above the safe floor: the case where the bottom
            // chrome stack has room to sit BELOW the picture, and the case whose mis-anchoring put the
            // Lens/Provenance band 148pt ABOVE the transport it should sit under.
            // `-LoupeChromeTall` seeds the 9:16 shape a portrait VIDEO has: it nearly fills the region, so it is
            // the shape with the least slack under the picture — and since the screen-bottom stack it is the one
            // seed where the chrome genuinely lies ON the photo (the founder's accepted case) and where the band
            // scrim therefore paints. The portrait / landscape seeds are the opposite end: their pictures end
            // well above the screen floor, so both rows sit on the frosted backdrop and no scrim draws at all.
            let original: CGImage
            if args.contains("-LoupeChromeLandscape") {
                original = DeviceShapedImage.landscape()
            } else if args.contains("-LoupeChromeTall") {
                original = DeviceShapedImage.tall()
            } else {
                original = DeviceShapedImage.portrait()
            }
            let w = CGFloat(original.width), h = CGFloat(original.height)

            // Seed ONE MANUAL (hidden, blur-only) face centred on the subject so a real tap selects it and the
            // move/resize/delete handle row renders — the real touch path for the item-14 delete-crash repro.
            let side: CGFloat = w * 0.30
            let manual = FaceRecord(rect: CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side),
                                    isMatch: false, isHidden: true, source: "manual", shape: "ellipse")

            // `-LoupeChromeLive` seeds the item as a LIVE PHOTO so the loupe mounts its play/scrub TRANSPORT row
            // — the OTHER half of the bottom chrome stack, and the row that used to hang off the screen bottom
            // while the band hung off the picture.
            //
            // WHY THIS WORKS WITHOUT A REAL MOVIE: the store seals `renderMovie` OPAQUELY (it never transcodes
            // or inspects those bytes), so dummy bytes are enough for `setVideoRender` to flip the item out of
            // `.rendering`. The Live scrub row's mount gate is `isLivePhoto && !isRendering` with NO readiness
            // gate, so the bar lays out; its play button simply stays disabled because the controller never
            // becomes ready on garbage bytes. Layout is exactly what this rig exists to photograph.
            let id: UUID
            if args.contains("-LoupeChromeLive") {
                let dummyMovie = Data(repeating: 0, count: 1024)
                id = try store.putRenderingVideo(originalMovie: dummyMovie,
                                                 placeholderThumbnail: original,
                                                 isLivePhoto: true)
                try store.setVideoRender(id: id, renderMovie: dummyMovie,
                                         posterRender: original, faces: [manual])
            } else {
                id = try store.putUndecided(original: original, render: original, faces: [manual])
            }

            let s = LightTableSession(store: store)
            try s.load()
            s.currentIndex = 0
            self.session = s
            self.frame = s.negativeFrames.first(where: { $0.id == id }) ?? s.negativeFrames.first
        } catch {
            print("[LoupeChromeRepro] seed failed: \(error)")
        }
    }
}
#endif
