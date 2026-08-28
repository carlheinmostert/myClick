import SwiftUI
import AVFoundation

/// The full-screen LOUPE — the Light Table's inspect + manual face-fix surface for one persisted frame.
///
/// REBUILT (issue #153, build-364 device feedback). The previous loupe was a HALF-WAY HOUSE: the negative
/// plate floated mid-size in the centre of the screen, visibly detached, with the frosted backdrop sliding
/// behind it during a pinch — and a double-tap then jumped to a SECOND, actually-fullscreen presentation.
/// Two inspect states, neither of them right. The model is now Carl's: "the boundaries of the screen should
/// be the film strip itself — it should remain intact; if I'm zooming, the picture will zoom inside of that."
///
/// THE FILM FRAME IS SCREEN-SHAPED, INSIDE THE SAFE AREA (issue #153 item 13 — the overscan fix). On entering
/// inspect the negative's frame (`NegativeTrimFrame` — the black rebate + BOTH perforation rows) scales up from
/// its in-strip footprint to fill a SCREEN-SHAPED region pinned just inside the top and bottom safe edges, so
/// BOTH perforation rows are FULLY VISIBLE (the previous build scaled the plate until the rows ran off both
/// edges). It SITS STATIC — never moves, never detaches; it IS the window chrome. The picture aperture is
/// whatever the middle allows; the photo aspect-fits inside it and zooms within. There is exactly ONE inspect
/// presentation; the old intermediate/fullscreen split is gone.
///
///  - ENTRY / EXIT. One motion: the plate grows from its in-strip size (`frameScale` from the entry ratio up
///    to 1) into the full-screen frame, and the reverse on exit — no intermediate floating rest.
///  - ZOOM / PAN happen INSIDE the frame's picture aperture. Pinch (fit -> 8x) scales the PHOTO within the
///    static frame, clipped to the aperture; a one-finger drag pans when zoomed. The FRAME and the BACKDROP
///    never move during zoom/pan (the background motion was the tell of the old model).
///  - DOUBLE-TAP. At fit -> exit to the strip; zoomed -> back to fit. No second fullscreen state.
///  - PINCH BELOW FIT -> the WHOLE frame shrinks back toward the strip (interactive dismiss): release past
///    the threshold exits, else it springs back to the full-screen frame.
///  - LOUPE-SLIDE at fit -> a horizontal drag slides CONTINUOUSLY (1:1) to the neighbour: the neighbouring
///    FULL-SCREEN frame drags in alongside (film moving through a fixed viewer), settles on release, and
///    syncs `session.currentIndex`. At zoom, horizontal = pan.
///
/// The face-fix model (decrypt-on-demand original, re-obscure-per-edit, the marker add / toggle / move /
/// resize / delete machinery) is preserved verbatim against the SAME `editFaces` working copy, the SAME
/// `SegmentationObscurer`, and the SAME `ManualFaceCapture` the review tray uses — only its rendering /
/// hit-testing lives inside the static aperture now, reusing the pure coordinate helper (`aspectFitRect`).
///
/// PRESENTATION. A frosted live-viewfinder backdrop (the same `FrostedViewfinderBackdrop` the table floats
/// over) shows through only AROUND whatever the frame does not cover — nothing when full-frame, but visible
/// during entry / exit / dismiss while the frame is scaled below the screen. The host (`LightTableView`)
/// hides the washing line, power switch, and drag hints while inspecting, so the loupe stands alone.
///
/// FLOW (the face-fix half, mirroring `ReviewView` against the pocket instead of `ReviewQueue`):
///  - Working copy. On appear it seeds a mutable `editFaces: [ReviewFace]` from the frame's persisted
///    `FaceRecord`s (via `FaceBridge.face`). All edits mutate this local copy.
///  - The original on demand. It decrypts the frame's original once (`session.original(of:)`) into
///    `original`. The throw is handled LOUD: on failure the editor stays VIEW-ONLY (markers render but are
///    non-interactive, no add/edit/persist) and logs — there is no original to re-obscure against.
///  - Re-obscured display render. Whenever `editFaces` changes it recomputes the obscured render from the
///    original + the hidden faces' rects using the SAME `SegmentationObscurer` the review tray uses, cached
///    in `display` and rebuilt only when the blur set changes.
///  - Persist on close / page. If `editFaces` changed from the seed, the final render is re-obscured and
///    persisted via `session.applyFaceFix(id:render:faces:)`. A persist throw is logged LOUD.
///  - STILLS ONLY for the two gated tools. `applyFaceFix` writes `renderBlob` and the thumbnail and never
///    `renderVideoBlob`, so on a Live Photo every mask edit and every erase covers the still while develop
///    ships the untreated movie beside it. Person removal (2026-07-26) and manual blur (2026-07-27) therefore
///    refuse on motion media via `StillOnlyEditAvailability`. FOCUS/DoF joined that file on 2026-07-28 but on a
///    NARROWER rule — refused on plain video only, because a video has no still to render against; a Live Photo
///    keeps working. Style remains deliberately untouched. The loupe hosts no Focus entry of its own (it only
///    READS `isDepthOfField`), so the gate lives on the shared pill and its host seams.
struct LightTableInspectEditor: View {
    @ObservedObject var session: LightTableSession
    /// The frame the editor opened on. While in focus mode the loupe-slide pages left/right between photos
    /// (at fit), which advances `session.currentIndex`; the live frame is then resolved from the session by
    /// index (see `frame`), not from this fixed value — so it only seeds the FIRST appearance.
    let initialFrame: LightTableFrame
    /// Label builders, evaluated live against the resolved frame so they stay correct as the user pages.
    let frameNumberFor: (LightTableFrame) -> String
    let positionLabelFor: (LightTableFrame) -> String
    /// The frosted backdrop's live frame — the same `ViewfinderModel.livePreview.displayImage` the table
    /// floats over, so the loupe's translucency matches the surface it rose from. nil falls back to the
    /// light no-frame frosted grey inside `FrostedViewfinderBackdrop` (in practice a simulator / rig state
    /// — on device the loupe is always opened off a live camera, so a frame is present).
    let liveFrame: CGImage?
    /// The TABLE's measured safe-area insets, threaded down from `LightTableView`'s top-level GeometryReader
    /// (wave-4 item 13 — the overscan fix). The loupe is mounted as the table's `inspectOverlay`, one level below
    /// the top surface; a GeometryReader nested there reports `safeAreaInsets == .zero` (the parent already
    /// consumed the safe area), so the loupe CANNOT read the real insets from its own geometry. The host reads
    /// them once and passes them in here; `frameRegion` insets the film by THESE, not by the nested zeros, so the
    /// bottom perforation row clears the home indicator instead of clipping at the glass edge.
    let safeArea: EdgeInsets
    /// THE DEVICE-TRUE SCREEN SIZE, threaded down from the viewfinder ROOT — the same root capture that feeds
    /// `safeArea`, extended to carry the SIZE too (issue #153 item 22 — the horizontal-overflow root cause). The
    /// loupe must NOT trust its own nested GeometryReader's `geo.size` on device: the `-LoupeDiagnostic` dump
    /// caught it reporting `583.5 x 892` where the real glass is `~402 x 874` — width inflated ~45% — which
    /// mis-centred the photo ~43pt left and ran the exit disc off the right edge. The host reads the true size at
    /// the root (where it is still honest) and passes it in here; the body prefers it over the nested reader
    /// whenever it disagrees (`LoupeFrame.loupeScreenSize`). Defaults to `.zero` so non-host callers (previews,
    /// the repro harness) fall back to the nested reader — exactly as `safeArea` defaults to `.zero` for them.
    var trueScreenSize: CGSize = .zero
    /// Mirrors the loupe's live photo `zoom` UP to the host so its floating-tool-pill surface can switch
    /// between `.loupeAtFit` and `.loupeZoomed` (each with its own persisted pill rest). Optional + defaulted
    /// nil so non-host callers (previews, repro harnesses, tests) are unchanged; when present the loupe writes
    /// `zoom` into it on every change.
    var loupeZoomBinding: Binding<CGFloat>? = nil
    // K33 — the host's `zoomToFitTrigger` zoom-to-fit command was retired with the bar's zoom-out control:
    // double-tap now TOGGLES fit <-> zoom (K32) and pinch handles finer zoom, so no external command remains.
    /// AH16 — a manual mask id to SELECT when the loupe first seeds (set by a strip Blur placement), so its
    /// dashed outline + move/resize/delete handles show immediately. nil for a plain double-tap open.
    var initialSelection: UUID? = nil
    var onClose: () -> Void
    // C7 (2026-07-26, the founder's set-vs-photo rule) — THE LOUPE HAS NO DECISION HOOKS. It used to take
    // `onKeepCurrent` / `onCutCurrent` for a vertical swipe at fit (north shredded the frame, south only
    // advanced the index — it never published). Both are GONE: the FILMSTRIP owns the SET of photos (shred,
    // publish, order), the LOUPE owns the PHOTO (zoom, pan, page, edit). Binning the photo you are inspecting
    // now means returning to the strip — that is the rule's intended consequence, not an oversight, so no
    // compensating per-photo Shred was added to the loupe's toolbar either.
    /// The loupe's fixed BOTTOM CONTROL BAND slot ("one large photo" surface), fed the live loupe frame. The host
    /// passes the SAME `LightTableControlBand` it mounts under the strip's centred plate (Lens · Provenance ·
    /// `index / total` counter), so the loupe carries an identical bottom bar. Shown only at fit (a bar over a
    /// pixel-peeked photo would cover what the user zoomed in to see); defaulted to an empty view so existing
    /// call sites (previews / the repro harness) compile unchanged. The loupe never mounts the Publish / streams
    /// rack — publishing is the strip's flick only (build 896).
    ///
    /// THE SECOND ARGUMENT IS THE SCRIM'S PAINTED EXTENT, and the host MUST pass it through to the band. The
    /// loupe's band is anchored to the screen's floor, so it commonly sits below the aspect-fit picture, over
    /// the frosted backdrop — where the gradient must not draw at all. Only the loupe can compute that (it owns
    /// the fitted picture rect), which is why it is handed to the host rather than left for the band to guess.
    /// The strip's own mount takes `LightTableBandScrimExtent.full` and is unaffected.
    var bottomBandRack: (LightTableFrame, LightTableBandScrimExtent) -> AnyView = { _, _ in AnyView(EmptyView()) }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The frame currently shown — resolved LIVE from the session index so loupe-slide paging tracks.
    /// `session.currentIndex` pages the NEGATIVES strip (undecided frames), which is where inspect is
    /// entered from. Falls back to the frame the editor opened on if the index is somehow out of range.
    ///
    /// RESOLVED THROUGH THE SHARED SEAM (`LightTableSession.editTargetFrame`), not by indexing the strip here.
    /// `LightTableView` resolves the TOOLBAR's per-photo target through the same call, so the host can never
    /// arm Remove / Face blur / Style / Focus / Undo against a different photo than this view is drawing. It
    /// used to: the loupe pages by mutating `session.currentIndex` and tells the host nothing (`onClose` is the
    /// only callback), so the host froze on the frame inspect opened on and every edit went to the photo the
    /// user had paged away from. One predicate, one answer, no drift between surfaces — do not re-derive it here.
    private var frame: LightTableFrame {
        session.editTargetFrame(inspectingID: initialFrame.id) ?? initialFrame
    }
    private var frameNumber: String { frameNumberFor(frame) }
    private var positionLabel: String { positionLabelFor(frame) }

    // MARK: feel constants (FIRST-PASS — Carl tunes on device)

    /// The deepest pinch-in — one continuous axis from fit (1x) up to here, anchored at the pinch point.
    /// This zooms the PHOTO inside the static frame, not the frame.
    private let maxPhotoZoom: CGFloat = 8
    /// Photo fit (1x). Pinch below it inside the aperture does nothing to the photo; the dismiss is driven
    /// by the FRAME scale instead (a pinch-in at fit shrinks the whole frame — see the gesture handler).
    private let fitZoom: CGFloat = 1
    /// K32 — THE LEVEL THE LOUPE OPENS AT. Now `.fit` (100% full-screen), NOT the medium rung: opening a photo
    /// from the film strip IS the strip->100% double-tap (K32), so it must land at fit and let PINCH take it
    /// beyond 100%. The old `.medium` default made a fresh inspect open already zoomed in, with no way back to the
    /// strip from there — the exact wrong behaviour the device log caught (opens at zoom≈2.8).
    private let defaultOpenLevel: LoupeZoomLevel = .fit

    /// The full-screen frame at rest is `frameScale == 1`. The interactive dismiss (and the entry/exit
    /// grow) drives `frameScale` between this floor and 1. The floor is the smallest the live dismiss lets
    /// the frame shrink to before release decides — it still reads as heading back to the small in-strip
    /// plate without vanishing under the finger.
    private let frameFitScale: CGFloat = 1
    private let frameDismissFloor: CGFloat = 0.5
    /// Release a dismiss below this frame scale -> exit to the table; above it -> spring back to full frame.
    /// ~0.78 == "you pulled it most of the way closed" (iOS-Photos close-into-grid feel).
    private let frameDismissReleaseThreshold: CGFloat = 0.78
    /// The frame scale the plate STARTS at on entry — it grows from here to 1. The overlay is NOT matched-
    /// geometry-linked to the strip plate (no shared namespace), so there is no pixel-continuity contract to
    /// honour; this is a faithful-FEELING first-pass, not the literal in-strip ratio. (The real plate is
    /// ~320pt against a ~393pt screen, ~0.81 wide; 0.42 starts the grow-in smaller than that on purpose so the
    /// "small negative swelling up to fill the screen" reads. Carl tunes the feel on device.)
    private let frameEntryScale: CGFloat = 0.42

    /// Loupe-slide: travel past this fraction of the screen width (1:1 with the finger) commits the page;
    /// short of it the neighbour snaps back. ~28% reads as a deliberate flick, not a twitch.
    private let slideCommitFraction: CGFloat = 0.28
    /// End-of-strip rubber-band: a drag past the first/last negative tracks the finger at this reduced
    /// rate so the reel resists but still gives (iOS over-scroll feel).
    private let slideRubberBand: CGFloat = 0.35
    /// Spring used to settle every committed/sprung-back hand gesture. Quick, lightly damped.
    private let settleResponse: Double = 0.34
    private let settleDamping: Double = 0.82
    /// The entry grow + the dismiss/exit travel beat. Short enough that entry/exit feel decisive.
    private let growResponse: Double = 0.32
    private let growDamping: Double = 0.86
    private let dismissExitDuration: Double = 0.22

    // MARK: photo zoom / pan state (hand-driven; one continuous axis INSIDE the aperture)

    /// The live PHOTO zoom relative to fit. 1 == fit; > 1 == zoomed in (pan enabled). A pinch drives it
    /// directly; it never drops below fit (a pinch-in at fit drives the FRAME dismiss instead).
    @State private var zoom: CGFloat = 1
    /// The zoom committed at the START of the current pinch — `zoom` is `gestureZoom * committedZoom`, so a
    /// pinch resumes from where the last one left off rather than snapping to 1.
    @State private var committedZoom: CGFloat = 1
    /// The pan translation of the zoomed photo, in aperture points, clamped to the content so the image
    /// can't be dragged off its own edges. Zero at fit.
    @State private var pan: CGSize = .zero
    /// Pan committed at the START of the current one-finger drag, so a drag resumes from the last position.
    @State private var committedPan: CGSize = .zero
    /// The pinch's anchor in the aperture's local space (unit coords, 0...1), captured on the first pinch
    /// tick so the zoom grows AROUND the pinch point rather than the centre.
    @State private var pinchAnchor: UnitPoint = .center

    /// THE CURRENT DISCRETE ZOOM LEVEL (#17) — the rung the photo is RESTING on (fit · medium · max). The live
    /// `zoom` may travel continuously DURING a pinch for feel, but on release it snaps to this rung's scale.
    /// Drives the loupe's own snap/double-tap behaviour; the bar's depth gauge reads `PillNavDepth` (F15), not
    /// this, so it is no longer mirrored up to the host.
    @State private var zoomLevel: LoupeZoomLevel = .fit

    // MARK: frame scale + slide state (the WHOLE-frame transforms — entry/exit/dismiss/slide)

    /// The whole-frame scale. 1 == the static full-screen frame. < 1 == either the entry grow not-yet-
    /// finished or the interactive dismiss in progress (the frame shrinking back toward its in-strip size).
    /// During zoom/pan this stays pinned at 1 — the frame NEVER moves while the photo zooms.
    @State private var frameScale: CGFloat = 1

    /// The loupe-slide page drag, in screen points (1:1 with the finger at fit). Negative slides toward the
    /// NEXT negative (finger left), positive toward the PREVIOUS. Settles to 0 on release after the index
    /// moves (the reel re-centres on the new frame), or springs back to 0 if short / rubber-banded.
    @State private var slide: CGFloat = 0

    /// Drives the entry grow exactly once on appear (so `frameScale` springs from the entry ratio to 1).
    @State private var entered = false

    // MARK: face-fix state (preserved from the previous editor)

    @State private var editFaces: [ReviewFace] = []
    @State private var seedFingerprint: [FaceFingerprint] = []
    @State private var original: CGImage?
    /// The DoF "refine focus" brush (Obscure Styles spec section 4.1). Seeded with the auto-kept dabs when
    /// the brush tool turns on, so the user corrects auto rather than starting blank; on stroke-end it drives
    /// `session.applyDoFBrush`. Visual feel is device-truth; the seed + resolve logic is unit-tested.
    @State private var dofBrush = PersonBrushMask()
    @State private var display: CGImage?
    @State private var displayBlurKey: [CGRect] = []
    /// The style token the cached `display` was rendered in — part of the change key, so a rack
    /// restyle while the loupe is open rebuilds the render (blur set alone no longer suffices).
    @State private var displayStyleToken: String = ""
    /// The DoF state the current `display` was rendered under — the third display-cache key
    /// (alongside `displayBlurKey` + `displayStyleToken`), so the pill's DoF toggle re-renders
    /// the open loupe instead of leaving a stale non-DoF (or stale DoF) preview.
    @State private var displayDoFKey = false
    /// The DoF brush fingerprint the current `display` was rendered under (item 4) — folded into the display
    /// cache key so a brush correction (which changes neither the blur set nor the DoF flag) still rebuilds.
    @State private var displayBrushKey = 0
    /// The erased-face count the current `display` was rendered under (item 4) — so a removal / undo rebuilds
    /// the cached render even though the blur set / style / DoF flag are unchanged.
    @State private var displayRemovedKey = 0
    @State private var selectedFaceId: UUID?

    // MARK: remove-person UX flow state (design spec section 4.2)

    /// Whether the removal ACTIVATION HINT ("Tap someone to remove them", spec a) has been dismissed for the
    /// current tool-on session — it fades the moment the user first acts (auto-zooms or selects). Re-shown when
    /// the removal tool is toggled off then on again.
    @State private var removalHintDismissed = false

    /// v2 (brush-to-trace) — the removal "brush to remove" stroke the user paints over the person to erase. Empty
    /// until they brush (removal never seeds — the user indicates exactly who). On stroke-end it resolves against
    /// the faces (`RemovalBrushResolver`): a recognised person REFUSES, a detected stranger becomes a
    /// `.face` pending removal, an undetected person a `.trace` pending removal. Reuses the SAME `PersonBrushMask`
    /// family the DoF refine brush uses. Cleared when the tool switches off, the frame changes, or a removal
    /// resolves/cancels.
    @State private var removalBrush = PersonBrushMask()
    /// The removal awaiting confirm (spec section 4.2 change c). nil = nothing pending (the brush is live).
    /// Non-nil shows the ARM-CONFIRM RING (X54) and hides the brush; a two-tap arm→confirm erases, Cancel clears it.
    @State private var pendingRemoval: PendingRemoval?

    // MARK: X54 — the removal ARM-CONFIRM ring state (REPLACES the retired centre-screen modal confirm CARD)

    /// Whether the removal tile is ARMED (first tap taken, awaiting the confirm tap). The SHARED `ActionTile`
    /// ring renders off this + `removalArmProgress`, EXACTLY as the tool-card Develop / Shred actions do — the
    /// component is reused, never reinvented. Carl: NO modal confirms anywhere.
    @State private var removalArmed = false
    /// The armed countdown ring's raced fraction (0→1), driven by `removalArmTask`. Pinned FULL (static) under
    /// reduce-motion, mirroring the pill.
    @State private var removalArmProgress: CGFloat = 0
    /// The wall-clock countdown that races the ring and auto-DISARMS at the end (it never removes on its own —
    /// only the confirm tap does). Cancelled on confirm / cancel / re-arm / pending-cleared. Mirrors
    /// `FloatingToolPill.armID`: the host owns the timer BY DESIGN so `ActionGate` stays a pure, testable law.
    @State private var removalArmTask: Task<Void, Never>?

    /// A resolved-but-not-yet-confirmed removal target (person-removal v2): a detected face (stranger OR
    /// recognised — the latter gets a named confirm, build 1568 F3), or an undetected person to trace.
    private enum PendingRemoval: Equatable {
        case face(UUID)                 // a detected face under the brush — erase that instance after confirm
        case trace(PersonBrushMask)     // no known face under the brush — trace the brushed region
    }

    /// AH25 — true ONLY when the decrypt genuinely THREW (view-only). The selected manual mask's action-button
    /// row (move/resize/delete) gates on this, NOT on `editable` (`original != nil`). On AUTO-open the loupe seeds
    /// `selectedFaceId` and decrypts `original` in the SAME `seed()` call; gating the buttons on `editable` made the
    /// row couple two computed properties (`editable` AND `selectedFace`), so the seeded selection's row missed the
    /// first paint while `original` propagated — the dashed outline (gated only on the selection, item E) showed but
    /// the buttons did not, exactly as the founder saw (they only appeared after an interactive re-tap, by which
    /// point `original` was long-decrypted). Gating on "a manual mask is selected AND decrypt did not fail" makes the
    /// buttons paint WITH the outline on the seeded auto-selection, and still hides them honestly on the genuine
    /// view-only failure (the decrypt threw) — never a fake editor. Defaults false; set true only in `seed()`'s catch.
    @State private var decryptFailed = false

    // MARK: "Who is this?" teach state (item 52 — the live-surface teach flow, PROTOCOL §4.7)

    /// The obscured detected face the user tapped to identify (nil = no dialog). A tap on a blurred detected
    /// face opens the roster picker over THIS id; picking a name teaches + un-blurs it, "Show anyway" reveals
    /// without teaching (the old toggle). The SAME flow `ReviewView` runs, ported onto the live surface.
    @State private var whoIsThisFaceId: UUID?
    /// A quiet, honest note (title + line) shown when a correction did not fully land — too poor to teach, the
    /// tapped face could not be confirmed (proximity guard, spec §14 — then the face also stays blurred), or
    /// the profile write failed (storage, named as such). PROTOCOL §4.7 — refusals are surfaced, never silently
    /// swallowed. Identical copy to `ReviewView`, so the two surfaces read as one.
    @State private var correctionNote: (title: String, message: String)?
    /// AI4 — the tap-to-explain popup for a face's match score. Set when a tap lands on a scored face's caption
    /// band (`scoreCaptionTarget`); presents the founder-approved `RecognitionScoreExplanation` copy. Purely a UI
    /// overlay — never written into the photo. nil when nothing is being explained.
    @State private var scoreExplanation: (title: String, message: String)?
    /// Plain-video playback is embedded directly in the loupe aperture. Live uses key-photo scrub + X5 long-press.
    @StateObject private var videoSurface = EmbeddedRenderMovieController()
    /// X5 — in-aperture Live Photo long-press (`PHLivePhotoView`) for the loupe.
    @StateObject private var liveAperture = LivePhotoApertureController()
    /// X34 — the Live key-photo SCRUBBER's real player (an `AVPlayer` over the decrypted obscured render movie),
    /// mirroring `videoSurface`. Backs the scrubber bar's true duration + play-head + seek + play button. Separate
    /// from `liveAperture` (which stays the X5 press-and-hold motion preview).
    @StateObject private var liveScrubSurface = EmbeddedRenderMovieController()

    // MARK: - the Live key-photo prompt (the transient offer that replaced the permanent button)

    /// The live offer raised by a scrub-end, or nil at rest. See `LoupeKeyPhotoPrompt`.
    ///
    /// The prompt's RECT is deliberately not state beside this: it is a pure function of the chrome-stack
    /// placement and the glass width (`keyPhotoPromptRect(screen:region:)`), both of which the tap handler
    /// already has in hand. Deriving it in both places from one function means the hit target cannot drift off
    /// the pixels that were drawn, and there is no binding to write back during a layout pass.
    @State private var keyPhotoOffer: LoupeKeyPhotoPrompt.Offer?
    /// Mounted transport row's LOCAL height (`LoupeTransportMeasuredHeightKey`). Nil until first layout; the
    /// chrome then seats with `LoupeChromeStack.effectiveTransportHeight` so a Dynamic-Type-taller caption
    /// (device: 72.33 vs a composed 65) gets a seat that fits and the Live key-photo prompt still clears its top
    /// (AN-T4 A). It moves NOTHING ELSE: the aperture reserves nothing, and both rows' bottom edges are fixed
    /// off the region floor — a measurement that lands mid-flight must never resize the photo or shift a row.
    @State private var measuredTransportHeight: CGFloat?
    /// The Lens/Provenance band's TAP TARGETS in true-glass loupe space (`LightTableBandTargetsKey`), so
    /// `handleCatcherTap` can swallow a tap that belongs to the band. Empty while the band is hidden (at zoom),
    /// which is also when `LightTableBandHitGate.swallowsTap` is told not to swallow at all.
    ///
    /// WHY THIS IS NEEDED AT ALL — see `LightTableBandHitGate`. `LoupeTapCatcher` is a WINDOW-level recogniser
    /// that never hit-tests, so putting a bigger `contentShape` on the band's labels (which is the whole fix on
    /// the filmstrip) does not stop the loupe placing a mask underneath: both fired on the same touch.
    @State private var bandTapTargets: [CGRect] = []
    /// THE PARKED SCRUB FRAME — what keeps "it stays on the frame I scrubbed to" true.
    ///
    /// `liveScrubActive` used to drop the instant the finger lifted (`isPlaying || isScrubbing` both false), so
    /// the aperture reverted to the static poster. That was invisible only because scrub-end COMMITTED, which
    /// rewrote the poster to be the scrubbed frame. Now that scrubbing no longer commits, nothing would hold the
    /// picture there — it would snap back mid-prompt, and the prompt would be offering a frame the user could no
    /// longer see.
    ///
    /// So a scrub-end PARKS the surface: the render-movie layer stays up, showing the frame under the play-head,
    /// until something legitimately changes the picture. Dismissing the prompt is NOT one of those things — that
    /// is the founder's explicit ruling, and it is why this outlives `keyPhotoOffer`. The displayed frame and the
    /// stored key photo are allowed to diverge; only a commit, a Reset, or paging to another frame reconciles
    /// them.
    ///
    /// A SECOND CAUSE PARKS IT TOO (G1/A96): an identity tap on a track marker while THIS surface drives the
    /// picture (`handlePhotoTap`'s `.identify` branch). The pause there must not let `liveScrubActive` collapse —
    /// with the surface down, `trackingSurface` goes nil, the aperture snaps to the poster, and `whoIsThisFace`'s
    /// drawn rung loses the very track the menu is about (a mid-clip arrival has no poster entry, so its toggle
    /// label would fall to the `?? true` default and mislabel a kept track). The park holds the tapped frame under
    /// the open menu. It is NOT cleared on menu dismiss — same ruling as the key-photo prompt above: dismissing a
    /// prompt must not move the picture — and the same reconcilers (page-away, key-photo commit/Reset) clear it.
    @State private var liveScrubParked = false

    // MARK: marker-drag state (item 14 — the container drag OWNS the handles, so they stop being starved)

    /// The selected face's MOVE and RESIZE handle frames, in the loupe container's coordinate space, reported
    /// up from the rendered handles via `HandleFramePreference`. The container drag reads these to decide, on
    /// its START location, whether a drag grabs a handle (continuous move/resize) or falls through to pan/slide
    /// — the root-cause fix for "a parent highPriorityGesture starves a child drag" (the gotcha in reverse).
    /// `.null` until the selected face renders its handle row.
    @State private var moveHandleRect: CGRect = .null
    @State private var resizeHandleRect: CGRect = .null
    /// K31 — the selected face's DELETE button frame (loupe space), reported like the move/resize handles. The
    /// touch probe routes a tap inside it (grown to a comfortable target) to `deleteSelected()` — so deleting no
    /// longer depends on the trash's descendant `.onTapGesture` surviving gesture arbitration, and a near-miss
    /// can never fall through to "place a new mask".
    @State private var deleteHandleRect: CGRect = .null

    // K16 FOURTH FIX — the single/double tap are now UIKit `UITapGestureRecognizer`s (`LoupeTapCatcher`) with
    // deterministic delivery + a real require-to-fail relationship, so the SwiftUI touch-probe state (down time,
    // travel, second-tap detection, grace-window work item) is GONE. UIKit owns tap qualification and the
    // single/double disambiguation; the only SwiftUI touch state left is the AH28 grab-buzz flags below.

    #if DEBUG
    // MARK: device-truth diagnostic state (issue #153 items 22 / 12 / 25 — launch-arg gated, DEBUG only)

    /// The chrome frames (exit disc, frame chip, photo layer) the loupe's elements report into the named loupe
    /// space, collected for the diagnostic dump. `.null` for any element that never rendered a frame — the smoking
    /// gun for item 12 (the exit disc that "never renders visibly" on device). Empty when the diagnostic is off.
    @State private var diagChromeFrames: [LoupeChromeElement: CGRect] = [:]
    /// The loupe's OWN nested GeometryReader safe-area reading — captured to compare against the threaded
    /// `safeArea` the host passes in (the core hypothesis: the two diverge on device).
    @State private var diagNestedSafeArea: EdgeInsets = EdgeInsets()
    /// One-shot guard so the dump writes exactly once per loupe open (after decrypt + first layout), not on
    /// every layout pass. Cleared after Reset / Make Key Photo so that path can overwrite the JSON.
    @State private var diagWritten = false
    /// When the first write happened before the transport row reported a measured height, allow exactly one
    /// upgrade rewrite once that preference lands (never hard-block the first write on transport).
    @State private var diagTransportUpgraded = false
    /// Set when a key-photo prompt choice just ran — becomes `faces.keyPhotoBranch` / `trigger` on the next write.
    @State private var diagKeyPhotoBranch: String? = nil
    #endif
    /// Which handle (if any) the in-flight container drag grabbed at its start, and the selected face's rect at
    /// that instant. The drag applies its CUMULATIVE translation to this committed anchor every tick, so the
    /// region follows the finger continuously with no per-tick compounding. nil == the drag is panning/sliding.
    @State private var activeHandle: MarkerHandleKind?
    // C7 — the cut/keep decision STATE is gone with the gesture (`decisionDrag`, `decisionCrossed`,
    // `committingDecision`, `decisionFadeOpacity`). The loupe no longer decides anything, so it no longer
    // tracks a swipe's travel, latches a threshold crossing, or cross-dissolves to a successor frame.
    /// The continuous Core Haptics engine for the handle move/resize buzz (item 12). Lazy + fail-silent on a
    /// device without haptics AND on the simulator (every verb no-ops), so the editor never special-cases either.
    @State private var handleHaptics: CutHapticsDriving = CutHapticsEngine()
    @State private var handleDragAnchorRect: CGRect = .zero
    /// AH28 — has the touch-down grab buzz already fired for the CURRENT finger-down? The scoped touch-down
    /// detector (`loupeTouchProbe`) sets this so the buzz fires exactly once per touch; cleared on lift.
    @State private var handleGrabBuzzed = false
    /// AH28 — did the touch-DOWN detector (not the 6pt drag) deliver the grab haptic this gesture? When true,
    /// `beginHandleDrag` skips its own grab tap/buzz so the two don't double up; reset when the grab ends.
    @State private var handleGrabHapticFired = false

    // C7 — AH26 / #277's SUSTAINED "feeding into the off-screen laser" buzz engine (`feedHaptics` /
    // `feedBuzzing`) is DELETED. It existed only to make the loupe's north shred-swipe felt; with that gesture
    // switched off nothing drives it. The `CutHapticsEngine` TYPE stays — the strip's own cut still owns an
    // instance (`LightTableView.cutHaptics`), and the loupe still owns `handleHaptics` for the marker
    // move/resize grab buzz. Only this loupe-north instance went.

    // The SAME obscurer + reverse-detector the review tray uses.
    private let obscurer: ImageObscuring = SegmentationObscurer()
    private let manualCapture = ManualFaceCapture()

    /// Editing is only possible once the original decrypted. Without it there is nothing to re-obscure
    /// against, so markers render for context but do not accept taps/handles (fail-loud, not fake).
    private var editable: Bool { original != nil }

    /// Whether the shared touch-up brush is ARMED for THIS photo right now (build 1568 F6). Armed in EITHER
    /// edit mode: DoF refine (`dofBrushMode`, only while this photo carries DoF) or removal erase
    /// (`removeMode && removeBrushMode`). While armed the loupe does NOT mount its one-finger pan/slide at all
    /// (not merely an unreachable `minimumDistance` — a parent high-priority SimultaneousGesture still starved
    /// the brush overlay twice), so `PersonBrushOverlay` owns the drag and paints. Two-finger pinch stays
    /// alive. The two modes are mutually exclusive, so at most one brush is ever armed. This is the SINGLE
    /// notion of "brush owns this photo's drag" — the strip's `session.editToolArmed` is the coarser sibling
    /// (any brush mode on, regardless of photo) used only to gate the filmstrip pan.
    private var brushArmed: Bool {
        guard editable else { return false }   // view-only (decrypt failed): no brush is mounted — keep pan alive
        return LoupeBrushGesturePolicy.brushArmed(
            editable: true,
            dofBrushMode: session.dofBrushMode,
            dofOnThisPhoto: session.isDepthOfField(frame.id),
            removeMode: session.removeMode,
            removeBrushMode: session.removeBrushMode,
            removalAllowed: removalAvailable)
    }

    /// STILLS-ONLY EDITS for the INSPECTED photo, from the one predicate every surface reads
    /// (`StillOnlyEditAvailability`). Governs PERSON REMOVAL (founder decision 2026-07-26) and MANUAL BLUR
    /// (founder decision 2026-07-27) — one media answer, two tools, so the loupe cannot let one through and
    /// refuse the other. Focus/DoF and Style are deliberately NOT gated by it (they only ever ADD obscuring).
    ///
    /// A plain video already failed closed here by accident — a movie decrypts no still `original`, so
    /// `editable` is false and neither tool mounts. A LIVE PHOTO did not: `isEmbeddedVideo` excludes it
    /// (`frame.isVideo && !frame.isLivePhoto && …`), so the loupe treats it as an ordinary editable still and
    /// the erase brush, the arm-confirm ring, the erase, AND every manual-mask edit all worked — on the STILL
    /// half only, while develop pairs that still with the untreated render movie. This closes it explicitly
    /// rather than leaning on a side effect of the decrypt path.
    private var stillOnlyEditsAvailable: Bool { StillOnlyEditAvailability.allows(frame) }

    /// The removal arm of `stillOnlyEditsAvailable`, kept as its own name because the removal mounts read it by
    /// tool rather than by rule. Same answer — one predicate, never two.
    private var removalAvailable: Bool { stillOnlyEditsAvailable }

    /// Refuse a MANUAL BLUR edit on motion media and say why (founder decision 2026-07-27). The loupe
    /// surfaces `session.lastError` in `loupeRefusalBanner` — and as of C49 it genuinely does. Before
    /// that the banner was nested inside `removalOverlay`, which cannot mount for a `.livePhoto` or
    /// `.video` verdict: exactly the verdicts this function refuses on. The claim was aspirational and
    /// every refusal raised here was silent. Returns true when the edit may proceed. Manual blur is the fallback for a person the DETECTOR
    /// MISSED: missed on the still means no track on the render movie, so a mask that only reaches `renderBlob`
    /// leaves them fully visible in the published motion. See `StillOnlyEditAvailability`.
    private func allowManualBlurEdit() -> Bool {
        let verdict = StillOnlyEditAvailability.verdict(for: frame)
        guard !verdict.isAvailable else { return true }
        if let hint = verdict.refusalHint(for: .manualBlur) { session.lastError = hint }
        return false
    }

    /// Presentation bindings for the two dialogs `body` raises, hoisted out of the chain for the same reason
    /// `scoreExplanationAlert` was factored out: an inline `Binding(get:set:)` is expensive to infer, and with
    /// AN4 A19's render-revision `.onChange` added the body went over the type-checker's ceiling and the build
    /// failed outright. Behaviour is unchanged — same getter, same nil-on-dismiss setter.
    ///
    /// Both waves that merged into this file hoisted `whoIsThisPresented` independently, and for the same
    /// reason: inline, its two closures were the expression the type-checker gave up on. The error it reported
    /// named THAT line while the real cost was the whole body's budget, so it pointed nowhere near whatever had
    /// just been added. This body is at the ceiling — put new work in methods and lift compound expressions out.
    private var whoIsThisPresented: Binding<Bool> {
        Binding(get: { whoIsThisFaceId != nil }, set: { if !$0 { whoIsThisFaceId = nil } })
    }

    private var correctionNotePresented: Binding<Bool> {
        Binding(get: { correctionNote != nil }, set: { if !$0 { correctionNote = nil } })
    }

    /// AN4 A19 — the inspected frame's RENDER REVISION (`LightTableSession.renderRevision(of:)`), hoisted out of
    /// `body` for the same reason `renderRefreshToken` is: an inline `session.renderRevision(of: frame.id)` in an
    /// `.onChange(of:)` pushed this body past the type-checker's budget and failed the build outright. A change
    /// here means a NEWER obscured render movie landed for the frame under the loupe, so both playback surfaces
    /// (and the Live pairing) must reload rather than keep the asset they hold.
    private var frameRenderRevision: Int { session.renderRevision(of: frame.id) }

    /// The loupe's photo render IDENTITY (redesign 2026-07-08 — item 4). The zoomed loupe holds its own drawn
    /// image (`displayedImage`), and SwiftUI's value diff of a nested `CGImage` did NOT detect a depth-of-field
    /// toggle (or an erase) while zoomed — the user saw stale pre-DoF pixels until an unrelated re-zoom. Keying
    /// the photo view on this identity (mirroring `CentrePlateRenderKey`) folds in the drawn pixels' object
    /// identity PLUS `dofApplied` + the brush fingerprint + the erased count + the style token, so a DoF toggle
    /// or removal remounts the photo and shows the fresh render IMMEDIATELY at any zoom. The `.onChange` hooks
    /// that rebuild `display` when DoF / removal state flips are what mint the new pixels this key then remounts.
    /// A composite token folding the render axes the loupe's cached `display` must react to while open (item 4):
    /// the DoF flag, the DoF brush fingerprint, and the erased-face count for the inspected frame. A single
    /// `.onChange(of:)` on this (rather than three separate ones) keeps the body inside the type-checker's budget.
    private var renderRefreshToken: Int {
        var h = Hasher()
        h.combine(session.isDepthOfField(frame.id))
        h.combine(session.dofBrushFingerprint(for: frame.id))
        h.combine(editFaces.filter { $0.isRemoved }.count)
        return h.finalize()
    }

