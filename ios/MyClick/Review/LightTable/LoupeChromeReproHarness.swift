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
/// Launch arg: `-LoupeChromeRepro`, plus one optional shape/state sub-flag:
///   - `-LoupeChromeTall` / `-LoupeChromeLandscape` — seed the 9:16 / 16:9 picture instead of the portrait one.
///   - `-LoupeChromeLive`      — seed a settled LIVE PHOTO, so the play/scrub transport row mounts.
///   - `-LoupeChromeRendering` — seed a clip that is STILL RENDERING and drive its progress on a timer (A48).
///     The only rig that can reach that loupe state at all: `openInspect` refuses to open a rendering clip, so
///     on device it is reachable only by PAGING onto one while a real render happens to be in flight.
///     Three further sub-flags shape that seed, all `-LoupeChromeRendering`-only (A46 / A47):
///       - `-LoupeChromeBrightFrame` — a near-WHITE live frame instead of a near-black one, for the other half
///         of the caption's legibility case.
///       - `-LoupeChromePaused`      — the clip is set aside, so the tile says so.
///       - `-LoupeChromeWaiting`     — no ticks and no in-flight claim: a clip queued behind another.
///   - `-ZeroInsets`           — force `safeArea == .zero`, reproducing the device's collapsed insets.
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
                                    contentInset: LoupeChromeStack.contentInset,
                                    scrim: scrim,
                                    // A63 — the LOUPE's taller ramp, the same number the editor hands
                                    // `LoupeChromeStack.placement`. Hard-coding the strip's here would draw a
                                    // ramp the painted extent was not measured against, which is precisely the
                                    // disagreement this rig exists to photograph.
                                    scrimRampHeight: LoupeChromeStack.scrimRampHeight))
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
    /// Held so the `-LoupeChromeRendering` ticker is not deallocated mid-run.
    private var ticker: Timer?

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

            // WHY THE VIDEO SEEDS WORK WITHOUT A REAL MOVIE, which both branches below rely on: the store seals
            // `renderMovie` OPAQUELY (it never transcodes or inspects those bytes), so dummy bytes are enough.
            // For `-LoupeChromeLive` that means `setVideoRender` will flip the item out of `.rendering`; for
            // `-LoupeChromeRendering` it means the item can exist at all without one.
            let id: UUID
            if args.contains("-LoupeChromeRendering") {
                // A48 — LEAVE THE ITEM `.rendering`, which is the whole point of this seed: SKIP `setVideoRender`
                // so nothing flips it out of that state. It is the one loupe surface that had no on-device
                // repro at all — `openInspect` refuses to open a rendering clip, so it is reachable only by
                // PAGING onto one, and only while a real render is genuinely in flight. Here the state is simply
                // held, and the model below drives progress + live frames at it on a timer.
                //
                // The placeholder thumbnail is deliberately the NEUTRAL GREY SQUARE the real pocket writes
                // (`ViewfinderModel.neutralVideoPlaceholder` — 256x256, grey 0.16), not the device-shaped
                // original: that square IS the A-T71 grey block, and seeding a correctly-shaped thumbnail here
                // would hide the very defect the rig exists to show.
                let dummyMovie = Data(repeating: 0, count: 1024)
                id = try store.putRenderingVideo(originalMovie: dummyMovie,
                                                 placeholderThumbnail: Self.neutralPlaceholder(),
                                                 isLivePhoto: false)
            } else if args.contains("-LoupeChromeLive") {
                // Seed the item as a LIVE PHOTO so the loupe mounts its play/scrub TRANSPORT row — the OTHER
                // half of the bottom chrome stack, and the row that used to hang off the screen bottom while
                // the band hung off the picture. The Live scrub row's mount gate is `isLivePhoto && !isRendering`
                // with NO readiness gate, so the bar lays out; its play button simply stays disabled because the
                // controller never becomes ready on garbage bytes. Layout is what this seed exists to photograph.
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
            // RESOLVE THROUGH THE PAGING SET, not the negatives. `negativeFrames` filters `state == .undecided`,
            // and a still-RENDERING clip is not undecided — so the `-LoupeChromeRendering` seed was invisible
            // there and the rig sat on "seeding…". `pageableFrames` is the set the strip actually pages, which
            // is also exactly how a rendering clip is reached in the loupe on device (`openInspect` refuses it).
            self.frame = s.pageableFrames.first(where: { $0.id == id }) ?? s.pageableFrames.first
            if args.contains("-LoupeChromeRendering") { startRenderTicker(id: id, shape: original) }
        } catch {
            print("[LoupeChromeRepro] seed failed: \(error)")
        }
    }

    /// The same content-free grey tile the capture pipeline writes for a `.rendering` item. Reproduced here
    /// rather than reached for, because `ViewfinderModel`'s is private — and the SHAPE is what matters: a
    /// square, so the loupe's aspect-fit measures something that is not the clip.
    private static func neutralPlaceholder() -> CGImage {
        let side = 256
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 0.16, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// Drive the render the way the worker does: progress + frame counts every tick, and — after a deliberate
    /// DELAY — the first live frame. The delay is the rig's most useful property: it holds the loupe in the
    /// state Carl's decision is about (no real frame yet, so the ring must trace the whole APERTURE rather than
    /// the 256x256 placeholder square) long enough to photograph, then lets it snap to the true picture.
    ///
    /// A FRESH `CGImage` EVERY TICK, WHICH IS THE OTHER HALF OF THE POINT. The loupe keys its drawn photo on
    /// `loupeRenderKey`, which folds `ObjectIdentifier(displayedImage)` — an OBJECT identity. Handing the same
    /// image back four times a second would keep that key constant and quietly prove nothing about the case that
    /// matters: the real worker produces a NEW image per frame, so the key changes on every tick and the photo
    /// view is at risk of REMOUNTING four times a second. A rig that cannot reproduce that cannot rule it out.
    /// A47 — SUB-FLAGS THIS TICKER HONOURS, so a screenshot can pin the caption's legibility rather than a
    /// reviewer reasoning about it:
    ///   - `-LoupeChromeBrightFrame` fills the live frame near-WHITE instead of near-black. The caption is black
    ///     with a white halo, so the two failure directions are "black on black" (the default seed) and "halo on
    ///     white" (this one); a single seed can only ever prove one of them.
    ///   - `-LoupeChromePaused` marks the clip paused, and `-LoupeChromeWaiting` leaves it out of flight with no
    ///     ticks at all — the two states A46 gave words to, neither of which is otherwise reachable in a rig.
    private func startRenderTicker(id: UUID, shape: CGImage) {
        let args = ProcessInfo.processInfo.arguments
        let bright = args.contains("-LoupeChromeBrightFrame")
        // WAITING is the absence of work, so it is seeded by NOT starting the ticker and NOT claiming the id —
        // exactly the state a clip queued behind a long render is in. Anything else would be a mock of it.
        guard !args.contains("-LoupeChromeWaiting") else { return }
        session?.renderInFlightID = id
        if args.contains("-LoupeChromePaused") { session?.pauseRender(id: id) }
        let total = 240
        var current = 0
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] t in
            Task { @MainActor in
                guard let self, let session = self.session else { t.invalidate(); return }
                current += 4
                guard current <= total else { t.invalidate(); return }
                // The real worker's split: Pass 1 owns the first half of the bar, Pass 2 the second, and the
                // frame count runs monotonically across both. Crossing the boundary mid-run is the point — it is
                // where the caption has to change word without the number resetting.
                session.updateRenderProgress(id: id,
                                             phase: current * 2 <= total ? .findingFaces : .obscuring,
                                             fraction: Double(current) / Double(total),
                                             currentFrame: current, totalFrames: total)
                // First live frame at ~10 ticks in, so the aperture-traced state is photographable first.
                if current >= 40 {
                    session.updateLatestRenderedFrame(
                        id: id, image: Self.tickFrame(like: shape, tick: current, bright: bright))
                }
            }
        }
    }

    /// A DISTINCT `CGImage` per tick, same extent as the seeded shape, carrying a bar that MOVES down the frame.
    /// Two jobs: a new object identity each tick (so the remount question is actually asked), and visible motion
    /// (so a screen recording distinguishes "the picture is updating smoothly" from "the picture is flickering").
    /// `bright` seeds the blown-out case (A47): a near-white frame, which after `.grayscale(1)` and the tile's
    /// 22% dim is still the brightest thing the caption ever has to sit on.
    private static func tickFrame(like shape: CGImage, tick: Int, bright: Bool = false) -> CGImage {
        let w = shape.width, h = shape.height
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let base: CGFloat = bright ? 0.97 : 0.10
        ctx.setFillColor(red: base, green: base, blue: base + (bright ? 0 : 0.02), alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let band = CGFloat(h) / 8
        let y = (CGFloat(tick % 60) / 60) * (CGFloat(h) - band)
        ctx.setFillColor(red: 0.95, green: 0.35, blue: 0.20, alpha: 1)   // colour, so `.grayscale(1)` is visible
        ctx.fill(CGRect(x: 0, y: y, width: CGFloat(w), height: band))
        return ctx.makeImage()!
    }
}
#endif
