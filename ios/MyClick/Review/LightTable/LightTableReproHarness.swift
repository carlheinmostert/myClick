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
            || glazeTunerRepro
    }

    /// AF69 glaze tuner rig (2026-07-17): the same seeded frames + publish context as the publish repro — so the
    /// REAL `PublishBandRack` renders REAL chips through REAL compositing — plus two live sliders over the table
    /// for the STREAMS glaze's feel values (how fuzzy, how dark). Carl's acceptance, verbatim: "go out of the
    /// focus to the point where you can still RECOGNISE THE PANEL but not READ THE CONTENT" — a feel call, so it
    /// gets a variant flipper on glass, never build → iPhone → guess.
    ///
    /// NO PUBLISH FIRES. Folding this into `publishReproActive` seeds the frames + Click context, but the
    /// auto-fire flick in `LightTableView.onAppear` gates on the EXACT `-LightTablePublishRepro` /
    /// `-LightTablePublishReproStall` args — so the table just sits there, glazeable and tunable.
    /// (Suffix must stay "…Repro" — `MyClickApp.debugRigActive` suppresses the sign-in gate by suffix.)
    static var glazeTunerRepro: Bool {
        ProcessInfo.processInfo.arguments.contains("-LightTableGlazeRepro")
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

    /// AF69 — how far below the safe-area top the glaze tuner sits. Sized to clear the floating pill's default
    /// mount (~y105-176 on an iPhone 17 Pro) so the TOOLBAR stays tappable underneath: the panel hit-tests
    /// first, and at a bare `.top` it swallowed the bar's own taps. See the overlay comment in `body`.
    private static let panelTopInset: CGFloat = 130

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
                    // AF69 — the tuner mounts as a SIBLING OVERLAY ABOVE the `LightTableView` overlay, never
                    // inside it. HAZARD: while a toolbar branch is open the bar mounts a FULL-GLASS DISMISS
                    // SCRIM (`FloatingToolbarBrushChromePolicy.showsDismissScrim`) across the table — any tap
                    // landing in it collapses the branch → `onBranchClose` → `toolbarExpanded = false` → the
                    // glaze switches OFF. Sliders placed inside the table would be swallowed by that scrim, so
                    // Carl could never tune WHILE glazed — the one thing this rig exists to do. Mounted here
                    // they sit above it and hit-test first; `GlazeTuning.forceOn` is the second line.
                    //
                    // PLACEMENT is load-bearing, and hit-testing cuts BOTH ways. Top-aligned keeps the panel off
                    // the STREAMS band it exists to judge (the band owns the bottom ~38%) — but at a bare `.top`
                    // the panel lands exactly on the floating pill's default mount (~y105-176 on an iPhone 17
                    // Pro) and, hit-testing first, made the TOOLBAR untappable: no branch could be opened, so the
                    // glaze could never be triggered from the bar at all (observed on the sim, build 1853).
                    // `panelTopInset` drops it clear of the pill, onto the photo's top third — the photo is not
                    // what is being judged here, so that is the cheap side to spend. The pill is draggable and
                    // its position persists, so if it ever lands under the panel, drag it away or just use
                    // "pin on" (which needs no toolbar at all).
                    .overlay(alignment: .top) {
                        if LightTableReproHarness.glazeTunerRepro {
                            GlazeTunerPanel()
                                .padding(.top, Self.panelTopInset)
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

// MARK: - GlazeTunerPanel — AF69's on-screen variant flipper for the STREAMS glaze

/// Two live sliders + a pin, bound straight to `GlazeTuning.shared`, which the REAL `PublishBandRack` reads —
/// so a drag re-renders the real band at the new feel immediately. The readouts are the POINT: they are the
/// values Carl reports back, which then become `GlazeTuning`'s defaults (and so the shipped values). That has
/// now happened — blur 2 / dim 0 (build 1907) — though it happened on Settings > Developer > Feel rather than
/// here, because the sim cannot sign in and Carl never reached this rig (AF75/AF80).
///
/// BLUR spans 0…20 and DIM the full 0…1 — both reach well past any shipped value, in both directions, because
/// the two trade against each other: blur is what makes the content unreadable while the panel stays
/// recognisable, dim is what erodes the hairline silhouette that makes the panel recognisable at all. Carl needed
/// to be able to drive dim to 0; that is exactly where it ended up.
private struct GlazeTunerPanel: View {
    @ObservedObject private var glaze = GlazeTuning.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            sliderRow(label: "BLUR", readout: String(format: "%.1f", glaze.blur)) {
                Slider(value: $glaze.blur, in: 0...20)
                    .accessibilityIdentifier("glaze-tuner-blur")
            }
            sliderRow(label: "DIM", readout: String(format: "%.2f", glaze.dim)) {
                Slider(value: $glaze.dim, in: 0...1)
                    .accessibilityIdentifier("glaze-tuner-dim")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Color.white.opacity(0.18), lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("glaze-tuner-panel")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("GLAZE")
                .font(.system(size: 10, weight: .bold)).tracking(1.2)
                .foregroundStyle(.white.opacity(0.8))
            Spacer(minLength: 0)
            Text("pin on")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            Toggle("", isOn: $glaze.forceOn)
                .labelsHidden()
                .accessibilityIdentifier("glaze-tuner-force-on")
        }
    }

    /// Extracted so each row type-checks as its own expression — the house rule for this surface.
    @ViewBuilder
    private func sliderRow<S: View>(label: String, readout: String,
                                    @ViewBuilder slider: () -> S) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 34, alignment: .leading)
            slider()
            Text(readout)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 42, alignment: .trailing)
        }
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

    /// AF69 — the rig's DESTINATION roster: four Clicks whose names deliberately span the `StreamChip`
    /// `nameMaxWidth` decision (140pt, ~23 chars at 12pt semibold) — one very short, two that fit, one that MUST
    /// truncate. Two things fall out for free: the chip wrap gets real rows to judge the glaze against (one pill
    /// told Carl nothing about whether the panel still reads), and the 140pt cap can be eyeballed in the same
    /// sitting.
    ///
    /// This drives the CHIPS ONLY: `LightTablePublishModel.validBands` reads `streamingClickIDs`, NOT the frames'
    /// `contributingClickIDs`. Which frames carry which Clicks is decided separately in `seed()` — see the note
    /// there about the publish repro's auto-fire.
    static let reproClickRoster: [(id: UUID, name: String)] = [
        (reproClickID, "MostertVille"),                                                          // 12 — fits
        (UUID(uuidString: "0000C71C-0000-0000-0000-0000000000C3")!, "Home"),                     //  4 — tightest pill
        (UUID(uuidString: "0000C71C-0000-0000-0000-0000000000C4")!, "Greenfield Primary 3B"),    // 21 — just under
        (UUID(uuidString: "0000C71C-0000-0000-0000-0000000000C5")!,
         "Greenfield Primary School Marketing"),                                                 // 35 — must truncate
    ]

    /// Build 907: a MOCK publish context (only used under the publish / glaze repro args), so the band rack
    /// resolves the seeded Clicks' names and a flick runs the full publish path without the live Supabase relay.
    /// AF69 widened this from one hard-coded name to `reproClickRoster`.
    var publishContext: PublishContext? {
        guard LightTableReproHarness.publishReproActive else { return nil }
        let mock = MockStreamRelayApiClient()
        let names = Dictionary(uniqueKeysWithValues: Self.reproClickRoster.map { ($0.id, $0.name) })
        // Same fall-back shape as the live context: an unknown id degrades to its prefix, never a crash.
        return PublishContext(relay: mock,
                              clickName: { names[$0] ?? String($0.uuidString.prefix(8)) },
                              streamingClickIDs: Self.reproClickRoster.map(\.id))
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
            // AF69 — which Clicks the FRAMES carry is a different question from which CHIPS show (chips come from
            // `streamingClickIDs` — see `reproClickRoster`). The glaze rig carries the WHOLE roster: its
            // auto-fire never runs, so a wide contributing set is free and enriches the contributing-Clicks
            // popover + lens chrome to boot. The publish repros keep the SINGLE `reproClickID` deliberately —
            // their auto-fire arms every `contributingClickIDs` + My Photos, so widening this would silently
            // turn their designed TWO-lane repro into a five-destination one.
            let clickRefs: [UUID]? = LightTableReproHarness.glazeTunerRepro
                ? Self.reproClickRoster.map(\.id)
                : (publishRepro ? [Self.reproClickID] : nil)
            // AF69 — the glaze rig seeds TWO frames, not the publish repro's five. JETSAM, measured: at five
            // frames the sim killed the app ~42s after launch (`RBSProcessExitStatus| domain:jetsam(1)`), because
            // the session hydrates a full 3024x4032 render per frame (~48MB each) on top of the originals. Forty
            // seconds is fine for a screenshot rig; it is useless for a TUNING rig, where Carl sits and works two
            // sliders for minutes. The five frames exist to give `-LightTablePublishRepro` real strip neighbours
            // for its cover-flow re-centering — the glaze tuner judges the STREAMS BAND and needs only a photo on
            // the table, so it buys headroom instead. Chip count is unaffected either way: the chips come from
            // `streamingClickIDs`, not from the frames.
            let frameCount = (publishRepro && !LightTableReproHarness.glazeTunerRepro) ? 5 : 2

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

            // A45 — `-LightTableVideoSeed` adds a PLAIN VIDEO to the strip, which is the only frame kind that
            // mounts the control band's sound glyph (`LightTableView.stripBandSound` gates on
            // `centredPlayableVideoFrame`). It is the strip's counterpart to `-LoupeChromeLive`, and it exists
            // for the same reason: without it this rig can seed every state of that band except the one carrying
            // the control this wave restored.
            //
            // The movie bytes are DUMMY, exactly as `LoupeChromeReproHarness` does it: the store seals
            // `renderMovie` opaquely — it never transcodes or inspects those bytes — so a placeholder is enough
            // to reach `.undecided` and draw. The consequence is honest and worth stating: the player never
            // becomes ready and its audio probe never resolves, so the glyph photographs in its `.unknown`
            // state — dimmed and inert, which is exactly what myClick shows before it knows whether a clip has
            // sound.
            let videoSeed = ProcessInfo.processInfo.arguments.contains("-LightTableVideoSeed")
            if videoSeed {
                let dummyMovie = Data(repeating: 0, count: 1024)
                let videoID = try store.putRenderingVideo(originalMovie: dummyMovie,
                                                          placeholderThumbnail: original,
                                                          isLivePhoto: false)
                try store.setVideoRender(id: videoID, renderMovie: dummyMovie,
                                         posterRender: cleanRender, faces: [])
            }

            let s = LightTableSession(store: store)
            try s.load()
            // The video is appended LAST, so the video seed opens on it rather than on the stills before it.
            s.currentIndex = videoSeed ? max(0, s.pageableFrames.count - 1) : 0
            s.manualObscureMode = true     // a tap in the loupe places a manual mask (AH5 reproduction)
            self.session = s
            self.frame = s.negativeFrames.first
        } catch {
            print("[LightTableRepro] seed failed: \(error)")
        }
    }
}
#endif