    /// THE PHOTO ON SCREEN PAIRED WITH ITS EDIT-STACK DEPTH — the signal the host-undo hook watches. Live in the
    /// body because `session.editHistory` is an `ObservableObject` whose `objectWillChange` the session forwards
    /// (see `LightTableSession.editHistoryForwarder`), so a push/pop re-runs this body and `.onChange` sees it.
    ///
    /// THE ID IS PART OF THE VALUE ON PURPOSE. Depth alone drops when the user PAGES to a neighbouring negative
    /// with a shallower stack, which is not an undo — `seed()` already owns that path, and a resync racing it
    /// would fight over `display`.
    private var editStackDepth: LoupeEditStackResync.StackDepth {
        LoupeEditStackResync.StackDepth(photoID: frame.id, depth: session.editUndoDepth(for: frame.id))
    }

    private var loupeRenderKey: CentrePlateRenderKey {
        CentrePlateRenderKey(
            frameID: frame.id,
            // A48 — A RENDERING CLIP IS EXEMPT FROM THE SOURCE IDENTITY, and it has to be. This key is the drawn
            // photo's `.id`, so a change REMOUNTS the image view. While a clip renders, `displayedImage` is the
            // worker's newest frame, which is a BRAND NEW `CGImage` about four times a second — so the key would
            // churn at 4Hz and tear down / rebuild the picture on every tick, for nothing. Pinning it to the
            // placeholder's identity holds the key still and lets SwiftUI update the image BY VALUE, which is
            // what it does well.
            //
            // Nothing is lost by exempting it: the key exists so a DoF toggle / restyle / erase while ZOOMED
            // repaints immediately, and a rendering clip is view-only (`seed()`'s decrypt throws, so `editable`
            // is false) — none of those edits can happen on it. The moment the render lands the frame stops
            // being `.rendering`, the key returns to the real source, and that transition remounts once, which
            // is exactly the "developed" flip.
            //
            // A91 — a RE-DEVELOPING developed clip is exempt for the SAME 4Hz reason: `displayedImage` returns
            // the worker's live frame for it too now, so the exemption keys on the shared predicate
            // (`wearsDevelopingTreatment`), never on `.rendering` alone. Its still anchor is the thumbnail as
            // well — stable for the life of the re-render, and the `applyVideoRender` poster patch mints a new
            // thumbnail image, so the finished flip still remounts exactly once.
            source: ObjectIdentifier(wearsDevelopingTreatment ? frame.thumbnail : displayedImage),
            dofApplied: session.isDepthOfField(frame.id),
            styleToken: session.effectiveStyle(for: frame.id).token,
            dofBrushFingerprint: session.dofBrushFingerprint(for: frame.id),
            removedCount: editFaces.filter { $0.isRemoved }.count)
    }

    /// The blur rects (hidden faces) — the obscurer input, and the change key for the display cache.
    private var blurRects: [CGRect] { editFaces.filter { $0.isHidden }.map { $0.rect } }

    /// A91 — does the inspected frame wear the DEVELOPING treatment? First render (`.rendering`) or a
    /// developed clip whose re-development is owed. Hoisted per this file's type-checker-ceiling rule and
    /// delegating to the session's single predicate (`showsDevelopingChrome`), so this surface and the strip
    /// cannot drift. Read by the live-picture gate (`displayedImage`), the render-key 4Hz exemption
    /// (`loupeRenderKey`), and the A66 diag rects.
    private var wearsDevelopingTreatment: Bool { session.showsDevelopingChrome(frame) }

    /// X5 / X34 / A91 — may the loupe's LIVE-PHOTO motion surfaces (the press-and-hold preview, the
    /// key-photo scrubber, and their transport row) run for this frame? ONE hoisted read, so every mount
    /// gate, every loader guard, and the diagnostic transport read key on the SAME answer. Refuses for the
    /// whole of the developing treatment — a first render or an A91 re-development — because the paired
    /// movie those surfaces would play is the superseded render, and playing it in colour while the chrome
    /// says work is happening is the invisible-re-render confusion A91 repaired.
    private var livePlaybackAllowed: Bool {
        LivePhotoApertureChrome.loupePressEnabled(isLivePhoto: frame.isLivePhoto,
                                                  isDeveloping: wearsDevelopingTreatment)
    }

    /// THE ONE IMAGE THE LOUPE DRAWS, and the ONE honest size every piece of loupe math reads (issue #153
    /// item 22 — the horizontal-fit / face-fix-projection root cause). Until the original decrypts this is the
    /// persisted obscured render; once it does it is the live re-obscured `display`. EITHER WAY its pixel
    /// dimensions are the coordinate space `editFaces[].rect` live in (the obscurer preserves the original's
    /// extent, and the persisted render was obscured from the same original at capture), so the fit rect, the
    /// marker projection, the pan clamp, AND the tap un-projection MUST all measure against THIS — never a
    /// second, separately-fetched size. The previous code computed `fit` from this image but un-projected taps
    /// against `original.width/height`: identical in the common case, but a divergence (e.g. an orientation
    /// transpose where the decrypted original's W/H differ from the drawn render's) silently mis-scaled the
    /// face-fix tap, the exact "something is lying about dimensions" the item-22 audit names. One size, here.
    ///
    /// FULL-RES INVARIANT UNDER LAZY HYDRATION (wave-lazy-render). `editFaces[].rect` live in FULL-RES pixels, so
    /// the coordinate basis MUST be the full-res extent — NEVER the thumbnail. The resolution order guarantees it:
    /// `display` (full-res, re-obscured from the decrypted original — set synchronously in `seed()` whenever the
    /// frame is editable) ?? the hydrated full render (the inspected frame is in-window, so normally hydrated) ??
    /// an on-demand decrypt of the persisted full render ?? — only on the view-only failure path, where NO
    /// coordinate edit can happen — the thumbnail as a last-resort placeholder. So whenever the loupe is editable,
    /// `displayedImageSize` is the genuine full-res extent and the marker projection / tap un-projection hold; the
    /// thumbnail is reachable only when editing is already impossible (privacy: never the raw original).
    ///
    /// A48 — AND ON A CLIP THAT IS STILL RENDERING, THE THUMBNAIL FALLBACK IS A LIE ABOUT THE PICTURE'S SHAPE.
    /// A `.rendering` item's `thumbnail` is `ViewfinderModel.neutralVideoPlaceholder()`: a 256x256 SQUARE of flat
    /// grey 0.16, deliberately content-free. Every ladder rung above it is empty at that point (no `display` —
    /// `seed()`'s decrypt throws for a rendering clip; no `render`; nothing in the pocket), so the loupe fell all
    /// the way through to it and `aspectFitRect` measured a SQUARE that has nothing to do with the clip. That
    /// square IS the grey block Carl saw paging onto a rendering clip (A-T71), and any chrome drawn against that
    /// `fit` would have traced the wrong rectangle. Returning the newest OBSCURED frame the worker has written
    /// gives `fit`, `loupePictureRect`, the band scrim and the chrome ONE true picture to measure, with no second
    /// geometry anywhere. It is never the scene frame — that is the whole reason the placeholder exists — and the
    /// loupe is view-only here (`editable` is false), so no coordinate edit rests on it.
    ///
    /// A91 — a RE-DEVELOPING developed clip shows the live frame too (`wearsDevelopingTreatment`, never
    /// `.rendering` alone). The session stores the worker's live picture for ANY frame; gating the draw on
    /// `.rendering` was one of the traced reasons a re-render was invisible — the newest obscured frame
    /// existed and nothing showed it. While no live frame has arrived yet the ladder below still answers
    /// with the developed render, which is the honest picture for a re-render that has not produced one.
    private var displayedImage: CGImage {
        if wearsDevelopingTreatment, let live = session.latestRenderedFrame[frame.id] { return live }
        // Committed movie-res key: resting pixels ARE `frame.render`. Never prefer a re-obscured shutter
        // `display`, and never fall back to `session.render(of:)` (pocket shutter poster) while a key is set.
        if LoupeKeyPhotoDisplaySync.preferCommittedKeyStill(keyPhotoTimeSeconds: frame.keyPhotoTimeSeconds) {
            return frame.render ?? display ?? frame.thumbnail
        }
        return display ?? frame.render ?? (try? session.render(of: frame.id)) ?? frame.thumbnail
    }
    private var displayedImageSize: CGSize {
        CGSize(width: displayedImage.width, height: displayedImage.height)
    }
    /// A91 — the embedded movie layer is the DEVELOPED clip's playback surface, so it stands down for the
    /// whole of the developing treatment, never only a first render. A developed clip re-developing still
    /// has a render movie on disk, but it is the SUPERSEDED one: keeping it playing (in colour, over a
    /// still picture hidden at opacity 0) was the loupe half of the A91 invisibility — the re-render ran
    /// for minutes with nothing on this surface saying so. While the treatment is worn, the still picture
    /// (the worker's live frame, in grey) owns the aperture — the identical first-render posture.
    private var isEmbeddedVideo: Bool {
        frame.isVideo && !frame.isLivePhoto && !wearsDevelopingTreatment
    }
    /// X34 — the Live key-photo scrub surface is actively driving the aperture picture: PLAYING (press play →
    /// picture animates in sync with the bar), being DRAGGED (the scrubbed frame is WYSIWYG), or PARKED on the
    /// frame a finished scrub left it at (`liveScrubParked`). While true the loupe shows the `liveScrubSurface`
    /// render-movie layer over the static re-obscured `display`; when it goes idle the picture reverts to
    /// `display`. Separate from the X5 press-and-hold PHLivePhotoView preview.
    ///
    /// The PARKED term is what makes "scrubbing is looking" possible at all. Without it the picture would snap
    /// back to the poster the moment the finger lifted, because a scrub-end no longer writes the poster.
    private var liveScrubActive: Bool {
        liveScrubSurface.isReady
            && (liveScrubSurface.isPlaying || liveScrubSurface.isScrubbing || liveScrubParked)
    }

    /// The render-movie surface currently DRIVING the aperture picture, or nil when the static poster
    /// (`display`) is what's drawn. Mirrors the picture-source ladder in the aperture body EXACTLY — the same
    /// order as the `.opacity` gate on the still image: the embedded video layer wins while it is ready, else
    /// the Live key-photo scrub layer while it is playing / being dragged, else nobody. The face markers read
    /// this same ladder (`displayFaces`), so the marker source can never disagree with the pixels underneath it.
    ///
    /// `liveAperture` (the X5 press-and-hold PHLivePhotoView preview) is deliberately NOT here: PHLivePhotoView
    /// exposes no playback time, so there is no frame index to track to. Markers HIDE for the duration of that
    /// press instead (the gate at the end of `markerLayer`) rather than sit frozen over moving pixels.
    private var trackingSurface: EmbeddedRenderMovieController? {
        if isEmbeddedVideo, videoSurface.isReady { return videoSurface }
        if liveScrubActive { return liveScrubSurface }
        return nil
    }

    /// THE FACES THE LOUPE DRAWS AND HIT-TESTS — per-frame track boxes while a render movie drives the picture,
    /// `editFaces` (the still poster's set) at every other moment. This is what makes a video's face marker
    /// follow its subject instead of sitting frozen at the key-photo position while the baked-in blur moves.
    ///
    /// "AND HIT-TESTS" IS SUBJECT TO THE MARKERS TOGGLE, on both branches, and neither gate lives here. The
    /// track branch feeds its router a nil hit when markers are off (A64); the still branch filters through
    /// `LoupeMarkerHitSet.interactive` (A65). Both mirror what `markerLayer` actually draws — nothing at all
    /// with markers off, except the manual mask you are actively placing.
    ///
    /// DISPLAY + HIT-TEST ONLY (the invariant this whole property rests on). `editFaces` remains the sole
    /// mutation target and the sole persistence baseline (`seedFingerprint`). A track face is a per-frame
    /// PROJECTION of the sealed Pass-1 timeline, not an entry in the working copy: it is recomputed on every
    /// tick and carries the TRACK's id, so writing one back into `editFaces` would corrupt the persisted face
    /// set with a rect that was only ever true for one frame. Nothing here mutates.
    ///
    /// The track id is nonetheless the BRIDGE to the working copy, not a dead end: `posterFaces` is
    /// `faces(onFrame: firstObserved)` and both mint `FaceRecord(id: track.id)`, so a tapped track box resolves
    /// by id to its `editFaces` entry when it has one. `handlePhotoTap`'s track branch uses that to pause and
    /// open "Who is this?" against the ENTRY (poster space, decrypted still) — never against the track box.
    /// A track with no such entry (first observed mid-clip) only moves the SELECTION.
    ///
    /// VANISH, NOT FREEZE. `faces(onFrame:)` returns empty for a frame no track was observed on, so a marker
    /// disappears when its subject is occluded and returns when the tracker re-acquires it. The A92 smoothing
    /// below moves an EXISTING box and never manufactures one, so this is unchanged by it: an occluded subject
    /// still has no marker rather than a stale one drifting where they used to be. Selection survives the gap
    /// for free: the ids are TRACK ids, stable across frames, so a reappearing track is still the selected one
    /// — and the same stability is what the smoother keys its per-track filters on.
    ///
    /// SMOOTHED, SINCE A92 (device build 2410, Carl: the markers sit on the faces now but are "still very
    /// jittery"). The sealed per-frame boxes shimmer, so the DRAWN rect goes through this surface's own
    /// `TrackMarkerSmoother` before the poster scale. Display only, like everything else on this property:
    /// the filter output is never written back to `editFaces`, and the boxes the render actually obscured
    /// with are the unsmoothed sealed ones. `TrackMarkerSmoothing` carries the measurements behind the choice
    /// of filter and tunables; the filter is the viewfinder's own `RectOneEuro`, not a second one.
    ///
    /// TWO PIXEL SPACES, MEASURED — NEVER ASSUMED EQUAL. The marker projection measures against
    /// `displayedImageSize`, the POSTER's pixels; `faces(onFrame:)` maps into the MOVIE's upright extent
    /// (`VideoTrackTimeline.displaySize`). For a plain video those coincide, because the poster is generated
    /// from the render movie with `appliesPreferredTrackTransform`. For a LIVE PHOTO they genuinely DO NOT:
    /// `VideoRenderWorker.renderMovie` seals the full-res obscured shutter still as the poster ("full-res
    /// obscured shutter still when sealed; else movie-res upright poster") while the timeline it seals
    /// alongside stays in movie space. Treating them as one space would shrink every Live Photo's markers by
    /// the still/movie ratio and pile them into the top-left corner. So both extents are read from their own
    /// authority — the poster from the image actually drawn, the movie from the naturalSize + preferredTransform
    /// the controller loaded off the movie actually playing — and the boxes are scaled between them.
    ///
    /// FALLS BACK TO `editFaces`, NEVER TO A GUESS, in the two honest gaps: a legacy clip sealed before the
    /// timeline existed (`videoTracks == nil`), and the handful of ticks before the controller's async track
    /// load lands (`nativeVideoSize` still zero). Both draw today's still-poster markers rather than invent
    /// geometry, and both resolve themselves — the second within a frame or two of the surface going ready.
    /// That zero-extent guard covers the clock as well as the geometry: the controller assigns duration and
    /// track size in ONE main-actor hop, so a valid `nativeVideoSize` proves `durationSeconds` is the movie's
    /// real duration and not the 1-second placeholder the time -> frame mapping would otherwise divide by.
    ///
    /// THE RENDER PATH NOW SHARES THIS MAPPING. `VideoRenderWorker.renderMovie`'s poster block applies the same
    /// two corrections to the boxes it OBSCURES the shutter still with (native -> movie display via
    /// `VideoTrackTimeline.blurBoxes(onFrame:nativeSize:transform:)`, then movie extent -> poster extent, both
    /// measured). Before that it obscured with raw native-space boxes, so on a portrait Live Photo the markers
    /// drawn here and the blur baked into the poster disagreed by 90 degrees. Handedness never enters either
    /// mapping: the Live Photo's key still is the `AVCapturePhotoOutput` frame, stamped with the same
    /// un-mirrored `CameraSession.captureUprightOrientation()` the movie's `recordingTransform` consumes
    /// (`ViewfinderModel.captureLivePhoto`), so the two lanes agree at source. (It used to be the front
    /// camera's MIRRORED preview frame, un-mirrored at the seal; that correction is gone with its cause.)
    private var displayFaces: [ReviewFace] {
        guard let timeline = frame.videoTracks, let surface = trackingSurface else { return editFaces }
        let native = surface.nativeVideoSize
        let movieExtent = VideoTrackTimeline.displaySize(nativeSize: native,
                                                        transform: surface.preferredTransform)
        let poster = displayedImageSize
        guard movieExtent.width > 0, movieExtent.height > 0,
              poster.width > 0, poster.height > 0 else { return editFaces }
        // Time -> frame against the movie truth (A39): the timeline's own sealed frame count when it carries
        // one, else the controller's measured video-track truth (`movieTiming`), else the documented
        // proportional fallback — the one law `VideoTrackTimeline.nearestFrameIndex` states and the strip's
        // `StripTrackMarkers.faces` shares.
        let frameIndex = timeline.nearestFrameIndex(timeSeconds: surface.currentSeconds,
                                                    durationSeconds: surface.durationSeconds,
                                                    movie: surface.movieTiming) ?? 0
        let sx = poster.width / movieExtent.width
        let sy = poster.height / movieExtent.height
        let raw = timeline.faces(onFrame: frameIndex, nativeSize: native,
                                 transform: surface.preferredTransform)
        // A92 — smooth in MOVIE space, BEFORE the poster scale, so this surface and the strip's
        // `StripTrackMarkers.faces` share one set of filter constants rather than each inheriting its own
        // extent's units. The smoother is the tracking surface's own, which is what makes the reset events
        // (seek, loop restart, new asset, teardown) reach the right filter state — see
        // `EmbeddedRenderMovieController.markerSmoother`.
        return surface.markerSmoother.smoothed(raw, seconds: surface.currentSeconds)
            .map { record in
                var face = FaceBridge.face(from: record)
                // `record.rect` is already upright movie-space; carry it the rest of the way into poster space.
                face.rect = CGRect(x: record.rect.minX * sx, y: record.rect.minY * sy,
                                   width: record.rect.width * sx, height: record.rect.height * sy)
                return face
            }
    }

    /// True while the interactive dismiss is in progress (a pinch shrank the whole frame below 1).
    private var dismissing: Bool { frameScale < frameFitScale - 0.001 }
    /// Backdrop dim fades out as the dismiss progresses, so the table reads as coming back UP behind the
    /// shrinking frame. Full frame -> full frost; full dismiss -> nearly clear. During the entry grow the
    /// frost stays full so the room doesn't flash through.
    private var backdropOpacity: Double {
        guard dismissing else { return 1 }
        let t = (frameScale - frameDismissFloor) / (frameFitScale - frameDismissFloor)   // 1 full -> 0 floor
        return max(0.15, min(1, Double(t)))
    }

    var body: some View {
        GeometryReader { geo in
            // THE FILM FRAME REGION (issue #153 item 13 — the overscan fix). The film frame is laid out AT
            // SCREEN SHAPE but INSIDE the safe area, so BOTH perforation rows are fully visible, pinned just
            // inside the top and bottom safe edges — never scaled past the screen until the rows run off. The
            // backdrop still fills edge-to-edge behind it; only the FRAME is inset.
            //
            // We must NOT read `geo.safeAreaInsets` here. This nested GeometryReader is mounted as the table's
            // `inspectOverlay`, ONE LEVEL BELOW the top-level surface inside `LightTableView`'s ZStack — and at
            // that depth the parent has already consumed the safe area, so this nested reader reports
            // `safeAreaInsets == .zero` (rig-captured: top 0 / bottom 0). Inset by those zeros, the frame filled
            // 854 of 862pt and the bottom sprocket row clipped at the glass edge (Carl's overscan). Instead we use
            // `safeArea` — the table's OWN top-level GeometryReader insets (top 101 / bottom 34 on the rig sim),
            // threaded in by the host — so the region clears the real insets on every device. The reel + every
            // neighbour lay out in THIS region, centred on screen.
            //
            // AND WE MUST NOT TRUST `geo.size` EITHER (issue #153 item 22 — the horizontal-overflow root cause).
            // The same nested reader that lies about the safe area ALSO lies about the SIZE on device: the
            // `-LoupeDiagnostic` dump caught it reporting `583.5 x 892` where the real glass is `~402 x 874` —
            // width inflated ~45%. Laid out against that phantom width, the film region, the aperture, the
            // aspect-fit, and the chrome all sit too wide: the photo midX fell ~43pt left of the aperture centre
            // (the "overflow") and the top-right exit disc ran off past the real 402pt edge. So we resolve the
            // TRUE screen size up front — the host-captured `trueScreenSize` when it disagrees with this nested
            // reader, else the nested size (the sim path) — and lay EVERYTHING out against `screen`, never
            // `geo.size`. With the true width the aperture is centred on the real glass, so `aspectFitRect`
            // centres the photo (`|photoMid - apertureMid| == 0`) and the trailing exit disc seats inside the
            // real right edge.
            let screen = resolvedScreen(geo.size)
            let region = frameRegion(in: screen)
            ZStack {
                // FROSTED BACKDROP — never opaque black. It fills edge-to-edge behind the inset frame and shows
                // AROUND it (the safe-edge margins + during the entry grow / exit / dismiss), dimming toward
                // clear as a dismiss develops so the table behind reads as rising back up.
                //
                // IT IS THE ONE THING HERE THAT LAYS OUT IN THE PHANTOM SPACE — and that is now SAFE, which it
                // was not. This comment used to argue that a too-wide fill behind the centred container was
                // "harmless — it just over-paints into the off-glass margin the screen never shows". That was
                // wrong twice over (A66, Carl's build-2412 photographs), and the correction is worth keeping
                // because the reasoning is the trap:
                //
                //   1. The fill was never a plain fill. It was an un-pinned `scaledToFill`, which reports its
                //      OVERFLOWED extent as its LAYOUT SIZE — so the backdrop did not merely paint too wide, it
                //      MEASURED too wide, and the `ZStack`/overlay chain above carried that outward. It was a
                //      source of the phantom, not just a resident of it.
                //   2. The over-paint was not off-glass either. Handed the already-inflated `geo`, this instance
                //      grew again (546 -> 615 on the 12 mini), so it spilled past BOTH real edges and painted to
                //      the LEFT of the frame — the second thing Carl photographed.
                //
                // `FrostedViewfinderBackdrop` now contains its own fill (pinned + clipped), so its reported size
                // is exactly what it is proposed and it can no longer feed the phantom. Mounting it out here at
                // the phantom level is therefore a free choice again — it covers the whole inherited space with
                // no layout consequence — rather than the load-bearing hazard it had quietly become.
                FrostedViewfinderBackdrop(frame: liveFrame)
                    .opacity(backdropOpacity)

                // THE TRUE-GLASS CONTAINER (issue #153 item 22 wave-6 — the phantom-geometry CLOSER). EVERYTHING
                // the user sees and touches inside the loupe — the reel, the chrome row (exit disc + reset), the
                // photo layer, the markers, the named coordinate space, the gestures, AND the diagnostic reporters —
                // lives in ONE container sized to the TRUE glass (`screen`, never `geo.size`) and `.position`-centred
                // inside the phantom geo. WHY ONE CONTAINER: the previous build sized the OUTER ZStack to the true
                // glass but then `.position`-expanded THAT whole stack (named space included) to fill the phantom
                // `geo`, so `.coordinateSpace(loupeSpace)` spanned 583.5pt and the chrome's trailing `Spacer()` +
                // every `frame(in: .named(loupeSpace))` reporter measured against the phantom width — the exit disc
                // landed at x≈555 (right edge ≈601, ~109pt past the centred container's real right edge) and the
                // photo layer mid-X fell at 165 instead of the region centre. Pulling the backdrop OUT to the phantom
                // level and giving the reel + chrome their OWN true-glass-sized container — with the named space, the
                // gestures, and the reporters applied to THAT container (which really is `screen.width` wide) —
                // makes the loupe space span the real glass, so the trailing-aligned disc seats `chromeCornerInset`
                // in from the REAL right edge and the photo centres on the region. The `.position` only re-anchors
                // this true-glass container's CENTRE at the phantom geo centre (the width-scalar-only hypothesis: the
                // geo centre still maps to the physical screen centre); on the sim, where `geo.size == screen`, it is
                // a no-op centre-in-itself.
                trueGlass(screen: screen, region: region, geo: geo)

                // X8: the loupe itself is the plain-video playback surface. No sheet or AVKit transport view.
                // Sibling of `trueGlass` (not a descendant) so the loupe's highPriorityGesture cannot starve
                // the control. Mount in TRUE-GLASS space (item 22) — same frame + `.position` as
                // `LoupeTapCatcher` — so the glyph lands on the video aperture and matches
                // `EmbeddedVideoPlayPauseChrome.loupeControlCenter` for tap swallowing. It claims only its own
                // 56pt target and nothing else: see `loupePlayPauseControl`.
                if EmbeddedVideoPlayPauseChrome.loupeOverlayVisible(
                    isEmbeddedVideo: isEmbeddedVideo,
                    surfaceReady: videoSurface.isReady) {
                    // A59 / A-T50 — THE CENTRE PLAY DISC IS GONE. It sat in the middle of the picture, which is
                    // where faces are: it physically covered them, and a tap meant for a face played the clip
                    // instead. Carl reported it on 2259, 2346 and 2349. Play now lives in the transport row
                    // below, with the sound glyph and the scrubber, exactly as it does for a Live Photo.

                    // The play/scrub transport is a SCREEN-BOTTOM OVERLAY stacked directly above the
                    // Lens/Provenance band — its bottom edge is the band's top edge (`LoupeChromeStack`). The
                    // aperture reserves NOTHING for it: the photo is full-region whether this row is mounted or
                    // not, which is the founder's "no movement or resizing".
                    //
                    // ON THE PICTURE IS ALLOWED HERE, AND IT IS NOT AN AN-T4 REVERSAL. Carl rejected the capsule
                    // crossing a subject when it was seated against the PICTURE's bottom edge — on a letterboxed
                    // photo that rides up INTO the image, photo above and below it. Anchored to the screen it
                    // lands in the letterbox on almost every shape, and for the tall shapes where the picture
                    // does reach this far down he accepted the overlap in terms: "if the photo/video needs to go
                    // underneath them it can". Do not restore a reserve from the AN-T4 note alone.
                    //
                    // (Its seat used to hang off the SCREEN bottom by `max(safeArea.bottom, 12) + 64`, where the
                    // undocumented `+ 64` was the band's clearance from BEFORE AF4 moved the band onto the
                    // picture edge; the two anchors drifted apart and on a letterboxed frame the rows swapped
                    // order outright. One anchor serves both, and now it is the screen floor again — with the
                    // band's height, not a magic 64, as the stacking distance.)
                    //
                    // AN4 Part 2 — the row carries the three-state SOUND glyph, resolved HERE from the session's
                    // app-wide preference and the controller's own audio probe, so the row itself stays
                    // free of the session. Since C5 took the transport off the filmstrip band, this is the only
                    // sound control a plain video has.
                    let stack = chromeStackPlacement(region: region)
                    seatChromeRow(LoupeTransportControls(
                                    controller: videoSurface,
                                    soundState: PlaybackSoundState.resolve(
                                        hasAudio: videoSurface.hasAudioTrack,
                                        userWantsSound: session.playbackSoundOn),
                                    onToggleSound: { togglePlaybackSound(on: videoSurface) })
                                    .padding(.horizontal, LoupeChromeStack.transportOuterInset)
                                    .modifier(LoupeTransportFrameReporter()),
                                  bottomY: stack.transportBottomY,
                                  minX: stack.bandMinX, width: stack.bandWidth,
                                  screen: screen, geo: geo)
                        .zIndex(19)
                }

                // X34 / #669 — Live key-photo scrub. Same sibling mount as video scrub above: inside
                // `trueGlass` the loupe highPriorityGesture stole the drag and panned the photo (1616).
                // STAYS MOUNTED during playback (the `&& !liveAperture.isPlaying` gate is gone) so its bar can
                // sweep the real play-head — the scrubber's own play button drives its AVPlayer, and the X5
                // long-press motion preview coexists as a separate bottom-of-aperture overlay.
                // A91 — gated on `livePlaybackAllowed`, never `!frame.isRendering` alone: a re-developing
                // Live's paired movie is the superseded one, so the scrub row stands down with the rest of
                // the motion surfaces while the developing treatment is worn.
                if livePlaybackAllowed {
                    let stack = chromeStackPlacement(region: region)
                    // X34 — mount EXACTLY like the working video controls above: sibling of `trueGlass`, zIndex
                    // 19. The bar + its play button ride the real `EmbeddedRenderMovieController` (`liveScrubSurface`),
                    // and the interactive `ExclusiveScrubSlider` wins its own touch via UIKit control-tracking.
                    // Same bottom-chrome-stack seating as the video transport, so Live and video place identically.
                    // This row is EXACTLY `LoupeTransportRow.height` — the same capsule the video transport is,
                    // and nothing else. It used to grow a second stacked child (a permanent "Use shutter still"
                    // button), which took it ~19pt past the composed height; seated by its BOTTOM edge that
                    // surplus rode UP over the picture and lifted the row off the Provenance band below. Carl
                    // rejected that on device; the button is gone and the prompt that replaced it mounts
                    // SEPARATELY below. The rule stands: nothing else goes in this row.
                    seatChromeRow(LoupeTransportControls(
                                    controller: liveScrubSurface,
                                    soundState: PlaybackSoundState.resolve(
                                        hasAudio: liveScrubSurface.hasAudioTrack,
                                        userWantsSound: session.playbackSoundOn),
                                    onToggleSound: { togglePlaybackSound(on: liveScrubSurface) },
                                    keyPhoto: .init(
                                        currentTimeSeconds: frame.keyPhotoTimeSeconds,
                                        isFullResShutter: frame.keyPhotoIsFullResShutter,
                                        onScrubEnded: { seconds in raiseKeyPhotoPrompt(at: seconds) }))
                                    .padding(.horizontal, LoupeChromeStack.transportOuterInset)
                                    .modifier(LoupeTransportFrameReporter()),
                                  bottomY: stack.transportBottomY,
                                  minX: stack.bandMinX, width: stack.bandWidth,
                                  screen: screen, geo: geo)
                        .zIndex(19)

                    // THE TRANSIENT KEY-PHOTO PROMPT — a POSITIONED SIBLING of the row above, not a child of it.
                    // That separation is the fix: the prompt gets to sit over the picture (fine — it is transient
                    // and deliberate) without adding a single point to the transport row's height.
                    if keyPhotoOffer != nil {
                        let promptRect = LoupeKeyPhotoPrompt.frame(
                            transportBottomY: stack.transportBottomY,
                            screenWidth: screen.width,
                            transportHeight: effectiveTransportHeight)
                        LoupeKeyPhotoPromptView(
                            onMakeKeyPhoto: { resolveKeyPhotoPrompt(.makeKeyPhoto) },
                            onReset: { resolveKeyPhotoPrompt(.reset) })
                            .position(x: promptRect.midX, y: promptRect.midY)
                            .frame(width: screen.width, height: screen.height)
                            .position(x: geo.size.width / 2, y: geo.size.height / 2)
                            .transition(.opacity)
                            .zIndex(21)
                    }
                }

                // THE LENS / PROVENANCE BAND — the same band the filmstrip draws, but no longer in the same
                // place. Its BOTTOM edge is the SCREEN's floor (the region's `maxY`, already inside the real
                // safe inset), so it is the row nearest the glass edge with the transport stacked above it.
                // Shown only at fit, because zoomed in the picture fills the aperture and the band would cover
                // pixels the user went in to inspect.
                //
                // PICTURE-WIDE, NOT SCREEN-WIDE — unchanged by the move. C3 shipped this seated at
                // `screen.width`, which is only the same thing when the fit happens to be width-limited.
                // Aspect-fit a 16:9 photo into a landscape 874x402 glass and the picture is ~547.6pt wide inside
                // an 874pt band — ~163pt of the scrim's black painted onto the `FrostedViewfinderBackdrop` on
                // each side, which is documented right here in this file as never opaque black. `bandMinX` /
                // `bandWidth` come off the SAME fitted rect the marker layer and the pan clamp read.
                //
                // AND PICTURE-DEEP. Anchoring to the screen opened the same hole vertically: on almost every
                // aspect the row now sits BELOW the picture's bottom edge, over the frosted backdrop. So the
                // scrim's painted extent is computed too (`stack.bandScrim`) and it darkens only the part of the
                // photo the row actually covers — zero when it covers none. The backdrop plus the band's own
                // text shadow carry the labels there; a gradient laid on the backdrop would be C3's black bar
                // relocated.
                //
                // MOUNTING AND UNMOUNTING THIS COSTS THE PHOTO NOTHING, and moves nothing else. It used to be
                // part of the aperture reserve, so pinching past fit grew the picture and pinching back shrank
                // it; it reserves nothing now, and the transport above it does not drop into its place when it
                // hides. DEVICE-ONLY-TRUTH: its overlap with the loupe's pan/zoom gesture lanes is first-pass
                // and verified on device.
                if showsBottomBand {
                    let stack = chromeStackPlacement(region: region)
                    // The seat is NAMED so the band's Lens / Provenance / Status targets report their rects in
                    // the SAME space `LoupeTapCatcher` reports its tap point in (both are screen-sized boxes
                    // centred on the phantom geo), and `handleCatcherTap` can swallow a tap that belongs to the
                    // band. Without that the window-level recogniser places a mask on the photo even when the
                    // label's own SwiftUI gesture also fired — device-proven. The reported rects follow the seat,
                    // so moving the row to the screen floor moves the swallow targets with it for free.
                    seatChromeRow(bottomBandRack(frame, stack.bandScrim),
                                  bottomY: stack.bandBottomY,
                                  minX: stack.bandMinX, width: stack.bandWidth,
                                  screen: screen, geo: geo,
                                  coordinateSpaceName: LightTableBandHitGate.targetSpace)
                        .onPreferenceChange(LightTableBandTargetsKey.self) { rects in
                            if bandTapTargets != rects { bandTapTargets = rects }
                        }
                        .transition(.opacity)
                }

                // THE REMOVE-PERSON UX OVERLAY (design spec section 4.2, brush-to-trace) — the "brush to remove"
                // surface plus the activation hint (a), the CENTRE-SCREEN confirm card (c), and the quick-undo
                // with its 10s countdown (d/e). Sized to the TRUE glass (`screen`) and centred in the phantom geo
                // (the same item-22 fix `trueGlass` uses), so the confirm card lands centre-SCREEN on device —
                // the earlier region-anchored overlay drifted off the bottom-left under the inflated width.
                // Present the removal chrome (hint / brush / confirm / undo) at ANY zoom (item 1 — brushing must
                // work while zoomed in to reach one person). The brush SURFACE inside gates on `removeBrushMode`
                // so pan/zoom stays free until the user arms it; the confirm card + undo ride any zoom.
                // `removalAvailable` is the stills-only gate: on a Live Photo NONE of this chrome mounts, so the
                // brush, the arm-confirm ring and the erase are all unreachable rather than half-correct.
                if session.removeMode, removalAvailable, let original {
                    removalOverlay(screen: screen, region: region,
                                   imageSize: CGSize(width: original.width, height: original.height))
                        .frame(width: screen.width, height: screen.height)
                }

                // THE DoF "refine focus" BRUSH (Obscure Styles spec section 4.1, auto-first-then-brush). Shown
                // while the brush is ARMED and the inspected photo carries DoF — at ANY zoom now (item 1): the
                // coordinate map folds in the live zoom/pan so a stroke lands on the right pixels when zoomed in
                // to brush one person. Seeded with the auto-kept set so the user corrects auto; a stroke marks
                // people keep-sharp, unbrushed melt, a stranger stroke is refused.
                if session.dofBrushMode, session.isDepthOfField(frame.id), let original {
                    // Full-screen frame matches removalOverlay so the brush sibling owns hit-testing over
                    // trueGlass (build 1572 D4z — without it, zoomed pan stole the drag).
                    dofBrushOverlay(screen: screen, region: region,
                                    imageSize: CGSize(width: original.width, height: original.height))
                        .frame(width: screen.width, height: screen.height)
                }

                // A48 — THE RENDER CHROME (ring + frame caption + pause) for a clip that is still finishing.
                // A BODY-LEVEL SIBLING, exactly like the refusal banner below and the transport rows above,
                // never inside `centreFrame`: it seats itself against `loupeRenderChromeRect`, which resolves
                // through this view's own private aperture/picture methods, so it needs nothing from the
                // aperture's local geometry. Self-gating on `wearsDevelopingTreatment` (a first render OR an
                // A91 re-development) — `EmptyView` otherwise, so a settled frame's view chain never churns.
                loupeRenderChrome(screen: screen, region: region)

                // THE REFUSAL BANNER — LOUPE-LEVEL, ALWAYS MOUNTED (C49). It used to be nested
                // inside `removalOverlay`, so it could not draw on a Live Photo, a plain video, a
                // still mid-decrypt, or in any mode but remove — every refusal in those cases
                // looked like a silent no-op. Sized + centred exactly like `removalOverlay`, so
                // its seat is unchanged on the paths where it already worked. `.zIndex(22)` lives
                // inside the builder (one above the key-photo prompt's 21). It cannot cover the
                // floating toolbar or the loupe provenance pill — both are HOST-level overlays
                // applied AFTER this ZStack, so no internal zIndex outranks them.
                loupeRefusalBanner(screen: screen, region: region)
            }
            // Production: widen the transport row's SEAT when the mounted row measures taller than the composed
            // floor (AN-T4 A — measured 72.33 vs a composed 65). Always on, not diagnostic-gated. Nothing else
            // follows it: the aperture reserves nothing and both rows are bottom-pinned at fixed Ys, so the
            // surplus grows upward over the picture and neither the photo nor the band moves.
            .onPreferenceChange(LoupeTransportMeasuredHeightKey.self) { height in
                if measuredTransportHeight != height {
                    measuredTransportHeight = height
                }
            }
            #if DEBUG
            // DEVICE-TRUTH DUMP prefs must be collected HERE (outer ZStack), not on `trueGlass` alone.
            // `LoupeTransportFrameReporter` mounts on the Live/video transport — a SIBLING of `trueGlass` —
            // so a collector on `trueGlass` never sees `.transport`. Build 2070 waited forever for that key
            // and wrote nothing on Carl's Live Photo capture attempts.
            .onPreferenceChange(LoupeChromeFramePreference.self) { frames in
                if LoupeDiagnostic.enabled {
                    diagChromeFrames = frames
                    writeDiagnosticIfReady(geo: geo, region: region)
                }
            }
            .onChange(of: original != nil) { _, _ in
                if LoupeDiagnostic.enabled { writeDiagnosticIfReady(geo: geo, region: region) }
            }
            #endif
        }
        .ignoresSafeArea()
        .onAppear {
            seed()
            growIn()
            // Open at the default level — `.fit` (100%) since K32; pinch takes it beyond.
            // Set after `seed()` (which resets to fit) so the entry grow swells the frame in WHILE the photo
            // rests at the default rung. Centred (pan zero) — the user pinches/double-taps/pans from there.
            applyDefaultOpenZoom()
            // Seed the host's loupe-zoom mirror so its pill surface is correct from the first frame. Subsequent
            // zoom changes flow through `.onChange(of: zoom)` below.
            loupeZoomBinding?.wrappedValue = zoom
            #if DEBUG
            if LoupeDiagnostic.enabled {
                LoupeTapDiag.log(
                    "device-truth loupe-open live=\(frame.isLivePhoto) video=\(isEmbeddedVideo) hasTransport=\(hasBottomTransport)"
                )
            }
            #endif
        }
        .onDisappear {
            videoSurface.tearDown()
            liveAperture.tearDown()
            liveScrubSurface.tearDown()
        }
        // Mirror the live photo zoom UP to the host so its floating-tool-pill surface flips between
        // `.loupeAtFit` and `.loupeZoomed`. A no-op for non-host callers (binding nil).
        .onChange(of: zoom) { _, new in loupeZoomBinding?.wrappedValue = new }
        // Loupe-slide paging swaps `frame` (a new id). Re-seed the working copy + decrypt the new original
        // for the frame now centred. The previous frame's pending edit was persisted in `commitSlide`
        // BEFORE the index advanced, so this only ever seeds a clean new frame.
        .onChange(of: frame.id) { _, _ in
            seed()
            // Paging to another negative ends any key-photo offer AND its parked frame: the park holds the
            // PREVIOUS movie's play-head position, which means nothing on the frame now centred.
            keyPhotoOffer = nil
            liveScrubParked = false
        }
        // AN4 A19 / A91 — the loupe's playback surfaces re-sync on ONE folded key: a NEWER obscured render
        // landing for the frame under the loupe (a Retry, a Show-anyway re-render, a landed Render again —
        // `frame.id` did not change, so nothing else re-runs the load and both players would keep the
        // superseded movie), and the frame STARTING or STOPPING the developing treatment with the loupe open
        // (Render again is offered on this surface, so this is the ordinary case, not an edge). One key, one
        // handler, because this body is at the type-checker's ceiling — a second `.onChange` for the
        // treatment failed the build outright, exactly as `LightTableView`'s revision note records.
        .onChange(of: loupePlaybackSyncKey) { (_: Int, _: Int) in
            syncLoupePlaybackSurfaces()
        }
        // THE HOST UNDO LANDED ON THIS PHOTO (ADR-0035). The toolbar's Undo calls `session.undoEdit` directly —
        // it never routes through the loupe — so the session rewrites this frame's faces + render UNDER a loupe
        // that is still drawing its own working copy. Watch the STACK DEPTH, the one signal that always moves
        // when an op is popped: a REMOVAL inverts into `frames[i].faces[].isRemoved`, which this view MIRRORS in
        // `editFaces`, so every session-state hook below (`styleOverrides`, `renderRefreshToken`) stayed silent
        // and the erased person never came back. Re-seeding — not just repainting — is what closes the far worse
        // second-order defect: a stale `isRemoved` mirror makes the NEXT edit's `persistIfChanged` silently
        // re-erase the person with no new stack op behind it.
        //
        // THIS REPLACED the old `removalFlow.undoRequested` listener the loupe used to consume: that one-shot
        // command, its `performRemovalUndo` handler and the countdown behind it are all deleted (see
        // `RemovalFlowController`'s header), so watching the stack depth is now the only signal there is.
        .onChange(of: editStackDepth) { old, new in
            guard LoupeEditStackResync.popped(from: old, to: new) else { return }
            resyncFromSession()
        }
        // Toggling the removal tool OFF re-arms the activation hint for next time; a fresh page (a new frame)
        // also clears any stale in-flight selection so it can't act on the wrong photo. Toggling ON re-shows
        // the hint.
        .onChange(of: session.removeMode) { _, on in
            removalHintDismissed = false
            // v2 (brush-to-trace): clear any half-painted brush / pending confirm so the tool opens clean, and
            // drop the transient recognised-refusal notice.
            removalBrush = PersonBrushMask()
            pendingRemoval = nil
            session.removalRejectionNotice = nil
            _ = on
        }
        // Disarming the removal brush (the sub-menu's brush button, redesign 2026-07-08 — item 3) clears any
        // half-painted stroke + pending confirm so re-arming starts clean and pan/zoom resumes cleanly.
        .onChange(of: session.removeBrushMode) { _, armed in
            if !armed {
                removalBrush = PersonBrushMask()
                pendingRemoval = nil
                session.removalRejectionNotice = nil
            }
        }
        // X54 — CENTRAL teardown for the arm-confirm ring: whenever the pending removal clears (confirm, cancel,
        // tool off, brush disarm, or a page change), tear down the armed state + its countdown so no orphaned
        // timer can fire against a stale target. The confirm/cancel paths also disarm eagerly; this is the
        // belt-and-braces catch-all for the clears that happen elsewhere.
        .onChange(of: pendingRemoval) { _, pending in handlePendingRemovalChange(pending) }
        // C19/C45 — the toolbar's confirming tap arrives HERE. The shared Apply-brush tile lives in the host's
        // pill, but the erase must run against `editFaces`, this view's own working copy — so the host raises a
        // token and the loupe does the work. Nothing erases on the token alone: `confirmRemoval` still checks it
        // has a resolved target, and the entanglement gate still refuses inside `attemptRemoval`.
        //
        // Both handlers are METHODS, not inline closures, deliberately: this body is at the Swift type-checker's
        // complexity ceiling and adding two inline `.onChange` bodies tipped it into "unable to type-check this
        // expression in reasonable time". Keep new work in methods.
        .onChange(of: session.loupeRemovalConfirmToken) { _, token in handleRemovalConfirmToken(token) }
        // A style-rack restyle while the loupe is open must rebuild the cached render — the style token
        // is part of the display change key (blur set alone no longer suffices, Obscure Styles v2).
        .onChange(of: session.styleOverrides) { _, _ in refreshDisplay() }
        // ITEM 4 — a DoF toggle / brush / erase from the pill rewrites the frame's persisted render, but the
        // loupe's cached `display` would otherwise stay the pre-change pixels while zoomed (SwiftUI never
        // re-derived it). One composite token folds those axes together (kept a single `.onChange` so the body
        // stays inside the type-checker's budget); a change rebuilds the cache so `displayedImage` — and the
        // render key that remounts the photo — reflect the fresh render immediately at any zoom.
        .onChange(of: renderRefreshToken) { _, _ in refreshDisplay() }
        // DoF "refine focus" brush (spec section 4.1): turning the tool ON SEEDS the brush with the auto-kept
        // set (a dab over each recognised face), so the user corrects auto rather than starting from a blank
        // mask; turning it OFF (or paging to a new frame) clears the working brush + its transient notice.
        .onChange(of: session.dofBrushMode) { _, on in
            if on, let original {
                dofBrush = session.seedDoFBrush(
                    for: frame.id, imageSize: CGSize(width: original.width, height: original.height))
            } else {
                dofBrush = PersonBrushMask()
                session.dofBrushRejectionNotice = nil
            }
        }
        // AH22 — keep the handle-buzz player WARM while a manual mask is selected (a drag always follows a
        // selection), and tear it down when nothing editable is selected, so the buzz fires on the first
        // millimetre and ends instantly with no cold-start / trailing.
        .onChange(of: selectedFaceId) { _, _ in refreshHandleHapticWarmth() }
        // "Who is this?" correction (item 52 — the live-surface teach flow). Tapping an obscured face opens this
        // dialog of EXISTING roster members (never an "add new person" entry — the never-mint guarantee, §4.7).
        // Picking a member un-blurs the face here and teaches their profile (quality-gated, against the in-memory
        // original); "Show anyway" reveals it without identifying (the old toggle). A plain list of names matches
        // the review screen's minimal style — the SAME dialog `ReviewView` shows, now on the live surface.
        // A64 — BOTH BUILDERS ARE HOISTED, and that is not tidiness. This body is at the Swift type-checker's
        // complexity ceiling (see the notes at :1051 and :485), and growing the inline dialog by the media
        // branches below tipped it into "unable to type-check this expression in reasonable time" — a failure
        // that names an unrelated line. The strip solved the same problem the same way
        // (`LightTableView.stripFaceMenuActions`). Keep new work in methods.
        .confirmationDialog("Who is this?",
                            isPresented: whoIsThisPresented,
                            titleVisibility: .visible) {
            loupeFaceMenuActions()
        } message: {
            loupeFaceMenuMessage()
        }
        // Quiet, honest note when a correction did not fully land (§4.7 / spec §14 — never silently swallowed):
        // too poor to teach, face not confirmed (then it also stayed blurred), or a storage failure (named as
        // exactly that — fail loud, house rule). Identical copy to `ReviewView`.
        .alert(correctionNote?.title ?? "",
               isPresented: correctionNotePresented) {
            Button("OK") { correctionNote = nil }
        } message: {
            Text(correctionNote?.message ?? "")
        }
        // AI4 — the tap-to-explain popup for a face's match score (loupe). A standard `.alert` (framework-first,
        // renders identically in portrait + landscape); the copy is the shared `RecognitionScoreExplanation`.
        // Factored into `scoreExplanationAlert` so this large body stays under the type-checker's ceiling.
        .scoreExplanationAlert($scoreExplanation)
    }

    // A59 / A-T50 — THE LOUPE'S CENTRE PLAY DISC IS GONE. It was mounted centred on the video aperture,
    // which is where faces are: it covered them, and a tap aimed at one played the clip instead. Carl
    // reported it on 2259, 2346 and 2349. Play now rides the transport row with the sound glyph and the
    // scrubber (`LoupeTransportControls`), which is where a player's play button belongs and which also
    // makes the video and Live Photo surfaces one control rather than two that drift.
    //
    // The hard-won note this replaces is worth keeping in one line: the glyph once sat on a FULL-SCREEN
    // `Color.clear` overlay, and because `Color` is a hit-testable shape rather than a transparent hole it
    // owned every tap on the glass. If a centred control is ever reintroduced here, it claims its own 56pt
    // target and nothing more.


    // MARK: the true-glass container (issue #153 item 22 wave-6 — the single coordinate basis)

    /// THE TRUE-GLASS CONTAINER — the ONE place every visual + interactive loupe element lays out, sized to the
    /// REAL glass (`screen`) and `.position`-centred inside the phantom `geo`. The reel, the chrome row, the photo
    /// layer, the markers, the named coordinate space, the gestures, and the diagnostic reporters ALL hang off this
    /// `screen`-sized inner stack — so the loupe space spans the real width and nothing measures against the
    /// phantom 583.5.
    ///
    /// ORDER IS LOAD-BEARING. `.coordinateSpace(loupeSpace)` (and the preference reporters that read it) are applied
    /// to the inner stack BEFORE the `.position` — so the named space is established on a view that really is
    /// `screen.width` wide, and `.position` only RE-ANCHORS that finished container's centre into the geo. The old
    /// build applied the named space AFTER `.position`, which is why it spanned the phantom width. Keep the named
    /// space + reporters + gestures INSIDE (before the `.position`); keep only the centre-anchoring `.position` last.
    @ViewBuilder
    private func trueGlass(screen: CGSize, region: CGRect, geo: GeometryProxy) -> some View {
        ZStack {
            // The frame reel: the centred screen-shaped frame plus, at fit, its neighbours peeking in as the
            // loupe-slide drags. The WHOLE reel carries the entry/exit/dismiss `frameScale`, positioned at the
            // safe-inset region's centre (region-local, so it centres on the true glass).
            frameReel(in: region.size)
                .frame(width: region.size.width, height: region.size.height)
                .position(x: region.midX, y: region.midY)

            // Chrome: the close control is pinned in the safe area; the reset-to-fit control floats trailing only
            // while the photo is zoomed. Both ride above the frame, trailing-aligned against the TRUE glass width
            // (the chrome HStack's `Spacer()` now runs to `screen.width`, not the phantom geo width).
            chrome

            // Live key-photo scrub mounts as a SIBLING of this container (see body) — same pattern as
            // `EmbeddedVideoPlaybackControls` — so the loupe's highPriorityGesture cannot steal the drag.
        }
        // THE CONTAINER IS THE TRUE GLASS (item 22), NOT `geo.size`. Sizing the inner stack to `screen` here — and
        // establishing the named space + gestures + reporters on THIS sized stack below, before the `.position` —
        // is what makes the loupe space span the real glass: the trailing exit disc seats inside the real right
        // edge, and the photo + chip centre on the region.
        .frame(width: screen.width, height: screen.height)
        // The loupe's own coordinate space — applied to the `screen`-sized stack ABOVE the `.position`, so the
        // handle frames, the chrome reporters, and the gesture start locations all resolve in TRUE-GLASS-local
        // coordinates regardless of the zoom/pan transforms (and regardless of the phantom geo width).
        .coordinateSpace(name: Self.loupeSpace)
        // Collect the rendered MOVE/RESIZE handle frames (reported in `loupeSpace`) so the container drag knows
        // where they are. Only the selected face emits them; cleared to `.null` when none is selected.
        .onPreferenceChange(HandleFramePreference.self) { frames in
            moveHandleRect = frames[.move] ?? .null
            resizeHandleRect = frames[.resize] ?? .null
            deleteHandleRect = frames[.delete] ?? .null
        }
        #if DEBUG
        // DEVICE-TRUTH DUMP (issue #153 items 22 / 12 / 25). Capture this nested GeometryReader's OWN safe-area
        // reading (the hypothesis: it diverges from the threaded `safeArea` on device). Chrome preference
        // collection + dump write live on the OUTER ZStack (parent of this container AND the transport sibling)
        // — see body — so Live/video transport height is not invisible to the dump.
        .onAppear { if LoupeDiagnostic.enabled { diagNestedSafeArea = geo.safeAreaInsets } }
        .onChange(of: geo.safeAreaInsets) { _, new in if LoupeDiagnostic.enabled { diagNestedSafeArea = new } }
        #endif
        // GESTURE EXCLUSIVITY. A full-screen hit shape under a high-priority gesture set means the container owns
        // EVERY touch — nothing leaks to the strip's pan/hit-band underneath while the loupe is up. The host also
        // stops mounting the strip's gesture while `inspecting != nil`, so this is belt-and-braces.
        //
        // ONE drag gesture (not two): the slide and the pan are the SAME one-finger drag, branched on the live
        // `zoom` inside the handler (at fit -> loupe-slide; zoomed -> pan). A single drag combined SIMULTANEOUSLY
        // with the magnify keeps pinch + drag both alive; the double-tap is independent so it always resolves.
        //
        // Build 1568 F6: while a brush is ARMED for this photo, the container's one-finger drag is masked to
        // `.subviews` so it does NOT claim the touch — the brush overlay's own high-priority drag paints.
        // (An unreachable `minimumDistance` on a still-mounted parent SimultaneousGesture starved the brush
        // twice.) Magnify stays on `.all` so two-finger pinch still works while brushing. Same GestureMask
        // pattern the filmstrip uses for `editToolArmed`.
        .contentShape(Rectangle())
        .highPriorityGesture(loupeMagnifyGesture(screen: screen, region: region))
        .highPriorityGesture(loupeDragGesture(screen: screen, region: region),
                             including: brushArmed ? .subviews : .all)
        .onChange(of: brushArmed) { _, armed in
            BrushGestureDiag.log("fit-drag.policy brushArmed=\(armed) paging=\(!armed) zoom=\(String(format: "%.3f", Double(zoom)))")
        }
        // K16, FOURTH FIX — BOTH the single tap AND the double tap are now UIKit `UITapGestureRecognizer`s on a
        // transparent sibling overlay (`LoupeTapCatcher`), NOT SwiftUI gestures. The device `loupe-tap-diag.txt`
        // proved the third fix's fatal flaw: a `.simultaneousGesture(DragGesture(minimumDistance:0))` has its
        // `.onEnded` DROPPED whenever SwiftUI's high-priority drag/magnify claims the touch (isolated taps logged
        // a `down` with NO `up`), so the tap routing never ran. UIKit's tap recognizers have their own touch
        // delivery independent of SwiftUI's arbitration graph — they fire deterministically on a stationary
        // press-and-lift and cannot be starved. The overlay's delegate makes them coexist with SwiftUI's
        // pan/pinch (simultaneous) and the single waits for the double to fail (require-to-fail). The SwiftUI
        // double-tap gesture is REMOVED (the catcher owns it now). See `LoupeTapCatcher`.
        .overlay {
            LoupeTapCatcher(
                onTap: { local in handleCatcherTap(local, screen: screen, region: region) },
                onDoubleTap: { local in handleCatcherDoubleTap(local, screen: screen, region: region) },
                onLivePressChanged: { pressing in
                    guard livePlaybackAllowed else { return }
                    // Don't steal Live press while a brush is painting. `removalAvailable` is false on this
                    // path by construction (it only runs for a Live Photo), so only a DoF refine brush can
                    // claim the press here — the removal arm is gated off (stills only, 2026-07-26).
                    if pressing, LoupeBrushGesturePolicy.brushArmed(
                        editable: true,
                        dofBrushMode: session.dofBrushMode,
                        dofOnThisPhoto: session.isDepthOfField(frame.id),
                        removeMode: session.removeMode,
                        removeBrushMode: session.removeBrushMode,
                        removalAllowed: removalAvailable) { return }
                    liveAperture.setPressing(pressing)
                },
                livePressEnabled: livePlaybackAllowed
            )
            // Fill the SAME true-glass container so a tap's overlay-local point IS loupe-space (item 22): the
            // catcher lays out against `screen`, centred in the phantom geo exactly like `trueGlass`.
            .frame(width: screen.width, height: screen.height)
            .allowsHitTesting(true)
        }
        // AH28's touch-DOWN grab buzz still rides a SwiftUI simultaneous min-0 drag — it only needs the touch-DOWN
        // (`onChanged`), which the diag confirms IS reliably delivered; the unreliable part was the `.onEnded`
        // routing, which the UIKit catcher now owns. So the buzz keeps its cheap simultaneous channel.
        .simultaneousGesture(handleGrabBuzzGesture())
        // EXPLICIT CENTRING ON THE GEO CENTRE (item 22 robustness). When the nested reader inflates the width
        // (device: `geo.size ~= 583.5` vs the real `screen ~= 402`), a bare `.frame(screen.width)` would leave
        // SwiftUI to implicitly centre the smaller container inside the larger phantom `geo` — version-dependent.
        // We pin it: position the FINISHED true-glass container's CENTRE at the nested geo's centre. Crucially this
        // is applied AFTER the named space + reporters, so the loupe space already spans the real glass and the
        // `.position` only re-anchors the whole container — it does NOT re-expand the named space. On the sim,
        // where `geo.size == screen`, this is a no-op centre-in-itself.
        .position(x: geo.size.width / 2, y: geo.size.height / 2)
    }

    // MARK: the frame reel (centred full-screen frame + sliding neighbours)

    /// The negative reel at the frame-region size: the centred frame plus, at fit, its immediate neighbours
    /// peeking in as the loupe-slide drags. Each is a COMPLETE `NegativeTrimFrame` sized to the region
    /// (full region width, perforation rows just inside the safe edges). The centred frame carries the photo
    /// zoom/pan AND the interactive markers; the neighbours are static renders that only exist to be dragged
    /// into view (no markers, no photo zoom). While the photo is zoomed the neighbours are not mounted — there
    /// is no paging while zoomed (a horizontal drag pans the photo instead). The WHOLE reel carries the
    /// entry/exit/dismiss `frameScale`, anchored centre (the frame heads back toward its small in-strip
    /// footprint, which lives centred on this surface).
    ///
    /// THE BLACK FILM RIBBON IS GONE (A62, Carl 2026-08-06). The frame and its neighbours used to sit on one
    /// opaque black ribbon spanning the reel, so the band between photos read as continuous film rather than
    /// showing the frosted backdrop. On a screen-shaped region an aspect-fit photo does not reach the top and
    /// bottom edges, so that ribbon also showed as BLACK BANDS above and below the picture — which is what Carl
    /// photographed. His call: "they are a reminder of the filmstrip at the higher level, but at this zoomed in
    /// level (the Loupe) that metaphor is stale."
    ///
    /// Removing it lets the backdrop through above, below and between the photos, which is the intent: at loupe
    /// zoom the surface is a picture on glass, not a strip of film. The strip mode is untouched and still draws
    /// its rebates and perforations — this was always loupe-only chrome.
    @ViewBuilder
    private func frameReel(in size: CGSize) -> some View {
        let step = size.width + neighbourGap
        let slidingAtFit = !dismissing && zoom <= fitZoom + 0.001
        ZStack {
            // HORIZONTAL loupe-slide (paging prev/next): the side neighbours on black film. Only while a slide can
            // reveal them.
            if slidingAtFit {
                if let prev = neighbour(at: session.currentIndex - 1) {
                    staticFrame(prev, in: size).offset(x: -step + slide)
                }
                if let next = neighbour(at: session.currentIndex + 1) {
                    staticFrame(next, in: size).offset(x: step + slide)
                }
            }
            // C7 — the cut/keep cross-dissolve layer is GONE with the vertical decision gesture. There is no
            // successor rendered behind the current frame and no fade-out: the ONLY way one photo replaces
            // another in the loupe is the horizontal loupe-slide above, which brings its neighbour in bodily.
            // The current negative. Nothing fades it; only the horizontal slide moves it.
            centreFrame(in: size)
                .offset(x: slide)               // only the horizontal loupe-slide moves the centre sideways
        }
        .frame(width: size.width, height: size.height)
        // Clip the peeking neighbours to the region. (It used to also clip the over-wide black ribbon; that is
        // gone with A62, but the clip is still load-bearing for the neighbours during a slide.)
        .clipped()
        // The whole reel grows in on entry and shrinks on dismiss/exit, anchored centre.
        .scaleEffect(frameScale, anchor: .center)
    }

    /// The CENTRED screen-shaped negative — the interactive one. The frame itself is STATIC (it never moves
    /// while the photo zooms); the photo and the marker layer live INSIDE the picture aperture and carry the
    /// zoom/pan, clipped to the aperture so the photo can never spill onto the rebate or the gutter. `size` is
    /// the frame REGION (the screen inset by the safe edges, item 13), not the whole screen.
    @ViewBuilder
    private func centreFrame(in size: CGSize) -> some View {
        // Until the original decrypts, fall back to the persisted render so the frame is never blank.
        // ONE honest image + size for every loupe seam (item 22): the same `displayedImage` whose pixels
        // feed the fit rect ALSO defines the marker projection and the tap un-projection, so they can never
        // disagree about the photo's dimensions.
        let shown = displayedImage
        // The on-photo top-right counter is hoisted into the bottom control band whenever that band is shown (at
        // fit), exactly as the strip empties its plate number when its band is up. Zoomed in (band hidden) the
        // on-photo chip returns so the `index / total` position is never lost.
        let bandCarriesCounter = zoom <= fitZoom + 0.001
        NegativeTrimFrame(frameNumber: bandCarriesCounter ? "" : frameNumber, positionLabel: positionLabel,
                          captureMode: CaptureMode.forLightTableMedia(
                            isVideo: frame.isVideo, isLivePhoto: frame.isLivePhoto),
                          trimHidden: true,
                          chipAlignment: .topTrailing, chipTopInset: loupeChipTopInset) {
            // The picture aperture — the image well between the rebates and inside the gutter. The photo
            // zooms/pans WITHIN this, clipped to it: the frame stays put, only the picture moves.
            GeometryReader { ap in
                // THE PHOTO APERTURE IS THE WHOLE WELL. `chromeBottomReserve` is ZERO in every state (the
                // screen-bottom stack), so this subtraction is a no-op — and it is written rather than deleted
                // on purpose: `apertureSize` (the pinch anchor, the pan clamp, the marker projection and the tap
                // un-projection) subtracts the SAME value, so the drawn picture and the hit-test basis cannot
                // drift apart the way the filmstrip's did before C3. Neither chrome row takes anything from the
                // photo now; both overlay it from the screen's bottom edge.
                let reserve = chromeBottomReserve
                let photoAp = CGSize(width: ap.size.width, height: max(0, ap.size.height - reserve))
                // The aspect-fit rect of the photo inside the aperture at fit — the marker basis and the
                // pan-clamp basis. Measured against the ONE honest size (`displayedImageSize`).
                let fit = aspectFitRect(imageSize: displayedImageSize, in: photoAp)
                ZStack {
                    // ASPECT-FIT (not fill): the whole photo must be inspectable, and the marker basis is
                    // `aspectFitRect`, so the displayed geometry MUST match it.
                    //
                    // DRAW AT THE EXPLICIT FIT RECT, NOT `.scaledToFit()` ALONE (issue #153 item 22 — the
                    // horizontal-fit / fill-crop root cause, build-393 device feedback). A bare
                    // `.scaledToFit()` Image fits correctly ON ITS OWN, but here it shares a ZStack with the
                    // fixed-size `markerLayer` (`.frame(fit.width × fit.height)`), and the whole ZStack is then
                    // given a definite `.frame(ap.size)`. In that composition SwiftUI draws the flexible
                    // `.scaledToFit()` image at the OUTER frame's HEIGHT — a FILL-by-height — even though
                    // `aspectFitRect` (and so every marker, the pan clamp, the projection, and the tap router)
                    // measured a width-limited FIT. The image and the markers then disagree about the photo's
                    // on-screen extent: on a portrait capture in this portrait aperture that is a ~1.5x
                    // height-fill that crops the left/right flanks and drifts the markers (exactly Carl's
                    // device repro; the wave-5 rig's near-aperture-aspect seed masked it because fit≈fill there).
                    // Forcing the image to the SAME `fit` frame the markers use makes the drawn geometry equal
                    // the marker basis by construction — one honest extent for the picture AND its markers.
                    Image(decorative: shown, scale: 1, orientation: .up)
                        .resizable()
                        .scaledToFit()
                        .frame(width: fit.width, height: fit.height)
                        // ITEM 4 — key the drawn photo on its render identity so a DoF toggle / erase while ZOOMED
                        // remounts it immediately (SwiftUI's nested-CGImage value diff missed it — the stale-pixels
                        // bug). `loupeRenderKey` folds in the drawn pixels' identity + dofApplied + brush + erased
                        // count + style, mirroring `CentrePlateRenderKey`.
                        .id(loupeRenderKey)
                        // DEVICE-TRUTH DUMP (issue #153 item 22). Report the photo layer's ACTUAL on-screen extent
                        // so the dump can compare what the picture really occupies against what `aspectFitRect`
                        // predicts — the horizontal-overflow lie made concrete. No-op in normal builds.
                        .modifier(LoupePhotoFrameReporter())
                        // A48 — STILL DEVELOPING, SO IT IS NOT IN COLOUR YET (Carl 2026-08-07). The rule the
                        // strip already follows at `LightTableView.renderProgressOverlay`, applied to the same
                        // pixels on this surface: while a clip develops the CONTENT is grey and everything the
                        // APP says is in colour, so the two can never be mistaken for each other. It earns its
                        // keep hardest during pass 1, whose frames are RAW — the app has not decided who anyone
                        // is yet, so faces are not blurred (A50). A colour frame of unblurred people reads as a
                        // publishable photo; a grey one reads as work in progress, which is what it is. The
                        // instant the render lands the picture flips to the real thing, and that flip IS the
                        // developed moment.
                        //
                        // A91 — keyed on the SAME predicate `displayedImage` uses to hand the worker's live
                        // frames to this picture, never `.rendering` alone. Keying them apart is exactly how a
                        // re-developing clip's in-progress frames were drawn IN COLOUR — the colour law broken
                        // by the surface built to state it.
                        .grayscale(wearsDevelopingTreatment ? 1 : 0)
                        .opacity((isEmbeddedVideo && videoSurface.isReady)
                                 || liveAperture.isPlaying || liveScrubActive ? 0 : 1)
                    if isEmbeddedVideo, let player = videoSurface.player {
                        EmbeddedRenderMovieLayer(player: player, videoGravity: .resizeAspect)
                            .frame(width: fit.width, height: fit.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    // X34 — the Live key-photo SCRUBBER's render-movie layer, over the SAME `EmbeddedRenderMovieLayer`
                    // the video loupe uses. Shown only while the scrub surface is PLAYING or being DRAGGED, so
                    // pressing play animates the picture in sync with the bar and dragging shows the frame at the
                    // scrub position (WYSIWYG key-photo pick). Idle → this is gone and the static `display` shows.
                    if liveScrubActive, let player = liveScrubSurface.player {
                        EmbeddedRenderMovieLayer(player: player, videoGravity: .resizeAspect)
                            .frame(width: fit.width, height: fit.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    // X5 — long-press Live playback in loupe aperture (PHLivePhotoView); release stops.
                    // Press is driven by LoupeTapCatcher (UIKit); this host is visual-only. Gated OFF while the
                    // scrub surface is playing so the two motion layers never draw at once (X34) — the
                    // press-and-hold PHLivePhotoView preview and the scrubber-play AVPlayer stay mutually exclusive.
                    if livePlaybackAllowed,
                       !liveScrubSurface.isPlaying {
                        LivePhotoAperturePressHost(controller: liveAperture,
                                                   surface: .loupe,
                                                   videoGravityFill: false)
                            .frame(width: fit.width, height: fit.height)
                    }
                    // K17 — WHILE MOVING / RESIZING a manual blur, reveal the face UNDER it so the element can be
                    // placed accurately: the unobscured original, clipped to the live dashed ellipse, drawn over
                    // the baked-in blur render for exactly the duration of the handle drag. It clears the instant
                    // the drag ends (`activeHandle` back to nil), and `applyHandleDrag(.end)` re-obscures against
                    // the released rect — so the blur reappears on release with no per-tick re-render cost.
                    revealLayer(fit: fit)
                    // The SwiftUI marker layer, in the photo's display space. The MUTATING interactions (toggle
                    // obscure, place / move / resize a mask, teach an identity) still need the original in hand
                    // and fail loud without it — no fake editor. SELECTION is the exception, and deliberately:
                    // a track marker on a video whose original is nil by design accepts a tap and highlights,
                    // because a surface that swallowed every touch would read as broken rather than as
                    // view-only (`handlePhotoTap`'s track branch, which runs ahead of the `editable` guard).
                    markerLayer(fit: fit)
                }
                // ANCHOR THE ZOOM AGAINST THE APERTURE BOX, NOT THE FIT BOX (issue #153 item 33 — the
                // detected-toggle-dead-while-zoomed root cause). The ZStack's natural size is its `fit`-sized
                // children, so a bare `.scaleEffect(anchor: pinchAnchor)` here would resolve `pinchAnchor`
                // against the FIT box (and that box is then centred in the aperture by the outer frame). But the
                // tap router un-projects with `anchorPt = pinchAnchor × APERTURE` (`handlePhotoTap`), and the
                // pinch captures `pinchAnchor` in APERTURE-unit space (`apertureAnchor`). On a LETTERBOXED photo
                // (`fit.size != aperture.size`) those two bases disagree, so while zoomed the un-projection
                // landed off the real pixel and a tap on an obscured detected region MISSED it — the toggle
                // looked dead (manual move/resize survived because the container drag routes through the handle
                // FRAMES, a different path). Framing the ZStack to the APERTURE size FIRST makes the scaleEffect
                // anchor resolve in the SAME aperture-unit basis the projection inverts, so the draw transform
                // and the tap un-projection are exact inverses at any zoom — the tap lands on the real pixel and
                // the detected branch fires at fit AND zoomed. The fit-sized `markerLayer` stays centred inside
                // this aperture box (`aspectFitRect` already centres the photo there), so markers are unmoved.
                //
                // APERTURE = the whole photo well. `chromeBottomReserve` is zero (the screen-bottom stack), so
                // this is the same box `apertureSize` hands the projection — one basis, by construction.
                .frame(width: photoAp.width, height: photoAp.height)
                // THE PHOTO ZOOM/PAN. Anchored at the pinch point so the zoom grows AROUND it; the offset
                // pans the zoomed photo. The FRAME does not carry this — only the aperture content does.
                .scaleEffect(zoom, anchor: pinchAnchor)
                .offset(pan)
                // Clip to the aperture so the zoomed photo never spills onto the film rebate / gutter — the
                // picture zooms INSIDE the static frame's window, exactly as a real loupe over a negative.
                .frame(width: photoAp.width, height: photoAp.height)
                .clipped()
                // K16 — the face-fix single tap is NO LONGER a descendant `.onTapGesture` here. A descendant tap
                // sits UNDER the container's `.highPriorityGesture(dragAndPinchGesture)`, whose pan/slide
                // `DragGesture(minimumDistance: 6)` claims any touch that drifts >= 6pt — routine on a real finger
                // tap, and at the loupe's DEFAULT `.medium` zoom that drift is a live pan — so the descendant tap
                // was starved and never fired: neither PLACING a mask (so its toolbar never appeared) nor SELECTING
                // an existing one (the "select fails at level-1" bug; the prior hit-slop couldn't help a tap that
                // never arrived). THIRD FIX: the tap is no longer any TapGesture at all — it is derived from raw
                // touch data on the container's SIMULTANEOUS `loupeTouchProbe` (which no gesture can starve) and
                // routed through `routeSingleTap`. The `.contentShape` stays so the aperture is the hit region
                // (a rebate tap adds no face).
                .contentShape(Rectangle())
                // Top-align the reserved photo aperture so the transport strip owns the bottom of the well.
                .frame(width: ap.size.width, height: ap.size.height, alignment: .top)
            }
        }
        // The frame fills the REGION: full region width, and a region height that puts the perforation rows
        // just inside the top/bottom safe edges (the rebates sit there) — both rows fully visible (item 13).
        .frame(width: size.width, height: size.height)
    }

    /// A non-interactive neighbour negative at the region size — a static render in a complete negative
    /// frame, mounted only so the loupe-slide has something to drag into view. No markers, no photo zoom, no
    /// decrypt: it shows the frame's display image (the hydrated full render when in-window — a peeking
    /// neighbour at `currentIndex ± 1` normally is — else the thumbnail placeholder; never the raw original).
    @ViewBuilder
    private func staticFrame(_ f: LightTableFrame, in size: CGSize) -> some View {
        NegativeTrimFrame(frameNumber: frameNumberFor(f), positionLabel: positionLabelFor(f),
                          captureMode: CaptureMode.forLightTableMedia(
                            isVideo: f.isVideo, isLivePhoto: f.isLivePhoto),
                          trimHidden: true,
                          chipAlignment: .topTrailing, chipTopInset: loupeChipTopInset) {
            GeometryReader { ap in
                Image(decorative: f.displayRender, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    .frame(width: ap.size.width, height: ap.size.height)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    /// Horizontal gap between the centred full-screen frame and a peeking neighbour during a slide.
    private let neighbourGap: CGFloat = 16

    private func neighbour(at index: Int) -> LightTableFrame? {
        // The PAGEABLE set (undecided + still-rendering), in capture order. Since A48 the slide also COMMITS
        // onto a rendering tile rather than only peeking it, so the loupe's active frame may be one — which is
        // the point, because it now shows the live rendered picture. Fail-closed is preserved a level up rather
        // than here: `StillOnlyEditAvailability` answers `.rendering` for every per-photo tool, so a rendering
        // placeholder can be LOOKED AT and never edited.
        let f = session.pageableFrames
        guard index >= 0, index < f.count else { return nil }
        return f[index]
    }

    // MARK: markers (SwiftUI; preserves the face-fix interaction model)

    /// The marker overlay in the photo's DISPLAY space (`fit` is the aspect-fit rect of the photo inside the
    /// aperture at fit). Each face projects from image pixels to display points via the fit rect. Detected
    /// faces draw a solid outline (white obscured / green kept) and caption recognised people; manual
    /// ellipses draw a dashed white oval and, when selected, a move/resize/delete handle row. Counter-scaled
    /// by the live zoom so the strokes + handles hold a constant on-screen size. The whole layer rides
    /// INSIDE the aperture content, so the photo's `scaleEffect`/`offset` carry the markers with the picture.
    /// Its face set is `displayFaces` — the still working copy on a photo, the CURRENT FRAME's track boxes
    /// while a render movie drives the picture — so a video's markers travel with their subjects.
    /// K17 — the temporary FACE-REVEAL while a manual blur is being moved/resized. Draws the UNOBSCURED original
    /// (the same pixels, at the same `fit` rect as the displayed image) clipped to the SELECTED manual mask's LIVE
    /// ellipse, so the face shows through the element you are positioning. Present ONLY while `activeHandle != nil`
    /// on a selected manual mask with the original decrypted; empty the rest of the time (zero cost at rest). The
    /// ellipse tracks `editFaces[i].rect` every tick (a pure view transform), so the reveal follows the finger, and
    /// on release the drag re-obscures and this clears — the blur snaps back over the freshly-placed element.
    @ViewBuilder
    private func revealLayer(fit: CGRect) -> some View {
        if activeHandle != nil, let sel = selectedFace, sel.source == .manual, let original {
            let r = displayRect(sel.rect, imageSize: displayedImageSize, fit: fit)
            Image(decorative: original, scale: 1, orientation: .up)
                .resizable()
                .scaledToFit()
                .frame(width: fit.width, height: fit.height)
                // Clip the revealed original to the live ellipse (fit-local coords), positioned at its centre.
                .mask {
                    Ellipse()
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                        .frame(width: fit.width, height: fit.height)
                }
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func markerLayer(fit: CGRect) -> some View {
        let imageSize = displayedImageSize
        ZStack(alignment: .topLeading) {
            // `displayFaces`, not `editFaces`: while a render movie drives the picture these are the CURRENT
            // frame's track boxes, so the marker travels with its subject (and holds with the BLUR across
            // frames the detector missed — A93; it vanishes only where the blur does, e.g. a frame the track
            // was not observed on). Everywhere else it IS `editFaces`, unchanged.
            //
            // SMOOTHED SINCE A92 — this comment used to say the opposite, and the reversal is Carl's device
            // report on build 2410: with the timebase fixed (A39) the markers finally sat on the faces, and
            // were "still very jittery". The old note reasoned that any smoothing would make the marker lag
            // the blur it describes. The premise was right and the conclusion was too broad: it is true of a
            // fixed-strength filter, which has to pick one trade for the whole clip, and NOT true of one that
            // reads the subject's own speed. Replaying the real sealed boxes off the device measured the
            // difference — at an equal cut in shimmer, the adaptive filter costs about two-thirds of the
            // fixed one's lag, and at the shipped setting it removes 67% of the centre shimmer and 79% of the
            // outline's breathing for 0.062 face widths of mean trailing. So the boxes no longer step at the
            // raw 30 Hz cadence; they are filtered per track by the SAME `RectOneEuro`, at the SAME tunables,
            // that already calms the live viewfinder's outlines. `TrackMarkerSmoothing` carries the numbers.
            //
            // THE BLUR IS UNAFFECTED, which is why the trade is affordable at all. Only the DRAWN rect is
            // filtered; `blurRects` and every sealed verdict still read the unsmoothed observation.
            ForEach(Array(displayFaces.enumerated()), id: \.element.id) { index, face in
                // Erased faces are gone from the photo — never draw a marker over the inpainted hole.
                if !face.isRemoved {
                    let r = displayRect(face.rect, imageSize: imageSize, fit: fit)
                    #if DEBUG
                    // A-B rig read hook: expose each face's recognised subject as a stable a11y element, ALWAYS present
                    // (independent of the Face-Markers stroke toggle) so the driver can read the recognised/stranger
                    // verdict off the tree. Label mirrors caption(for:)'s name logic; "stranger" for a non-match.
                    Color.clear
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                        .accessibilityElement()
                        .accessibilityIdentifier("lighttable.marker.subject.\(index)")
                        .accessibilityLabel(markerSubjectLabel(for: face))
                        .allowsHitTesting(false)
                    #endif
                    // THE MARKERS TOGGLE (fail-closed). `session.showMarkers` gates whether the marker STROKE
                    // draws — the obscuring FOOTPRINT only. It NEVER touches a face's `isHidden`, and the
                    // obscured render (`blurRects` = hidden faces, refreshed independently) is unaffected by it,
                    // so hiding markers can NEVER reveal a face. Distinct from the per-face "Show anyway" reveal.
                    //
                    // ITEM E (the just-placed mask must be visible): the SELECTED manual mask ALWAYS draws its dashed
                    // outline, even with Face Markers toggled OFF. Otherwise placing a manual mask while markers are
                    // off shows nothing — no outline, and (since the handles sit on the selected manual face) the
                    // edit affordances looked absent too. The footprint toggle governs the AMBIENT markers; the one
                    // you are actively placing/editing is exempt so you can always see + grab it.
                    //
                    // A65 — THIS EXPRESSION IS ALSO THE TAP RULE. `LoupeMarkerHitSet.interactive` is this exact
                    // predicate, and `handlePhotoTap` filters its still hit-tests through it so the one marker
                    // still drawn is the one marker still touchable. Change the exemption here and it must
                    // change there in the same edit, or the loupe goes back to drawing one set and touching
                    // another — which is the whole shape of the defect A65 closed.
                    let isActiveManualMask = (face.source == .manual && selectedFaceId == face.id)
                    if session.showMarkers || isActiveManualMask {
                        MarkerShape(face: face,
                                    rect: r,
                                    selected: selectedFaceId == face.id,
                                    zoom: zoom,
                                    caption: caption(for: face))
                            // Markers are PURELY VISUAL now (issue #153 item 17): selection + toggle are hit-tested by
                            // the aperture tap router (`handlePhotoTap`), which un-projects the live zoom/pan and checks
                            // EXISTING regions first in image space — reliable at any zoom, where a marker-local tap
                            // gesture was starved/mis-placed under the scale. So the marker takes no touches; only the
                            // selected face's `MarkerHandles` (below) stay interactive for move/resize/delete.
                            .allowsHitTesting(false)
                    }
                }
            }
            // AH25 — the SELECTED manual mask's action-button row (move / resize / delete). It draws for ANY
            // selected manual mask — whether the selection was made interactively OR seeded on auto-open by a strip
            // Blur placement (`initialSelection`) — so the buttons appear WITH the dashed outline (item E, above)
            // on the very first paint, not only after a manual re-tap. It gates on `!decryptFailed` rather than on
            // `editable` (`original != nil`): on auto-open the seed sets `selectedFaceId` and decrypts `original`
            // in the same `seed()` call, so an `editable` gate coupled two computed properties and the row missed
            // the seeded selection's first render while `original` propagated. `!decryptFailed` is true the instant
            // a mask is selected and only goes false on the genuine view-only failure (the decrypt threw) — so the
            // buttons still correctly hide there (never a fake editor; delete/handle-drag also guard on `original`).
            if !decryptFailed, let sel = selectedFace, sel.source == .manual {
                let r = displayRect(sel.rect, imageSize: imageSize, fit: fit)
                MarkerHandles(rect: r,
                              zoom: zoom,
                              space: Self.loupeSpace,
                              fitBounds: CGRect(origin: .zero, size: fit.size))
                #if DEBUG || MYCLICK_DEVELOPER
                    .background(handlesRenderProbe(sel: sel, rect: r))
                #endif
            }
        }
        // The layer's frame IS the aspect-fit photo rect. `aspectFitRect` centres the photo inside the
        // aperture, and a `.frame(fit.width x fit.height)` is centred in that same aperture by default — so
        // the two coincide and the marker positions (`displayRect` returns fit-LOCAL coords) land on their
        // faces with no extra offset. (An `.offset(fit.minX, fit.minY)` here would DOUBLE-shift off centre.)
        .frame(width: fit.width, height: fit.height)
        // X5 — the press-and-hold Live preview is the ONE surface that plays WITHOUT a readable playhead
        // (PHLivePhotoView exposes no time), so no marker can track it. Hide them for the press rather than
        // leave poster-position boxes stranded over moving pixels; they return on release. Same condition as
        // the still image's own opacity gate in the aperture body, for the same reason.
        .opacity(liveAperture.isPlaying ? 0 : 1)
    }

    private var selectedFace: ReviewFace? { editFaces.first { $0.id == selectedFaceId } }

    // MARK: - remove-person UX overlays (design spec section 4.2)

    /// The DoF "refine focus" brush overlay (Obscure Styles spec section 4.1). Presents the reusable
    /// `PersonBrushOverlay` over the fitted photo, seeded with the auto-kept set; on stroke-end it applies the
    /// correction via `session.applyDoFBrush` (which re-renders keeping only the brushed recognised people,
    /// melts the rest, and refuses a stranger stroke with a gentle notice) and rebuilds the loupe render.
    /// DEVICE-TRUTH: the on-photo feel + positive segmentation are judged on the iPhone.
    private func dofBrushOverlay(screen: CGSize, region: CGRect, imageSize: CGSize) -> some View {
        // The overlay covers the whole APERTURE (region — rebate/gutter are 0 in the loupe) so a touch lands
        // anywhere the zoomed photo can reach; the coordinate map folds in the live zoom/pan/anchor so the
        // stroke maps to the right pixels (item 1). At fit these all reduce to the plain aspect-fit projection.
        ZStack {
            PersonBrushOverlay(imageSize: imageSize, radiusFraction: session.brushRadiusFraction,
                               zoom: zoom, pan: pan,
                               anchor: CGPoint(x: pinchAnchor.x, y: pinchAnchor.y), mask: $dofBrush) { mask in
                applyDoFBrushStroke(mask, imageSize: imageSize)
            }
            .frame(width: region.width, height: region.height)
            .position(x: region.midX, y: region.midY)

            // Hint / stranger-refusal / keeps-nobody notice (build 1572 D2 — fail-closed must not
            // look silent).
            //
            // C49 — THE `?? session.lastError` FALLBACK IS GONE, and its removal is the point. This
            // capsule preferred `dofBrushRejectionNotice`, which SHADOWS a refusal and has no dwell
            // of its own (cleared only when the brush disarms or the surface powers down). So one
            // stranger-refine stroke pinned a coaching line here, and every later refusal — a failed
            // save, a failed undo, a failed Develop — was invisible behind it for its whole life,
            // on a capsule that is `.allowsHitTesting(false)` and could not be dismissed. Refusals
            // now belong to `loupeRefusalBanner` alone, and this capsule stands down while one is up.
            VStack {
                if session.lastError == nil {
                    Text(session.dofBrushRejectionNotice
                         ?? "Brush the people to keep sharp")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(.black.opacity(0.62), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("dofBrush.hint")
                }
                Spacer()
                brushSizeControl                                   // item 4 — adjust the brush thickness
                    .padding(.bottom, max(safeArea.bottom, 12) + 8)
            }
            .padding(.top, region.minY + 46)
        }
        .frame(width: screen.width, height: screen.height)
        .animation(.easeOut(duration: 0.2), value: session.dofBrushRejectionNotice)
        .animation(.easeOut(duration: 0.2), value: session.lastError)
    }

    /// Stroke-end for the loupe DoF brush (build 1572 D2). Applies + refreshes the photo. On success the
    /// overlay strokes CLEAR (the photo change is the feedback — leaving the blue path looked like a no-op).
    /// On failure, restore the auto-kept seed dabs and surface the reason in the hint.
    private func applyDoFBrushStroke(_ mask: PersonBrushMask, imageSize: CGSize) {
        session.dismissNotice()
        // X25 — Refine strokes are preview-only until Apply refinements.
        let ok = session.previewDoFBrush(mask, for: frame.id)
        if ok {
            refreshDisplay()
            Haptics.tap()
            dofBrush = PersonBrushMask()
        } else {
            dofBrush = session.seedDoFBrush(for: frame.id, imageSize: imageSize)
        }
    }

    /// THE BRUSH-SIZE CONTROL (item 4) — a compact slider that sets the shared `session.brushRadiusFraction`
    /// (clamped in the session). Used by BOTH brush surfaces (DoF refine + removal) so the "brush to indicate
    /// people" family has one size the user tunes. A minus/plus glyph flanks the slider so the direction reads at
    /// a glance; the track is narrow so it never covers the photo. DEVICE-TRUTH: the on-photo feel is judged on
    /// the iPhone; the mask-radius plumbing is unit-tested.
    private var brushSizeControl: some View {
        HStack(spacing: 10) {
            Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.white.opacity(0.8))
            Slider(value: $session.brushRadiusFraction,
                   in: PersonBrushOverlay.minRadiusFraction...PersonBrushOverlay.maxRadiusFraction)
                .frame(width: 150)
                .tint(.white)
                .accessibilityIdentifier("brush.size")
            Image(systemName: "circle.fill").font(.system(size: 15)).foregroundStyle(.white.opacity(0.8))
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.black.opacity(0.62), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
        // C24 — a real `Slider` on a drawn capsule, floating over the picture. Dragging it is safe (the loupe's
        // observer only recognises a stationary tap), but a TAP on it also reached the photo. Claimed.
        .claimsChromeTouches("loupe.brushSize")
    }

    /// FAIL-LOUD REFUSAL IN THE LOUPE — the loupe's ONLY refusal surface (C49; originally build
    /// 1568 F3).
    ///
    /// This lived INSIDE `removalOverlay`, which mounts only under `session.removeMode`,
    /// `removalAvailable` AND a decrypted `original`. `removalAvailable` is
    /// `stillOnlyEditsAvailable`, i.e. `StillOnlyEditAvailability.allows(frame)`, and
    /// `verdict(_:)` answers `.livePhoto` FIRST — so on a Live Photo, on a plain video, and on a
    /// still whose `original` has not finished decrypting, the slab could not mount IN ANY MODE.
    /// Every refusal that names a media rule (`allowManualBlurEdit`, Apply Focus) is raised for
    /// exactly those verdicts: the loupe was silent precisely when it had the most to say. It is
    /// now mounted at the top of the loupe's own ZStack — always available, every mode, every
    /// media type. Its two old gates (`!flow.isRemoving`, `pendingRemoval == nil`) are GONE:
    /// both predate the confirm ring moving off the glass (C19/C45), and both were live
    /// fail-closed holes, because `confirmRemoval` raises its refusals from inside `withRemoving`.
    ///
    /// The host's table banner is NO LONGER a backstop: `LightTableView` genuinely does not mount
    /// it while the loupe presents. It must not be `.opacity(0)` there — `errorBanner` carries no
    /// `claimsChromeTouches`, so a mounted-but-invisible capsule would still let the window-level
    /// `LoupeTapCatcher` take the tap and place a manual blur mask on the photo (C24).
    ///
    /// Gated on `session.noticeSurface`, not on "am I mounted": `closeInspect` flips the surface to
    /// `.table` in the same synchronous turn it nils `inspecting`, so during the ~0.2s close
    /// animation this banner is already off while the loupe is still fading and the table's is on —
    /// exactly one banner, never two. ACCEPTED (Carl, C49): a refusal raised inside that window draws
    /// on the table over the fading loupe. No state is added for it.
    ///
    /// THE TOP NOTICE SLOT HAS ONE OCCUPANT, AND A HARD REFUSAL OWNS IT. The DoF brush hint and
    /// the erase brush activation hint both stand down while this is up (see their gates). Not
    /// for a geometric reason — this slab is `.position`ed (a CENTRE) and the DoF hint is
    /// `.padding(.top,)`ed (a TOP EDGE), so they are not actually co-located — but because a
    /// refusal outranks coaching. Yielding the other way would be silent-refusal by construction:
    /// `dofBrushRejectionNotice` SHADOWS `lastError` in that capsule's chain and has no dwell.
    ///
    /// HIT-TESTING IS CONDITIONAL, ON PURPOSE. This slab sits ABOVE `PersonBrushOverlay`, which
    /// covers the whole region — and a `.onTapGesture` swallows any drag that BEGINS inside it.
    /// So while a brush is armed the banner goes hit-transparent and the band stays paintable;
    /// tap-to-dismiss is then unavailable and the dwell is the message's only exit. The
    /// `claimsChromeTouches` plate is hit-transparent by construction (it registers on
    /// `didMoveToWindow`, not on hit-testing), so the "a tap here never places a mask" guarantee
    /// holds in BOTH states — the same shape the erase brush's own hint already uses.
    ///
    /// Kept as a `@ViewBuilder` func, never inline in `body` — that body is at the Swift
    /// type-checker's complexity ceiling and the error it emits names an unrelated line (see the
    /// notes at :993 and :1849).
    // MARK: A48 — the render chrome, on the LOUPE (the strip has worn it since A55; this surface never did)

    /// The rect the render chrome traces — the true PICTURE once there is one, the whole APERTURE before that.
    ///
    /// CARL'S CALL, AND THE PLACEHOLDER IS EXACTLY WHY. Until the worker writes its first frame there is nothing
    /// on this surface whose shape we know: `displayedImage` still falls through to the 256x256 grey placeholder,
    /// so `loupePictureRect` would hand back a SQUARE that is not the clip's shape and not the picture's — a ring
    /// traced on it would sit wrong and then jump. Tracing the aperture says something true instead ("the work is
    /// happening in here"), and the moment a real frame lands the rect snaps to the picture it belongs to. One
    /// jump, at the moment there is finally something to be right about.
    ///
    /// The picture branch reads the SAME `loupePictureRect` the band scrim and the chrome stack read, so the ring
    /// cannot disagree with the rest of the loupe about where the photo is (A55's lesson, on this surface).
    private func loupeRenderChromeRect(region: CGRect) -> CGRect {
        RenderProgressChrome.chromeRect(
            picture: loupePictureRect(region: region),
            aperture: CGRect(origin: apertureOrigin(region: region), size: apertureSize(in: region.size)),
            hasLiveFrame: session.latestRenderedFrame[frame.id] != nil)
    }

    /// THE CLIP THAT IS STILL FINISHING, SEEN IN THE LOUPE — the ring, the frame caption, and pause.
    ///
    /// WHY IT EXISTS. `renderProgressOverlay` is private to `LightTableView` and mounted on the STRIP PLATE, and
    /// it was the only place this chrome had ever been drawn. Paging onto a rendering clip in the loupe therefore
    /// gave a plain grey block: no picture, no ring, no caption, nothing to press (A-T71, build 2358). Carl's
    /// original spec asked for the ring and the pause on BOTH surfaces; the strip got them and this did not.
    ///
    /// A BODY-LEVEL SIBLING, LIKE `loupeRefusalBanner` AND `removalOverlay`, not something inside `centreFrame`.
    /// It positions against `loupeRenderChromeRect`, which resolves through `apertureSize` / `apertureOrigin` /
    /// `loupePictureRect` — all private methods on this view, no body-local lets to thread — so the hoist costs
    /// nothing and keeps the main body under the type-checker's ceiling.
    ///
    /// THE PICTURE IS NOT REDRAWN HERE, and that is the difference from the strip's version. There the tile shows
    /// the grey placeholder and the overlay paints the live frame on top of it; here `displayedImage` already
    /// RETURNS the live frame, so the loupe's own photo view draws it (in grey, at the aperture body) and this
    /// chrome is only the things the app is saying about it. Drawing it twice would put a `scaledToFill` copy
    /// over an aspect-fit one.
    ///
    /// The information block is `allowsHitTesting(false)`; pause sits OUTSIDE it, because it is the only thing
    /// here a finger is aiming at. Same split as the strip, same reason.
    ///
    /// A91 — MOUNTED ON `wearsDevelopingTreatment`, NEVER `.rendering` ALONE. A developed clip re-developing
    /// is `.undecided`, so a `.rendering` gate here left the loupe with no ring, no caption, no pause and no
    /// dim for the whole of a re-render — the A91 invisibility, reproduced on the one surface Carl was
    /// actually looking at when Render again is asked from the loupe. The same widening also keeps the A66
    /// diag rects honest: they report chrome geometry off the same predicate, so what the dump describes is
    /// what is on screen.
    @ViewBuilder
    private func loupeRenderChrome(screen: CGSize, region: CGRect) -> some View {
        if wearsDevelopingTreatment {
            let picture = loupeRenderChromeRect(region: region)
            let clamped = RenderProgressChrome.drawableFraction(session.renderProgress[frame.id] ?? 0)
            let counts = session.renderFrameCounts[frame.id]
            let isPaused = session.pausedRenders.contains(frame.id)
            let hasLiveFrame = session.latestRenderedFrame[frame.id] != nil
            ZStack {
                ZStack {
                    // Dimmed so the picture still reads "not ready yet" — lighter once a real frame is under it,
                    // because there is now something worth seeing. Same two values the strip uses.
                    Color.black.opacity(hasLiveFrame ? 0.22 : 0.38)
                    // The line round the edge rather than a bar across the middle: a bar competes with the
                    // subject, and this surface in particular has already learned that lesson (A-T50).
                    // ROUNDED LIKE THE PICTURE IT IS TRACING, not like the strip plate. The loupe's photo is
                    // clipped at `NegativeTrimFrame`'s trimHidden radius; the strip's shared 14 cut this ring's
                    // corners tighter than the photo's own, so the line curved away from the edge it draws.
                    RenderProgressRing(fraction: clamped,
                                       cornerRadius: RenderProgressChrome.loupeCornerRadius)
                        .padding(RenderProgressChrome.lineWidth / 2)
                    // The ring shows how FAR ALONG the work is, never WHERE — and a long clip renders for half an
                    // hour, so the frame numbers are the only place the actual position appears. Since A46/A47
                    // the same line also says WHAT is happening (waiting / paused / finding faces / obscuring),
                    // resolved by `RenderProgressChrome.caption` so this surface and the strip cannot word the
                    // same state differently.
                    if let caption = renderCaption(counts: counts, isPaused: isPaused) {
                        RenderPhaseCaptionLabel(text: caption, pictureWidth: picture.width)
                    }
                }
                .frame(width: picture.width, height: picture.height)
                .clipShape(RoundedRectangle(cornerRadius: RenderProgressChrome.loupeCornerRadius,
                                            style: .continuous))
                .allowsHitTesting(false)
                .accessibilityIdentifier("loupe.renderProgress")
                .accessibilityLabel(RenderProgressChrome.accessibilityLabel(
                    fraction: clamped, counts: counts,
                    caption: renderCaption(counts: counts, isPaused: isPaused)))
                .position(x: picture.midX, y: picture.midY)

                // PAUSE, CENTRED ON THE PICTURE like any player's play control (A57). Seated by framing a
                // container to the picture and using the shared `pauseCentre` inside it — the same two steps the
                // strip takes — so the two surfaces cannot drift on where this control belongs. Suppressed on a
                // picture too small to carry it, which in the loupe is only the degenerate case.
                if RenderProgressChrome.pictureCanCarryControls(picture.size) {
                    RenderControlIcon(
                        system: isPaused ? "play.fill" : "pause.fill",
                        label: isPaused ? "Continue processing this clip" : "Pause processing this clip",
                        action: {
                            if isPaused { session.resumeRender(id: frame.id) }
                            else { session.pauseRender(id: frame.id) }
                        })
                        .position(RenderProgressChrome.pauseCentre(in: picture.size))
                        .frame(width: picture.width, height: picture.height)
                        .position(x: picture.midX, y: picture.midY)
                        .accessibilityIdentifier("loupe.renderControls")
                }
            }
            .frame(width: screen.width, height: screen.height)
            // Above the picture and the transport rows (19), below the key-photo prompt (21) and the refusal
            // banner (22) — a refusal must always be readable over this.
            .zIndex(20)
        }
    }

    /// A46 / A47 — what the loupe's render chrome SAYS this clip is doing, or nil for "say nothing". The strip's
    /// twin is `LightTableView.renderCaption`; both defer to `RenderProgressChrome.caption`, which is where the
    /// decision lives, so the two surfaces cannot word the same state differently. Hoisted because it is wanted
    /// twice in the same builder (the drawn caption and the spoken label) and this body is at the type-checker's
    /// ceiling. (It replaces `renderChromeAccessibilityLabel`, whose whole body moved to
    /// `RenderProgressChrome.accessibilityLabel` so the strip could stop keeping its own copy.)
    /// A72 — the whose-decision-was-it read is done HERE rather than passed in from the builder, for the same
    /// ceiling reason the hoist itself exists, and identically to the strip's twin.
    private func renderCaption(counts: (current: Int, total: Int)?, isPaused: Bool) -> String? {
        RenderProgressChrome.caption(isPaused: isPaused,
                                     pausedForBackground: session.backgroundPausedRenders.contains(frame.id),
                                     isInFlight: session.renderInFlightID == frame.id,
                                     phase: session.renderPhases[frame.id],
                                     counts: counts)
    }

    // MARK: A64 — the loupe's "Who is this?" menu (the same offer the strip's menu reads)

    /// The menu's action set, hoisted out of the view body. Every conditional reads ONE `StripFaceMenuOffer`
    /// derived from the frame, so the names, the toggle and the message cannot describe different kinds of
    /// thing — the same discipline `LightTableView.stripFaceMenuActions` follows, against the same seam.
    ///
    /// THE PRESENTER IS DELIBERATELY NOT SHARED WITH THE STRIP'S. That one is private to `LightTableView` and
    /// closes over `stripFaceMenu` / `identifyStripFace` / `stripCorrectionNote`, all of which are its own
    /// state; this one closes over `whoIsThisFaceId`, `editFaces` and `identify`, all of which are the loupe's.
    /// Two presenters, ONE offer — the seam is where the rule lives, so they cannot word it differently.
    ///
    /// A LIVE PHOTO LOSES ITS ROSTER NAMES HERE, and that withdrawal is the point rather than a side effect
    /// (Carl, A64, explicitly). `StripFaceMenuOffer.of` classes a Live Photo as `.clip`, so `offersRosterNames`
    /// is false. The loupe used to list them and teach through `session.identify(faceRect:in:asPersonID:)`,
    /// which — unlike the strip's `identifyDetectedFace` — carries NO media guard, so the teach succeeded and
    /// stamped an identity onto the POSTER while the movie's `videoTracks` timeline, the only thing deciding who
    /// is blurred in the clip, ignored it and overwrote the poster on the next re-render. A control that appears
    /// to work and does not is worse than one that is not offered.
    @ViewBuilder
    private func loupeFaceMenuActions() -> some View {
        let offer = StripFaceMenuOffer.of(frame)
        let isHidden = whoIsThisFace?.isHidden ?? true
        // G10 — a face under the identification floor loses the roster names here too (ruling R4): the
        // pipeline refused to score it, so offering to identify it is a control that cannot work, and the
        // teach service refuses independently (`.tooSmallToLearn`). The blur toggle below is untouched.
        if offer.offersRosterNames(belowSizeFloor: whoIsThisFace?.belowSizeFloor == true) {
            ForEach(session.rosterMembers(), id: \.id) { member in
                // AH21 — the member the face is CURRENTLY identified as is MARKED ("(identified)"), so the menu
                // shows you its current identity, not just the bare list. Stable per-member id for the rig.
                let isCurrent = (whoIsThisCurrentName == member.name)
                Button(isCurrent ? "\(member.name)  (identified)" : member.name) {
                    identify(faceId: whoIsThisFaceId, asPersonID: member.id)
                }
                .accessibilityIdentifier("who-is-this-member-\(member.id.uuidString)")
            }
        }
        // AH21 — blurring / revealing happens THROUGH the menu, so a stray tap never flips it. The WORDING is the
        // offer's, not this view's: a still says "Unblur" / "Blur"; a clip says "Show them in this clip", because
        // a video reveal is EDITORIAL and asserts no identity, so it must not promise the stronger thing.
        if offer.offersBlurToggle {
            Button(offer.toggleLabel(isHidden: isHidden)) {
                applyFaceMenuToggle(offer: offer, isHidden: isHidden)
            }
            .accessibilityIdentifier("who-is-this-blur-toggle")
        }
        Button("Cancel", role: .cancel) { whoIsThisFaceId = nil }
            .accessibilityIdentifier("who-is-this-cancel")
    }

    /// The menu's message line — the SHARED copy, so the loupe and the strip say the same sentence about the
    /// same media. For a still this is verbatim what the inline dialog said before the hoist. The G10
    /// sub-floor flag rides along (from the same resolved face the actions read), so the "Too far away to
    /// recognise" wording can never disagree with the withheld names.
    @ViewBuilder
    private func loupeFaceMenuMessage() -> some View {
        Text(StripFaceMenuOffer.of(frame).message(currentName: whoIsThisCurrentName,
                                                  belowSizeFloor: whoIsThisFace?.belowSizeFloor == true))
    }

    /// Apply the menu's blur toggle — through the RIGHT machinery for the media, which is the whole reason this
    /// is not one call.
    ///
    /// A STILL is the loupe's own working copy: `toggleDetected` flips `editFaces` and re-obscures in memory, and
    /// the change persists when the loupe closes. That path is correctly stills-only and stays exactly as it was.
    ///
    /// A CLIP is a SESSION edit and cannot go through `editFaces` at all. A video's blur is a whole-TRACK
    /// decision living on the sealed timeline, not a per-rect flip on a poster: `setDetectedFaceHidden` routes to
    /// `showAnywayTrack` / `obscureTrack`, which rewrite the timeline and re-enqueue the render. The poster face
    /// id IS the track id (`posterFaces` and `faces(onFrame:)` both mint `FaceRecord(id: track.id)`), which is
    /// what lets the tapped marker address a track at all — and why `faceID` is the key the session resolves by,
    /// with no rect fallback. `.onChange(of: frameRenderRevision)` reloads the loupe when the re-render lands.
    ///
    /// The rect is carried for the STILL path's benefit only; the session's video branch never reads it. It is
    /// taken from `editFaces` — poster space, the space a "faceRect" means — never from a mid-clip track box.
    private func applyFaceMenuToggle(offer: StripFaceMenuOffer, isHidden: Bool) {
        defer { whoIsThisFaceId = nil }
        guard let id = whoIsThisFaceId else { return }
        switch offer {
        case .photo:
            toggleDetected(id: id)
        case .clip, .clipWithoutTracks:
            let posterRect = editFaces.first(where: { $0.id == id })?.rect ?? .zero
            session.setDetectedFaceHidden(!isHidden, faceRect: posterRect, faceID: id, on: frame.id)
        }
    }

    @ViewBuilder
    private func loupeRefusalBanner(screen: CGSize, region: CGRect) -> some View {
        // The ZStack is ALWAYS mounted and the `if` is INSIDE it, so `.animation(value:)` has a
        // persistent host to animate against. A conditionally-mounted view cannot fade in — a
        // fresh mount inside an animated transaction pops.
        ZStack {
            if session.noticeSurface == .loupe, let message = session.lastError {
                Text(message)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    // Take every line the sentence needs, once the bound below gives it a width to wrap in.
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(.white.opacity(0.2), lineWidth: 1))
                    // C24 — claimed on the SLAB (before the outer padding + `.position`), so the
                    // 28pt gutters either side of it stay the picture's.
                    .claimsChromeTouches("loupe.refusal")
                    // THE BOUND, and `.padding(.horizontal, 28)` alone was never it. `.position` hands its child
                    // the child's IDEAL size, so a full `session.lastError` sentence laid out on ONE unbounded
                    // line and was then centred — running off both edges of the glass, exactly the way the
                    // table's `errorBanner` did. The padding could not help: it sits OUTSIDE a view that was
                    // already far too wide. `screen` is the loupe's device-true size (`resolvedScreen`), never
                    // the phantom nested reader, and the `- 56` leaves the 28pt inset the padding was reaching
                    // for on each side of the real glass. The bound sits outside the capsule chrome on purpose,
                    // so a short refusal stays a snug pill and only a long sentence widens to the limit and
                    // wraps; on the Text it would stretch every capsule to full width instead.
                    .frame(maxWidth: LightTableBannerLayout.loupeRefusalMaxWidth(screenWidth: screen.width))
                    .padding(.horizontal, 28)
                    .position(x: screen.width / 2, y: region.minY + 46)
                    .allowsHitTesting(!session.dofBrushMode && !session.removeBrushMode)
                    .transition(.opacity)
                    .onTapGesture { session.dismissNotice() }
                    .accessibilityIdentifier("remove.refusal")
            }
        }
        .frame(width: screen.width, height: screen.height)
        .animation(.easeOut(duration: 0.2), value: session.lastError)
        .zIndex(22)
    }

    /// THE REMOVE-PERSON OVERLAY (design spec section 4.2, brush-to-trace). Laid out in TRUE-glass (`screen`)
    /// coordinates — the caller frames this to `screen`, which the parent ZStack centres in the phantom geo (the
    /// item-22 fix `trueGlass` uses), so the CENTRE-SCREEN confirm card actually lands centre-screen on device.
    /// It hosts, in time order: the "brush to remove" surface + hint (while brushing), brush-size control, the
    /// confirm card (once a target resolves), and the processing spinner. Undo is toolbar L1 only (X32).
    /// At most one of confirm/spinner is up at a time.
    @ViewBuilder
    private func removalOverlay(screen: CGSize, region: CGRect, imageSize: CGSize) -> some View {
        let flow = session.removalFlow
        // The aperture (rebate/gutter are 0 in the loupe, so aperture == region) in screen-local coords. The
        // brush overlay COVERS the aperture so a touch lands anywhere the zoomed photo can reach; the coordinate
        // map folds in the live zoom/pan/anchor so a stroke maps to the right pixels at any zoom (item 1).
        let topY = region.minY + 46
        let bottomY = region.maxY - max(safeArea.bottom, 12) - 44
        ZStack {
            // THE BRUSH SURFACE — only while the erase brush is ARMED (the sub-menu's brush button; never auto —
            // item 3) and no erase is mid-flight. Dragging over the person paints the removal brush; on stroke-end
            // it resolves (recognised -> refuse; stranger -> pending face; undetected -> pending trace). Reuses the
            // shared `PersonBrushOverlay` family. When the brush is NOT armed the surface is absent, so pan/zoom
            // stays free until the user reaches for the brush.
            //
            // C-T33, build 2254 — THIS USED TO ALSO REQUIRE `pendingRemoval == nil`, AND THAT WAS A TRAP. The
            // reason was purely physical: the arm-confirm ring used to be drawn ON THE GLASS, so you could not be
            // allowed to paint underneath it, and the ring's Cancel was the documented "honest escape hatch (no
            // silent trap)". C19/C45 moved the confirm into the toolbar and deleted that Cancel — but left this
            // gate behind. So when the toolbar's arm window simply TIMED OUT, the target stayed pending, the brush
            // surface stayed unmounted, and the user was left with a dead brush while the toolbar still read
            // "Erase brush · On". Carl caught it on device.
            //
            // The gate is gone rather than replaced with another state sync: with the confirm off the picture
            // there is nothing to paint underneath, so the brush simply stays live and painting again re-resolves
            // to a new target. The timeout keeps its C20 meaning — the window elapsing DISARMS, it never cancels
            // and never removes on its own, so the resolved target survives and Apply brush stays offered.
            if session.removeBrushMode && !flow.isRemoving {
                PersonBrushOverlay(imageSize: imageSize, radiusFraction: session.brushRadiusFraction,
                                   zoom: zoom, pan: pan,
                                   anchor: CGPoint(x: pinchAnchor.x, y: pinchAnchor.y), mask: $removalBrush) { mask in
                    resolveRemovalBrush(mask)
                }
                .frame(width: region.width, height: region.height)
                .position(x: region.midX, y: region.midY)
            }

            // (a) ACTIVATION HINT / recognised-refusal notice — shown while the brush is armed + brushing (nothing
            // pending). Founder voice, subtle. The refusal notice replaces the hint text when it fires.
            //
            // C49 — stands down while a hard refusal is up. A refusal outranks coaching, and this
            // capsule renders `removalRejectionNotice` only: it would never have shown the refusal
            // itself, so leaving it up would put a coaching line where the failure belongs.
            if session.removeBrushMode, pendingRemoval == nil, !flow.isRemoving, !removalHintDismissed, session.lastError == nil {
                Text(session.removalRejectionNotice ?? "Brush over a stranger to remove them")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(.black.opacity(0.62), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
                    // C24 — inert to SwiftUI, and now inert to the loupe's window observer too. Claimed before
                    // `.position` so the rect is the capsule, not the screen-wide positioning frame.
                    .claimsChromeTouches("loupe.remove.hint")
                    .position(x: screen.width / 2, y: topY)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("remove.hint")
            }

            // The shared BRUSH-SIZE control (item 4) — while the erase brush is armed and no erase is mid-flight.
            // It used to hide on a pending confirm too, for the same now-obsolete reason as the brush surface
            // above: the confirm card it would have sat under is no longer on the glass. Hiding it after a resolve
            // was half the dead-brush trap — the size control vanished with the brush that used the size.
            if session.removeBrushMode && !flow.isRemoving {
                brushSizeControl
                    .position(x: screen.width / 2, y: bottomY)
                    .transition(.opacity)
            }

            // (c) ARM-CONFIRM RING (X54) — REPLACES the retired centre-screen modal confirm CARD. Once a removal
            // target resolves, the SHARED `ActionTile` ring appears centred (the SAME two-tap arm→confirm the
            // tool-card Develop / Shred actions use — reused, never reinvented). The first tap ARMS it (the ring
            // races a ~3s countdown + the NAMED "Tap again to remove Alex" cue — build 1568 F3's named confirm
            // preserved); a second tap within the window CONFIRMS and runs the erase; the window elapsing auto-
            // DISARMS (it never removes on its own). Entanglement refusals still apply at confirm time inside
            // `confirmRemoval`. A plain Cancel sits below — the brush surface is hidden while a removal is pending,
            // so this is the honest escape hatch (no silent trap). Centred by the UNIT-TESTED pure
            // `RemovalFlowController.confirmFrame`. Carl: NO modal confirms anywhere.
            // (No confirm ring here any more — C19/C45, founder on device 2026-07-27.) The arm-confirm ring and
            // its Cancel used to be drawn HERE, mid-glass, positioned by `RemovalFlowController.confirmFrame`.
            // The filmstrip never did that: it vends an "Apply brush" tile into the toolbar's own two-tap
            // arm-confirm, and Carl's rule is that a tool's controls belong IN the toolbar, not on the picture.
            // The loupe now publishes its resolved target to the session (`setLoupeRemovalPending`), so the SAME
            // shared tile serves both surfaces and there is one confirm affordance in the app rather than two.
            //
            // Deleting this also retires two on-glass touch claims ("loupe.remove.cancel" and `ActionTile`'s own)
            // rather than re-homing them: chrome that no longer sits over the picture cannot leak a tap into it.

            // (b) PROCESSING SPINNER (item 2) — while the erase runs, a centre-screen spinner replaces the confirm
            // card so the user sees the app is working, not frozen. `pendingRemoval` is already cleared by the time
            // this shows, so the spinner and the confirm card are never up together.
            if flow.isRemoving {
                VStack(spacing: 12) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(1.2)
                    Text("Removing…")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 26).padding(.vertical, 22)
                .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(.white.opacity(0.16), lineWidth: 1))
                // C24 — a drawn slab dead centre of the picture while the erase runs. A tap on it must do
                // nothing at all, not place a mask behind the word "Removing…".
                .claimsChromeTouches("loupe.remove.spinner")
                .position(x: screen.width / 2, y: screen.height / 2)
                .transition(.opacity)
                .accessibilityIdentifier("remove.spinner")
            }

            // The fail-loud refusal used to be drawn HERE, and was therefore mode-gated, media-gated
            // and flow-gated. C49 promoted it to loupe level (`loupeRefusalBanner`). Do not re-add a
            // second copy on this overlay.

            // X32 — on-photo Undo chrome removed. Undo lives on floating-toolbar L1 only; it calls
            // `session.undoEdit` directly and this view adopts the result via `resyncFromSession`.
            // Brush-size slider stays above.
        }
        // C49 — no `value: session.lastError` here on purpose: the refusal banner LEFT this overlay
        // for loupe level and carries its own `.animation(.easeOut(duration: 0.2), value:
        // session.lastError)`. While the banner lived here this list omitted `lastError` entirely,
        // which is why it POPPED in and out with no fade at all.
        .animation(.easeOut(duration: 0.2), value: session.removeMode)
        .animation(.easeOut(duration: 0.2), value: pendingRemoval)
        .animation(.easeOut(duration: 0.2), value: session.removalFlow.isRemoving)
        .animation(.easeOut(duration: 0.2), value: session.removalRejectionNotice)
    }

    /// The recognised person's name under the pending removal, or nil (a stranger, an undetected trace, or
    /// nothing pending). Names the arm-confirm cue ("Tap again to remove Alex") — build 1568 F3's NAMED confirm,
    /// preserved through the arm-confirm ring (X54) that REPLACED the centre-screen modal card.
    private var removalTargetName: String? {
        switch pendingRemoval {
        case .face(let id):
            return editFaces.first(where: { $0.id == id }).flatMap { face -> String? in
                let n = face.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return (!face.isHidden && face.isMatch && !n.isEmpty) ? n : nil
            }
        case .trace, nil:
            return nil
        }
    }

    /// The removal ARM-CONFIRM tile (X54) — a `PillTool` action fed to the SHARED `ActionTile` ring, the SAME
    /// two-tap arm→confirm affordance the tool-card Develop / Shred actions use. It REPLACES the modal confirm
    /// card: no centre-screen dialog, just tap-to-arm then tap-to-remove. `activate` is empty on purpose — the
    /// host (`handleRemovalTileTap`) runs `confirmRemoval()` on the gate's FIRE transition, so the tile is a pure
    /// renderer. The count-free confirm cue carries the named copy ("Tap again to remove Alex").
    private var removalActionTile: PillTool {
        PillTool(id: "loupe.removePerson",
                 glyph: "person.slash.fill",
                 label: "Remove",
                 kind: .action,
                 requiresConfirm: true,
                 isEnabled: { true },
                 confirmCuePrefix: RemovalConfirmCopy.armedCue(personName: removalTargetName),
                 activate: {})
    }

    /// Resolve a finished removal brush (person-removal v2, spec section 4.2 / build 1568 F3). A detected face
    /// (recognised OR stranger) becomes a `.face` pending removal — recognised people get a NAMED confirm, not a
    /// hard refuse; an undetected person becomes a `.trace` pending removal. Either way the ARM-CONFIRM RING
    /// (X54) appears. An empty / no-op brush is cleared. Entanglement still refuses at erase time.
    private func resolveRemovalBrush(_ brush: PersonBrushMask) {
        // Stills only (founder decision 2026-07-26) — the brush surface is not mounted on a Live Photo or a
        // video at all, so this is defence in depth on the stroke seam. See `StillOnlyEditAvailability`.
        guard removalAvailable else { return }
        session.removalRejectionNotice = nil
        session.dismissNotice()
        let candidates = session.removalCandidates(from: editFaces)
        switch RemovalBrushResolver.resolve(brush: brush, candidates: candidates, imageSize: displayedImageSize) {
        case .targetFace(let id):
            removalHintDismissed = true
            pendingRemoval = .face(id)
            // C19/C45 — TELL THE SESSION, so the SHARED toolbar hosts the confirm instead of this view drawing
            // its own ring on the glass. `previewRemoveBrushStroke` is what makes the pill vend its Apply-brush
            // tile; it is the same call the strip already makes, which is why the strip was already correct.
            session.previewRemoveBrushStroke(brush)
            session.setLoupeRemovalPending(true, targetName: removalTargetName(for: id))
        case .traceRegion:
            removalHintDismissed = true
            pendingRemoval = .trace(brush)
            session.previewRemoveBrushStroke(brush)
            // A trace has no detected face, so no name — the cue falls back to its unnamed wording.
            session.setLoupeRemovalPending(true, targetName: nil)
        case .empty:
            // A stroke that painted nothing (a stray tap while armed): clear it and re-show the gentle nudge
            // rather than a silent nothing (item 3 — no silent no-op).
            removalBrush = PersonBrushMask()
            removalHintDismissed = false
            session.discardPendingRemoveBrush()
            session.setLoupeRemovalPending(false, targetName: nil)
        }
    }

    /// X54 teardown + C19/C45 publication, in one place. Whenever the pending removal clears — confirm, cancel,
    /// tool off, brush disarm, or a page change — tear down the armed state and its countdown so no orphaned
    /// timer can fire against a stale target, AND retract what the toolbar was told, so it cannot keep offering
    /// Apply brush for a target this view has already forgotten.
    private func handlePendingRemovalChange(_ pending: PendingRemoval?) {
        guard pending == nil else { return }
        disarmRemoval()
        if session.loupeRemovalPending {
            session.discardPendingRemoveBrush()
            session.setLoupeRemovalPending(false, targetName: nil)
        }
    }

    /// The shared toolbar's confirming tap, relayed through the session. See the `.onChange` note in `body`.
    private func handleRemovalConfirmToken(_ token: UUID?) {
        guard token != nil, pendingRemoval != nil else { return }
        confirmRemoval()
    }

    /// The recognised person's name for a resolved face target, or nil for a stranger. Mirrors the strip's
    /// `stripRemovalTargetName` exactly — same predicate, so the two surfaces cannot name the same person
    /// differently.
    private func removalTargetName(for id: UUID) -> String? {
        editFaces.first(where: { $0.id == id }).flatMap { face -> String? in
            let n = face.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return (!face.isHidden && face.isMatch && !n.isEmpty) ? n : nil
        }
    }

    /// Cancel a pending removal (spec c) — drop the confirm and clear the brush so the surface is live again.
    private func cancelRemoval() {
        disarmRemoval()
        pendingRemoval = nil
        removalBrush = PersonBrushMask()
        session.removalRejectionNotice = nil
        // Keep the toolbar in step — a cancelled removal must un-vend the Apply-brush tile, not leave a live
        // confirm pointing at a target this view has already dropped.
        session.discardPendingRemoveBrush()
        session.setLoupeRemovalPending(false, targetName: nil)
    }

    // MARK: X54 — the removal ARM-CONFIRM ring handlers (the SHARED ActionGate/ActionTile two-tap gate)

    /// A tap on the removal arm-confirm tile. Routes through the SAME pure `ActionGate` the pill uses: the first
    /// tap ARMS (starts the countdown ring), a second tap within the window FIRES `confirmRemoval()`. The tile is
    /// always enabled while pending (a resolved target is, by definition, actionable).
    private func handleRemovalTileTap() {
        switch ActionGate.tap(isArmed: removalArmed, isEnabled: true) {
        case .ignore:
            return
        case .arm:
            armRemoval()
        case .fire:
            disarmRemoval()
            Haptics.shutter()
            confirmRemoval()
        }
    }

    /// ARM the removal tile: light haptic, race the ring over the ~3s window, auto-DISARM at the end (it NEVER
    /// removes on its own — only the confirm tap does). Reduce-motion pins the ring FULL (static). Mirrors
    /// `FloatingToolPill.armID`; the host owns the timer BY DESIGN so `ActionGate` stays a pure, testable law.
    private func armRemoval() {
        disarmRemoval()
        removalArmed = true
        Haptics.tap()
        if reduceMotion {
            removalArmProgress = 1
            removalArmTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(ActionGate.armWindowSeconds))
                guard !Task.isCancelled else { return }
                disarmRemoval()
            }
            return
        }
        removalArmProgress = 0
        removalArmTask = Task { @MainActor in
            let steps = 60
            let total = ActionGate.armWindowSeconds
            let stepNanos = UInt64(total / Double(steps) * 1_000_000_000)
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: stepNanos)
                if Task.isCancelled { return }
                withAnimation(.linear(duration: total / Double(steps))) {
                    removalArmProgress = CGFloat(i) / CGFloat(steps)
                }
            }
            if !Task.isCancelled { disarmRemoval() }
        }
    }

    /// Tear down the armed state + its countdown (confirm / cancel / window elapsed / re-arm / pending-cleared).
    private func disarmRemoval() {
        removalArmTask?.cancel()
        removalArmTask = nil
        removalArmed = false
        removalArmProgress = 0
    }

    #if DEBUG || MYCLICK_DEVELOPER
    /// BUG A diagnostic — logs, on the render pass, that the SELECTED manual mask's handle row is actually being
    /// built (the `if !decryptFailed, sel.source == .manual` gate passed) and WHERE it landed. If the device log
    /// shows a `select`/`place` outcome but NO matching `handles-render` line, the render gate is the culprit; if
    /// it DOES log but the row is off-screen, its rect tells us. A transparent background probe, DEBUG-only.
    @ViewBuilder
    private func handlesRenderProbe(sel: ReviewFace, rect: CGRect) -> some View {
        Color.clear.onAppear {
            LoupeTapDiag.log("handles-render id=\(LoupeTapDiag.id(sel.id)) rect=\(LoupeTapDiag.r(rect)) zoom=\(LoupeTapDiag.f(zoom)) showMarkers=\(session.showMarkers)")
        }
    }
    #endif

    /// The detected face the "Who is this?" menu is open over (AH21), and the name it is CURRENTLY identified as
    /// (a recognised match), or nil if it isn't identified yet. Drives the menu's "(identified)" mark + message,
    /// and — since A64 — the blur toggle's WORDING.
    ///
    /// IT READS THE LIVE SOURCES BEFORE THE WORKING COPY, and that ordering is the fix for a stale label. A
    /// clip's reveal is a SESSION edit: `showAnywayTrack` rewrites `frames[i].faces` and re-renders. `editFaces`
    /// is seeded ONCE in `seed()` and only re-seeds on a page or an undo pop — `.onChange(of: frameRenderRevision)`
    /// reloads the movie surfaces but deliberately does not touch it. So within one loupe session: reveal a
    /// person, tap the same face again, and a label read off `editFaces` still said "Show them in this clip"
    /// about someone already showing.
    ///
    /// The order is live -> drawn -> working (G1/A96 — `LoupeFaceMenuTarget` records why). The session's own
    /// `frame.faces` first: the poster entry is the whole-person answer the STRIP words this same menu from,
    /// restated by `refreshedPosterFaces` on every reveal, so the two surfaces read one answer. The DRAWN track
    /// boxes next — only while a render movie is actually driving the picture (`displayFaces` falls back to
    /// `editFaces` on its own, so consulting it blind would hand the working copy in on the wrong rung) — and
    /// that rung delegates a no-poster track (a mid-clip arrival) to the shared seam's whole-track mint rather
    /// than answering from the per-frame box. Then the working copy, which is the right answer for a still
    /// (where nothing edits behind the loupe's back, and where drawn and live are both nil).
    private var whoIsThisFace: ReviewFace? {
        LoupeFaceMenuTarget.resolve(
            id: whoIsThisFaceId,
            // Only while a render movie genuinely drives the picture: `displayFaces` falls back to `editFaces`
            // on its own, so passing it unconditionally would hand back the stale copy on this rung. The G1
            // park is what keeps this non-nil under the open menu on a Live Photo — see `liveScrubParked`.
            drawn: trackingSurface != nil ? displayFaces : nil,
            // A clip's faces are rewritten by the SESSION (`showAnywayTrack`); a still's are not.
            live: frame.isVideo ? frame.faces.map(FaceBridge.face) : nil,
            working: editFaces,
            // For the no-poster whole-track mint; nil on a still and on a legacy clip alike.
            timeline: frame.videoTracks)
    }
    private var whoIsThisCurrentName: String? {
        guard let f = whoIsThisFace, f.isMatch, !f.name.isEmpty else { return nil }
        return f.name
    }

    /// Project an image-pixel rect to the photo's DISPLAY space (inside the fit rect). The marker layer is
    /// already offset to the fit origin, so this returns fit-local coordinates.
    private func displayRect(_ imageRect: CGRect, imageSize: CGSize, fit: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let sx = fit.width / imageSize.width
        let sy = fit.height / imageSize.height
        return CGRect(x: imageRect.minX * sx, y: imageRect.minY * sy,
                      width: imageRect.width * sx, height: imageRect.height * sy)
    }

    /// The caption for a recognised person (a kept, detected, matched face) — the only faces captioned,
    /// mirroring the review screen. Strangers / obscured / manual blurs get none.
    private func caption(for face: ReviewFace) -> String {
        // AH21 — the recognised person's name sits under the marker like the viewfinder does, whether the face is
        // revealed OR still blurred (a SwiftUI overlay only — never written into the saved photo), so you can see
        // who a blurred recognised face is and tap to manage them.
        let base = (face.source == .detected && face.isMatch && !face.name.isEmpty) ? face.name : ""
        // AI4 dev diagnostic: in a developer build the caption also carries the cosine match score after the name
        // (e.g. "mary anne (0.46)") via the shared composer; release builds return the name alone.
        // G12: a backfilled video frame carries no score, and the developer caption reads `bf` there.
        return RecognitionMarkerCaption.compose(name: base, score: face.similarity,
                                                backfilled: face.backfilled)
    }

    #if DEBUG
    /// A-B rig: the CLEAN recognised-subject label for a face's a11y element — the person name for a
    /// kept, detected, matched face (the same predicate `caption(for:)` uses for its base name), or
    /// "stranger" for everything else (obscured / manual / head fallback). No dev score suffix.
    private func markerSubjectLabel(for face: ReviewFace) -> String {
        (face.source == .detected && face.isMatch && !face.name.isEmpty) ? face.name : "stranger"
    }
    #endif

    // MARK: chrome

    /// THE LOUPE CHROME IS NOW EMPTY (this wave, part 3). The in-loupe controls — the top-right persistent xmark
    /// EXIT and the top-left zoom-out RESET-to-fit button — are GONE: both moved onto the floating tool bar's
    /// single drill-OUT handle (single-press = loupe-to-strip at fit / zoom-to-fit when zoomed; long-press = the
    /// camera). The bar is the consistent, always-present back control across every depth, so the loupe no longer
    /// carries its own. The GESTURE paths are untouched (double-tap fit<->zoom + exit-at-fit, pinch-to-zoom, the
    /// horizontal loupe-slide) — they remain the fast path alongside the bar's button. The vertical decision
    /// swipe that used to sit alongside them is gone (C7). `chrome` is kept as an empty view so the body's
    /// composition is unchanged; if a future loupe-local affordance is needed it slots here.
    @ViewBuilder
    private var chrome: some View {
        EmptyView()
    }

    // MARK: gestures

    /// The loupe's primary touch surface: ONE drag branched on zoom, combined SIMULTANEOUSLY with the
    /// continuous pinch, so a one-finger drag and a two-finger pinch are both live without two competing
    /// drag recognisers starving each other.
    ///
    ///   - PINCH (magnify): ONE CONTINUOUS AXIS. Above fit it zooms the PHOTO inside the static aperture
    ///     (anchored at the pinch point); the FRAME stays put. Pinching IN below fit drives the FRAME
    ///     dismiss instead — the whole frame shrinks toward its in-strip size; release decides exit vs
    ///     spring-back. So one pinch axis spans: frame-dismiss (below fit) <-> photo-zoom (above fit).
    ///   - DRAG (one finger), branched on the live PHOTO zoom:
    ///       * AT FIT -> the LOUPE-SLIDE: 1:1 horizontal travel to the prev/next negative, the neighbouring
    ///         FULL-SCREEN frame dragging in alongside; release past the threshold commits the page (and
    ///         updates `session.currentIndex` so the strip underneath stays synced), else snaps back;
    ///         rubber-bands at the ends. A clearly-VERTICAL drag at fit does NOTHING (C7) — it neither
    ///         decides nor dismisses; it just parks the slide at 0 and lets go. See `LoupeFitDragPolicy`.
    ///       * ZOOMED -> a PAN of the photo, clamped to content so it can't be dragged off its own edges.
    /// Two-finger pinch — always mounted (build 1568 F6 keeps it alive while the brush owns one-finger drag).
    private func loupeMagnifyGesture(screen: CGSize, region: CGRect) -> some Gesture {
        let aperture = apertureSize(in: region.size)
        return MagnifyGesture()
            .onChanged { value in
                if reduceMotion { return }   // RM: zoom is a discrete double-tap action, not a live pinch
                let raw = committedZoom * value.magnification
                // K32 — PINCH ZOOM WITH A FLOOR AT FIT/100%. Pinch IN zooms the PHOTO past 100% (anchored at the
                // pinch point); pinch OUT eases back toward 100% and BOTTOMS OUT there — it never goes below fit
                // and never drives a frame-dismiss (the earlier pinch-below-fit "shrink the whole frame to exit"
                // is retired: the way back to the strip is DOUBLE-TAP at fit, K32). `clampedZoom` already floors
                // at `fitZoom`, so a hard pinch-out simply rests at 100%. The FRAME stays full-screen throughout.
                frameScale = frameFitScale
                pinchAnchor = apertureAnchor(fromScreen: value.startAnchor, screen: screen, region: region, aperture: aperture)
                zoom = InspectClamp.clampedZoom(raw, fitZoom: fitZoom, maxZoom: maxPhotoZoom)
                clampPan(aperture: aperture)
            }
            .onEnded { value in
                if reduceMotion { return }
                let raw = committedZoom * value.magnification
                // Settle onto the nearest discrete rung (fit · medium · max) for feel, anchored on the live pinch
                // centroid. `nearest` clamps to fit at the low end, so a pinch-out settles at 100% — the floor.
                let level = LoupeZoomLevel.nearest(to: raw, fitZoom: fitZoom, maxZoom: maxPhotoZoom)
                frameScale = frameFitScale
                snapToLevel(level, anchor: pinchAnchor, aperture: aperture)
            }
    }

    /// One-finger drag: at fit = loupe-slide (a vertical drag is inert since C7); zoomed = pan. Masked to `.subviews` while `brushArmed`
    /// so the brush overlay owns the drag (build 1568 F6).
    private func loupeDragGesture(screen: CGSize, region: CGRect) -> some Gesture {
        let aperture = apertureSize(in: region.size)
        // AH28's zero-distance TOUCH-DOWN GRAB was REMOVED (it caused a critical regression). As a
        // `minimumDistance: 0` member of this HIGH-PRIORITY gesture set on the full-screen container, it claimed
        // every touch-down the instant a finger landed and STARVED all descendant taps — face-marker menus, the
        // close / reset chrome buttons, and manual-mask place/select all went dead. The grab buzz fires from the
        // 6pt `drag` below instead (its `onChanged` calls `beginHandleDrag` on the first tick that lands on a
        // handle), which is the prior behaviour; re-doing the earlier buzz WITHOUT eating taps is a separate change.
        return DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.loupeSpace))
            .onChanged { value in
                // ITEM 14 — A DRAG THAT STARTS ON A HANDLE OWNS IT. On the first tick we decide once whether
                // the drag began inside the selected face's MOVE or RESIZE handle; if so EVERY tick routes the
                // live, continuous delta to move/resize (through the zoom into image space) instead of pan/slide.
                // The container drag winning here is exactly what un-starves the handles — a descendant drag on
                // the small glyph could never beat this high-priority container drag, so the container does the
                // job. Pinch/pan/slide/double-tap are untouched: a drag that starts anywhere else falls straight
                // through to the existing branches below. The grab itself (tap + buzz) has usually ALREADY fired
                // from `touchDownGrab` on touch-down; this is the fallback path if it hadn't.
                if activeHandle == nil, let grabbed = handleHit(at: value.startLocation) {
                    beginHandleDrag(grabbed)
                }
                if let handle = activeHandle, let fit = handleFit(in: region) {
                    // LANE A (issue #153 item 14 — the Jetsam fix). A LIVE tick moves ONLY the geometry: the
                    // dashed ellipse, the marker layer, and the handle row are pure view transforms over
                    // `editFaces[i].rect`, so they track the finger with zero full-res image work. The expensive
                    // re-obscure is DEFERRED to `.end` (see `applyHandleDrag` / `MarkerDrag.shouldReObscure`).
                    applyHandleDrag(handle, translation: value.translation, fit: fit, phase: .changed)
                    return
                }
                // Build 1572 D4z: while a brush is armed, do NOT pan/page — F6's `.subviews` mask still lets
                // touches on the photo (a subview of trueGlass) claim this high-priority drag. The brush
                // overlay owns one-finger drags; pinch stays on the separate magnify gesture.
                if brushArmed {
                    BrushGestureDiag.log("zoom-drag.pan suppressed brushArmed=true zoom=\(String(format: "%.2f", zoom))")
                    return
                }
                if zoom > fitZoom + 0.001 {
                    // ZOOMED -> pan the photo (clamped).
                    pan = CGSize(width: committedPan.width + value.translation.width,
                                 height: committedPan.height + value.translation.height)
                    clampPan(aperture: aperture)
                } else if !dismissing {
                    // AT FIT -> HORIZONTAL is the loupe-slide. VERTICAL is INERT (C7): the loupe owns the PHOTO,
                    // the filmstrip owns the SET, so there is no north shred and no south advance any more.
                    // Build 1568 F6 diag: this path only runs when the drag mask is `.all` (brush disarmed).
                    BrushGestureDiag.log("fit-drag.paging brushArmed=false dx=\(Int(value.translation.width)) dy=\(Int(value.translation.height))")
                    // One axis at a time, decided by the SAME pure policy the release reads: whichever axis
                    // dominates this tick owns the gesture. A vertical-dominant tick parks the slide at 0 so a
                    // drag that starts sideways and turns north can never leave a half-slid frame behind.
                    switch LoupeFitDragPolicy.outcome(translation: value.translation) {
                    case .inert:
                        slide = 0
                    case .page:
                        slide = rubberBanded(value.translation.width)
                    }
                }
            }
            .onEnded { value in
                // A handle drag ends by persisting nothing extra (the live edit already wrote `editFaces`);
                // just clear the in-flight handle so the next drag is free to pan/slide again.
                if activeHandle != nil {
                    if let handle = activeHandle, let fit = handleFit(in: region) {
                        // LAND ON THE FINAL DELTA and re-obscure ONCE (the `.end` phase): the only tick of the
                        // whole drag that runs the heavy full-res pipeline, against the rect the finger released on.
                        applyHandleDrag(handle, translation: value.translation, fit: fit, phase: .end)
                    }
                    endHandleDrag()
                    return
                }
                // Build 1572 D4z: brush owns the drag — do not commit pan/slide from this gesture.
                if brushArmed { return }
                if zoom > fitZoom + 0.001 {
                    committedPan = pan
                } else if !dismissing {
                    // C7 — A VERTICAL RELEASE AT FIT DECIDES NOTHING. No shred, no publish, no advance, no
                    // dismiss: the loupe owns the photo, not the set. The dominance test is kept (and is now the
                    // load-bearing guard) so a near-vertical flick can never fall through into the horizontal
                    // page commit below; it settles any residual slide and lets go.
                    if LoupeFitDragPolicy.outcome(translation: value.translation) == .inert {
                        snapSlideBack()
                        return
                    }
                    let commit = region.size.width * slideCommitFraction
                    // A48 — THE LOUPE NOW LANDS ON A RENDERING CLIP. It used to peek one and refuse to commit,
                    // on the grounds that there was no reviewable render to edit. That was true when the tile
                    // was a grey placeholder; since A50 it carries the live rendered frame, so there is a moving
                    // picture to look at. Refusing also made a rendering clip a WALL in the loupe — Carl:
                    // "I can't swipe onto them... I have to go back to the film strip, and that does not make
                    // any sense." Landing on one is safe because paging is not editing: every per-photo tool
                    // resolves through `StillOnlyEditAvailability`, which answers `.rendering` and refuses.
                    if value.translation.width <= -commit, neighbour(at: session.currentIndex + 1) != nil {
                        commitSlide(direction: 1, in: region.size)
                    } else if value.translation.width >= commit, neighbour(at: session.currentIndex - 1) != nil {
                        commitSlide(direction: -1, in: region.size)
                    } else {
                        snapSlideBack()
                    }
                }
            }
    }

    /// AH28 — THE TOUCH-DOWN GRAB BUZZ, scoped by hit-test, attached as a SIMULTANEOUS gesture so it never eats a
    /// tap. A `minimumDistance: 0` drag fires `onChanged` the instant a finger lands; as a simultaneous (not
    /// high-priority) gesture it observes that touch-down WITHOUT claiming it, so the loupe's descendant taps —
    /// face-marker menus, the close/reset chrome, manual-mask place/select, the delete handle — all still resolve
    /// (the exact regression the reverted high-priority version caused). The grab haptic fires exactly once per
    /// finger-down, and ONLY when the touch landed on the SELECTED manual mask's move/resize handle (`handleHit`);
    /// everywhere else this is inert. The continuous buzz starts here (the warm player ramps from the grab), so the
    /// move/resize feels alive from touch-DOWN instead of from the 6pt drag threshold; `beginHandleDrag` then sees
    /// the haptic already delivered and skips its duplicate. On lift with no drag (a bare tap on a handle, which
    /// does nothing), the buzz is silenced here so it can never hang on.
    private func handleGrabBuzzGesture() -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.loupeSpace))
            .onChanged { value in
                // AH28 — the touch-DOWN grab buzz: once per finger-down, only when the touch landed on the
                // selected manual mask's move/resize handle; inert everywhere else. This channel needs ONLY the
                // touch-DOWN (`onChanged`), which the device diag confirms is reliably delivered even when the
                // high-priority drag/magnify later claims the sequence — the unreliable part was the `.onEnded`
                // tap routing, which the UIKit `LoupeTapCatcher` now owns. The warm player (AH22) means `start`
                // ramps with no spin-up.
                guard !handleGrabBuzzed else { return }
                handleGrabBuzzed = true
                if editable, let sel = selectedFace, sel.source == .manual,
                   handleHit(at: value.startLocation) != nil {
                    Haptics.tap()
                    handleHaptics.start(intensity: 0.85, sharpness: 0.5)
                    handleGrabHapticFired = true
                }
            }
            .onEnded { _ in
                // Buzz cleanup: if the 6pt container drag took over (a real move/resize), its `endHandleDrag`
                // silences the buzz; a lift with NO drag silences it here. If SwiftUI drops THIS `onEnded` under
                // arbitration (the failure mode we escaped for tap routing), the buzz is still silenced by the
                // selection-change teardown (`refreshHandleHapticWarmth`) or the next touch-down's re-arm, so a
                // dropped end never leaves the buzz hanging.
                handleGrabBuzzed = false
                if activeHandle == nil {
                    handleHaptics.update(intensity: 0, sharpness: 0)
                    handleGrabHapticFired = false
                }
            }
    }

    // MARK: K16 — the UIKit tap-catcher handlers (deterministic single/double tap)

    /// K16 FOURTH FIX — a UIKit `UITapGestureRecognizer` recognised a SINGLE tap (the double already failed).
    /// `local` is in the catcher overlay's own space, which fills the true-glass container, so it is loupe-space
    /// points — exactly what the SwiftUI side used. Handle K31 CONTROL taps first (delete / move-resize handles),
    /// then route the tap through `handlePhotoTap` (place / select / identity). Fully logged.
    ///
    /// C24 — WHAT NO LONGER REACHES HERE. Every DRAWN chrome surface that plants a `ChromeTouchClaim` (the whole
    /// floating toolbar and its cascade / card / scrim / hints, and the loupe's own play-scrub transport rows,
    /// removal chrome and key-photo prompt) is refused at `LoupeTapCatcher`'s admission gate, so this function is
    /// never called for those taps at all. The bespoke swallow branches below are the surfaces that predate the
    /// claim and keep their own rects for a stated reason (the key-photo prompt needs an OUTSIDE-tap verdict the
    /// claim cannot express; the control band is drawn twice at once — see `LightTableBandHitGate`).
    private func handleCatcherTap(_ local: CGPoint, screen: CGSize, region: CGRect) {
        LoupeTapDiag.log("single-tap loc=\(LoupeTapDiag.p(local)) zoom=\(LoupeTapDiag.f(zoom)) level=\(String(describing: zoomLevel))")
        // THE LIVE KEY-PHOTO PROMPT'S OUTSIDE-TAP DISMISSAL, decided FIRST and by the same authority every other
        // loupe tap goes through.
        //
        // WHY HERE AND NOT A DISMISSAL LAYER. The obvious shape — a full-glass `Color.clear` behind the prompt
        // with an `.onTapGesture` — is the exact thing `LightTableOverlayHitGate` exists because of ("SwiftUI
        // `Color.clear` + `contentShape` is flaky as a hit target under simultaneous gesture graphs"), and a real
        // hit-testable layer would swallow the loupe's pinch/pan the way `LoupeTapCatcher`'s retired fourth fix
        // did (K32: pinch went dead). The catcher is already a pure WINDOW-LEVEL OBSERVER that intercepts
        // nothing, and `handleCatcherTap` is already the loupe's sole tap authority with a swallow-first
        // convention (video play/pause, then the marker controls). The prompt joins that convention: no new
        // layer, no new recogniser, nothing added to the gesture graph.
        //
        // `.passThrough` — the no-prompt case — falls straight into the existing routing untouched, so with no
        // prompt up NOTHING about loupe tap handling changes. Face markers keep working exactly as before.
        switch LoupeKeyPhotoPrompt.route(tapAt: local,
                                         offer: keyPhotoOffer,
                                         promptRect: keyPhotoPromptRect(screen: screen, region: region)) {
        case .insidePrompt:
            // The prompt's own SwiftUI buttons own this touch. Returning WITHOUT dismissing is load-bearing: the
            // window recogniser and the button both see the same tap, so tearing the prompt down here could
            // remove the button before its action ran and eat the commit silently.
            LoupeTapDiag.log("key-photo prompt swallow single-tap loc=\(LoupeTapDiag.p(local))")
            return
        case .dismiss:
            // Outside the prompt: dismiss and SWALLOW, so this tap does not also place a mask / open an identity
            // menu / deselect underneath. The picture STAYS on the scrubbed frame (`liveScrubParked` survives).
            LoupeTapDiag.log("key-photo prompt outside-tap dismiss loc=\(LoupeTapDiag.p(local))")
            dismissKeyPhotoPrompt()
            return
        case .passThrough:
            break
        }
        // X8 — play/pause is a sibling UIButton above trueGlass; the window catcher still observes the same
        // touch. Swallow here so play does not also place a mask / open identity / deselect.
        if isEmbeddedVideo, videoSurface.isReady,
           EmbeddedVideoPlayPauseChrome.shouldSwallowTap(
               local,
               controlCenter: EmbeddedVideoPlayPauseChrome.loupeControlCenter(screen: screen)) {
            LoupeTapDiag.log("video-play-pause swallow single-tap loc=\(LoupeTapDiag.p(local))")
            return
        }
        // THE LENS / PROVENANCE BAND, same convention. Its labels sit ON the photo since C3, so a tap that opens
        // the Lens popover must not ALSO place a manual mask under it — which is exactly what happened on device
        // once the labels got real targets, because this recogniser is a window-level observer that no SwiftUI
        // shape can outrank. ONLY the three drawn elements' reported rects swallow; the band's empty middle is
        // not in `bandTapTargets`, so a face in the bottom 34pt of the picture is still tappable through it.
        if LightTableBandHitGate.swallowsTap(local, targets: bandTapTargets, bandVisible: showsBottomBand) {
            LoupeTapDiag.log("control-band swallow single-tap loc=\(LoupeTapDiag.p(local))")
            return
        }
        // BUG B (K16 unification) — CONTROL TAPS FIRST, and they NEVER fall through to place/select. The catcher
        // is the SOLE tap authority: a tap on the DELETE button (reported rect grown to a >=44pt target plus the
        // handle slop) deletes; a tap on the move/resize handles is a deliberate no-op (they are drag
        // affordances). The SwiftUI delete `.onTapGesture` was REMOVED (handles are `.allowsHitTesting(false)`),
        // so this is the ONLY delete path — no more "delete + a stray new mask" double-fire.
        if !decryptFailed, selectedFace?.source == .manual {
            if controlHit(local, in: deleteHandleRect) {
                LoupeTapDiag.log("delete-button tap loc=\(LoupeTapDiag.p(local)) rect=\(LoupeTapDiag.r(deleteHandleRect))")
                deleteSelected()
                return
            }
            if let kind = handleHit(at: local) {
                LoupeTapDiag.log("handle tap (no-op) kind=\(String(describing: kind)) loc=\(LoupeTapDiag.p(local))")
                return
            }
        }
        routeSingleTap(at: local, region: region)
    }

    /// K16/K32 FOURTH FIX — a UIKit `UITapGestureRecognizer` recognised a DOUBLE tap. Runs the K32 strip<->100%
    /// toggle: zoomed past fit (via pinch) => back to FIT/100%; at fit/100% => DISMISS to the film strip (the same
    /// exit the bar out-handle does). `local` is loupe-space; anchor the zoom-in-to-fit-from-zoom on it.
    private func handleCatcherDoubleTap(_ local: CGPoint, screen: CGSize, region: CGRect) {
        // X8 — do not dismiss / snap-to-fit when the double-tap lands on play/pause.
        if isEmbeddedVideo, videoSurface.isReady,
           EmbeddedVideoPlayPauseChrome.shouldSwallowTap(
               local,
               controlCenter: EmbeddedVideoPlayPauseChrome.loupeControlCenter(screen: screen)) {
            LoupeTapDiag.log("video-play-pause swallow double-tap loc=\(LoupeTapDiag.p(local))")
            return
        }
        // And the band swallows the DOUBLE tap too: at fit a double-tap DISMISSES the loupe, so two quick taps
        // on the Lens label would otherwise open the popover and walk out from under it.
        if LightTableBandHitGate.swallowsTap(local, targets: bandTapTargets, bandVisible: showsBottomBand) {
            LoupeTapDiag.log("control-band swallow double-tap loc=\(LoupeTapDiag.p(local))")
            return
        }
        let aperture = apertureSize(in: region.size)
        if zoom > fitZoom + 0.001 {
            // Zoomed beyond 100% (via pinch): a double-tap returns to fit/100% first (stay in the loupe).
            LoupeTapDiag.log("double-tap loc=\(LoupeTapDiag.p(local)) zoom=\(LoupeTapDiag.f(zoom)) -> fit")
            let anchor = apertureAnchor(fromScreen: unitPoint(of: local, in: screen),
                                        screen: screen, region: region, aperture: aperture)
            snapToLevel(.fit, anchor: anchor, aperture: aperture)
        } else {
            // At fit/100%: the double-tap DISMISSES back to the film strip — strip<->100% is the double-tap axis.
            LoupeTapDiag.log("double-tap loc=\(LoupeTapDiag.p(local)) zoom=\(LoupeTapDiag.f(zoom)) -> strip (dismiss)")
            close()
        }
    }

    /// K31 — does a tap land on a marker CONTROL? The control's reported rect is grown to at least a 44pt
    /// square (Apple's minimum comfortable target — the glyphs render at ~32pt) and then cushioned by the same
    /// `handleHitSlop` the drag routing uses. A `.null`/unrendered rect never matches.
    private func controlHit(_ point: CGPoint, in rect: CGRect) -> Bool {
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return false }
        let growW = max(0, (44 - rect.width) / 2)
        let growH = max(0, (44 - rect.height) / 2)
        return rect.insetBy(dx: -(growW + handleHitSlop), dy: -(growH + handleHitSlop)).contains(point)
    }

    // MARK: the vertical drag at fit — DELIBERATELY INERT (C7)
    //
    // THE WHOLE cut/keep DECISION MACHINERY IS GONE. It was: a 22% commit threshold, a `Decision` enum, a
    // cross-dissolve to `decisionSuccessor()`, `commitDecision` / `finishDecision` / `snapDecisionBack`, and
    // AH26/#277's sustained north feed-buzz (`driveFeedBuzz` / `stopFeedBuzz` over a dedicated
    // `CutHapticsEngine`). Under the founder's standing rule (2026-07-26) the FILMSTRIP owns the SET of photos
    // and the LOUPE owns the PHOTO, so neither swipe survives:
    //   - NORTH really did shred (`LightTableView.cutCurrentFromLoupe`, 4s undo window) — a set-level action.
    //   - SOUTH was never a publish. It only did `session.currentIndex += 1` (or closed on the last photo), and
    //     the horizontal loupe-slide already pages better than it did.
    // Nothing replaced them: a vertical drag at fit performs NO action at all. Pull-down-to-dismiss was
    // considered and rejected — it would be a fourth way out of the loupe alongside the double-tap at fit, the
    // floating bar's drill-out handle, and the host's own close.
    //
    // The strip's cut/keep is untouched — it has its own threshold, its own `LaserCurtainCut` animation, and
    // its own sustained feed buzz (`LightTableView.updateCutBuzz` over `cutHaptics`, driven by the pure
    // `CutHaptics.action` policy). None of that was shared with this file, so nothing here was load-bearing
    // for the strip.

    // MARK: marker-drag routing (item 14 — the container drag drives the handles continuously)

    /// The loupe container's coordinate-space name. The handle frames report into it and the container drag
    /// reads its `startLocation` in it, so both sides speak the same coordinates regardless of the zoom/pan
    /// transforms layered between the container and the handle glyphs.
    private static let loupeSpace = "loupeContainer"
    /// A near-miss cushion around a handle's reported frame, so a drag that lands just outside the small glyph
    /// still grabs it (the handles are only ~32pt on screen).
    private let handleHitSlop: CGFloat = 14

    /// Which selected handle (if any) a drag-start point grabs — RESIZE is checked first because the two handle
    /// rects can overlap under the slop cushion and resize is the more specific intent. nil falls through to the
    /// pan/slide branches. Only meaningful while a manual face is selected and editable (no handles render
    /// otherwise, so both rects are `.null` and never match). One-line forward to the pure `MarkerDrag.routedHandle`
    /// so the single-owner routing DECISION (resize-first, then move, else fall-through) is the regression-checked
    /// seam, not a view-body detail — and the pure result maps back to the view's `MarkerHandleKind`.
    private func handleHit(at point: CGPoint) -> MarkerHandleKind? {
        switch MarkerDrag.routedHandle(start: point, moveRect: moveHandleRect,
                                       resizeRect: resizeHandleRect, slop: handleHitSlop) {
        case .resize: return .resize
        case .move:   return .move
        case .none:   return nil
        }
    }

    /// Commit the selected face's CURRENT rect as the drag anchor — the cumulative translation applies to THIS
    /// every tick (continuous, no compounding). A guard against a stale selection: only arm if a manual face is
    /// actually selected.
    ///
    /// THE `sel.source == .manual` GUARD IS LOAD-BEARING — do not drop it. The handle rects (`moveHandleRect` /
    /// `resizeHandleRect`) are reset to `.null` by `onPreferenceChange` when the selection clears and the handle
    /// GeometryReaders unmount, but that reset is not guaranteed within the SAME runloop as a deselect. In the
    /// brief window after a deselect a drag could still match a stale handle rect; this guard early-returns there
    /// (falling through to pan/slide), so no item-14 handle drag ever fires against a cleared selection.
    private func beginHandleDrag(_ kind: MarkerHandleKind) {
        guard let sel = selectedFace, sel.source == .manual else { return }
        activeHandle = kind
        handleDragAnchorRect = sel.rect
        // HANDLE HAPTICS (item 12). A crisp confirm tap the INSTANT you catch a handle — you can't SEE it under
        // your fingertip, so you FEEL the grab — then a gentle CONTINUOUS buzz that rides until you let go (the
        // same Core Haptics seam the shred feed uses), so a move/resize feels alive in the hand. Both no-op on a
        // device without haptics (the engine is fail-silent), so nothing has to special-case the simulator.
        //
        // AH28 — the touch-DOWN detector (`loupeTouchProbe`) usually delivers the grab haptic first, on the
        // finger-down, ahead of this 6pt drag. If it already fired, DON'T double up the tap/buzz here — only run
        // the drag mechanics above. This path still owns the grab haptic when the detector didn't fire it (e.g.
        // a drag that began off the handle and slid onto it).
        guard !handleGrabHapticFired else { return }
        Haptics.tap()
        // The player is already WARM (kept primed while this mask is selected — see `refreshHandleHapticWarmth`),
        // so this `start` routes through `update` and the buzz ramps up on the FIRST tick with no spin-up (AH22).
        // AH28 — a FELT level (~0.85), and because the warm player is now built at full BASE intensity the
        // dynamic control actually reaches it (1 × 0.85), instead of the old base-0 product that buzzed at zero.
        handleHaptics.start(intensity: 0.85, sharpness: 0.5)
        handleGrabHapticFired = true
    }

    /// End the in-flight handle grab: clear `activeHandle` and ramp the buzz to silence INSTANTLY. Called from
    /// BOTH release paths — the 6pt `drag`'s `onEnded` (after a move/resize) and the `touchDownGrab`'s `onEnded`
    /// (a tap-and-lift with no travel, which the 6pt drag never recognises). Idempotent: the first to fire clears
    /// `activeHandle` and the other no-ops (the caller guards on `activeHandle != nil`).
    ///
    /// AH22 — ramp to silence but keep the player WARM (the mask stays selected, so another drag likely follows):
    /// the buzz ends with no trailing AND the next grab fires with no spin-up. The player is torn down (`stop`)
    /// only when the selection clears (`refreshHandleHapticWarmth`). AH28 — over the full-base warm player this
    /// `update(0)` is TRUE silence (1 × 0 = 0), so the buzz genuinely stops even though the player keeps running.
    private func endHandleDrag() {
        activeHandle = nil
        handleHaptics.update(intensity: 0, sharpness: 0)
        handleGrabHapticFired = false   // AH28 — re-arm the grab haptic for the next touch-down
    }

    /// AH22 — keep the handle-buzz player primed while a manual mask is selected (a move/resize almost always
    /// follows a selection), and tear it down when nothing editable is selected. Driven from `onChange` of the
    /// selection so the buzz fires on the first millimetre of a drag and the engine isn't left running idle.
    private func refreshHandleHapticWarmth() {
        if editable, let sel = selectedFace, sel.source == .manual {
            handleHaptics.warm()
        } else {
            handleHaptics.stop()
        }
    }

    /// Apply the live, cumulative drag translation to the committed anchor rect through the zoom into image
    /// space, writing the moved/resized rect into the selected face. MOVE translates, RESIZE grows from the held
    /// top-left corner; both clamp inside the image. Anchored at the drag start, so the region tracks the finger
    /// 1:1 without drift.
    ///
    /// LANE A — THE RE-OBSCURE IS DEFERRED TO `.end` (issue #153 item 14; device JetsamEvent 2026-06-11). On a
    /// `.changed` tick this writes ONLY the rect and returns: the dashed ellipse, the marker layer, and the handle
    /// row are pure SwiftUI view transforms over `editFaces[i].rect`, so they follow the finger live with NO
    /// full-res image work, NO CGImage allocation, NO store write. The expensive `refreshDisplay()` — a full-res
    /// Vision segmentation + Core Image blur composite + a fresh 3024×4032 CGImage off the decrypted original —
    /// runs EXACTLY ONCE, on the `.end` phase, against the rect the finger released on. Running it per tick under a
    /// continuous gesture (the previous behaviour) piled full-res buffers at finger speed while the runloop never
    /// drained, until Jetsam killed the app (~1.7GB resident). The phase gate is the pure
    /// `MarkerDrag.shouldReObscure` law, so the deferral can never silently regress.
    ///
    /// Stills only (founder decision 2026-07-27) — a move/resize is a manual-blur edit. Defence in depth behind
    /// the selection gate (no selection on motion media means no handle row means no drag), silent because a
    /// continuous gesture is the wrong place to float a sentence; the refusal was already spoken at the tap.
    private func applyHandleDrag(_ kind: MarkerHandleKind, translation: CGSize, fit: CGRect, phase: MarkerDrag.DragPhase) {
        guard stillOnlyEditsAvailable else { return }
        guard let id = selectedFaceId,
              let i = editFaces.firstIndex(where: { $0.id == id }), editFaces[i].source == .manual else { return }
        // THE ONE honest size (item 22): the handle-drag maps its delta against the SAME image the marker layer,
        // fit rect, and tap router measure against, so a move/resize can never disagree with the marker it drives.
        let imageSize = displayedImageSize
        // ONE shared per-tick law (issue #153 item 14, Lane A): the editor and the memory rig both drive
        // `MarkerDrag.handleStep`, so the geometry AND the re-obscure deferral can never diverge between them. It
        // returns the moved/resized rect (written every tick — pure view transform, no image work) and whether THIS
        // tick should run the heavy pipeline (false on `.changed`, true once on `.end`).
        let step = MarkerDrag.handleStep(kind: kind == .resize ? .resize : .move,
                                         anchorRect: handleDragAnchorRect, screenTranslation: translation,
                                         zoom: zoom, fit: fit, imageSize: imageSize,
                                         minSide: manualMinSide, phase: phase)
        editFaces[i].rect = step.rect
        // Geometry tracked above (every tick, free). The heavy pixels follow ONCE at release — never per tick.
        guard step.reObscure else { return }
        refreshDisplay()
    }

    /// The smallest a manual ellipse may shrink to under a resize drag (image pixels). Matches the legacy
    /// `resizeSelected` floor so the persisted minimum is unchanged.
    private let manualMinSide: CGFloat = 24

    /// K16 — the on-screen tap tolerance (points) used to grow each region before the tap hit-test, so selecting a
    /// small mask at fit (level-1 zoom) doesn't require pixel-perfect aim. Mapped into image pixels per tap through
    /// the live display scale in `handlePhotoTap`.
    private let tapHitTolerance: CGFloat = 22
    /// K31 — the on-screen PLACEMENT clearance (points): a tap this close to an existing marker acts on that
    /// marker instead of placing a new one. Wider than the select tolerance (a full comfortable finger-target
    /// radius), so the band between them is "meant that one, missed" — the exact zone that used to spawn
    /// accidental duplicate masks. Mapped into image pixels per tap like `tapHitTolerance`.
    private let placementClearTolerance: CGFloat = 44

    /// The aspect-fit rect of the displayed photo inside the picture aperture at fit — the SAME basis the marker
    /// layer and pan clamp use. Recomputed here (not threaded from the nested aperture GeometryReader) so the
    /// container drag can map a screen-space handle translation into image pixels without reaching into the view
    /// body. Returns nil for a degenerate aperture.
    private func handleFit(in region: CGRect) -> CGRect? {
        let ap = apertureSize(in: region.size)
        guard ap.width > 0, ap.height > 0 else { return nil }
        // The ONE honest size again (item 22) — the handle-drag's fit basis matches the marker layer's exactly.
        return aspectFitRect(imageSize: displayedImageSize, in: ap)
    }


    /// K16, FOURTH FIX — route a UIKit-recognised single tap (`handleCatcherTap`) into the face-fix pipeline. The
    /// location is in the catcher overlay's space == the loupe container's named space; `handlePhotoTap` expects
    /// APERTURE-LOCAL, so subtract the aperture's screen origin (the aperture equals the region here —
    /// rebate/gutter 0 — but the origin math is honoured exactly). `fit` is the same aspect-fit basis the marker
    /// layer and the handle drag read (`handleFit`), so the tap un-projection, the drawn markers, and the
    /// persisted rects all speak ONE coordinate system. A degenerate region (no fit) drops the tap — logged.
    private func routeSingleTap(at location: CGPoint, region: CGRect) {
        guard let fit = handleFit(in: region) else {
            LoupeTapDiag.log("route DROPPED degenerate-region loc=\(LoupeTapDiag.p(location))")
            return
        }
        let aperture = apertureSize(in: region.size)
        let origin = apertureOrigin(region: region)
        let aperturePoint = CGPoint(x: location.x - origin.x, y: location.y - origin.y)
        handlePhotoTap(aperturePoint, fit: fit, aperture: aperture)
    }

    /// Convert a tap location (points, full-screen container space) to a UnitPoint in that same space, so it
    /// can be threaded into `apertureAnchor(fromScreen:screen:region:aperture:)` exactly like the pinch's
    /// `startAnchor`.
    private func unitPoint(of location: CGPoint, in size: CGSize) -> UnitPoint {
        guard size.width > 0, size.height > 0 else { return .center }
        return UnitPoint(x: location.x / size.width, y: location.y / size.height)
    }

    // MARK: entry / exit / zoom / dismiss / slide mechanics

    /// The entry grow — once, on appear: the frame springs from its in-strip footprint (`frameEntryScale`)
    /// up to the full-screen frame (1). Under Reduce Motion it lands at full frame instantly.
    private func growIn() {
        guard !entered else { return }
        entered = true
        if reduceMotion { frameScale = frameFitScale; return }
        frameScale = frameEntryScale
        withAnimation(.spring(response: growResponse, dampingFraction: growDamping)) {
            frameScale = frameFitScale
        }
    }

    /// Open at the default level — `.fit` (100%) since K32; pinch takes it beyond. Lands the photo on the
    /// `defaultOpenLevel` rung, CENTRED — no anchor, pan zero — so a fresh inspect opens at fit. Set directly (not through
    /// `snapToLevel`'s anchored animate) because on open there is no tap/pinch point to grow around and the entry
    /// `growIn` already carries the visible swell; under Reduce Motion this lands instantly, exactly like fit did.
    private func applyDefaultOpenZoom() {
        let scale = defaultOpenLevel.scale(fitZoom: fitZoom, maxZoom: maxPhotoZoom)
        zoomLevel = defaultOpenLevel
        zoom = scale
        committedZoom = scale
        pan = .zero
        committedPan = .zero
        pinchAnchor = .center
    }

    /// Rubber-band the slide at the ends: a drag toward a missing neighbour (start/end of the strip) tracks
    /// the finger at the reduced `slideRubberBand` rate so the reel resists but still gives.
    private func rubberBanded(_ dx: CGFloat) -> CGFloat {
        let goingNext = dx < 0
        let blocked = goingNext ? neighbour(at: session.currentIndex + 1) == nil
                                : neighbour(at: session.currentIndex - 1) == nil
        return blocked ? dx * slideRubberBand : dx
    }

    /// Commit a loupe-slide page: settle the reel one step (a full screen width) in the swipe direction,
    /// then advance the index and re-centre. The pending face-fix on the current frame is persisted FIRST
    /// (against the id we're STILL on), so an edit is never lost when the user slides to the next photo.
    /// Updating `session.currentIndex` keeps the strip underneath synced — exiting lands on the photo viewed.
    private func commitSlide(direction d: Int, in size: CGSize) {
        let step = size.width + neighbourGap
        persistIfChanged(for: frame)
        selectedFaceId = nil
        if reduceMotion {
            slide = 0
            session.currentIndex = clampIndex(session.currentIndex + d)
            return
        }
        // Settle the reel a full step toward the neighbour, then swap the index and zero the slide (the new
        // centre frame now sits exactly where the neighbour settled, so the reset is invisible).
        withAnimation(.spring(response: settleResponse, dampingFraction: settleDamping)) {
            slide = -CGFloat(d) * step
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + settleResponse) {
            session.currentIndex = clampIndex(session.currentIndex + d)
            slide = 0
        }
    }

    private func snapSlideBack() {
        if reduceMotion { slide = 0; return }
        withAnimation(.spring(response: settleResponse, dampingFraction: settleDamping)) { slide = 0 }
    }

    /// A53/A48 — bound to the PAGED set. It used to clamp to the negatives, which pinned the loupe's reachable
    /// range to the finished clips: with renders appended last that merely stopped it at the newest negative,
    /// but in capture order it would strand every clip that happens to sit after a rendering one.
    private func clampIndex(_ i: Int) -> Int {
        max(0, min(i, session.pageableFrames.count - 1))
    }

    /// Animate the PHOTO zoom back to fit (the `fit` rung of the discrete ladder — reached by a double-tap that
    /// wraps, by the bar's zoom-to-fit out-handle, or by a pinch that settles to fit). Clears the pan and records
    /// the `fit` level so the loupe's own snap state stays consistent whatever path brought us here.
    private func animateToFit() {
        zoomLevel = .fit
        if reduceMotion {
            zoom = fitZoom; committedZoom = fitZoom; pan = .zero; committedPan = .zero
            pinchAnchor = .center
            return
        }
        withAnimation(.spring(response: settleResponse, dampingFraction: settleDamping)) {
            zoom = fitZoom; pan = .zero
        }
        committedZoom = fitZoom; committedPan = .zero; pinchAnchor = .center
    }

    /// Animate the PHOTO zoom IN to a target scale, anchored on a point (the symmetric counterpart of
    /// `animateToFit`). Double-tap-from-fit uses it, and it is the loupe's only zoom-IN path under Reduce
    /// Motion — so it carries the same RM instant branch `animateToFit` has: set `zoom`/`committedZoom`
    /// directly (no spring), with the pan reset and clamped, so a Reduce-Motion user lands at the zoomed
    /// scale instantly rather than getting no zoom at all. `pinchAnchor` is committed so the displayed
    /// `scaleEffect` grows around the tapped spot, and so a subsequent pinch resumes from this scale/anchor.
    private func animateToZoom(_ target: CGFloat, anchor: UnitPoint, aperture: CGSize) {
        let clamped = InspectClamp.clampedZoom(target, fitZoom: fitZoom, maxZoom: maxPhotoZoom)
        pinchAnchor = anchor
        pan = .zero; committedPan = .zero
        if reduceMotion {
            zoom = clamped; committedZoom = clamped
            clampPan(aperture: aperture)
            return
        }
        withAnimation(.spring(response: settleResponse, dampingFraction: settleDamping)) {
            zoom = clamped
        }
        committedZoom = clamped
        clampPan(aperture: aperture)
    }

    /// SNAP to a DISCRETE zoom LEVEL (#17) — the single entry point for the three-rung ladder (fit · medium ·
    /// max). It records the rung (`zoomLevel`), then animates the photo to that rung's scale: `.fit` routes
    /// through the existing `animateToFit()` (clears the pan, drops the surface back to `.loupeAtFit`);
    /// medium/max ease to the rung's scale anchored on `anchor` (the pinch centroid or the tap), so the zoom
    /// grows around where the finger is. Reduce Motion is honoured by the callees, which land instantly.
    /// `committedZoom` is updated so a following pinch resumes from this rung, not from 1.
    private func snapToLevel(_ level: LoupeZoomLevel, anchor: UnitPoint, aperture: CGSize) {
        zoomLevel = level
        if level == .fit {
            animateToFit()
            return
        }
        let target = level.scale(fitZoom: fitZoom, maxZoom: maxPhotoZoom)
        animateToZoom(target, anchor: anchor, aperture: aperture)
    }

    /// Released a dismiss short of the exit threshold -> spring the whole FRAME back up to the full screen.
    private func springToFullFrame() {
        if reduceMotion { frameScale = frameFitScale; return }
        withAnimation(.spring(response: settleResponse, dampingFraction: settleDamping)) {
            frameScale = frameFitScale
        }
    }

    /// Released a dismiss past the exit threshold -> let the FRAME finish shrinking toward its in-strip size
    /// and exit. The host removes the overlay; the photo it returns to is the one being viewed
    /// (`session.currentIndex` already tracks any loupe-slide), so the strip lands where the loupe was.
    private func exitFromDismiss() {
        if reduceMotion { close(); return }
        // Persist before leaving (the dismiss is an exit, like the close button).
        persistIfChanged(for: frame)
        withAnimation(.spring(response: growResponse, dampingFraction: growDamping)) {
            frameScale = frameEntryScale
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + dismissExitDuration) { onClose() }
    }

    // MARK: frame region + aperture geometry + anchor mapping

    /// The film FRAME REGION on screen (issue #153 item 13) — the screen-shaped frame laid out INSIDE the safe
    /// area so BOTH perforation rows are fully visible, pinned just inside the top/bottom safe edges. The frame
    /// is full screen WIDTH (the 35mm strip runs edge to edge; the rebate's sprocket holes tile across the
    /// width), and its height is the screen minus the top/bottom safe insets and a small `safeEdgeMargin` so
    /// the perforation rows clear the Dynamic Island / home indicator rather than tucking under them. Returned
    /// as a rect (origin + size) so the reel is `position`ed at its centre and the gestures can map a
    /// screen-space touch into the region's aperture.
    ///
    /// The insets come from the threaded `safeArea` (the table's measured top-level insets), NOT this view's own
    /// nested GeometryReader — which reports zeros at the inspectOverlay mount depth (see `body`). Pure math lives
    /// in `LoupeFrame.region`; this is the one-line forward.
    private let safeEdgeMargin: CGFloat = 4
    private func frameRegion(in screen: CGSize) -> CGRect {
        LoupeFrame.region(screen: screen, safeTop: safeArea.top, safeBottom: safeArea.bottom, edgeMargin: safeEdgeMargin)
    }

    /// The TRUE screen size the loupe lays out against (issue #153 item 22) — the host-captured `trueScreenSize`
    /// when it disagrees with the loupe's own nested GeometryReader `nested`, else the nested size. The nested
    /// reader is honest on the SIM (and `trueScreenSize` defaults to `.zero` for non-host callers, so the sim /
    /// preview / harness keep their own size); on DEVICE the nested reader inflates the width ~45% and the host
    /// size is the real glass, so the host wins. One-line forward to the pure `LoupeFrame.loupeScreenSize`, so the
    /// preference order is regression-checkable. Used for the film region, the aperture, the chrome container,
    /// AND the gesture mapping — every loupe seam reads THIS, never `geo.size`.
    private func resolvedScreen(_ nested: CGSize) -> CGSize {
        LoupeFrame.loupeScreenSize(hostSize: trueScreenSize, nestedSize: nested)
    }

    /// The picture aperture's size inside the frame REGION. In the loupe the negative renders FULL-BLEED
    /// (`NegativeTrimFrame(trimHidden: true)` at every loupe call site — K1), so there is NO film rebate band
    /// and NO inter-frame gutter to inset by: the aperture IS the whole region and the photo fills the screen
    /// width edge-to-edge. These insets are therefore ZERO so the pinch/double-tap anchor and the pan clamp are
    /// computed against exactly the well the photo is drawn in — the full region. (The strip mode still draws the
    /// rebate/gutter via `NegativeTrimFrame`'s own private constants; those are unaffected by these loupe-only
    /// values.) `region.size` is the screen-shaped frame, NOT the whole screen.
    private let frameRebate: CGFloat = 0
    private let frameGutter: CGFloat = 0
    /// One sprocket-hole's height — `NegativeTrimGeometry.holeSize.height`, the single source
    /// (NegativeTrimFrame.swift). The perforation row is centred in the rebate, so its INNER edge (the edge
    /// nearest the picture) sits `(frameRebate + frameHoleHeight) / 2` from the frame's outer edge. Item 13
    /// extends the inter-frame black band up to that inner edge — matching the external strip, where the
    /// black runs to the perforations.
    private let frameHoleHeight: CGFloat = NegativeTrimGeometry.holeSize.height
    /// THE LOUPE FRAME-NUMBER CHIP top inset (issue #153, rig S1 + item 25). The chip rides TOP-TRAILING in the
    /// loupe just as it does in the strip (Carl item 25: "the photo number is top right in the strip mode" — the
    /// loupe must match), so the only loupe-specific adjustment is to DROP it below the 46pt top chrome ROW so it
    /// clears the always-present top-right exit disc that it would otherwise sit directly under. Geometry: the
    /// chrome row's top == the frame region's top, but the picture (where the chip's 6pt margin starts) is
    /// `frameRebate` (26pt) below that; the chrome disc is `chromeControlSize` (46pt) tall, so its bottom sits
    /// `46 - 26 = 20`pt below the picture top. The chip's TOP must clear that plus a small breathing gap, so the
    /// extra top inset is `46 - frameRebate + gap` — with `gap` 8pt that seats the chip 14pt below the disc's
    /// bottom (chip top at `frameRebate + 6 + inset` = 60pt vs the disc's 46pt bottom, both from the region top).
    private let chromeControlSize: CGFloat = 46
    private let loupeChipGap: CGFloat = 8
    private var loupeChipTopInset: CGFloat { chromeControlSize - frameRebate + loupeChipGap }
    /// THE TOP-RIGHT CORNER's horizontal inset (issue #153 item 22 + 25) — how far in from the trailing glass edge
    /// the exit disc (and, below it, the frame chip) sit. Named so the recomposed corner is ONE piece: with the
    /// loupe finally laid out against the TRUE width, this inset is measured from the REAL right edge, so the disc
    /// seats inside the glass instead of running off it (the inflated width used to push the trailing edge ~181pt
    /// past the real edge). The film chip rides `NegativeTrimFrame`'s own 6pt trailing margin, a hair further in,
    /// so the chip tucks just inside the disc — the two read as one stacked corner.
    private let chromeCornerInset: CGFloat = 18
    /// Seat height for the transport slot — composed floor, or measured when taller (AN-T4 A).
    private var effectiveTransportHeight: CGFloat {
        LoupeChromeStack.effectiveTransportHeight(measured: measuredTransportHeight)
    }

    /// Bottom strip the loupe photo aperture gives up to chrome, from `LoupeChromeStack.apertureReserve`: ZERO.
    ///
    /// THE SCREEN-BOTTOM STACK — NOTHING IS RESERVED, AND THE LIVE GATES ARE STILL PASSED IN so a test can prove
    /// it. Both chrome rows are screen-bottom OVERLAYS now, so the photo must not change size when a clip
    /// becomes ready, when you page from a still to a video, or when a pinch past fit hides the Lens/Provenance
    /// band — and it must not be permanently shorter than the region either, which is what C3's unconditional
    /// 65pt transport reserve cost every still and what the founder rejected on device. Reading the reserve
    /// through a named function rather than deleting the arithmetic is deliberate: `apertureSize` and
    /// `centreFrame` both subtract THIS, so the drawn picture and the hit-test basis cannot drift apart the way
    /// they did on the filmstrip before C3.
    private var chromeBottomReserve: CGFloat {
        LoupeChromeStack.apertureReserve(hasTransport: hasBottomTransport, hasBand: showsBottomBand)
    }

    /// Photo aperture inside the film region — FULL width (minus gutter) and, since the screen-bottom stack,
    /// FULL height (minus rebate): `chromeBottomReserve` is zero, so the picture uses the whole region in every
    /// state. Pinch, pan, markers and `chromeStackPlacement` all read this size.
    private func apertureSize(in regionSize: CGSize) -> CGSize {
        let fullHeight = max(0, regionSize.height - frameRebate * 2)
        return CGSize(width: max(0, regionSize.width - frameGutter * 2),
                      height: max(0, fullHeight - chromeBottomReserve))
    }
    /// The aperture's origin ON THE FULL SCREEN (top-left): the region's own origin plus the per-frame
    /// rebate/gutter inset. A screen-space touch maps into aperture-local space by subtracting this.
    private func apertureOrigin(region: CGRect) -> CGPoint {
        CGPoint(x: region.minX + frameGutter, y: region.minY + frameRebate)
    }

    // MARK: - the bottom chrome stack (transport + Lens/Provenance band on ONE photo-relative anchor)

    /// Does the Lens/Provenance band show right now? Only at fit — zoomed in, the picture fills the aperture, so
    /// a band at the screen's bottom would cover pixels the user went in to inspect. (This used to add "and at
    /// full zoom the loupe suppresses the publish flick anyway"; C7 retired the loupe's vertical swipe at EVERY
    /// zoom, so the crowding reason is the whole reason now.) Hiding it costs the photo nothing — the band
    /// reserves no aperture — AND it moves nothing else: the transport's seat is a constant off the region
    /// floor, so it does not slide down into the vacated row.
    private var showsBottomBand: Bool { zoom <= fitZoom + 0.001 }

    /// Is a play/scrub transport row mounted right now — the UNION of the two transport gates in `body` (a ready
    /// embedded video, or a settled Live photo)? This NO LONGER sizes or moves anything: the aperture reserves
    /// nothing and both chrome rows sit at fixed Ys, precisely so that this flag flipping (a clip finishing its
    /// load, a page from a still to a video) cannot resize the photo or shift the band. It survives as a
    /// diagnostic read.
    private var hasBottomTransport: Bool {
        EmbeddedVideoPlayPauseChrome.loupeOverlayVisible(isEmbeddedVideo: isEmbeddedVideo,
                                                         surfaceReady: videoSurface.isReady)
            || livePlaybackAllowed
    }

    /// THE FITTED PICTURE, in true-glass screen space — the ONE rect every bottom-chrome seat reads.
    ///
    /// It is the SAME aspect-fit geometry the marker layer and the pan clamp read (`aspectFitRect` inside the
    /// rebate/gutter-free aperture), shifted by the aperture's screen origin. Returned as a whole RECT because
    /// the chrome seats need all of it: the band takes the picture's WIDTH and LEFT EDGE (its scrim's vertical
    /// edges have to fall on the photo's edges), and both rows' overlap plus the scrim's painted extent come off
    /// the picture's vertical span. Nothing here recomputes the fit — the loupe already computed it, and a
    /// second copy is exactly how the band's width and the photo's width drifted apart in the first place.
    ///
    /// IT NO LONGER SEATS EITHER ROW'S Y. Both rows hang off the region floor now (`LoupeChromeStack`), so a
    /// change in this rect can change what the chrome COVERS but never where the chrome IS.
    ///
    /// A degenerate image size (mid-render) yields `.zero`; `LoupeChromeStack.placement` owns the fallback to
    /// the region, so this and the diagnostic dump cannot disagree about it.
    private func loupePictureRect(region: CGRect) -> CGRect {
        let aperture = apertureSize(in: region.size)
        let fit = aspectFitRect(imageSize: displayedImageSize, in: aperture)
        guard fit.width > 0, fit.height > 0 else { return .zero }
        let origin = apertureOrigin(region: region)
        return CGRect(x: origin.x + fit.minX, y: origin.y + fit.minY, width: fit.width, height: fit.height)
    }

    /// Where this frame's bottom chrome sits — the ONE anchor shared by the transport and the band: the film
    /// region's FLOOR, with the band on it and the transport stacked directly above. Both Ys are constants for a
    /// given region, so no chrome moves when a clip loads, when the band hides at zoom, or when a taller row
    /// measures. The picture rect still feeds the band's LEFT EDGE and WIDTH, the two rows' reported overlap,
    /// and how much of the band's scrim may paint.
    ///
    /// FAIL-SAFE: a degenerate image size (mid-render) makes `loupePictureRect` return `.zero` and the placement
    /// falls back to the region, so the band spans the region rather than collapsing to a sliver. The rows' own
    /// Ys are already inside the safe inset by construction — the region's floor IS the safe floor — so the
    /// chrome is never placed over the home indicator.
    ///
    /// A63 — IT PASSES THE LOUPE'S OWN RAMP HEIGHT. `scrimHeight` here and `scrimRampHeight` on the mounted band
    /// are the SAME number by construction (`LoupeChromeStack.scrimRampHeight`): this one decides how much of the
    /// ramp may paint, that one decides how tall the ramp is drawn. Two different values would trim the gradient
    /// against a ramp it is not made of, and the fade would stop in the wrong place.
    private func chromeStackPlacement(region: CGRect) -> LoupeChromeStack.Placement {
        LoupeChromeStack.placement(pictureRect: loupePictureRect(region: region), region: region,
                                   transportHeight: effectiveTransportHeight,
                                   scrimHeight: LoupeChromeStack.scrimRampHeight)
    }

    // MARK: - the Live key-photo prompt

    /// Where the prompt sits right now, in true-glass screen space. Derived, never stored: the body positions the
    /// prompt with this and `handleCatcherTap` hit-tests with this, so the target and the pixels are the same
    /// rect by construction. (It used to be optional because the placement was — the transport row's seat is a
    /// constant off the region floor now, computed whether or not a row is mounted, so there is no "nowhere to
    /// hang it" case left.)
    private func keyPhotoPromptRect(screen: CGSize, region: CGRect) -> CGRect {
        let stack = chromeStackPlacement(region: region)
        return LoupeKeyPhotoPrompt.frame(transportBottomY: stack.transportBottomY,
                                         screenWidth: screen.width,
                                         transportHeight: effectiveTransportHeight)
    }

    /// A scrub ended. PARK the surface on that frame (so the picture stays where the user left it — the poster is
    /// no longer rewritten on scrub-end) and raise the offer.
    private func raiseKeyPhotoPrompt(at seconds: Double) {
        liveScrubParked = true
        withAnimation(.easeOut(duration: 0.18)) {
            keyPhotoOffer = LoupeKeyPhotoPrompt.offer(scrubEndedAt: seconds)
        }
    }

    /// One of the prompt's two buttons was pressed. The decision is `LoupeKeyPhotoPrompt`'s; this performs it.
    private func resolveKeyPhotoPrompt(_ choice: LoupeKeyPhotoPrompt.Choice) {
        switch LoupeKeyPhotoPrompt.effect(of: choice, offer: keyPhotoOffer) {
        case .commitKeyPhoto(let seconds):
            // `setKeyPhoto` persists the pick and extracts the movie-res key still into `frame.render`.
            // `syncLoupeAfterKeyPhotoChange` MUST then draw THAT still (not re-obscure the full-res shutter),
            // or dropping the park snaps the picture and piles movie-res face boxes into the top-left (AN-T4 B).
            _ = session.setKeyPhoto(id: frame.id, timeSeconds: seconds)
            Haptics.shutter()
            liveScrubParked = false
            syncLoupeAfterKeyPhotoChange(playheadSeconds: seconds)
            #if DEBUG
            scheduleKeyPhotoDiagnosticRewrite(branch: LoupeDiagnostic.Trigger.makeKeyPhoto.rawValue)
            #endif
        case .restoreShutterStill:
            // The only route back to the full-res shutter still now that the permanent button is gone. Restores
            // the poster, so the park must drop too — otherwise the movie layer would keep showing the scrubbed
            // frame over the very still we just restored.
            _ = session.setKeyPhoto(id: frame.id, timeSeconds: nil)
            liveScrubSurface.seek(to: 0)
            Haptics.tap()
            liveScrubParked = false
            syncLoupeAfterKeyPhotoChange(playheadSeconds: 0)
            #if DEBUG
            scheduleKeyPhotoDiagnosticRewrite(branch: LoupeDiagnostic.Trigger.reset.rawValue)
            #endif
        case .dismissKeepingFrame, .none:
            break
        }
        dismissKeyPhotoPrompt()
    }

    #if DEBUG
    /// After Reset / Make Key Photo, clear the one-shot guard so the next settled layout overwrites
    /// `loupe-device-truth.json` with the post-branch chrome + face numbers.
    private func scheduleKeyPhotoDiagnosticRewrite(branch: String) {
        guard LoupeDiagnostic.enabled else { return }
        diagKeyPhotoBranch = branch
        diagWritten = false
        diagTransportUpgraded = false
    }
    #endif

    /// After Make Key Photo / Reset: rebuild `editFaces` in the pixel space of the still the loupe will draw,
    /// and install that still into `display`. See `LoupeKeyPhotoDisplaySync` — the AN-T4 B defect was rewriting
    /// faces into the movie-res key still's size then calling `refreshDisplay()` which stamped full-res
    /// `display` over it (`displayedImage` prefers `display` over `frame.render`).
    private func syncLoupeAfterKeyPhotoChange(playheadSeconds: Double) {
        display = nil
        displayBlurKey = []
        let keyStill = frame.render
        let keyStillSize = keyStill.map { CGSize(width: $0.width, height: $0.height) }
        switch LoupeKeyPhotoDisplaySync.plan(keyPhotoTimeSeconds: frame.keyPhotoTimeSeconds,
                                             keyStillPixelSize: keyStillSize) {
        case .drawKeyStill(let posterSize):
            if let seconds = frame.keyPhotoTimeSeconds,
               let timeline = frame.videoTracks,
               liveScrubSurface.nativeVideoSize.width > 0 {
                editFaces = StripTrackMarkers.faces(
                    posterFaces: frame.faces,
                    timeline: timeline,
                    surface: StripTrackMarkers.Surface(
                        nativeVideoSize: liveScrubSurface.nativeVideoSize,
                        preferredTransform: liveScrubSurface.preferredTransform,
                        currentSeconds: seconds,
                        durationSeconds: max(liveScrubSurface.durationSeconds, playheadSeconds, 0.01),
                        movieTiming: liveScrubSurface.movieTiming),
                    posterPixelSize: posterSize,
                    // NO SMOOTHING ON THIS CALL, and it is the one place in the app where that is a
                    // correctness requirement rather than a preference. Every other caller draws the result;
                    // this one WRITES it into `editFaces`, the persisted working copy that `seedFingerprint`
                    // is taken from on the next line. A92 smoothing is a per-tick display projection — a box
                    // that was true of no frame in particular — and persisting one would bake a filter's
                    // transient state into the face set the render and the pocket read back.
                    smoother: nil
                ).map(FaceBridge.face)
            } else {
                editFaces = frame.faces.map(FaceBridge.face)
            }
            seedFingerprint = editFaces.map(FaceFingerprint.init)
            // Draw the committed key still. Do NOT refreshDisplay() — that re-obscures the full-res original
            // and breaks the marker/pixel invariant (movie-res boxes on a full-res plate → top-left pile).
            if let keyStill {
                display = keyStill
                displayBlurKey = blurRects
                displayStyleToken = session.effectiveStyle(for: frame.id).token
                displayDoFKey = session.isDepthOfField(frame.id)
                displayBrushKey = session.dofBrushFingerprint(for: frame.id)
                displayRemovedKey = editFaces.filter(\.isRemoved).count
            }
            // Re-pair X5 long-press temps for the new key still (prepare identity includes key time).
            loadLiveAperture()
        case .drawShutterPoster:
            editFaces = frame.faces.map(FaceBridge.face)
            seedFingerprint = editFaces.map(FaceFingerprint.init)
            if original != nil { refreshDisplay() }
            loadLiveAperture()
        }
    }

    /// Dismiss the prompt. Deliberately does NOT clear `liveScrubParked`: dismissing is not cancelling, and the
    /// picture stays on the frame the user scrubbed to. That is the founder's explicit ruling — the displayed
    /// frame and the stored key photo are allowed to diverge.
    private func dismissKeyPhotoPrompt() {
        withAnimation(.easeOut(duration: 0.18)) { keyPhotoOffer = nil }
    }

    /// THERE IS NO SCREEN-WIDE OVERLOAD ANY MORE (A63). There used to be one, taken by the play/scrub transport,
    /// and its whole justification was the capsule: "it is padded chrome inside its OWN capsule plate, so its
    /// darkening is bounded and can never wash the frosted backdrop the way an unbounded gradient would; nothing
    /// about it needs to line up with a photo edge." Dropping the capsule inverted every clause of that. The
    /// transport is now chrome over an unbounded soft shade, and over the band's gradient when one paints — so on
    /// a narrow picture a screen-wide seat would put its controls outside the scrim, on the frosted backdrop,
    /// which is the defect `7a888a36` already fixed once for the band (~163pt each side of a 16:9 photo in
    /// landscape). BOTH rows are seated at the fitted picture now, and there is exactly one way to seat a row.
    ///
    /// Seat a bottom-chrome row's BOTTOM edge at `bottomY` and its LEFT edge at `minX`, `width` wide, in
    /// true-glass screen space: a `[0, bottomY]`-tall wrapper pins the row to its own bottom, a leading pad
    /// carries it out to `minX`, then a full screen-sized wrapper pinned TOP-LEADING places that corner exactly.
    /// The trailing `.position` is the same true-glass centring every other loupe surface uses (item 22), so
    /// screen-space coordinates map straight through the phantom `geo` — the rows line up with the photo, not
    /// with the phantom width.
    ///
    /// Pinning by the BOTTOM (rather than the top) is deliberate: it is what keeps the promise that chrome never
    /// runs off the bottom of the screen — even if a row's intrinsic height ever drifts from the constant. That
    /// is a BACKSTOP, not a licence: every row mounted here must measure `LoupeTransportRow.height`. Since the
    /// screen-bottom stack the placement hands this a `bottomY` fixed off the region floor, so a taller row
    /// reaches further UP over the picture — an overlay doing what an overlay does, but still an overflow, and
    /// the row's height is still pinned by test.
    ///
    /// `coordinateSpaceName` names the finished screen-sized box — applied BEFORE the `.position`, so the named
    /// space's origin is the true-glass origin, the same origin `LoupeTapCatcher` reports its tap points against.
    /// Anything inside the row that reports `frame(in: .named(...))` therefore yields catcher-comparable
    /// coordinates. Only the band asks for it (so its labels can be swallowed); the transport passes nil.
    private func seatChromeRow<V: View>(_ row: V, bottomY: CGFloat, minX: CGFloat, width: CGFloat,
                                        screen: CGSize, geo: GeometryProxy,
                                        coordinateSpaceName: String? = nil) -> some View {
        row
            .frame(width: max(0, width))
            .frame(width: max(0, width), height: max(0, bottomY), alignment: .bottom)
            .padding(.leading, max(0, minX))
            .frame(width: screen.width, height: screen.height, alignment: .topLeading)
            .coordinateSpace(name: coordinateSpaceName ?? "loupeChromeSeat")
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
    }

    /// Map an anchor from the CONTAINER's unit space (full screen) into the APERTURE's unit space, so the
    /// photo's `scaleEffect` grows around the pinch/tap point INSIDE the picture window. The aperture is the
    /// REGION inset by the rebate/gutter at the region's screen origin, so: aperture-local point = screen point
    /// - aperture origin, divided by the aperture size. Clamped to [0,1] so a pinch started over the rebate (or
    /// the safe-edge margin) still anchors at the nearest aperture edge. The returned UnitPoint is relative to
    /// the aperture, exactly what `scaleEffect(zoom, anchor:)` expects on the aperture content.
    private func apertureAnchor(fromScreen u: UnitPoint, screen: CGSize, region: CGRect, aperture: CGSize) -> UnitPoint {
        guard aperture.width > 0, aperture.height > 0 else { return .center }
        let origin = apertureOrigin(region: region)
        let px = u.x * screen.width - origin.x
        let py = u.y * screen.height - origin.y
        let x = px / aperture.width
        let y = py / aperture.height
        return UnitPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    /// Clamp the pan so the zoomed photo can't be dragged off its own edges. At fit (or below) the pan is
    /// always zero. The clamp is approximate (aperture-space, not pixel-perfect) — enough that the content
    /// stays under the finger without floating away.
    private func clampPan(aperture: CGSize) {
        guard zoom > fitZoom + 0.001 else { pan = .zero; committedPan = .zero; return }
        // DOCK ON BOTH AXES (issue #153 item 34). The clamp's content extent is the PHOTO's aspect-fit rect
        // (`fitContent`), NOT the aperture — the photo is drawn at `fit` (letterboxed on its short axis) then
        // magnified, so its real on-screen extent is `fitContent * zoom`. Passing the aperture as the content
        // (the old behaviour) overstated the letterboxed axis and let the photo's edge retreat inside the
        // aperture (Carl's vertical peel). Measured against the ONE honest size every other loupe seam reads.
        let fitContent = aspectFitRect(imageSize: displayedImageSize, in: aperture).size
        pan = InspectClamp.clampedPan(pan, fitContent: fitContent, aperture: aperture, zoom: zoom, fitZoom: fitZoom)
    }

    // MARK: face-fix editing (mirrors ReviewQueue's surface, against editFaces)

    /// A single tap on the photo (issue #153 item 17 — the product's core-promise surface). The tap arrives in
    /// APERTURE space; it is un-projected through the EXACT live zoom/pan transform (`LoupeProjection`) before
    /// any region is consulted, so a tap on a blur region lands on the right region at fit, 2x, AND 8x.
    ///
    /// HIT-TEST PRIORITY — EXISTING REGION FIRST (the fix). The previous router only checked DETECTED faces and
    /// left manual ellipses to the marker's own tap, which is starved/mis-placed under zoom — so a tap on an
    /// existing manual blur fell through and wrongly ADDED a new region on top. Now BOTH sources are hit-tested
    /// in image space, topmost first: a manual region under the finger SELECTS it (its handle row appears); a
    /// detected region TOGGLES hide/show. A new blur is added ONLY when the tap genuinely hits no existing
    /// region. Only acts while editable.
    /// AI4 — the recognised, scored face whose SCORE CAPTION band contains `location` (aperture-local), or nil.
    /// The band sits just under each scored face's on-screen box, projected with the SAME forward transform the
    /// caption is drawn through (`displayRect` scale x live zoom, `LoupeProjection.displayPoint` for the centre),
    /// so it lands where the caption actually sits at any zoom / pan and in either orientation. A tap that also
    /// lands inside ANY face's CORE on-screen box defers to that face (returns nil), so a lower neighbour still
    /// selects rather than opening an upper face's explanation. Only faces that actually show a score qualify.
    private func scoreCaptionTarget(at location: CGPoint, imageSize: CGSize, fit: CGRect,
                                    anchorPt: CGPoint) -> ReviewFace? {
        func onScreenBox(_ face: ReviewFace) -> (centre: CGPoint, halfW: CGFloat, halfH: CGFloat) {
            let r = displayRect(face.rect, imageSize: imageSize, fit: fit)
            let centre = LoupeProjection.displayPoint(
                fromImage: CGPoint(x: face.rect.midX, y: face.rect.midY),
                imageSize: imageSize, fit: fit, zoom: zoom, pan: pan, anchorPt: anchorPt)
            return (centre, r.width / 2 * zoom, r.height / 2 * zoom)
        }
        // A tap on any face's CORE box (no tolerance) belongs to that face — never treated as a caption tap.
        let onCoreFace = editFaces.contains { face in
            guard !face.isRemoved else { return false }
            let b = onScreenBox(face)
            return abs(location.x - b.centre.x) <= b.halfW && abs(location.y - b.centre.y) <= b.halfH
        }
        guard !onCoreFace else { return nil }
        return editFaces.first { face in
            guard face.source == .detected, !face.isRemoved, face.isMatch,
                  !face.name.isEmpty, face.similarity != nil else { return false }
            let b = onScreenBox(face)
            let halfW = max(b.halfW, 65)      // min ~130pt wide so the name + score are an easy target
            let band = CGRect(x: b.centre.x - halfW, y: b.centre.y + b.halfH + 6, width: halfW * 2, height: 30)
            return band.contains(location)
        }
    }

    /// K16 SELECT — which drawn face (if any) is under an aperture-space tap. Hit-tested in ON-SCREEN space by
    /// projecting each face's rect FORWARD with the EXACT transform the marker layer draws it with, never by
    /// inverting that transform: the inverse drifts on device, and a select computed from an un-projected image
    /// point missed masks the user had tapped squarely (a ~498px miss in the device log). Whatever they tap ON
    /// is what matches, because the comparison happens in the pixels they can see. Topmost (last-added) first,
    /// so a newer manual ellipse over an older detected box wins the overlap. Erased faces are holes and never
    /// match. Shared by the still router below and the video-track branch above it, so the two surfaces can
    /// never drift apart on what "under the finger" means.
    private func onScreenHit(at location: CGPoint, among faces: [ReviewFace],
                             imageSize: CGSize, fit: CGRect, anchorPt: CGPoint) -> ReviewFace? {
        faces.reversed().first { face in
            guard !face.isRemoved else { return false }
            let r = displayRect(face.rect, imageSize: imageSize, fit: fit)   // fit-LOCAL, as drawn
            let centre = LoupeProjection.displayPoint(
                fromImage: CGPoint(x: face.rect.midX, y: face.rect.midY),
                imageSize: imageSize, fit: fit, zoom: zoom, pan: pan, anchorPt: anchorPt)
            // The mask's on-screen half-extent: its fit-local size scaled by zoom (the displayed magnification).
            let halfW = r.width / 2 * zoom + tapHitTolerance
            let halfH = r.height / 2 * zoom + tapHitTolerance
            return abs(location.x - centre.x) <= halfW && abs(location.y - centre.y) <= halfH
        }
    }

    private func handlePhotoTap(_ location: CGPoint, fit: CGRect, aperture: CGSize) {
        // TRACK MARKERS ARE HIT-TESTED FIRST — ahead of the `editable` guard below, which an EMBEDDED VIDEO
        // loupe can never pass: `seed()` deliberately leaves `original` nil and latches `decryptFailed` for one
        // (a movie is not a still editing source), so every tap on one would otherwise be dropped and a paused
        // tap could never select the track you are looking at. A LIVE PHOTO does pass it — it takes `seed()`'s
        // still path — which is what makes the identity branch below reachable there and only there.
        //
        // HIT-TEST WHAT IS DRAWN. The faces under the finger are `displayFaces` — the CURRENT frame's track
        // boxes while a render movie drives the picture. Hit-testing `editFaces` here instead (the poster's
        // first-observed boxes) is the mid-scrub defect: the moment a subject walks more than its own box
        // half-width from its poster position, a tap on the marker you can SEE matches nothing, falls through
        // to `PhotoTapRouter`, and with Blur mode ON drops a stray manual mask. `TrackMarkerTapRouter` owns the
        // decision from here and cannot place a mask, so that fall-through is structurally gone.
        //
        // A track face is still never a MUTATION target. It carries the TRACK's id, it is recomputed every
        // frame, and nothing writes it back (see `displayFaces`). What the shared track id DOES buy is the
        // identity branch: `posterFaces` is `faces(onFrame: firstObserved)` and both mint
        // `FaceRecord(id: track.id)`, so a track box tapped mid-clip resolves to the SAME `editFaces` entry the
        // paused surface would have hit — and that entry, in poster space against the decrypted still, is what
        // "Who is this?" teaches from. A track first observed MID-CLIP has no such entry (the kept photo never
        // saw them) — and since G1/A96 that no longer costs it the menu: the router's `trackIDs` term routes
        // it to `.identify` on its bare track id, and the menu words itself from the track's whole-clip state
        // (the shared `StripFaceMenuState` seam) and acts on the timeline by that id alone.
        //
        // Because the ids are track ids, the selection is stable across frames: a track that vanishes behind an
        // occlusion and reappears comes back STILL SELECTED. A brush owns the surface when armed, so this
        // defers to the same mode gate the still path uses.
        if !session.removeMode, !brushArmed, frame.videoTracks != nil, let surface = trackingSurface {
            let anchorPt = CGPoint(x: pinchAnchor.x * aperture.width, y: pinchAnchor.y * aperture.height)
            // A64 / X44 PARITY — A HIDDEN MARKER IS ALSO A NON-INTERACTIVE ONE. `session.showMarkers` is a
            // visibility toggle, and the strip has treated it as an interactivity toggle since X44
            // (`LightTableView.swift`): with markers off, a tap where a face happens to sit must not hit an
            // invisible box and pop a menu. The loupe's track branch never had that gate.
            //
            // EXPRESSED AS "EMPTY PICTURE", NOT AS AN EARLY RETURN, and the difference is load-bearing. The
            // strip lets a markers-off tap fall through to its browse/placement handling; this branch MUST NOT,
            // because falling through here reaches the STILL router — and on a Live Photo mid-scrub (which IS
            // editable) that is precisely the stray-mask path this whole branch exists to close. Feeding the
            // router a nil hit keeps the tap inside the enum and still deselects, which is exactly what a tap
            // on blank picture does.
            let hitID = session.showMarkers
                ? onScreenHit(at: location, among: displayFaces,
                              imageSize: displayedImageSize, fit: fit, anchorPt: anchorPt)?.id
                : nil
            // Erased faces are excluded FROM THE STILLS SET: their rect marks an inpainted hole, and the
            // still-worded menu must not be described by one. The filter deliberately governs only this term —
            // a hit the router's `trackIDs` term admits opens the whole-track menu regardless, because a video
            // track has no `isRemoved` concept on this path (person removal is stills-only) and the timeline,
            // not the hole, is what that menu acts on. The two terms answering differently for one id is
            // theoretical today (no video frame carries an erased face), but the filter stays: the stills
            // guarantee for a Live Photo rests on it and on `onScreenHit`'s own erased-face skip, not on
            // `tapDetected`'s `.photo` arm alone.
            //
            // A LEGACY SIDECAR NOW GAINS A WORKING MENU (G1/A96), where it used to degrade to select-only.
            // `FaceRecord.id` is optional (it postdates the earliest sidecars) and `FaceBridge.face` mints a
            // FRESH id for a nil one, so an old frame's `editFaces` ids are unrelated to its track ids and the
            // stills term never matches — but the hit IS a track id, so the `trackIDs` term routes it to the
            // whole-track menu, which resolves by that id alone. The inversion is the better outcome: there
            // was never a discriminator here between "legacy sidecar" and "mid-clip arrival", and under the
            // track term both get the menu that actually works instead of a dead highlight. Either way the tap
            // still never reaches the still router — painting a stray mask on the photo remains impossible.
            let stillIDs = Set(editFaces.filter { !$0.isRemoved }.map(\.id))
            // The router's second term (G1/A96): every live timeline track can carry the whole-track menu,
            // poster entry or not. Non-nil by the branch guard above (`frame.videoTracks != nil`).
            let trackIDs = Set(frame.videoTracks?.tracks.map(\.id) ?? [])
            // A64 — THE PREDICATE IS ABOUT THE MEDIA, NOT ABOUT THE DECRYPT. This used to pass `editable`, which
            // asks "did the still original decrypt, so a face could be cropped and taught?". On an embedded video
            // that is false by construction (`seed()` returns early and leaves `original` nil), so EVERY tap on a
            // clip's face marker fell to select-only — and a detected face's marker looks identical selected or
            // not, so the tap changed nothing on screen. The clip menu needs no crop; it needs a TRACK to reveal.
            // `StripFaceMenuOffer` is the seam that answers that, and it is the same value the strip's menu reads,
            // so the two surfaces cannot word the same rule differently.
            let menuOffer = StripFaceMenuOffer.of(frame)
            let action = TrackMarkerTapRouter.route(hitTrackID: hitID,
                                                    identifiableStillFaceIDs: stillIDs,
                                                    selectedID: selectedFaceId,
                                                    canOpenFaceMenu: menuOffer.offersAnyAction,
                                                    trackIDs: trackIDs)
            switch action {
            case .identify(let id):
                // PAUSE BEFORE THE MENU, always. What you see must be what you act on: with the surface still
                // running, the picture would keep moving between the tap and the choice, and the face you were
                // looking at would no longer be where you tapped by the time you named it. Both drivers stop
                // (`isPlaying` and `isScrubbing`) — and then, for a Live Photo, the scrub surface is PARKED so
                // `trackingSurface` deliberately STAYS non-nil and the aperture HOLDS the tapped frame under
                // the open menu. The park is LOAD-BEARING, not polish (G1/A96): without it `liveScrubActive`
                // collapses, the aperture snaps to the poster, and `whoIsThisFace`'s drawn rung loses its
                // target — for a mid-clip arrival (no poster entry) the toggle label then falls to its
                // `?? true` default and mislabels a kept track. A plain video needs no park: `videoSurface`
                // stays `isReady` through a pause, so its ladder never collapses.
                //
                // The park is NOT cleared when the menu dismisses — dismissing a prompt must not move the
                // picture (Carl's standing ruling; `dismissKeyPhotoPrompt` keeps its park for the same
                // reason). Page-away and a key-photo commit/Reset already clear it. One accepted wrinkle: a
                // menu toggle re-renders the clip, and the reload restores at `keyPhotoTime ?? 0`
                // (`loadLiveScrubSurface`), so the still-true park re-pins THERE rather than on the tapped
                // frame — pre-existing behaviour, visually near-identical, accepted at review.
                surface.pause()
                surface.setScrubbing(false)
                if surface === liveScrubSurface { liveScrubParked = true }
                // Deliberately does NOT touch `selectedFaceId`: the paused still path opens the menu without
                // selecting, and this branch exists to reproduce that outcome, not a variant of it.
                tapDetected(id: id)
            case .select(let id):
                selectedFaceId = id
            case .deselect:
                selectedFaceId = nil
            case .none:
                break
            }
            LoupeTapDiag.log("route track-marker id=\(LoupeTapDiag.id(hitID)) action=\(String(describing: action)) offer=\(menuOffer) canOpenFaceMenu=\(menuOffer.offersAnyAction) markers=\(session.showMarkers) loc=\(LoupeTapDiag.p(location)) selectedAfter=\(LoupeTapDiag.id(selectedFaceId))")
            return
        }
        // AN14 FAIL-SAFE (privacy). The track branch above requires a `videoTracks` timeline; if a render-movie
        // surface is DRIVING or PARKED on the picture but this frame has NO timeline, that branch was skipped and
        // the still router below would un-project this tap against the POSTER's pixels while the user is looking
        // at a MOVIE frame — a coordinate mismatch that could drop a manual mask in the wrong place. This is
        // unreachable in production (a scrubbable/parked movie always co-carries a timeline — see `LoupeTapSafety`
        // and `EncryptedPocketStore.setVideoRender`); REFUSE the tap rather than mis-place a privacy mask if the
        // invariant is ever violated. Fail safe, one direction only.
        if LoupeTapSafety.refusesMaskPlacement(hasTrackingSurface: trackingSurface != nil,
                                               hasTimeline: frame.videoTracks != nil) {
            LoupeTapDiag.log("route REFUSED movie-driven surface without timeline (AN14 fail-safe) loc=\(LoupeTapDiag.p(location))")
            assertionFailure("AN14 invariant violated: a movie-driven/parked loupe surface must carry a videoTracks timeline")
            return
        }
        guard editable, original != nil else {
            LoupeTapDiag.log("route DROPPED view-only (original not decrypted) loc=\(LoupeTapDiag.p(location))")
            return
        }
        // REMOVE TOOL MODE (Obscure Styles spec section 4.2, brush-to-trace) OWNS the surface via the brush
        // overlay, not the tap: while removal is on, a stray tap does NOTHING (it never places masks or opens the
        // identity menu). Targeting is the brush; confirm is the X54 arm-confirm ring. One mode at a time.
        //
        // Likewise while ANY touch-up brush is ARMED (item 1): the brush overlay owns the drag, but a stationary
        // dab could otherwise fall through to this router (SwiftUI/UIKit tap arbitration) and place a stray manual
        // mask. Fail safe — a tap while brushing does nothing; only the brush paints.
        if session.removeMode || brushArmed { return }
        // THE ONE honest size again (item 22): the un-projection MUST measure against the SAME image the `fit`
        // rect was built from — `displayedImageSize` — not a separately-fetched `original.width/height`. The
        // obscurer preserves the original's extent, so this equals the original's pixel space (where `editFaces`
        // rects and `addManualFace`'s reverse-detect live); reading it from the drawn image instead means the
        // fit, the projection, and the hit-test can never silently disagree about the photo's dimensions.
        let imageSize = displayedImageSize
        let anchorPt = CGPoint(x: pinchAnchor.x * aperture.width, y: pinchAnchor.y * aperture.height)

        // AI4 — a tap on a recognised face's SCORE CAPTION (the pill BELOW the marker) opens the plain-English
        // explanation of the number, not the identity toggle. Checked BEFORE the face hit-test below, whose
        // `tapHitTolerance` grows each box downward and would otherwise swallow a tap in the caption zone just
        // under it. `scoreCaptionTarget` projects the band with the SAME forward transform the caption draws
        // through, so it tracks the face at any zoom/pan and in either orientation, and defers to any face's core
        // box so a lower neighbour still selects. Gated on `showMarkers` (a hidden caption is not a target).
        if session.showMarkers,
           let scored = scoreCaptionTarget(at: location, imageSize: imageSize, fit: fit, anchorPt: anchorPt) {
            LoupeTapDiag.log("route score-caption id=\(LoupeTapDiag.id(scored.id)) loc=\(LoupeTapDiag.p(location))")
            scoreExplanation = (title: RecognitionScoreExplanation.title,
                                message: RecognitionScoreExplanation.message(forName: scored.name))
            return
        }

        // A65 — X44 PARITY ON THE STILL PATH, AND IT IS THE DRAW RULE, NOT A BLANKET KILL. Both hit-tests below
        // ran ungated on `session.showMarkers`, so with markers switched off a tap where a face sat still opened
        // "Who is this?" — the one surface still contradicting the help contract A64 shipped. `markerLayer` does
        // draw ONE marker while markers are off (the actively-selected manual mask, item E, with its
        // move/resize/delete row), so killing every hit would leave a visible outline you could not touch AND,
        // under Blur mode, let a tap on it fall through to `PhotoTapRouter` with an empty region set — where
        // K31's `placementClearance` has nothing to defer to and drops a SECOND mask over the first.
        // `LoupeMarkerHitSet` is that draw predicate transcribed, so the two cannot drift.
        //
        // `editFaces`, deliberately, and unchanged: the faces below this line feed the MUTATING router (toggle /
        // place / teach), and only the working copy may reach it. A per-frame track box is never a mutation
        // target, and the video branch at the top of this method has already returned by the time we get here.
        let interactiveFaces = LoupeMarkerHitSet.interactive(faces: editFaces,
                                                             showMarkers: session.showMarkers,
                                                             selectedID: selectedFaceId)
        // K16 SELECT FIX — HIT-TEST IN ON-SCREEN SPACE FIRST (the space the user actually sees), via the shared
        // forward projection in `onScreenHit` (which carries the full rationale).
        let hit = onScreenHit(at: location, among: interactiveFaces,
                              imageSize: imageSize, fit: fit, anchorPt: anchorPt)
        if let hit {
            let action = ManualPlacementGate.resolve(
                hit.source == .manual ? .selectManual(hit.id) : .toggleDetected(hit.id),
                modeOn: session.manualObscureMode)
            LoupeTapDiag.log("route on-screen-hit id=\(LoupeTapDiag.id(hit.id)) manual=\(hit.source == .manual) loc=\(LoupeTapDiag.p(location)) -> \(String(describing: action))")
            applyTapAction(action, imgPt: nil, imageSize: imageSize, aperture: aperture)
            return
        }

        // Un-project the displayed aperture tap back to image pixels through the live zoom/pan + fit rect. nil
        // means the tap fell in the letterbox margin (off the picture). With the zoom anchored against the
        // APERTURE box (the item-33 draw/un-project basis fix above), this lands on the real pixel at any zoom.
        let imgPt = LoupeProjection.imagePoint(fromDisplay: location, fit: fit, imageSize: imageSize,
                                               zoom: zoom, pan: pan, anchorPt: anchorPt)
        // THE ROUTING DECISION is the pure, regression-checked `PhotoTapRouter` (item 33): a tap inside a
        // DETECTED region toggles reveal/re-obscure, a manual ellipse selects, a miss/empty tap deselects-or-adds
        // — the detected branch can no longer go silently dead. The view only MAPS each action onto its handler.
        // A65 — the SAME set the on-screen pass used. This is the image-space SECOND pass, and leaving it on the
        // full `editFaces` would have re-opened the identity menu by the back door the moment the first pass
        // missed by a pixel. It also carries K31's `placementClearance`, which is why the actively-selected
        // manual mask must stay IN the set while markers are off rather than be filtered out with the rest: a
        // near-miss on the one marker still drawn has to act on it, not spawn a duplicate beside it.
        let regions = interactiveFaces.map {
            PhotoTapRouter.Region(id: $0.id, rect: $0.rect, isManual: $0.source == .manual,
                                  isRemoved: $0.isRemoved)
        }
        // K16 — a fixed ON-SCREEN hit tolerance mapped into image pixels through the live display scale (points per
        // image-pixel = fit-scale × zoom). At fit (level-1) the scale is small so the image-space slop is generous,
        // making a small mask an easy target; zoomed-in the slop shrinks to near nothing. This stops a near-miss tap
        // at fit from dropping a stray new mask when the user meant to select the existing one.
        let ptsPerImagePixel = imageSize.width > 0 ? (fit.width / imageSize.width) * zoom : 1
        let hitSlop = ptsPerImagePixel > 0 ? tapHitTolerance / ptsPerImagePixel : 0
        // K31 — the PLACEMENT CLEARANCE: a wider band (also a fixed on-screen tolerance mapped into image px)
        // inside which a would-be "place a new mask" tap instead ACTS ON the nearest existing marker. Missing a
        // small mask (or its delete button) can therefore never spawn an accidental duplicate — placement only
        // happens on genuinely clear picture.
        let placementClearance = ptsPerImagePixel > 0 ? placementClearTolerance / ptsPerImagePixel : 0
        let routed = PhotoTapRouter.route(imagePoint: imgPt, regions: regions,
                                          hasSelection: selectedFaceId != nil, hitSlop: hitSlop,
                                          placementClearance: placementClearance)
        let nearest = imgPt.flatMap { PhotoTapRouter.nearestRegion(to: $0, regions: regions) }
        LoupeTapDiag.log("route aperturePt=\(LoupeTapDiag.p(location)) imgPt=\(LoupeTapDiag.p(imgPt)) zoom=\(LoupeTapDiag.f(zoom)) pan=\(LoupeTapDiag.sz(pan)) anchor=\(LoupeTapDiag.p(anchorPt)) fit=\(LoupeTapDiag.r(fit)) slopPx=\(LoupeTapDiag.f(hitSlop)) clearPx=\(LoupeTapDiag.f(placementClearance)) nearest=\(LoupeTapDiag.id(nearest?.region.id)) nearestPx=\(nearest.map { LoupeTapDiag.f($0.distance) } ?? "nil") routed=\(String(describing: routed)) mode=\(session.manualObscureMode) selectedBefore=\(LoupeTapDiag.id(selectedFaceId))")
        // THE MANUAL-OBSCURE MODE GATE. `ManualPlacementGate.resolve` turns the raw routed action into the
        // EFFECTIVE one for the current mode: while OFF, an empty-space tap is suppressed (no stray mask while
        // browsing); while ON, a tap on EMPTY picture places a manual mask — except a tap on an existing manual
        // mask (which selects it) or INSIDE a detected face. A detected-face tap ALWAYS opens the "Who is this?"
        // identity menu regardless of Blur mode (AH29, superseding AH5) — the menu must never be unreachable just
        // because Blur happens to be on. The pure gate lives in `ToolPillModel` so the test covers this routing.
        // It is MEDIA-BLIND — the stills-only manual-blur rule (2026-07-27) is applied one step later, on the
        // `.addManual` and `.selectManual` arms of `applyTapAction`, so this mode law keeps its own clean shape.
        let action = ManualPlacementGate.resolve(routed, modeOn: session.manualObscureMode)
        applyTapAction(action, imgPt: imgPt, imageSize: imageSize, aperture: aperture)
    }

    /// CONFIRM the pending removal — the X54 arm-confirm ring's second tap calls this. Dispatches
    /// on the resolved target: a detected stranger erases via the face-box instance path; an undetected person via
    /// the brushed-region trace. On success the erase lands as a photo-level stack op (ADR-0035) and take-back is
    /// toolbar Undo; a refusal is surfaced and nothing changes. Clears the pending state + brush.
    private func confirmRemoval() {
        let pending = pendingRemoval
        pendingRemoval = nil
        removalBrush = PersonBrushMask()
        session.dismissNotice()
        // The toolbar's tile has fired; retire it and the published target before the erase runs, so the tile
        // cannot be tapped a second time against a target that is already being consumed.
        session.discardPendingRemoveBrush()
        session.setLoupeRemovalPending(false, targetName: nil)
        guard pending != nil else { return }
        // ITEM 2 / build 1568 F2 — PROCESSING FEEDBACK. The LaMa erase is real, seconds-long work; hold the
        // processing flag over it (the removal overlay shows a spinner while it's set) so the user isn't left
        // staring at a frozen, silent photo. `withRemoving` flips the flag on, yields once so SwiftUI mounts the
        // spinner, then the erase runs OFF the main actor via `rerenderOffMain` (so the spinner actually paints),
        // and ALWAYS clears the flag on the way out (success OR refusal).
        Task { @MainActor in
            await session.removalFlow.withRemoving {
                switch pending {
                case .face(let id):
                    guard let face = editFaces.first(where: { $0.id == id }) else {
                        session.lastError = "Couldn't find that person to remove. Nothing was changed."
                        return
                    }
                    await attemptRemoval(of: face)
                case .trace(let brush):
                    await attemptTraceRemoval(brush: brush)
                case nil:
                    return
                }
            }
        }
    }

    /// Attempt to erase the DETECTED person `face` (spec section 4.2 — stranger OR recognised-with-named-confirm).
    /// Mutates a TRIAL copy of `editFaces`, re-renders OFF the main actor through the session's ONE router
    /// (which inpaints the whole body out and re-obscures the rest, composing with style + DoF). On success the
    /// trial becomes the live edit + display and is persisted immediately. On a REFUSAL — entangled with a kept
    /// subject, no person instance, or no model — NOTHING changes and the honest reason is surfaced. Fail-closed,
    /// one direction only.
    private func attemptRemoval(of face: ReviewFace) async {
        guard let original, let i = editFaces.firstIndex(where: { $0.id == face.id }) else {
            // No silent nothing (item 3): a decrypt-less photo or a target that vanished says so.
            session.lastError = "Couldn't open that photo to remove someone. Nothing was changed."
            return
        }
        let checkpoint = display   // the pre-erase pixels; the stack's instant-undo path restores from these
        var trial = editFaces
        trial[i].isRemoved = true
        trial[i].isHidden = false   // gone, not obscured — the router drops it from the obscure set
        // Build 1568 F2: heavy LaMa erase runs OFF the main actor so the spinner paints.
        guard let out = await session.rerenderOffMain(original: original, faces: trial,
                                                      style: session.effectiveStyle(for: frame.id),
                                                      for: frame.id) else {
            session.lastError = "Can't remove that person cleanly — they're too close to someone you're keeping, or removal isn't available."
            return
        }
        commitRemoval(trial: trial, render: out, undoFaceID: face.id, checkpoint: checkpoint)
    }

    /// Attempt to erase an UNDETECTED person the user brushed (spec section 4.2, brush-to-trace). Traces the
    /// brushed region into a whole-body target mask (`session.traceRemoval`), builds the recognised-body union to
    /// protect, and erases via the mask entry through the ONE router (`traceErase`) OFF the main actor. Persists a
    /// SYNTHESIZED removal face at the traced bounding box so a later restyle re-derives the erase. Fail-closed: a
    /// nil trace or a refused erase changes nothing and surfaces the honest reason.
    private func attemptTraceRemoval(brush: PersonBrushMask) async {
        guard let original else {
            session.lastError = "Couldn't open that photo to remove someone. Nothing was changed."
            return
        }
        guard let traced = session.traceRemoval(brush: brush, in: original) else {
            session.lastError = "Couldn't find a person there to remove. Try brushing over them again."
            return
        }
        let checkpoint = display   // the pre-erase pixels; the stack's instant-undo path restores from these
        // Entanglement protects every OTHER recognised person (not the one being erased). For a traced
        // (undetected) erase there is no recognised target, so the full recognised union stays protected.
        let recognisedRects = editFaces.filter { !$0.isHidden && !$0.isRemoved }.map(\.rect)
        let keptUnion = session.recognisedBodyMask(in: original, recognisedRects: recognisedRects)
        // Build 1568 F2: heavy LaMa erase runs OFF the main actor so the spinner paints.
        guard let out = await session.rerenderOffMain(original: original, faces: editFaces,
                                                      style: session.effectiveStyle(for: frame.id),
                                                      for: frame.id,
                                                      traceErase: (traced.mask, keptUnion)) else {
            session.lastError = "Can't remove that person cleanly — they're too close to someone you're keeping, or removal isn't available."
            return
        }
        let synth = ReviewFace(rect: traced.bbox, isMatch: false, isHidden: false,
                               source: .manual, isRemoved: true)
        commitRemoval(trial: editFaces + [synth], render: out, undoFaceID: synth.id, checkpoint: checkpoint)
    }

    /// Commit a successful erase (shared by the detected + traced paths): promote the trial to the live edit +
    /// display, persist, and push a Removal op onto the photo-level undo stack (ADR-0035 — no 10s countdown).
    /// `checkpoint` is the PRE-ERASE render; the stack's instant-undo path restores it byte-for-byte, and a nil
    /// one (view-only, never reached here) sends undo down the slower re-derive-from-original path.
    private func commitRemoval(trial: [ReviewFace], render out: CGImage, undoFaceID: UUID,
                               checkpoint: CGImage?) {
        editFaces = trial
        display = out
        displayBlurKey = blurRects
        displayStyleToken = session.effectiveStyle(for: frame.id).token
        displayDoFKey = session.isDepthOfField(frame.id)
        do {
            try session.applyFaceFix(id: frame.id, render: out, faces: editFaces)
            seedFingerprint = editFaces.map(FaceFingerprint.init)   // this render is now the persisted baseline
            Haptics.shutter()
            // ADR-0035: removal is a stack op; take-back is photo-level Undo for as long as pre-burn.
            session.recordLoupeRemoval(faceID: undoFaceID, on: frame.id, checkpointRender: checkpoint)
        } catch {
            print("[LightTable] inspect: removal persist failed for \(frame.id): \(error). Kept in-memory only.")
        }
    }

    /// ADOPT THE SESSION'S STATE after the host popped an op off this photo's edit stack (ADR-0035 Undo). Not a
    /// repaint — a full re-seed of the working copy, because the loupe's `editFaces` mirror is itself one of the
    /// things the undo rewrote (a `.removal` inverts into `frames[i].faces[].isRemoved`). Leaving the mirror stale
    /// would make the next edit's `persistIfChanged` re-render the person back out and persist it with NO stack op
    /// behind it — the pixels erased, the stack reading zero, and no Undo chip to take it back.
    ///
    /// Resolved through the SHARED SEAM `frame` (`LightTableSession.editTargetFrame`) — the same predicate the host
    /// toolbar resolves its target through. A second `session.frames.first(where:)` lookup here is exactly the
    /// drift that made the tools act on a photo other than the one on screen; do not reintroduce one.
    ///
    /// `seedFingerprint` is restamped too: the restored render IS the persisted baseline now, so a clean close
    /// writes nothing.
    private func resyncFromSession() {
        let copy = LoupeEditStackResync.workingCopy(
            for: frame,
            styleToken: session.effectiveStyle(for: frame.id).token,
            dof: session.isDepthOfField(frame.id),
            brushFingerprint: session.dofBrushFingerprint(for: frame.id))
        editFaces = copy.faces
        seedFingerprint = editFaces.map(FaceFingerprint.init)
        display = copy.display
        displayBlurKey = copy.blurKey
        displayStyleToken = copy.styleToken
        displayDoFKey = copy.dofKey
        displayBrushKey = copy.brushKey
        displayRemovedKey = copy.removedKey
        // A traced removal's SYNTHESIZED face is dropped entirely by the undo, so a selection pointing at it now
        // names nothing. Clear it rather than leave a handle row bound to a face that no longer exists.
        if let selected = selectedFaceId, !editFaces.contains(where: { $0.id == selected }) {
            selectedFaceId = nil
        }
        // Dehydrated frame: the session restored the pocket + thumbnail but holds no full-res render. Rebuild from
        // the decrypted original rather than install the thumbnail — `editFaces[].rect` are full-res coordinates.
        // The five keys above are already the session's truth, so `refreshDisplay()` proceeds only because
        // `display == nil`, and every OTHER hook (the style watcher, `renderRefreshToken`) now short-circuits on
        // that same key comparison instead of firing a second heavy re-obscure for the op we just adopted.
        if copy.needsRebuild { refreshDisplay() }
    }

    /// Apply the resolved tap action — shared by the ON-SCREEN hit-test path (select/toggle) and the
    /// un-projection router path (place/deselect). Kept in one place so both routes log the same `outcome` lines.
    ///
    /// K16 CORRECTED SPEC (Carl): the loupe IS the 100% level. A tap here places/selects AT THE CURRENT LEVEL —
    /// NO further auto-zoom (the previous auto-zoom-to-medium was wrong). The ONE auto-advance is filmstrip->100%
    /// and lives on the STRIP (`LightTableView`'s strip single-tap opens the loupe with the placed mask selected),
    /// not here. The BUG A flip/clamp handle-row fix keeps the toolbar visible at 100%, so no zoom is needed.
    private func applyTapAction(_ action: PhotoTapRouter.Action, imgPt: CGPoint?, imageSize: CGSize, aperture: CGSize) {
        switch action {
        case .toggleDetected(let id):
            tapDetected(id: id)
            LoupeTapDiag.log("outcome detected-menu id=\(LoupeTapDiag.id(id)) selectedAfter=\(LoupeTapDiag.id(selectedFaceId))")
        case .selectManual(let id):
            // STILLS ONLY (founder decision 2026-07-27). SELECTING a manual mask is the gateway to moving,
            // resizing and deleting it — the handle row mounts only for a selected mask — so on motion media
            // the selection itself is refused. That leaves no dead affordance: the user never gets handles that
            // silently ignore the drag, they get the reason instead. `deleteSelected` / `applyHandleDrag` keep
            // their own guards as defence in depth.
            guard allowManualBlurEdit() else {
                LoupeTapDiag.log("outcome select REFUSED stills-only id=\(LoupeTapDiag.id(id))")
                return
            }
            selectedFaceId = (selectedFaceId == id) ? nil : id   // tap-again toggles off; select at current level
            LoupeTapDiag.log("outcome select id=\(LoupeTapDiag.id(id)) selectedAfter=\(LoupeTapDiag.id(selectedFaceId))")
        case .deselect:
            selectedFaceId = nil
            LoupeTapDiag.log("outcome deselect")
        case .addManual:
            // Genuinely empty image tap -> add a face inside the photo bounds (router already proved imgPt is
            // on the picture; this re-guards the pixel bounds before the reverse-detect). Reached only with
            // the mode ON (the gate above). Placed + selected AT THE CURRENT LEVEL — no auto-zoom (already 100%
            // or deeper via pinch; the toolbar renders at 100% via the BUG A flip/clamp fix).
            //
            // STILLS ONLY (founder decision 2026-07-27) — refused here, where the user can be TOLD why, rather
            // than only deep in `addManualFace`. A mask placed on a Live Photo would cover the still while
            // develop ships the untreated movie beside it.
            guard allowManualBlurEdit() else {
                LoupeTapDiag.log("outcome place REFUSED stills-only imgPt=\(LoupeTapDiag.p(imgPt))")
                return
            }
            guard let imgPt, imgPt.x >= 0, imgPt.y >= 0, imgPt.x <= imageSize.width, imgPt.y <= imageSize.height else {
                LoupeTapDiag.log("outcome place DROPPED out-of-bounds imgPt=\(LoupeTapDiag.p(imgPt))")
                return
            }
            let newId = addManualFace(atImagePoint: imgPt)
            if let newId { selectedFaceId = newId }
            LoupeTapDiag.log("outcome place newMask=\(LoupeTapDiag.id(newId)) selectedAfter=\(LoupeTapDiag.id(selectedFaceId))")
        case .none:
            LoupeTapDiag.log("outcome none")
        }
    }

    /// Reverse-detect a face at `imagePoint` and append the hidden, blur-only ReviewFace. Returns its id.
    /// Stills only (founder decision 2026-07-27) — defence in depth behind the router's own refusal above, so a
    /// future caller that reaches this directly still cannot place a mask the render movie will never carry.
    private func addManualFace(atImagePoint imagePoint: CGPoint) -> UUID? {
        guard stillOnlyEditsAvailable else { return nil }
        guard let original else { return nil }
        let face = manualCapture.face(atImagePoint: imagePoint, in: original)
        editFaces.append(face)
        refreshDisplay()
        return face.id
    }

    /// A tap on a DETECTED face (item 52 — the live-surface teach flow). A tap on a detected face opens the
    /// "Who is this?" menu (AH21: roster picker + current identity + the blur toggle in one place, so a stray tap
    /// can never silently flip the blur); only the genuine view-only-STILL path falls back to the plain toggle.
    ///
    /// A64 — `editable` WAS THE SECOND WRONG PREDICATE ON THIS PATH, for the same reason as the router's. It asks
    /// whether the still original decrypted, which on a CLIP is always no — so a clip's tap, having finally been
    /// routed here, would have fallen straight back out to `toggleDetected`, whose own stills-only gate refuses
    /// it. Two gates, one dead end. The menu's contents are decided by the media (`StripFaceMenuOffer`), and a
    /// clip's menu is a real offer — the whole-track editorial reveal — so a clip OPENS it.
    ///
    /// What is left for `toggleDetected` is the case the fallback was written for, and ONLY that case: a STILL
    /// whose original could not be decrypted. There the menu's actions genuinely have nothing to work against —
    /// both identify and the still blur toggle act on the in-memory original — so the plain toggle stays.
    ///
    /// THE BRANCH IS PER-OFFER, NOT `editable || offersAnyAction`, and the difference is a real regression that
    /// shape would have caused: `.photo.offersAnyAction` is true, so an `||` would open the full menu on a
    /// view-only still — the one surface that has always, correctly, fallen back.
    ///
    /// A LEGACY CLIP OPENS THE MENU TOO, with only Cancel under a message explaining why nothing can be done.
    /// That is the STRIP's behaviour for the same frame, and matching it is the point of sharing the offer: the
    /// alternative here would be `toggleDetected`'s refusal banner, which words the same situation differently.
    ///
    /// THE WORKING-COPY GUARD IS THE PHOTO ARM'S, NOT THE GATE'S (G1/A96 — this was the second of the two
    /// gates in series that left a mid-clip arrival's tap dead: the router finally routed it here, and the
    /// old whole-function `editFaces` guard dropped it, silently, because a track first observed mid-clip has
    /// no working-copy entry at all). A CLIP's menu needs no working-copy entry: it is worded from the
    /// session's live poster set or the whole-track mint (`whoIsThisFace`), and it acts on the TIMELINE by
    /// track id (`applyFaceMenuToggle` -> `setDetectedFaceHidden` -> `setVideoTrackHidden`), which fails LOUD
    /// with a loupe banner on both failure shapes (no timeline / unresolvable id). So the branch on the offer
    /// comes FIRST, and only the `.photo` arm keeps the guard — byte-for-byte, so stills are identical.
    private func tapDetected(id: UUID) {
        switch StripFaceMenuOffer.of(frame) {
        case .photo:
            guard let face = editFaces.first(where: { $0.id == id }), !face.isRemoved else { return }
            if editable {
                whoIsThisFaceId = id
            } else {
                toggleDetected(id: id)
            }
        case .clip, .clipWithoutTracks:
            whoIsThisFaceId = id
        }
    }

    /// Stills only (founder decision 2026-07-27): this IS manual blur — the same hand edit
    /// `LightTableSession.setDetectedFaceHidden` runs on the strip, and gated identically. Both directions are
    /// refused, because letting the unblur half through would leave an incoherent tool rather than a smaller
    /// gate. The refusal names the rule in `loupeRefusalBanner`, which since C49 mounts at LOUPE level
    /// rather than inside `removalOverlay` — before that this path refused silently on exactly the
    /// media it refuses for. See `StillOnlyEditAvailability`.
    private func toggleDetected(id: UUID) {
        guard allowManualBlurEdit() else { return }
        guard let i = editFaces.firstIndex(where: { $0.id == id }) else { return }
        // AH33 — flip the obscure state through `setHidden`, which BLURRING a recognised face CLEARS its identity
        // (a freshly-hidden matched face becomes a hidden UNNAMED face: name "", isMatch false), so `caption(for:)`
        // draws nothing and AH27 persistence stores no name. Blur-then-unblur does NOT restore the old name (the
        // unblur direction never touches identity) — it yields a visible unnamed face the user can re-identify.
        editFaces[i].setHidden(!editFaces[i].isHidden)
        refreshDisplay()
    }

    /// Run the "Who is this?" correction for the dialog-selected face + member (item 52). Teaches the member's
    /// profile from the tapped face on the in-memory original (via the pocket session's shared `FaceCorrecting`)
    /// and un-blurs it HERE for every confirmed-face outcome; when reverse-detection cannot confirm the tapped
    /// face (proximity guard, spec §14) the face stays blurred and the refusal is surfaced honestly. The
    /// re-obscure (and so the persist-on-close) follows the un-blur via `refreshDisplay()`. Clears the dialog
    /// either way. Identical outcome -> note copy to `ReviewView.identify`, so the two surfaces read as one.
    private func identify(faceId: UUID?, asPersonID personID: UUID) {
        defer { whoIsThisFaceId = nil }
        guard let faceId,
              let original,
              let i = editFaces.firstIndex(where: { $0.id == faceId }) else { return }
        let faceRect = editFaces[i].rect
        let outcome = session.identify(faceRect: faceRect, in: original, asPersonID: personID)
        let name = session.rosterMembers().first(where: { $0.id == personID })?.name ?? ""

        switch outcome {
        case .notConfirmed:
            // The proximity guard refused (spec §14): the face under the finger could not be confirmed, so
            // nothing was taught AND it stays blurred ("Show anyway" remains the explicit reveal path).
            let who = name.isEmpty ? "this person's" : "\(name)'s"
            correctionNote = (title: "Couldn't read that face",
                              message: "Couldn't read that face — nothing was added to \(who) profile.")
        case .noop:
            break   // no correction collaborator wired / face vanished — nothing to surface.
        case .taughtAndUnblurred:
            unblur(faceIndex: i, name: name, personID: personID)   // un-blurred and learned; nothing to surface.
        case .unblurredOnly:
            unblur(faceIndex: i, name: name, personID: personID)
            // Honest about the limit: kept in this photo, but too blurry to improve the saved profile.
            let who = name.isEmpty ? "this person's" : "\(name)'s"
            correctionNote = (title: "Added to this photo",
                              message: "Kept in this photo — too blurry to add to \(who) profile.")
        case .unblurredOnlyTooSmall:
            unblur(faceIndex: i, name: name, personID: personID)
            // G10 — the identification-floor refusal, worded as what it is: too far away, never "too
            // blurry" (different refusal, different fix). Same copy as `ReviewView.identify`, so the two
            // surfaces read as one.
            let who = name.isEmpty ? "this person's" : "\(name)'s"
            correctionNote = (title: "Added to this photo",
                              message: "Kept in this photo — too far away to add to \(who) profile.")
        case .storageFailed:
            unblur(faceIndex: i, name: name, personID: personID)
            // A storage failure is a storage failure — never dressed up as "too blurry" (fail loud).
            let who = name.isEmpty ? "this person's" : "\(name)'s"
            correctionNote = (title: "Added to this photo",
                              message: "Kept in this photo — couldn't save it to \(who) profile. Nothing was learned this time.")
        }
    }

    /// Re-label the obscured face as the named recognised member and re-obscure (item 52). Mirrors
    /// `ReviewQueue.identify`'s un-blur half against the editor's working copy: flip it to a match, reveal it,
    /// and stamp the member's name so the marker caption reads it. The re-obscure drops it from the blur set;
    /// the change is persisted on close like every other face-fix.
    private func unblur(faceIndex i: Int, name: String, personID: UUID) {
        guard editFaces.indices.contains(i) else { return }
        editFaces[i].isMatch = true
        editFaces[i].isHidden = false
        editFaces[i].name = name
        // Stamp the ROSTER PERSON ID too (build-1518 lens ledger fix): without it the identified member
        // persisted (on close/page) as a named match with `personID == nil`, which every consent lookup
        // then fail-closed obscured in every shared copy (ledger reason "id?"). The id is the picker's
        // own selection — the stable identity per-Click sharing consent is keyed on.
        editFaces[i].personID = personID
        refreshDisplay()
    }

    // MOVE + RESIZE of the selected manual ellipse are now driven CONTINUOUSLY by the loupe container's drag
    // (item 14 — `applyHandleDrag` through `MarkerDrag`), not by per-handle gestures that the container drag
    // starved. The old `moveSelected` / `resizeSelected` button-nudge methods were removed with that change.

    /// Delete the selected manual blur (issue #153 item 14 — the device-only delete crash). The mutation is
    /// DEFERRED to the next runloop turn, not run inline in the trash button's tap callback. WHY: the trash
    /// `.onTapGesture` lives inside `MarkerHandles`, which is mounted ONLY while a manual face is selected; this
    /// method clears `selectedFaceId`, which UN-MOUNTS `MarkerHandles` — including the two `frameReporter`
    /// GeometryReaders that publish `HandleFramePreference` into the loupe's named coordinate space — the
    /// instant it runs. Doing that SYNCHRONOUSLY inside the tap callback tears the gesture's own host (and its
    /// preference reporters in the active `.coordinateSpace`/`.onPreferenceChange` cycle) out from under the
    /// in-flight touch delivery: harmless on the simulator, but on device it closes the app (no app crash
    /// report — the signature of a gesture/preference re-entrancy fault, not a Swift trap). Hopping one turn
    /// lets the tap fully resolve and the gesture machinery settle BEFORE the view tree changes, so the unmount
    /// happens on a clean turn. Idempotent: a stale double-fire after the id already cleared no-ops at the guard.
    ///
    /// Stills only (founder decision 2026-07-27) — defence in depth: on motion media a manual mask can no longer
    /// be SELECTED (see `applyTapAction`), so this row does not mount at all, but deleting a mask is a
    /// manual-blur edit and must refuse on its own terms if it is ever reached another way.
    private func deleteSelected() {
        guard stillOnlyEditsAvailable else { return }
        guard selectedFaceId != nil else { return }
        DispatchQueue.main.async {
            guard let id = selectedFaceId else { return }
            editFaces.removeAll { $0.id == id }
            selectedFaceId = nil
            refreshDisplay()
        }
    }

    // MARK: lifecycle (decrypt, re-obscure, persist — preserved)

    /// The loupe's sound glyph (AN4 Part 2). Flip the app-wide preference FIRST, then hand it to the
    /// player, which raises the audio-session demand before it unmutes (`EmbeddedRenderMovieController.
    /// setSoundOn` — category before unmute, the same ordering `CameraSession.setMicrophoneEnabled` documents).
    ///
    /// ONE flag, three players. `videoSurface` and `liveScrubSurface` are mutually exclusive (a frame is a
    /// plain video or a Live, never both) and the film strip's surface is torn down while the loupe is open, so
    /// applying to the caller's controller alone is complete — every other surface re-reads the flag on load.
    private func togglePlaybackSound(on controller: EmbeddedRenderMovieController) {
        session.playbackSoundOn.toggle()
        controller.setSoundOn(session.playbackSoundOn)
    }

    /// AN4 A19 / A91 — the ONE change key the loupe's playback re-sync watches: the inspected frame's render
    /// revision folded with its developing treatment. Folded rather than watched separately because the loupe
    /// body is at the type-checker's ceiling (a second `.onChange` failed the build), and because folding
    /// makes a landed re-render — which bumps the revision AND drops the treatment in the same turn — fire
    /// the handler exactly once, so the movie is never decrypted twice for one landing.
    private var loupePlaybackSyncKey: Int {
        var h = Hasher()
        h.combine(frameRenderRevision)
        h.combine(wearsDevelopingTreatment)
        return h.finalize()
    }

    /// A91 — re-sync the loupe's three playback surfaces to the frame's current truth. WEARING the developing
    /// treatment: every surface tears down at once — a movie playing under the treatment is the superseded
    /// render in colour, possibly with sound. NOT wearing it: all three loaders run; each is a no-op for the
    /// media kind it does not own, each early-returns when already current, and each tears down when its own
    /// gate now refuses. This is what restores playback after a FAILED re-development too (the clip keeps the
    /// version it has, and nothing else fires — there is no revision bump on a failure).
    private func syncLoupePlaybackSurfaces() {
        if wearsDevelopingTreatment {
            videoSurface.tearDown()
            liveScrubSurface.tearDown()
            liveAperture.tearDown()
            return
        }
        loadEmbeddedVideoSurface()
        loadLiveScrubSurface()
        loadLiveAperture()
    }

    private func loadEmbeddedVideoSurface() {
        guard isEmbeddedVideo else {
            videoSurface.tearDown()
            return
        }
        let id = frame.id
        // AN4 A19 — read the revision BEFORE the decrypt (see `LightTableView.syncStripEmbeddedVideo` for why),
        // and early-return only when the surface already holds THIS render of THIS frame. The guard is new: this
        // used to be called once per `seed()`, which had already torn the surface down, but it is now also driven
        // by the render-revision `.onChange` below — without the guard a bump would tear down and re-decrypt a
        // player that was already correct, under a user who may be mid-playback.
        let revision = session.renderRevision(of: id)
        if videoSurface.isCurrent(frameID: id, revision: revision) { return }
        // X38 — decrypt off MainActor (same hang class as strip open / Live pairing).
        Task { @MainActor in
            do {
                let url = try await session.renderMovieTempFileURLOffMain(for: id)
                guard frame.id == id, isEmbeddedVideo else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                videoSurface.load(url: url, frameID: id, revision: revision)
                // AN4 Part 2 — re-apply the app-wide sound preference to the FRESH player. `load` tears
                // the previous one down (dropping its audio-session demand and returning to the muted default),
                // so without this the remembered unmute would lapse on every loupe open and every page.
                videoSurface.setSoundOn(session.playbackSoundOn)
            } catch {
                videoSurface.tearDown()
                print("[LightTable] loupe embedded video: could not decrypt render movie for \(id): \(error)")
            }
        }
    }

    /// Prefetch X5 Live long-press resources for the loupe aperture; tear down when not a Live item —
    /// or when the frame wears the developing treatment (A91): the pairing it would build is superseded.
    private func loadLiveAperture() {
        guard livePlaybackAllowed else {
            liveAperture.tearDown()
            return
        }
        liveAperture.prepare(frameID: frame.id, session: session,
                             placeholderImage: displayedImage,
                             keyPhotoTimeSeconds: frame.keyPhotoTimeSeconds,
                             renderRevision: session.renderRevision(of: frame.id))
    }

    /// X34 — back the loupe Live key-photo SCRUBBER with a real player over the obscured render movie, decrypted
    /// on the SAME off-main path the loupe video surface uses (`renderMovieTempFileURLOffMain`). Restored at the
    /// frame's current key time so the bar opens on the pick, then follows the real play-head as it sweeps. Loud
    /// on failure (no silent 1.0s fallback). The X5 press-and-hold preview loads separately in `loadLiveAperture`.
    private func loadLiveScrubSurface() {
        guard livePlaybackAllowed else {
            liveScrubSurface.tearDown()
            return
        }
        let id = frame.id
        let restore = frame.keyPhotoTimeSeconds ?? 0
        // AN4 A19 — same pre-decrypt read + already-current guard as `loadEmbeddedVideoSurface`. A Live's paired
        // clip is the same obscured render movie and is replaced by the same re-render paths, so the key-photo
        // scrubber was pinned to a superseded asset in exactly the same way. The guard also protects a scrub in
        // progress: an unrelated frame's render landing must not yank this player back to `restore`.
        let revision = session.renderRevision(of: id)
        if liveScrubSurface.isCurrent(frameID: id, revision: revision) { return }
        // X38 — decrypt off MainActor (same hang class as the loupe video surface / Live pairing).
        Task { @MainActor in
            do {
                let url = try await session.renderMovieTempFileURLOffMain(for: id)
                guard frame.id == id, livePlaybackAllowed else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                liveScrubSurface.load(url: url, frameID: id, revision: revision, restoringAt: restore)
                // AN4 Part 2 — same re-apply as the video surface above: a Live's paired clip carries sound
                // through the identical path, and its player is torn down and rebuilt on every page.
                liveScrubSurface.setSoundOn(session.playbackSoundOn)
            } catch {
                liveScrubSurface.tearDown()
                print("[LightTable] loupe live scrub: could not decrypt render movie for \(id): \(error)")
            }
        }
    }

    /// Seed the working copy + decrypt the original (loud on failure), then build the first edit render.
    /// Re-runnable: loupe-slide paging calls this for the newly-centred frame, so it clears the previous
    /// frame's display cache + resets the photo zoom/pan first (the FRAME stays full-screen across a slide).
    private func seed() {
        videoSurface.tearDown()
        liveAperture.tearDown()
        liveScrubSurface.tearDown()
        handleHaptics.prepare()   // AH22 — spin the haptic engine up the moment the loupe (tool surface) appears
        // C7 — the second `feedHaptics.prepare()` that warmed AH26/#277's north feed-buzz went with the shred
        // swipe. `handleHaptics` (the marker move/resize grab buzz) is the loupe's only haptic engine now.
        display = nil
        displayBlurKey = []
        original = nil
        selectedFaceId = nil
        // AH25 — clear the view-only latch for the fresh frame; only a genuine decrypt throw below sets it true.
        // The selected manual mask's action buttons gate on this (not on `editable`), so they paint with the
        // outline on a seeded auto-selection and only retract on a real view-only failure.
        decryptFailed = false
        zoom = fitZoom; committedZoom = fitZoom; pan = .zero; committedPan = .zero; pinchAnchor = .center
        // A paged frame opens at fit (the slide gesture needs fit) — keep the discrete level in step (#17). The
        // initial open then bumps it to `defaultOpenLevel` in `onAppear`.
        zoomLevel = .fit
        editFaces = frame.faces.map(FaceBridge.face)
        // AH16 — if the loupe was opened to edit a just-placed strip mask, select it now (once editFaces exist)
        // so its dashed outline + handles show on open. A plain double-tap open has `initialSelection == nil`.
        selectedFaceId = editFaces.first(where: { $0.id == initialSelection })?.id
        seedFingerprint = editFaces.map(FaceFingerprint.init)
        // v2 (brush-to-trace): a fresh frame opens with a clean removal brush + no pending confirm, so a
        // half-painted stroke or a stale confirm never carries across a page.
        removalBrush = PersonBrushMask()
        pendingRemoval = nil
        if isEmbeddedVideo {
            // The video original is a movie, not a still editing source. Keep the persisted poster under the
            // embedded obscured render movie and make this a playback-only loupe.
            decryptFailed = true
            dofBrush = PersonBrushMask()
            loadEmbeddedVideoSurface()
            liveAperture.tearDown()
            liveScrubSurface.tearDown()
            return
        }
        do {
            let decrypted = try session.original(of: frame.id)
            original = decrypted
            // Shutter default only. A committed movie-res key is installed after the scrub surface loads
            // (below) — blind refreshDisplay() here would stamp the full-res shutter over the key still
            // every loupe re-open / page (device 2082 AN-T4 B).
            if !LoupeKeyPhotoDisplaySync.preferCommittedKeyStill(keyPhotoTimeSeconds: frame.keyPhotoTimeSeconds) {
                refreshDisplay()
            }
            // Build 1572 D2: if DoF refine is already armed (opened from strip, or paged while armed),
            // seed the auto-kept dabs — `.onChange(dofBrushMode)` alone misses this path.
            if session.dofBrushMode, session.isDepthOfField(frame.id) {
                let size = CGSize(width: decrypted.width, height: decrypted.height)
                dofBrush = session.dofBrush[frame.id] ?? session.seedDoFBrush(for: frame.id, imageSize: size)
            } else {
                dofBrush = PersonBrushMask()
            }
        } catch {
            original = nil
            decryptFailed = true   // AH25 — the genuine view-only path: hide the (non-functional) action buttons
            dofBrush = PersonBrushMask()
            // C49 — NOTE: this path raises no `session.lastError`, so `loupeRefusalBanner` has nothing
            // to draw. That is deliberate and is not a silent refusal: `decryptFailed` hides the action
            // buttons (AH25), so the loupe presents as view-only rather than offering tools that would
            // fail. The Help contract's refusal fact is worded for a REFUSED EDIT, not for this.
            print("[LightTable] inspect: could not decrypt original for \(frame.id): \(error). Inspect is view-only.")
        }
        loadLiveAperture()
        loadLiveScrubSurface()
        if let keySeconds = frame.keyPhotoTimeSeconds {
            syncLoupeAfterKeyPhotoChange(playheadSeconds: keySeconds)
        }
    }

    /// Rebuild the cached re-obscured render from the original + the current hidden-face rects, but only
    /// when the blur set actually changed. No original -> nothing to render (view-only).
    private func refreshDisplay() {
        guard let original else { return }
        let rects = blurRects
        let styleToken = session.effectiveStyle(for: frame.id).token
        let dof = session.isDepthOfField(frame.id)
        // ITEM 4 — fold the DoF brush fingerprint + the erased-face count into the change key. A brush
        // correction (or an erase) rewrites the render WITHOUT changing the blur set / style / DoF flag, so
        // without these the guard would skip the rebuild and leave the loupe showing the pre-brush pixels.
        let brushFingerprint = session.dofBrushFingerprint(for: frame.id)
        let removedCount = editFaces.filter { $0.isRemoved }.count
        guard rects != displayBlurKey || styleToken != displayStyleToken
                || dof != displayDoFKey || brushFingerprint != displayBrushKey
                || removedCount != displayRemovedKey || display == nil else { return }
        #if DEBUG
        // LANE A rig hook (issue #153 item 14): count the REAL heavy renders — past the change-key guard, so a
        // no-op skip does not tick. The rig asserts this rises by exactly one across a continuous handle drag.
        ObscureInvocationCounter.record()
        #endif
        // Route through the session's ONE render router (Obscure Styles spec section 4.1): a DoF
        // photo re-renders WITH the lens look; a plain photo takes the plain obscurer path.
        if let out = session.rerender(original: original, faces: editFaces,
                                      style: session.effectiveStyle(for: frame.id), for: frame.id) {
            display = out
            displayBlurKey = rects
            displayStyleToken = styleToken
            displayDoFKey = dof
            displayBrushKey = brushFingerprint
            displayRemovedKey = removedCount
        } else {
            // A71b — SAY IT. Keeping the previous render is the right pixels (the original is never exposed by a
            // failed re-obscure), but it is the WRONG PICTURE: the blur the user just drew is not in it, and for
            // the whole of this defect's life the only trace was a `print`. So the loupe showed an unchanged
            // photo and the user's reasonable reading was "my edit did nothing" — or worse, "my edit is there,
            // it just looks like that". `session.lastError` is the loupe's existing refusal surface
            // (`loupeRefusalBanner`), which is where a refused edit already speaks from.
            session.lastError = LoupeEditRefusal.couldNotRedraw
            print("[LightTable] inspect: re-obscure failed for \(frame.id) — keeping the previous render.")
        }
    }

    // MARK: persist on close / page

    /// Persist the face-fix if anything changed, then dismiss.
    ///
    /// C7 — the three decision teardowns that used to lead this (silence the feed buzz, clear
    /// `committingDecision`, restore `decisionFadeOpacity`) are gone with the vertical decision swipe: there is
    /// no half-faded decision or hanging buzz the loupe can now leave behind.
    private func close() {
        persistIfChanged(for: frame)
        onClose()
    }

    /// Persist the face-fix for `target` if anything changed. "Changed" is any difference in the ordered
    /// (rect + hidden-state) fingerprint — an add, a remove, a moved/resized manual ellipse, or a
    /// detected-face hide/show toggle. On no change we skip the write entirely. Called on close, before
    /// paging away, AND before a dismiss-exit, so an edit is never lost.
    private func persistIfChanged(for target: LightTableFrame) {
        guard let original else { return }   // view-only: nothing was editable, nothing to persist
        guard editFaces.map(FaceFingerprint.init) != seedFingerprint else { return }
        guard let finalRender = session.rerender(original: original, faces: editFaces,
                                                 style: session.effectiveStyle(for: target.id),
                                                 for: target.id) else {
            // A71b — THE LOUDER HALF OF THE SAME FAULT. This runs on close / page-away / dismiss, and its failure
            // means the edit is GONE, not merely undrawn. It used to `print` and return, so an edit could be lost
            // between the loupe closing and the strip redrawing with nothing to show for it. The notice survives
            // the close: `setNoticeSurface(.table)` re-points the owner without touching the dwell, so the table's
            // banner picks up a message raised a moment earlier in the loupe.
            session.lastError = LoupeEditRefusal.couldNotSave
            print("[LightTable] inspect: final re-obscure failed for \(target.id) — face-fix NOT persisted.")
            return
        }
        do {
            try session.applyFaceFix(id: target.id, render: finalRender, faces: editFaces)
        } catch {
            // A71b — same fault, storage rather than render: the re-obscure worked and the write did not.
            session.lastError = LoupeEditRefusal.couldNotSave
            print("[LightTable] inspect: applyFaceFix failed for \(target.id): \(error). Face-fix NOT persisted.")
        }
    }

    #if DEBUG
    // MARK: device-truth diagnostic dump (issue #153 items 22 / 12 / 25 — launch-arg gated, DEBUG only)

    /// Project a loupe-space (true-glass-local) rect into REGION-LOCAL coordinates by subtracting the region origin
    /// (issue #153 item 22 wave-6 — both-space assertions). After the wave-6 restructure the loupe space spans the
    /// real glass, so a chrome rect's region-local x is its loupe-space x minus `region.minX`, y minus `region.minY`
    /// — letting a reader assert containment directly against `region.size`. A `.null`/non-finite rect passes through
    /// `.null` (the NaN arithmetic preserves the never-rendered signal).
    private func regionLocal(_ rect: CGRect, region: CGRect) -> CGRect {
        guard rect.width.isFinite, rect.height.isFinite, rect.origin.x.isFinite, rect.origin.y.isFinite else {
            return .null
        }
        return CGRect(x: rect.minX - region.minX, y: rect.minY - region.minY,
                      width: rect.width, height: rect.height)
    }

    /// Assemble + write the one-shot device-truth dump once the loupe has laid out and the original has been
    /// decided (decrypted, or confirmed view-only). Re-entrant guard via `diagWritten`; collects EVERY geometry
    /// value the loupe seams read — both safe-area readings, the region, the aperture, the displayed image's pixel
    /// dimensions (labelled by source), the aspect-fit rect, the rest-state transforms, and the resolved chrome
    /// frames — into one JSON file. NUMBERS ONLY (never image content). Called from the body's preference / appear
    /// hooks; all gated on `LoupeDiagnostic.enabled` at the call sites.
    ///
    /// AN-T4: also records bottom chrome stack placement + Live face spaces. After Reset / Make Key Photo,
    /// `scheduleKeyPhotoDiagnosticRewrite` clears `diagWritten` so this overwrites the JSON with that branch.
    ///
    /// NEVER hard-wait on transport prefs. Build 2070's wait (`hasBottomTransport && transport == nil`) silently
    /// no-op'd the dump on Live Photos while tap-diag still wrote — Carl's attempts 1–2 produced no JSON.
    /// Write as soon as the photo layer reports; upgrade once if measured transport height arrives later.
    private func writeDiagnosticIfReady(geo: GeometryProxy, region: CGRect) {
        guard diagChromeFrames[.photo] != nil else {
            LoupeTapDiag.log(
                "device-truth wait photoPrefs missing keys=\(diagChromeFrames.keys.map(\.rawValue).sorted()) hasTransport=\(hasBottomTransport)"
            )
            return
        }
        let transportMeasured = diagChromeFrames[.transport] != nil
        if diagWritten {
            // One upgrade rewrite when transport measure lands after the first write.
            guard !diagTransportUpgraded, hasBottomTransport, transportMeasured else { return }
            diagTransportUpgraded = true
        } else {
            diagWritten = true
            // If transport is not mounted, or already measured, no upgrade pass is needed.
            diagTransportUpgraded = !(hasBottomTransport && !transportMeasured)
        }

        let aperture = apertureSize(in: region.size)
        let fit = aspectFitRect(imageSize: displayedImageSize, in: aperture)
        let isoFmt = ISO8601DateFormatter()

        // BOTH-SPACE CHROME RECTS (issue #153 item 22 wave-6 — unambiguous assertions). The reporters measure in the
        // loupe (true-glass) space; after the wave-6 restructure that space spans the real glass (0…screen.width).
        // We ALSO project each chrome rect into REGION-LOCAL coordinates (subtract the region origin) so a reader can
        // assert "x>=0 && x+w<=region.width" directly against the region the film/aperture/fit are all expressed in,
        // without re-deriving the loupe-space offset. `.null` survives the shift as `.null` (NaN-bearing).
        let exitLoupe = diagChromeFrames[.exit] ?? .null
        let chipLoupe = diagChromeFrames[.chip] ?? .null
        let photoLoupe = diagChromeFrames[.photo] ?? .null

        // The SAME fitted rect the live seat reads, so the dump records what was actually drawn — including the
        // band's width, which is the number the screen-wide-scrim defect got wrong, and (since the screen-bottom
        // stack) how far each row's fixed Y sits below the photo's bottom edge.
        let picture = loupePictureRect(region: region)
        let photoBottomY = picture.height > 0 ? picture.maxY : region.maxY
        let placement = LoupeChromeStack.placement(pictureRect: picture, region: region,
                                                   transportHeight: effectiveTransportHeight)
        let measuredTransport = diagChromeFrames[.transport].map(\.height)
        let chrome = LoupeDiagnostic.chromeDump(
            chromeBottomReserve: chromeBottomReserve,
            photoBottomY: photoBottomY,
            placement: placement,
            hasTransport: hasBottomTransport,
            hasBand: showsBottomBand,
            measuredTransportHeight: measuredTransport,
            region: region,
            interfaceOrientation: UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }.first?.interfaceOrientation ?? .unknown
        )

        let poster = displayedImageSize
        let movieExtent: CGSize? = {
            guard let surface = trackingSurface else { return nil }
            let native = surface.nativeVideoSize
            guard native.width > 0, native.height > 0 else { return nil }
            return VideoTrackTimeline.displaySize(nativeSize: native, transform: surface.preferredTransform)
        }()
        let usingTrackProjection = frame.videoTracks != nil
            && trackingSurface != nil
            && (movieExtent?.width ?? 0) > 0
            && (movieExtent?.height ?? 0) > 0
            && poster.width > 0 && poster.height > 0
        let faces = LoupeDiagnostic.facesDump(
            posterPx: poster,
            movieExtent: movieExtent,
            editFaces: editFaces.prefix(2).map { ($0.id, $0.rect) },
            displayFaces: displayFaces.prefix(2).map { ($0.id, $0.rect) },
            liveScrubParked: liveScrubParked,
            keyPhotoBranch: diagKeyPhotoBranch,
            usingTrackProjection: usingTrackProjection
        )
        let trigger = diagKeyPhotoBranch ?? LoupeDiagnostic.Trigger.loupeOpen.rawValue

        // A66 — the two rects the developing clip's chrome is built from, hoisted rather than written inline at
        // the call below. They are only meaningful while a clip wears the developing treatment (a first render
        // or an A91 re-development); on anything else there is no chrome to describe and a rect here would be a
        // number inviting a wrong conclusion.
        let renderPicture: CGRect? = wearsDevelopingTreatment ? loupePictureRect(region: region) : nil
        let renderChrome: CGRect? = wearsDevelopingTreatment ? loupeRenderChromeRect(region: region) : nil
        let renderHasLive: Bool? = wearsDevelopingTreatment
            ? (session.latestRenderedFrame[frame.id] != nil) : nil

        let snapshot = LoupeDiagnostic.Snapshot(
            capturedAt: isoFmt.string(from: Date()),
            trigger: trigger,
            screen: LoupeDiagnostic.s(geo.size),
            resolvedScreen: LoupeDiagnostic.s(resolvedScreen(geo.size)),
            threadedSafeArea: LoupeDiagnostic.i(safeArea),
            nestedSafeArea: LoupeDiagnostic.i(diagNestedSafeArea),
            frameRegion: LoupeDiagnostic.r(region),
            aperture: LoupeDiagnostic.s(aperture),
            displayedImageSource: (display != nil ? "original-reobscured" : "persisted-render"),
            displayedImagePixels: LoupeDiagnostic.s(displayedImageSize),
            originalPixels: original.map { LoupeDiagnostic.s(CGSize(width: $0.width, height: $0.height)) },
            persistedRenderPixels: LoupeDiagnostic.s(displayedImageSize),
            aspectFitRect: LoupeDiagnostic.r(fit),
            fitZoom: Double(fitZoom),
            zoom: Double(zoom),
            frameScale: Double(frameScale),
            exitButtonRect: LoupeDiagnostic.r(exitLoupe),
            exitButtonRectRegionLocal: LoupeDiagnostic.r(regionLocal(exitLoupe, region: region)),
            frameChipRect: LoupeDiagnostic.r(chipLoupe),
            frameChipRectRegionLocal: LoupeDiagnostic.r(regionLocal(chipLoupe, region: region)),
            photoLayerRect: LoupeDiagnostic.r(photoLoupe),
            photoLayerRectRegionLocal: LoupeDiagnostic.r(regionLocal(photoLoupe, region: region)),
            loupePictureRect: renderPicture.map { LoupeDiagnostic.r($0) },
            loupeRenderChromeRect: renderChrome.map { LoupeDiagnostic.r($0) },
            loupeRenderHasLiveFrame: renderHasLive,
            frameNumber: frameNumber,
            positionLabel: positionLabel,
            negativeCount: session.negativeFrames.count,
            currentIndex: session.currentIndex,
            constants: [
                "frameRebate": Double(frameRebate),
                "frameGutter": Double(frameGutter),
                "frameHoleHeight": Double(frameHoleHeight),
                "safeEdgeMargin": Double(safeEdgeMargin),
                "chromeControlSize": Double(chromeControlSize),
                "loupeChipGap": Double(loupeChipGap),
                "loupeChipTopInset": Double(loupeChipTopInset),
                "chromeTopPadding": Double(safeArea.top + safeEdgeMargin),
                // A66 — so a reading can check the ring's inset arithmetic without opening the source. The ring
                // is padded by HALF this, which is what makes an edge-to-edge picture put the stroke's outer half
                // exactly on the glass edge rather than past it.
                "renderRingLineWidth": Double(RenderProgressChrome.lineWidth),
                "renderRingLoupeCornerRadius": Double(RenderProgressChrome.loupeCornerRadius)
            ],
            chrome: chrome,
            faces: faces
        )
        let url = LoupeDiagnostic.write(snapshot)
        LoupeTapDiag.log(
            "device-truth \(url != nil ? "wrote" : "FAILED") trigger=\(trigger) live=\(frame.isLivePhoto) transportMeasured=\(transportMeasured) measuredH=\(measuredTransport.map { LoupeTapDiag.f($0) } ?? "nil") photoBottomY=\(LoupeTapDiag.f(photoBottomY)) reserve=\(LoupeTapDiag.f(chromeBottomReserve)) facesEdit=\(faces.editFaces.count) facesDisplay=\(faces.displayFaces.count) sx=\(faces.sx.map { LoupeTapDiag.f($0) } ?? "nil")"
        )
    }
    #endif
}

/// Reports the loupe's EXIT disc frame up to the diagnostic dump (issue #153 item 12) when enabled; a plain
/// identity modifier in release (DEBUG-gated body), so the chrome builder carries no overhead in shipping builds.
private struct LoupeExitFrameReporter: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        content.reportLoupeChromeFrame(.exit, in: LoupeDiagnostic.loupeSpace)
        #else
        content
        #endif
    }
}

/// Reports the loupe's drawn PHOTO layer frame up to the diagnostic dump (issue #153 item 22) when enabled;
/// identity otherwise. Its presence also signals "the picture has laid out" so the dump captures a settled state.
private struct LoupePhotoFrameReporter: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        content.reportLoupeChromeFrame(.photo, in: LoupeDiagnostic.loupeSpace)
        #else
        content
        #endif
    }
}

/// Preference the loupe transport row publishes with its LOCAL rendered height. Lives here (SwiftUI), not in
/// `LightTableLayout` (pure CoreGraphics), so the chrome stack can widen the row's SEAT when the mounted row
/// measures taller than `LoupeTransportRow.height` (AN-T4 A — device dump composed 65 / measured 72.33).
struct LoupeTransportMeasuredHeightKey: PreferenceKey {
    static var defaultValue: CGFloat? { nil }
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}

/// Reports the transport row's LOCAL height so the loupe can widen the row's SEAT (and the Live key-photo
/// prompt's hang above it) when the mounted row exceeds `LoupeChromeStack.transportHeight` (AN-T4 A). It cannot
/// move the row's bottom edge or the picture — both are fixed. Uses local size — not `loupeSpace` — because the
/// transport is a sibling of `trueGlass`. Always on in production; also feeds the DEBUG diagnostic dump.
private struct LoupeTransportFrameReporter: ViewModifier {
    func body(content: Content) -> some View {
        content.background(
            GeometryReader { g in
                #if DEBUG
                Color.clear
                    .preference(key: LoupeTransportMeasuredHeightKey.self, value: g.size.height)
                    .preference(key: LoupeChromeFramePreference.self,
                                value: LoupeDiagnostic.enabled
                                    ? [.transport: CGRect(origin: .zero, size: g.size)]
                                    : [:])
                #else
                Color.clear
                    .preference(key: LoupeTransportMeasuredHeightKey.self, value: g.size.height)
                #endif
            }
        )
    }
}

// MARK: - marker views (SwiftUI; the face-fix overlay rebuilt off the UIKit MarkerAnnotationView)

/// One face marker drawn in the photo's display space. A detected face is a solid outline (white when
/// obscured, green when kept) with an optional caption below; a manual face is a dashed white oval. The
/// stroke counter-scales by the live `zoom` so it holds a constant on-screen width at any zoom — the same
/// constant-screen-size discipline the UIKit annotation layer applied. No colour-coding of actions (the
/// stroke colour is the obscured/kept STATE, mirroring the review screen, never a verdict on a gesture).
private struct MarkerShape: View {
    let face: ReviewFace
    let rect: CGRect
    let selected: Bool
    let zoom: CGFloat
    let caption: String

    var body: some View {
        let lineWidth = (face.source == .manual ? (selected ? 2.5 : 2) : 2) / max(zoom, 0.0001)
        ZStack(alignment: .top) {
            if face.source == .manual {
                Ellipse()
                    .stroke(style: StrokeStyle(lineWidth: lineWidth,
                                               dash: [6 / max(zoom, 0.0001), 4 / max(zoom, 0.0001)]))
                    .foregroundStyle(.white.opacity(selected ? 1 : 0.85))
                    .frame(width: rect.width, height: rect.height)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(lineWidth: lineWidth)
                    .foregroundStyle(face.isHidden ? Color.white.opacity(0.7) : Color.green)
                    .frame(width: rect.width, height: rect.height)
            }
            if !caption.isEmpty {
                // AH27 — show the FULL name with NO ellipsis. The enclosing ZStack is framed to the narrow
                // face box (`rect.width`), so without `.fixedSize()` the caption is clamped to that width and a
                // name like "Lauren" truncates to "L…". `.fixedSize()` lets the pill render at its natural width
                // (there is plenty of room in the loupe); `.lineLimit(1)` keeps it a single line. Mirrors the
                // strip's `StripMarkerLayer` `.fixedSize()` treatment, but at the loupe's full `.caption` size.
                //
                // AI4 — a trailing info glyph marks the score as tappable. The tap is routed by the aperture tap
                // handler (`handlePhotoTap`), which hit-tests a caption band, so the glyph stays purely visual
                // here (markers are `.allowsHitTesting(false)`). Shown only when a score is actually present.
                HStack(spacing: 3) {
                    Text(caption)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if face.similarity != nil {
                        Image(systemName: "info.circle")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .fixedSize()
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.black.opacity(0.45), in: Capsule())
                .scaleEffect(1 / max(zoom, 0.0001))
                .offset(y: rect.height + 12 / max(zoom, 0.0001))
            }
        }
        .frame(width: rect.width, height: rect.height, alignment: .top)
        .position(x: rect.midX, y: rect.midY)
    }
}
/// `EmbeddedVideoPlaybackControls` IS GONE (A59). It and the Live Photo row were two implementations of
/// one control; they are now `LoupeTransportControls`. Play moved into that row from the centre of the
/// picture, which is what fixes A-T50 — a disc in the middle of the frame sat on faces and swallowed the
/// taps meant for them.

/// The kind of marker handle — the move/resize DRAG routing key (item 14) plus, since K31, the DELETE button's
/// frame-report key. Delete never routes a drag (it stays a discrete tap), but its reported rect lets the touch
/// probe hit-test delete taps with a generous target and stop a near-miss from placing a new mask.
enum MarkerHandleKind: Hashable {
    case move, resize, delete
}

/// Reports each rendered handle's frame up to the loupe container, keyed by kind, so the container drag knows
/// where the MOVE and RESIZE handles sit on screen (item 14). The merge unions the per-handle dictionaries; the
/// frames are measured in the loupe's named coordinate space, so they survive the zoom/pan transforms between
/// the container and the glyphs.
private struct HandleFramePreference: PreferenceKey {
    static var defaultValue: [MarkerHandleKind: CGRect] { [:] }
    static func reduce(value: inout [MarkerHandleKind: CGRect], nextValue: () -> [MarkerHandleKind: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The move / resize / delete handle row for the selected MANUAL ellipse — a white circle + black glyph
/// each (no coral, per issue #135). Counter-scaled by the live zoom so the handles hold a constant on-
/// screen size.
///
/// ITEM 14 — THE MOVE/RESIZE HANDLES ARE NO LONGER GESTURE OWNERS. They were `.gesture(DragGesture())`
/// children, which a parent `.highPriorityGesture` STARVES (the known repo gotcha, in reverse) — so Carl's
/// drags did nothing while the rig's taps slipped through. Now they are PURELY VISUAL (`.allowsHitTesting(false)`)
/// and report their on-screen frames via `HandleFramePreference`; the loupe container's own drag reads those
/// frames and, when a drag STARTS inside one, drives the move/resize continuously through the live zoom into
/// image space. DELETE is likewise visual-only: the UIKit `LoupeTapCatcher` is the single tap authority and
/// routes a tap on the reported delete frame to `deleteSelected()` (BUG B — the old descendant `.onTapGesture`
/// double-fired).
private struct MarkerHandles: View {
    let rect: CGRect
    let zoom: CGFloat
    let space: AnyHashable
    /// The photo's on-screen fit rect (fit-local: origin .zero, size fit). BUG A — the handle row is CLAMPED
    /// inside this so it is never clipped by the aperture's `.clipped()`: if it would fall below the photo's
    /// bottom edge it FLIPS to sit ABOVE the mask instead, and it is nudged horizontally to stay on-picture.
    /// Defaults to a huge rect for callers that don't pass it (no clamping) — the loupe always passes the real fit.
    var fitBounds: CGRect = CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)

    private let handleSize: CGFloat = 32
    private let rowGap: CGFloat = 10
    private let bottomGap: CGFloat = 10

    var body: some View {
        let inv = 1 / max(zoom, 0.0001)
        let s = handleSize * inv
        let gap = rowGap * inv
        let pos = rowPosition(inv: inv)
        let centreX = pos.x
        let rowY = pos.y
        HStack(spacing: gap) {
            // BUG B (K16 unification) — ALL THREE handles are now FULLY VISUAL-ONLY (`.allowsHitTesting(false)`).
            // The UIKit `LoupeTapCatcher` is the SINGLE tap authority for the whole loupe photo: it hit-tests the
            // reported delete/move/resize frames FIRST (in priority order) and routes a tap there to delete / a
            // handle no-op, never letting it fall through to place. The delete button's own `.onTapGesture` was
            // REMOVED — it processed the same touch a SECOND time (SwiftUI delete AND catcher place), which is
            // exactly the device double-fire ("delete deletes it, but still creates another"). One tap, one path.
            handle("arrow.up.and.down.and.arrow.left.and.right", size: s)
                .background(frameReporter(.move))
                .allowsHitTesting(false)
            handle("arrow.up.left.and.arrow.down.right", size: s)
                .background(frameReporter(.resize))
                .allowsHitTesting(false)
            handle("trash", size: s)
                .background(frameReporter(.delete))
                .allowsHitTesting(false)
        }
        .position(x: centreX, y: rowY)
    }

    /// The handle-row centre (fit-local): centred UNDER the ellipse by default; FLIPPED above if it would spill
    /// past the photo's bottom edge (BUG A — otherwise the aperture `.clipped()` swallows a row hanging below the
    /// picture, so a selected mask low in the frame showed no toolbar), then clamped inside `fitBounds` on both
    /// axes. Pure math, so the ViewBuilder body stays declarative.
    private func rowPosition(inv: CGFloat) -> CGPoint {
        let rowH = handleSize * inv
        let rowW = (handleSize * 3 + rowGap * 2) * inv
        let belowY = rect.maxY + (bottomGap + handleSize / 2) * inv
        let aboveY = rect.minY - (bottomGap + handleSize / 2) * inv
        let wantBelow = belowY + rowH / 2 <= fitBounds.maxY
        let rawY = wantBelow ? belowY : aboveY
        let y = min(max(rawY, fitBounds.minY + rowH / 2), fitBounds.maxY - rowH / 2)
        let x = min(max(rect.midX, fitBounds.minX + rowW / 2), fitBounds.maxX - rowW / 2)
        return CGPoint(x: x, y: y)
    }

    /// Report this handle's on-screen frame (in the loupe's named space) up to the container via the preference.
    @ViewBuilder
    private func frameReporter(_ kind: MarkerHandleKind) -> some View {
        GeometryReader { g in
            Color.clear.preference(key: HandleFramePreference.self, value: [kind: g.frame(in: .named(space))])
        }
    }

    @ViewBuilder
    private func handle(_ symbol: String, size: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13 * (size / 32), weight: .bold))
            .foregroundStyle(.black)
            .frame(width: size, height: size)
            .background(.white, in: Circle())
            .contentShape(Circle())
    }
}

/// A change fingerprint of one face: its rect + whether it is obscured. Equatable so close() can detect
/// any edit (move/resize/add/remove/toggle) by comparing the ordered list against the seed snapshot.
private struct FaceFingerprint: Equatable {
    let rect: CGRect
    let isHidden: Bool
    init(_ f: ReviewFace) { rect = f.rect; isHidden = f.isHidden }
}

