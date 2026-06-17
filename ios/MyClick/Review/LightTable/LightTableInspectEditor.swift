import SwiftUI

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
struct LightTableInspectEditor: View {
    @ObservedObject var session: LightTableSession
    /// The frame the editor opened on. While in focus mode the loupe-slide pages left/right between photos
    /// (at fit), which advances `session.currentIndex`; the live frame is then resolved from the session by
    /// index (see `frame`), not from this fixed value — so it only seeds the FIRST appearance.
    let initialFrame: LightTableFrame
    /// Label builders, evaluated live against the resolved frame so they stay correct as the user pages.
    let frameNumberFor: (LightTableFrame) -> String
    let positionLabelFor: (LightTableFrame) -> String
    /// The frosted backdrop's live frame — the same `ViewfinderModel.displayImage` the table floats over,
    /// so the loupe's translucency matches the surface it rose from. nil falls back to plain black inside
    /// `FrostedViewfinderBackdrop` (which still beats the old opaque `Color.black`).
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
    /// AH16 — a manual mask id to SELECT when the loupe first seeds (set by a strip Blur placement), so its
    /// dashed outline + move/resize/delete handles show immediately. nil for a plain double-tap open.
    var initialSelection: UUID? = nil
    var onClose: () -> Void
    /// Item I — the loupe's vertical DECISION swipe at fit, consistent with the strip's swipe-up-cut /
    /// swipe-down-keep. A decisive swipe UP asks the host to SHRED the current frame (the strip's 4s undo window);
    /// a decisive swipe DOWN asks it to KEEP the frame onto the drying line. The host performs the keep/cut on
    /// the current frame and advances the loupe (the live `frame` recomputes) or closes it when none remain.
    /// Zoom-out is double-tap only (the earlier swipe-down-to-zoom-out is retracted). Default no-ops so previews
    /// / rigs that don't wire them stay harmless.
    var onKeepCurrent: () -> Void = {}
    var onCutCurrent: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The frame currently shown — resolved LIVE from the session index so loupe-slide paging tracks.
    /// `session.currentIndex` pages the NEGATIVES strip (undecided frames), which is where inspect is
    /// entered from. Falls back to the frame the editor opened on if the index is somehow out of range.
    private var frame: LightTableFrame {
        let f = session.negativeFrames
        if session.currentIndex >= 0, session.currentIndex < f.count { return f[session.currentIndex] }
        return initialFrame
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
    /// A double-tap above this is treated as "zoomed" and animates the photo to fit; at/under it, the
    /// double-tap EXITS the loupe.
    private let doubleTapFitEpsilon: CGFloat = 1.05
    /// The photo zoom a double-tap (from fit) springs INTO, anchored on the tap.
    private let doubleTapZoom: CGFloat = 2.5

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
    @State private var display: CGImage?
    @State private var displayBlurKey: [CGRect] = []
    @State private var selectedFaceId: UUID?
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

    // MARK: marker-drag state (item 14 — the container drag OWNS the handles, so they stop being starved)

    /// The selected face's MOVE and RESIZE handle frames, in the loupe container's coordinate space, reported
    /// up from the rendered handles via `HandleFramePreference`. The container drag reads these to decide, on
    /// its START location, whether a drag grabs a handle (continuous move/resize) or falls through to pan/slide
    /// — the root-cause fix for "a parent highPriorityGesture starves a child drag" (the gotcha in reverse).
    /// `.null` until the selected face renders its handle row.
    @State private var moveHandleRect: CGRect = .null
    @State private var resizeHandleRect: CGRect = .null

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
    /// every layout pass.
    @State private var diagWritten = false
    #endif
    /// Which handle (if any) the in-flight container drag grabbed at its start, and the selected face's rect at
    /// that instant. The drag applies its CUMULATIVE translation to this committed anchor every tick, so the
    /// region follows the finger continuously with no per-tick compounding. nil == the drag is panning/sliding.
    @State private var activeHandle: MarkerHandleKind?
    /// Item I — the live vertical offset of the centre frame while a cut/keep decision swipe is in flight at fit
    /// (the photo lifts toward a cut or drops toward a keep, following the finger). 0 at rest; released past the
    /// commit threshold fires the decision, otherwise springs back to 0.
    @State private var decisionDrag: CGFloat = 0
    /// AH10 — whether the swipe has crossed the commit threshold (the off-screen laser/line). Latches so the
    /// "crossing" haptic fires exactly once per crossing; clears when the finger drags back inside the threshold.
    @State private var decisionCrossed = false
    /// The continuous Core Haptics engine for the handle move/resize buzz (item 12). Lazy + fail-silent on a
    /// device without haptics AND on the simulator (every verb no-ops), so the editor never special-cases either.
    @State private var handleHaptics: CutHapticsDriving = CutHapticsEngine()
    @State private var handleDragAnchorRect: CGRect = .zero
    /// AH28 — has the touch-down grab buzz already fired for the CURRENT finger-down? The scoped touch-down
    /// detector (`handleGrabBuzzGesture`) sets this so the buzz fires exactly once per touch; cleared on lift.
    @State private var handleGrabBuzzed = false
    /// AH28 — did the touch-DOWN detector (not the 6pt drag) deliver the grab haptic this gesture? When true,
    /// `beginHandleDrag` skips its own grab tap/buzz so the two don't double up; reset when the grab ends.
    @State private var handleGrabHapticFired = false

    /// AH26 — the in-flight CUT shred on the loupe's decision swipe. When a swipe-up commits a cut, the current
    /// photo is fed UP through the laser curtain and disintegrates into kerf shreds — the SAME `LaserCurtainCut`
    /// the strip plays — instead of the photo sliding off as one piece. `render` is the snapshot the strips are
    /// cut from (cropped ONCE into `strips` when the shred mounts, never per tick); `progress` animates 0 → 1 as
    /// the plate feeds through and the shreds fly off the screen top. nil when no cut is in flight; the live
    /// centre frame is hidden while it is non-nil so nothing intact is left behind. The `keepFlying` flag below is
    /// the keep counterpart (no snapshot needed — the live plate itself shrinks-and-flies toward the drying line).
    @State private var decisionShred: DecisionShred?
    /// AH26 — true while a KEEP is flying the photo down toward the (off-screen) drying line. Drives the centre
    /// frame's shrink-and-descend (the strip's keep choreography), cleared when the next frame heals in.
    @State private var keepFlying = false

    /// An in-flight loupe CUT shred (AH26): the snapshot the strips were cut from + the precomputed kerf shred
    /// crops + the feed progress. Mirrors `LightTableView.ShredState` but lives on the loupe surface.
    ///
    /// `progress` is HAND-DRIVEN during the up-swipe — set every tick to the geometric `feedFraction`, so the
    /// photo feeds through the laser in place AS YOU DRAG and reverses (heals) if you pull back. `releasing`
    /// flips true only on the committed release leg, when the remainder animates to 1 (and the empty-band
    /// cutoff applies); while it is false the `LaserCurtainCut` stays byte-identically reversible (the strip's
    /// magic-reversible contract).
    private struct DecisionShred {
        let render: CGImage
        let strips: [CGImage?]
        var progress: Double
        var releasing: Bool = false
    }

    // The SAME obscurer + reverse-detector the review tray uses.
    private let obscurer: ImageObscuring = SegmentationObscurer()
    private let manualCapture = ManualFaceCapture()

    /// Editing is only possible once the original decrypted. Without it there is nothing to re-obscure
    /// against, so markers render for context but do not accept taps/handles (fail-loud, not fake).
    private var editable: Bool { original != nil }

    /// The blur rects (hidden faces) — the obscurer input, and the change key for the display cache.
    private var blurRects: [CGRect] { editFaces.filter { $0.isHidden }.map { $0.rect } }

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
    private var displayedImage: CGImage {
        display ?? frame.render ?? (try? session.render(of: frame.id)) ?? frame.thumbnail
    }
    private var displayedImageSize: CGSize {
        CGSize(width: displayedImage.width, height: displayedImage.height)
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
                // FROSTED BACKDROP — never opaque black. The ONLY thing that lays out in the phantom space: it
                // fills edge-to-edge behind the inset frame (`geo.size` on device is the inflated width, but the
                // backdrop is a plain fill, so a too-wide fill behind the centred container is harmless — it just
                // over-paints into the off-glass margin the screen never shows). It shows AROUND the frame (the
                // safe-edge margins + during the entry grow / exit / dismiss), dimming toward clear as a dismiss
                // develops so the table behind reads as rising back up.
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
            }
        }
        .ignoresSafeArea()
        .onAppear {
            seed()
            growIn()
            // Seed the host's loupe-zoom mirror so its pill surface is correct from the first frame (a fresh
            // loupe opens at fit). Subsequent zoom changes flow through `.onChange(of: zoom)` below.
            loupeZoomBinding?.wrappedValue = zoom
        }
        // Mirror the live photo zoom UP to the host so its floating-tool-pill surface flips between
        // `.loupeAtFit` and `.loupeZoomed`. A no-op for non-host callers (binding nil).
        .onChange(of: zoom) { _, new in loupeZoomBinding?.wrappedValue = new }
        // Loupe-slide paging swaps `frame` (a new id). Re-seed the working copy + decrypt the new original
        // for the frame now centred. The previous frame's pending edit was persisted in `commitSlide`
        // BEFORE the index advanced, so this only ever seeds a clean new frame.
        .onChange(of: frame.id) { _, _ in seed() }
        // AH22 — keep the handle-buzz player WARM while a manual mask is selected (a drag always follows a
        // selection), and tear it down when nothing editable is selected, so the buzz fires on the first
        // millimetre and ends instantly with no cold-start / trailing.
        .onChange(of: selectedFaceId) { _, _ in refreshHandleHapticWarmth() }
        // "Who is this?" correction (item 52 — the live-surface teach flow). Tapping an obscured face opens this
        // dialog of EXISTING roster members (never an "add new person" entry — the never-mint guarantee, §4.7).
        // Picking a member un-blurs the face here and teaches their profile (quality-gated, against the in-memory
        // original); "Show anyway" reveals it without identifying (the old toggle). A plain list of names matches
        // the review screen's minimal style — the SAME dialog `ReviewView` shows, now on the live surface.
        .confirmationDialog("Who is this?",
                            isPresented: Binding(get: { whoIsThisFaceId != nil },
                                                 set: { if !$0 { whoIsThisFaceId = nil } }),
                            titleVisibility: .visible) {
            ForEach(session.rosterMembers(), id: \.id) { member in
                // AH21 — the member the face is CURRENTLY identified as is MARKED ("(identified)"), so the menu
                // shows you its current identity, not just the bare list. Stable per-member id for the rig.
                let isCurrent = (whoIsThisCurrentName == member.name)
                Button(isCurrent ? "\(member.name)  (identified)" : member.name) {
                    identify(faceId: whoIsThisFaceId, asPersonID: member.id)
                }
                .accessibilityIdentifier("who-is-this-member-\(member.id.uuidString)")
            }
            // AH21 — "Show anyway" becomes a deliberate Blur / Unblur, so blurring/revealing happens THROUGH the
            // menu (a stray tap never flips it): Unblur reveals a hidden face, Blur re-hides a revealed one.
            Button((whoIsThisFace?.isHidden ?? true) ? "Unblur" : "Blur") {
                if let id = whoIsThisFaceId { toggleDetected(id: id) }
                whoIsThisFaceId = nil
            }
            .accessibilityIdentifier("who-is-this-blur-toggle")
            Button("Cancel", role: .cancel) { whoIsThisFaceId = nil }
                .accessibilityIdentifier("who-is-this-cancel")
        } message: {
            if let name = whoIsThisCurrentName {
                Text("Identified as \(name). Pick a different name, or blur / unblur.")
            } else {
                Text("Identify this person, or unblur to reveal them.")
            }
        }
        // Quiet, honest note when a correction did not fully land (§4.7 / spec §14 — never silently swallowed):
        // too poor to teach, face not confirmed (then it also stayed blurred), or a storage failure (named as
        // exactly that — fail loud, house rule). Identical copy to `ReviewView`.
        .alert(correctionNote?.title ?? "",
               isPresented: Binding(get: { correctionNote != nil },
                                    set: { if !$0 { correctionNote = nil } })) {
            Button("OK") { correctionNote = nil }
        } message: {
            Text(correctionNote?.message ?? "")
        }
    }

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

            // AH26 — THE CUT COMB (the strip's `LaserCurtainCut`), mounted as a SIBLING of the reel — NOT inside
            // it — so its flying kerf shreds escape the reel's `.clipped()` frame and lift off the TRUE screen top,
            // exactly as the strip mounts `cutLayer` as a top-level sibling rather than a plate overlay. Present
            // only while a cut is in flight; the reel's live centre frame is hidden meanwhile (the shred gate).
            cutCombOverlay(region: region)

            // Chrome: the close control is pinned in the safe area; the reset-to-fit control floats trailing only
            // while the photo is zoomed. Both ride above the frame, trailing-aligned against the TRUE glass width
            // (the chrome HStack's `Spacer()` now runs to `screen.width`, not the phantom geo width).
            chrome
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
        }
        #if DEBUG
        // DEVICE-TRUTH DUMP (issue #153 items 22 / 12 / 25). Capture this nested GeometryReader's OWN safe-area
        // reading (the hypothesis: it diverges from the threaded `safeArea` on device), collect the chrome element
        // frames the loupe reports IN THE TRUE-GLASS SPACE, and write the one-shot JSON dump after the original
        // decrypts + the first layout settles. All gated on the launch arg inside the helpers — no-op in normal
        // builds.
        .onAppear { if LoupeDiagnostic.enabled { diagNestedSafeArea = geo.safeAreaInsets } }
        .onChange(of: geo.safeAreaInsets) { _, new in if LoupeDiagnostic.enabled { diagNestedSafeArea = new } }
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
        // GESTURE EXCLUSIVITY. A full-screen hit shape under a high-priority gesture set means the container owns
        // EVERY touch — nothing leaks to the strip's pan/hit-band underneath while the loupe is up. The host also
        // stops mounting the strip's gesture while `inspecting != nil`, so this is belt-and-braces.
        //
        // ONE drag gesture (not two): the slide and the pan are the SAME one-finger drag, branched on the live
        // `zoom` inside the handler (at fit -> loupe-slide; zoomed -> pan). A single drag combined SIMULTANEOUSLY
        // with the magnify keeps pinch + drag both alive; the double-tap is independent so it always resolves.
        .contentShape(Rectangle())
        // The gestures map screen-space touches into the aperture against the TRUE glass (item 22), so the
        // pinch/tap anchor lands where the finger actually is.
        .highPriorityGesture(dragAndPinchGesture(screen: screen, region: region))
        .highPriorityGesture(doubleTapGesture(screen: screen, region: region))
        // AH28 — the touch-DOWN grab buzz, SIMULTANEOUS (never high-priority) so it observes touch-downs WITHOUT
        // consuming them. The reverted version put a `minimumDistance: 0` drag into the HIGH-PRIORITY set, where it
        // claimed every touch-down and starved all loupe taps (markers, chrome, place/select). A simultaneous
        // gesture cannot do that — it runs ALONGSIDE the descendant taps, so they still fire — and the buzz is
        // gated by HIT-TEST (`handleHit`) to the selected mask's handles, inert everywhere else.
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
    /// ITEM 16 — OPAQUE BLACK FILM BETWEEN PHOTOS. The frame and its neighbours sit on a single OPAQUE BLACK
    /// FILM RIBBON spanning the whole reel, wide enough to cover the inter-frame gutters so the band between
    /// photos is continuous black film, never transparent to the frosted backdrop. The ribbon fills ONLY the
    /// picture band (between the rebates) — it must NOT sit behind the perforation rows, or the rebate's
    /// punched sprocket holes would reveal black instead of the backdrop (the `NegativeTrimFrame` warns of
    /// exactly this). The per-frame rebate rows draw their own punched black and line up across the slide, so
    /// the perforations stay continuous; the ribbon only joins the gutters between pictures into one solid
    /// film. It rides the same `slide`/`frameScale` as the frames so it tracks them exactly.
    @ViewBuilder
    private func frameReel(in size: CGSize) -> some View {
        let step = size.width + neighbourGap
        let slidingAtFit = !dismissing && zoom <= fitZoom + 0.001
        ZStack {
            // The continuous black film ribbon — three region-widths laid edge-to-edge so the centre frame and
            // both neighbours rest on solid black film with the gutters between them filled. ITEM 13: inset
            // vertically by `interFrameBandInset` (the perforation row's INNER edge), not by the full rebate, so
            // the inter-frame black reaches all the way UP TO the sprocket holes — matching the external strip,
            // where the black runs to the perforations — instead of stopping at the rebate inset and leaving a
            // transparent gap in the rebate region between frames. It stops flush against the holes (never
            // behind them, so they still reveal the backdrop). Only mounted while a slide can reveal a neighbour.
            if slidingAtFit {
                Rectangle()
                    .fill(Color(white: 0.04))
                    .frame(width: size.width * 3 + neighbourGap * 2,
                           height: max(0, size.height - interFrameBandInset * 2))
                    .offset(x: slide)
            }
            if slidingAtFit {
                // Neighbours only matter at fit, where the slide can reveal them.
                if let prev = neighbour(at: session.currentIndex - 1) {
                    staticFrame(prev, in: size)
                        .offset(x: -step + slide)
                }
                if let next = neighbour(at: session.currentIndex + 1) {
                    staticFrame(next, in: size)
                        .offset(x: step + slide)
                }
            }
            // The live centre frame — HIDDEN while a cut shred is in flight (AH26), so nothing intact is left
            // behind the disintegrating comb (exactly the strip's shred gate). While a KEEP is flying it SHRINKS
            // (~0.70) and rides the descent, the strip's keep choreography (a kept negative shrinks toward the
            // line). `decisionDrag` carries the live finger-follow during the swipe AND the keep's fly-down.
            // The CUT comb itself is NOT mounted here — it is a sibling of the reel in `trueGlass` so its flying
            // shreds escape this `.clipped()` reel frame and lift off the true screen top (see `cutCombOverlay`).
            if decisionShred == nil {
                centreFrame(in: size)
                    // AH26 — a KEEP shrinks the photo toward the off-screen drying line PROGRESSIVELY as the
                    // finger pulls down (not a release-time jump), reaching the strip's ~0.70 at the commit point
                    // and held there through the fly-down (`keepFlying`). A cut never gets here (its frame is the
                    // hidden plate behind the live shred overlay).
                    .scaleEffect(keepDecisionScale(in: size), anchor: .center)
                    .offset(x: slide)
                    .offset(y: decisionDrag)        // item I: drops toward a keep (a cut feeds in place, no offset)
            }
        }
        .frame(width: size.width, height: size.height)
        // Clip the over-wide ribbon (and the peeking neighbours) to the region so the only black that shows is
        // the film under the picture window, and the rebate sprocket holes still reveal the backdrop.
        .clipped()
        // The whole reel grows in on entry and shrinks on dismiss/exit, anchored centre.
        .scaleEffect(frameScale, anchor: .center)
    }

    /// AH26 — THE CUT COMB OVERLAY. The strip's `LaserCurtainCut` adapted to the loupe's full-screen region,
    /// mounted as a SIBLING of the reel (in `trueGlass`) so its flying kerf shreds are NOT clipped by the reel's
    /// `.clipped()` frame and lift off the TRUE screen top — exactly how the strip mounts `cutLayer` as a
    /// top-level sibling rather than a plate overlay.
    ///
    /// GEOMETRY ADAPTED TO THE LOUPE. The strip's plate is small (320×444) inside an ~852-tall screen, so its beam
    /// sits in the empty gap ABOVE the resting picture and the comb flies into that headroom. The loupe picture
    /// FILLS the region — there is no headroom — so the beam is placed at the region's TOP EDGE
    /// (`beamYLocal = -height/2`): at progress 0 the intact picture is exactly CENTRED (no jump on mount — it sits
    /// where the now-hidden `centreFrame` was), and as `progress` climbs the picture feeds UP through the beam at
    /// the top, peeling into the 13 kerf shreds that lift off past the screen top. The `extraLift` over-travel
    /// (520pt) carries them clear; nothing clips them now that the overlay is the reel's sibling. The shreds are
    /// cropped ONCE in `performLoupeCut`; this only positions + drives them.
    @ViewBuilder
    private func cutCombOverlay(region: CGRect) -> some View {
        if let shred = decisionShred {
            LaserCurtainCut(strips: shred.strips,
                            shredRects: Kerf.shredRects(plateWidth: region.size.width, plateHeight: region.size.height,
                                                        beamCount: cutBeamCount, edgeInset: cutBeamEdgeInset,
                                                        kerfWidth: cutKerfWidth),
                            render: shred.render,
                            plateSize: region.size,
                            // Beam at the region's TOP edge so the full-bleed picture starts CENTRED at progress 0
                            // (no mount jump) and feeds up through the beam from there.
                            beamYLocal: -region.size.height / 2,
                            progress: shred.progress,
                            rebate: 0,                 // the loupe snapshot is the bare photo, no film rebate
                            releasing: shred.releasing, // false while the finger drives the feed (reversible), true on the release leg
                            reduceMotion: reduceMotion)
                .frame(width: region.size.width, height: region.size.height)
                // Match the reel's entry/dismiss scale so a cut committed mid-grow/dismiss stays registered with
                // the picture it replaced.
                .scaleEffect(frameScale, anchor: .center)
                .position(x: region.midX, y: region.midY)
                .allowsHitTesting(false)
        }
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
        NegativeTrimFrame(frameNumber: frameNumber, positionLabel: positionLabel,
                          chipAlignment: .topTrailing, chipTopInset: loupeChipTopInset) {
            // The picture aperture — the image well between the rebates and inside the gutter. The photo
            // zooms/pans WITHIN this, clipped to it: the frame stays put, only the picture moves.
            GeometryReader { ap in
                // The aspect-fit rect of the photo inside the aperture at fit — the marker basis and the
                // pan-clamp basis. Measured against the ONE honest size (`displayedImageSize`).
                let fit = aspectFitRect(imageSize: displayedImageSize, in: ap.size)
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
                        // DEVICE-TRUTH DUMP (issue #153 item 22). Report the photo layer's ACTUAL on-screen extent
                        // so the dump can compare what the picture really occupies against what `aspectFitRect`
                        // predicts — the horizontal-overflow lie made concrete. No-op in normal builds.
                        .modifier(LoupePhotoFrameReporter())
                    // The SwiftUI marker layer, in the photo's display space. Interactive only once the
                    // original is in hand (fail-loud on decrypt — no fake editor).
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
                .frame(width: ap.size.width, height: ap.size.height)
                // THE PHOTO ZOOM/PAN. Anchored at the pinch point so the zoom grows AROUND it; the offset
                // pans the zoomed photo. The FRAME does not carry this — only the aperture content does.
                .scaleEffect(zoom, anchor: pinchAnchor)
                .offset(pan)
                // Clip to the aperture so the zoomed photo never spills onto the film rebate / gutter — the
                // picture zooms INSIDE the static frame's window, exactly as a real loupe over a negative.
                .frame(width: ap.size.width, height: ap.size.height)
                .clipped()
                // Tap routing for face-fix lives on the aperture content, NOT the whole frame, so a tap in
                // the film rebate never adds a face. It is a descendant gesture and only fires when the
                // zoom/pan/double-tap above it don't claim the touch (a stationary tap). The tap location is
                // in aperture space; `handlePhotoTap` un-projects the live zoom/pan to reach image pixels.
                .contentShape(Rectangle())
                .onTapGesture { location in handlePhotoTap(location, fit: fit, aperture: ap.size) }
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
        let f = session.negativeFrames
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
    @ViewBuilder
    private func markerLayer(fit: CGRect) -> some View {
        let imageSize = displayedImageSize
        ZStack(alignment: .topLeading) {
            ForEach(editFaces) { face in
                let r = displayRect(face.rect, imageSize: imageSize, fit: fit)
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
                              onDelete: { deleteSelected() })
            }
        }
        // The layer's frame IS the aspect-fit photo rect. `aspectFitRect` centres the photo inside the
        // aperture, and a `.frame(fit.width x fit.height)` is centred in that same aperture by default — so
        // the two coincide and the marker positions (`displayRect` returns fit-LOCAL coords) land on their
        // faces with no extra offset. (An `.offset(fit.minX, fit.minY)` here would DOUBLE-shift off centre.)
        .frame(width: fit.width, height: fit.height)
    }

    private var selectedFace: ReviewFace? { editFaces.first { $0.id == selectedFaceId } }

    /// The detected face the "Who is this?" menu is open over (AH21), and the name it is CURRENTLY identified as
    /// (a recognised match), or nil if it isn't identified yet. Drives the menu's "(identified)" mark + message.
    private var whoIsThisFace: ReviewFace? { editFaces.first { $0.id == whoIsThisFaceId } }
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
        (face.source == .detected && face.isMatch && !face.name.isEmpty) ? face.name : ""
    }

    // MARK: chrome

    @ViewBuilder
    private var chrome: some View {
        VStack {
            HStack {
                // Reset-to-fit, only while the photo is zoomed past fit. Top-LEADING (the persistent exit
                // owns top-right now); never tucks under the Dynamic Island.
                if zoom > doubleTapFitEpsilon {
                    Button { animateToFit() } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(width: 46, height: 46)
                            .background(.black.opacity(0.5), in: Circle())
                            .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1))
                    }
                }
                Spacer()
                // THE PERSISTENT EXIT (issue #153 item 15 + item 12) — a WHITE xmark pinned TOP-RIGHT, always
                // present at ANY zoom level. It exits through the SAME close path as a double-tap-at-fit
                // (`close()` → persist-then-dismiss), instantly from any zoom — a guaranteed escape that never
                // depends on a gesture landing. Double-tap semantics (item 15) are untouched; this is ADDITIVE.
                //
                // ITEM 12 — UNMISSABLE ON DEVICE. Carl couldn't see the exit on his iPhone 17 Pro: the previous
                // glyph was a bare white xmark with only a faint shadow, illegible the moment it sat over a
                // bright part of the photo (a portrait fills nearly the whole picture window, so the top-right
                // corner is photo, not black rebate). It now rides a subtle DARK TRANSLUCENT FROSTED disc — an
                // `.ultraThinMaterial` circle dimmed toward dark, NEVER opaque black (the frosted-backdrop rule)
                // and accent-free (no coral / no colour-coding) — exactly matching the reset-to-fit control's
                // weight, so it has guaranteed contrast on ANY photo while staying quiet. Same hit area.
                Button { close() } label: {
                    Image(systemName: "xmark")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        // ONE corner constant for the disc's hit area (item 25 — the corner recomposed as one
                        // piece): `chromeControlSize` is the SAME value `loupeChipTopInset` drops the frame chip
                        // by, so the disc and the chip are geometrically tied — move one, the other follows.
                        .frame(width: chromeControlSize, height: chromeControlSize)   // generous hit area
                        // Frosted disc dimmed toward dark — guaranteed contrast for the white glyph on ANY
                        // photo, never opaque black, no accent colour. Same weight as the reset-to-fit control.
                        .background(.ultraThinMaterial, in: Circle())
                        .background(.black.opacity(0.28), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))
                        .contentShape(Circle())
                }
                .accessibilityLabel("Close")
                // DEVICE-TRUTH DUMP (issue #153 item 12). Report the exit disc's resolved on-screen frame so the
                // dump records whether it rendered at all and where. No-op in normal builds.
                .modifier(LoupeExitFrameReporter())
            }
            // THE TOP-RIGHT CORNER IS ONE PIECE (issue #153 item 22 + 25). Now that the loupe lays out against the
            // TRUE glass width, the trailing-aligned exit disc seats INSIDE the real right edge (it ran off it
            // before, when the inflated width pushed the trailing edge ~181pt past the glass). The disc sits
            // `chromeCornerInset` in from the trailing edge; the frame chip — top-trailing inside `NegativeTrimFrame`
            // — is dropped below it by `loupeChipTopInset`, so the two stack in the same corner without overlapping.
            // One horizontal inset constant pins where the corner lives.
            .padding(.horizontal, chromeCornerInset)
            // THE CHROME RIDES THE SAME INSETS AS THE FILM (wave-4 item 13 / rig S2 caveat). The chrome `VStack`
            // sits in the loupe's container, which `.ignoresSafeArea()` — so a raw `.padding(.top, 6)` put the
            // xmark's upper half UNDER the system status bar (a tap at the glyph centre hit the battery/wifi
            // cluster). Pad from the REAL safe top (the same `safeArea.top` the film's top rebate now clears),
            // plus the film's `safeEdgeMargin`, so the WHOLE 46pt hit area lands below the status bar, sitting just
            // inside the film's top rebate region. Visual spec otherwise unchanged: the quiet-white glyph still
            // reads as part of the top rebate, the close path is the same.
            .padding(.top, safeArea.top + safeEdgeMargin)
            Spacer()
        }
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
    ///         rubber-bands at the ends. A clearly-vertical drag at fit is ignored.
    ///       * ZOOMED -> a PAN of the photo, clamped to content so it can't be dragged off its own edges.
    private func dragAndPinchGesture(screen: CGSize, region: CGRect) -> some Gesture {
        let aperture = apertureSize(in: region.size)
        // `MagnifyGesture` (iOS 17+) reports `startAnchor` — the pinch's centroid as a UnitPoint in the
        // gesture view's (the full-screen container's) space — so we can anchor the photo zoom AT the pinch
        // point (the spec's anchored zoom), not the centre. `magnification` is the scalar (1 at the start).
        let magnify = MagnifyGesture()
            .onChanged { value in
                if reduceMotion { return }   // RM: zoom is a discrete double-tap action, not a live pinch
                let raw = committedZoom * value.magnification
                if raw >= fitZoom {
                    // ABOVE FIT — zoom the PHOTO inside the static aperture, anchored at the pinch point. The
                    // anchor is in the CONTAINER's (full-screen) unit space; map it into the APERTURE's unit
                    // space through the region origin so the zoom grows around the real pinch point.
                    frameScale = frameFitScale
                    pinchAnchor = apertureAnchor(fromScreen: value.startAnchor, screen: screen, region: region, aperture: aperture)
                    zoom = InspectClamp.clampedZoom(raw, fitZoom: fitZoom, maxZoom: maxPhotoZoom)
                    clampPan(aperture: aperture)
                } else {
                    // BELOW FIT — the whole FRAME dismisses. Map the residual pinch (raw < 1) onto the frame
                    // scale, floored so the frame doesn't vanish under the finger. The photo stays at fit and
                    // the dismiss shrinks toward centre (where the small in-strip plate lives).
                    zoom = fitZoom
                    pinchAnchor = .center
                    frameScale = InspectClamp.dismissFrameScale(raw, floor: frameDismissFloor, fitScale: frameFitScale)
                }
            }
            .onEnded { value in
                if reduceMotion { return }
                let raw = committedZoom * value.magnification
                if raw >= fitZoom {
                    committedZoom = InspectClamp.clampedZoom(raw, fitZoom: fitZoom, maxZoom: maxPhotoZoom)
                    zoom = committedZoom
                    frameScale = frameFitScale
                    clampPan(aperture: aperture)
                } else if InspectClamp.dismissShouldExit(raw, releaseThreshold: frameDismissReleaseThreshold) {
                    exitFromDismiss()           // pulled most of the way closed -> exit to the table
                } else {
                    springToFullFrame()         // released short of the dismiss threshold -> back to full
                }
            }

        // AH28's zero-distance TOUCH-DOWN GRAB was REMOVED (it caused a critical regression). As a
        // `minimumDistance: 0` member of this HIGH-PRIORITY gesture set on the full-screen container, it claimed
        // every touch-down the instant a finger landed and STARVED all descendant taps — face-marker menus, the
        // close / reset chrome buttons, and manual-mask place/select all went dead. The grab buzz fires from the
        // 6pt `drag` below instead (its `onChanged` calls `beginHandleDrag` on the first tick that lands on a
        // handle), which is the prior behaviour; re-doing the earlier buzz WITHOUT eating taps is a separate change.
        let drag = DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.loupeSpace))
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
                if zoom > fitZoom + 0.001 {
                    // ZOOMED -> pan the photo (clamped).
                    pan = CGSize(width: committedPan.width + value.translation.width,
                                 height: committedPan.height + value.translation.height)
                    clampPan(aperture: aperture)
                } else if !dismissing {
                    // AT FIT -> HORIZONTAL is the loupe-slide; VERTICAL is the cut/keep decision swipe (item I).
                    // One axis at a time: whichever dominates this tick owns the gesture and the other resets,
                    // so the frame never slides and lifts at once.
                    if abs(value.translation.height) > abs(value.translation.width) {
                        decisionDrag = value.translation.height   // up toward a cut, down toward a keep
                        slide = 0
                        // AH26 — UP feeds the photo THROUGH the laser LIVE (the strip's reversible feed): the
                        // shred mounts once and its fed-through `progress` tracks the finger, so the picture
                        // disintegrates in place as you pull and rejoins if you pull back — it does NOT slide off
                        // as one piece. DOWN is the keep shrink-and-descend (the centre frame, scaled by
                        // `keepDecisionScale`), so any cut shred from an up-then-down reversal is dropped here.
                        if decisionDrag < 0 {
                            driveLoupeCutFeed(region: region.size)
                        } else {
                            cancelLoupeCutFeed()
                        }
                        // AH10 — fire the "crossing the laser/line" haptic ONCE as the swipe passes the commit
                        // point (where the shred laser / drying line would be, off-screen). Up = the shred-laser
                        // feel (rigid); down = the line-clip feel (soft). Re-arms if the finger drags back inside.
                        let crossPoint = region.size.height * decisionCommitFraction
                        if abs(decisionDrag) >= crossPoint {
                            if !decisionCrossed {
                                decisionCrossed = true
                                if decisionDrag < 0 { Haptics.cutTear() } else { Haptics.keepLanded() }
                            }
                        } else {
                            decisionCrossed = false
                        }
                    } else {
                        slide = rubberBanded(value.translation.width)
                        decisionDrag = 0
                        decisionCrossed = false
                        cancelLoupeCutFeed()          // a horizontal slide is never a cut — drop any in-flight feed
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
                if zoom > fitZoom + 0.001 {
                    committedPan = pan
                } else if !dismissing {
                    // VERTICAL release at fit -> the cut/keep decision (item I): up past the threshold cuts, down
                    // past it keeps; short of it the frame springs back. Decided on the FINAL translation's
                    // dominant axis so a diagonal commits the way it ended.
                    if abs(value.translation.height) > abs(value.translation.width) {
                        let commitV = region.size.height * decisionCommitFraction
                        if value.translation.height <= -commitV {
                            commitDecision(.cut, region: region.size)   // finish feeding the LIVE shred to 1
                        } else if value.translation.height >= commitV {
                            commitDecision(.keep, region: region.size)
                        } else {
                            snapDecisionBack()                          // heals the in-flight cut feed back to 0
                        }
                        return
                    }
                    let commit = region.size.width * slideCommitFraction
                    if value.translation.width <= -commit, neighbour(at: session.currentIndex + 1) != nil {
                        commitSlide(direction: 1, in: region.size)
                    } else if value.translation.width >= commit, neighbour(at: session.currentIndex - 1) != nil {
                        commitSlide(direction: -1, in: region.size)
                    } else {
                        snapSlideBack()
                    }
                }
            }

        // ONE drag combined SIMULTANEOUSLY with the magnify keeps pinch + drag both alive; a STATIONARY tap (no
        // 6pt travel) never engages this high-priority set, so it falls through to the descendant taps — face
        // markers, the chrome close / reset buttons, and manual-mask place/select.
        return magnify.simultaneously(with: drag)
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
                guard !handleGrabBuzzed else { return }   // once per finger-down
                handleGrabBuzzed = true
                guard editable, let sel = selectedFace, sel.source == .manual,
                      handleHit(at: value.startLocation) != nil else { return }
                // The crisp grab confirm + the continuous buzz, on touch-DOWN. The warm player (kept primed while
                // a manual mask is selected — AH22) means `start` ramps with no spin-up.
                Haptics.tap()
                handleHaptics.start(intensity: 0.85, sharpness: 0.5)
                handleGrabHapticFired = true
            }
            .onEnded { _ in
                handleGrabBuzzed = false
                // If the 6pt container drag took over (a real move/resize), its `endHandleDrag` silences the buzz.
                // If the finger lifted with NO drag (a bare tap on a move/resize glyph), silence it here so the
                // continuous buzz never outlives the touch.
                if activeHandle == nil {
                    handleHaptics.update(intensity: 0, sharpness: 0)
                    handleGrabHapticFired = false
                }
            }
    }

    // MARK: the vertical cut/keep decision swipe (item I — consistent with the strip)

    /// How far (as a fraction of the frame region's height) the vertical swipe must travel before it commits a
    /// cut or keep. ~22% — a deliberate flick, clear of an accidental nudge while inspecting.
    private let decisionCommitFraction: CGFloat = 0.22

    private enum Decision { case keep, cut }

    // MARK: AH26 — the loupe decision reproduces the STRIP's cut/keep choreography

    /// The laser-cut kerf geometry for the loupe shred — mirrors `LightTableView`'s private cut constants
    /// (`laserDotCount` / `laserBeamEdgeInset` / `laserKerfWidth = laserDotRadius * 2`) so the loupe's
    /// disintegration reads identically to the strip's: 12 edge-inset beams cut 13 physically-narrower kerf
    /// shreds. Duplicated rather than shared because the strip's constants are `private` to that view and these
    /// are cut-FEEL tuning, not a cross-surface contract. `decisionCutDuration` is the release-leg span the feed
    /// animates 0 → 1 over (a touch slower than the snap so the shreds read as they fly off).
    private let cutBeamCount = 12
    private let cutBeamEdgeInset: CGFloat = 16
    private let cutKerfWidth: CGFloat = 10            // == the strip's laserDotRadius (5) * 2
    private let decisionCutDuration: Double = 0.5
    private let decisionKeepDuration: Double = 0.34

    /// Fire the decision on the current frame (AH26 — REPRODUCING the strip's animation, not a plain slide-off).
    /// A CUT finishes feeding the photo UP through the laser curtain to full disintegration (the live shred the
    /// drag was already driving — see `finishLoupeCut`); a KEEP shrinks the photo and flies it DOWN toward the
    /// (off-screen) drying line, then the next frame heals in. The strip / dotted laser / line are off-screen
    /// because we are zoomed into the loupe, but the MOTION is the strip's own — the negative is consumed by the
    /// laser (cut) or carried to the line (keep), never just snapped off as one rigid piece. Reduce Motion takes
    /// the quick fade/slide path (`LaserCurtainCut` itself cross-fades under RM; the keep just drops).
    private func commitDecision(_ kind: Decision, region: CGSize) {
        decisionCrossed = false
        switch kind {
        case .cut:  finishLoupeCut(region: region)
        case .keep: performLoupeKeep(region: region)
        }
    }

    /// AH26 — the live KEEP scale. As the finger pulls DOWN the centre frame shrinks PROGRESSIVELY toward the
    /// strip's ~0.70 (the kept-negative size on the drying line), reached at the commit point and held through
    /// the fly-down (`keepFlying`). Returns 1 for everything else (resting, sliding, or an up-swipe cut — whose
    /// frame is the hidden plate behind the shred overlay). Pure function of `decisionDrag` so the shrink tracks
    /// the finger with no extra state.
    private func keepDecisionScale(in size: CGSize) -> CGFloat {
        if keepFlying { return 0.70 }
        guard decisionShred == nil, decisionDrag > 0, size.height > 0 else { return 1 }
        let commit = size.height * decisionCommitFraction
        let p = min(max(decisionDrag / commit, 0), 1)        // 0 at rest → 1 at the commit point
        return 1 - 0.30 * p                                  // 1.0 → 0.70 as it descends toward the line
    }

    /// AH26 — mount the loupe CUT shred ONCE (idempotent). Snapshots the obscured photo and crops it a SINGLE
    /// time into the 13 kerf shreds, then mounts the `LaserCurtainCut` overlay at progress 0 with NO animation —
    /// an intact, at-rest baseline paint exactly where the (now-hidden) centre frame was, so there is no jump on
    /// mount and the live feed has a baseline to interpolate from. The crop is the only heavy work and it happens
    /// here, on the first upward tick, never per tick.
    private func ensureCutShredMounted(region: CGSize) {
        guard decisionShred == nil else { return }
        let render = displayedImage
        let rects = Kerf.shredRects(plateWidth: region.width, plateHeight: region.height,
                                    beamCount: cutBeamCount, edgeInset: cutBeamEdgeInset, kerfWidth: cutKerfWidth)
        let strips = ShredStrips.shreds(of: render, plateWidth: region.width, rects: rects)
        var mount = Transaction()
        mount.disablesAnimations = true
        withTransaction(mount) {
            decisionShred = DecisionShred(render: render, strips: strips, progress: 0, releasing: false)
        }
    }

    /// AH26 — LIVE CUT FEED. The fix for "the photo slides off then the shred plays on nothing": the photo is fed
    /// through the laser IN PLACE, driven straight from the finger. On the first upward tick this mounts the shred
    /// (`ensureCutShredMounted`); every tick it sets `progress` to the geometric fed-through fraction (the same
    /// `LaserFeed.feedFraction` the strip uses, against the loupe's top-edge beam), so the comb separates exactly
    /// as far as the picture has fed through and REVERSES (the shreds slide back and rejoin) if you pull back —
    /// `LaserCurtainCut` is magic-reversible while `releasing` is false. Never fights the committed release leg.
    private func driveLoupeCutFeed(region: CGSize) {
        ensureCutShredMounted(region: region)
        guard decisionShred?.releasing == false else { return }   // release leg owns the feed from here
        let feed = LaserFeed.feedFraction(dragY: decisionDrag,
                                          beamYLocal: -region.height / 2,   // beam at the region's top edge (cutCombOverlay)
                                          plateHeight: region.height)
        var live = Transaction()
        live.disablesAnimations = true                            // the finger drives it directly — no per-tick spring
        withTransaction(live) { decisionShred?.progress = feed }
    }

    /// AH26 — the finger left cut territory (flipped into keep, or went horizontal) before any release. Drop the
    /// in-flight cut shred WITHOUT animation so the live centre frame takes back over cleanly. Never touches a
    /// shred already on its committed release leg (that one is finishing on its own).
    private func cancelLoupeCutFeed() {
        guard let shred = decisionShred, shred.releasing == false else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { decisionShred = nil }
    }

    /// AH26 RELEASE LEG — the up-swipe crossed the threshold, so finish feeding the photo through the laser to full
    /// disintegration. The shred is ALREADY mounted and sitting at the live fed-through fraction the finger left it
    /// at (`driveLoupeCutFeed`); this flips it onto the release leg (so the empty-band cutoff applies) and animates
    /// `progress` the REST of the way to 1, then the host cuts the frame and the next heals in. A fast flick that
    /// released before any `.changed` tick mounted a shred mounts one first, so a commit is never swallowed.
    ///
    /// TWO-TICK DISCIPLINE (build-355 lesson) still holds: the shred has a painted baseline (the live drag's last
    /// frame, or the `ensureCutShredMounted` progress-0 paint), and the 0/partial → 1 remainder is animated on the
    /// NEXT runloop tick, so SwiftUI never coalesces a mount+animate into a single invisible body at progress 1.
    private func finishLoupeCut(region: CGSize) {
        Haptics.cutTear()
        ensureCutShredMounted(region: region)
        // Flip onto the release leg WITHOUT animation (sets the cutoff state + clears any stray finger offset under
        // the hidden plate), then drive the remainder on the next tick from the painted baseline.
        var leg = Transaction()
        leg.disablesAnimations = true
        withTransaction(leg) {
            decisionShred?.releasing = true
            decisionDrag = 0
        }
        let duration = reduceMotion ? 0.2 : decisionCutDuration
        DispatchQueue.main.async {
            guard decisionShred != nil else { return }   // a close landed on the tick between flip and drive
            withAnimation(.easeIn(duration: duration)) {
                decisionShred?.progress = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                var swap = Transaction()
                swap.disablesAnimations = true
                withTransaction(swap) {
                    decisionShred = nil
                    onCutCurrent()           // the host cuts the frame; the next frame heals in behind
                }
            }
        }
    }

    /// THE KEEP — shrink the photo and fly it DOWN toward the off-screen drying line (AH26), the strip's keep
    /// choreography (a kept negative shrinks ~0.70 and sinks to hang on the line). `keepFlying` drives the centre
    /// frame's shrink + descent; on completion the host hangs the print and the next frame heals in. Reduce Motion
    /// drops it quickly with no spring.
    private func performLoupeKeep(region: CGSize) {
        Haptics.keepLanded()
        let drop = max(trueScreenSize.height, region.height, 1200)   // comfortably past the bottom edge
        let duration = reduceMotion ? 0.18 : decisionKeepDuration
        withAnimation(.easeIn(duration: duration)) {
            keepFlying = true            // shrink ~0.70 AS it descends (animated, not a jump)
            decisionDrag = drop          // sink toward the (off-screen, below) drying line
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            var swap = Transaction()
            swap.disablesAnimations = true
            withTransaction(swap) {
                decisionDrag = 0
                keepFlying = false
                onKeepCurrent()          // the host hangs the print on the line; the next frame heals in
            }
        }
    }

    /// Released short of the threshold — nothing decided. If a CUT feed was in flight, REVERSE it: animate the
    /// fed-through fraction back to 0 so the shreds slide back down and rejoin the intact plate (the strip's own
    /// magic-reversible heal), then unmount and let the live centre frame take back over. Otherwise (a keep that
    /// fell short) spring the dropped frame back to centre.
    private func snapDecisionBack() {
        decisionCrossed = false
        if let shred = decisionShred, shred.releasing == false {
            let duration = reduceMotion ? 0.15 : 0.25
            withAnimation(.easeOut(duration: duration)) { decisionShred?.progress = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                guard decisionShred?.releasing == false else { return }   // a commit raced in — leave it to finish
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { decisionShred = nil }
            }
            return
        }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { decisionDrag = 0 }
    }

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
        // AH28 — the touch-DOWN detector (`handleGrabBuzzGesture`) usually delivers the grab haptic first, on the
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
    private func applyHandleDrag(_ kind: MarkerHandleKind, translation: CGSize, fit: CGRect, phase: MarkerDrag.DragPhase) {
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

    /// DOUBLE-TAP — the discrete zoom toggle (spec): zoomed past ~1.05 -> animate the photo back to fit; at
    /// fit -> EXIT the loupe to the strip. There is NO second fullscreen state, so a double-tap at fit has
    /// nothing larger to grow into — its job is the way back out.
    ///
    /// THE ONE Reduce-Motion EXCEPTION. Under Reduce Motion the live pinch is suppressed, so double-tap is
    /// the ONLY zoom-IN path — the loupe's whole reason to exist (close inspection / manual face-fix on small
    /// faces) would be unreachable if double-tap-at-fit only ever exited. So under RM, a double-tap at fit
    /// zooms IN to `doubleTapZoom` (anchored on the tap), and a second double-tap (now zoomed) returns to
    /// fit; the xmark button stays the RM user's exit. Under normal motion the live pinch handles zoom-in, so
    /// double-tap-at-fit is free to be the spec's exit.
    ///
    /// `SpatialTapGesture` (not plain `TapGesture`) reports the tap point so the RM zoom-in can anchor on it;
    /// the point is in the full-screen container's space, mapped into the aperture's anchor space exactly as
    /// the pinch anchor is. A separate high-priority gesture so it always resolves regardless of the
    /// pinch/slide state.
    private func doubleTapGesture(screen: CGSize, region: CGRect) -> some Gesture {
        let aperture = apertureSize(in: region.size)
        return SpatialTapGesture(count: 2)
            .onEnded { value in
                if zoom > doubleTapFitEpsilon {
                    animateToFit()                  // zoomed -> back to fit (both motion modes)
                } else if reduceMotion {
                    // RM only: double-tap at fit zooms IN (the sole zoom-in path without a live pinch),
                    // anchored on the tap. `animateToZoom` lands instantly under Reduce Motion.
                    let anchor = apertureAnchor(fromScreen: unitPoint(of: value.location, in: screen),
                                                screen: screen, region: region, aperture: aperture)
                    animateToZoom(doubleTapZoom, anchor: anchor, aperture: aperture)
                } else {
                    close()                         // spec: double-tap at fit EXITS the loupe to the strip
                }
            }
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

    private func clampIndex(_ i: Int) -> Int {
        max(0, min(i, session.negativeFrames.count - 1))
    }

    /// Animate the PHOTO zoom back to fit (double-tap when zoomed, or the reset control). Clears the pan.
    private func animateToFit() {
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

    /// The picture aperture's size inside the frame REGION — the region inset by the rebate bands (top/bottom)
    /// and the gutter (left/right). It MUST track `NegativeTrimFrame`'s own insets (`rebate` 26pt, `gutter`
    /// 6pt) so the pinch/double-tap anchor and the pan clamp are computed against the same well the photo is
    /// actually drawn in. (Kept in step with `NegativeTrimFrame` by these named constants; if its insets
    /// change, change these too.) `region.size` is the screen-shaped frame, NOT the whole screen.
    private let frameRebate: CGFloat = 26
    private let frameGutter: CGFloat = 6
    /// One sprocket-hole's height — mirrors `NegativeTrimFrame.holeSize.height` (private to that view). The
    /// perforation row is centred in the rebate, so its INNER edge (the edge nearest the picture) sits
    /// `(frameRebate + frameHoleHeight) / 2` from the frame's outer edge. Item 13 extends the inter-frame
    /// black band up to that inner edge — matching the external strip, where the black runs to the perforations.
    private let frameHoleHeight: CGFloat = 14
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
    /// The inset from the frame's top/bottom edge to the perforation row's INNER edge: how deep the inter-frame
    /// black band reaches INTO each rebate (stopping flush against the holes, never behind them — the holes must
    /// still reveal the backdrop). 20pt for the production 26/14 geometry. Pure math in `LoupeFrame`.
    private var interFrameBandInset: CGFloat {
        LoupeFrame.interFrameBandInset(rebate: frameRebate, holeHeight: frameHoleHeight)
    }
    private func apertureSize(in regionSize: CGSize) -> CGSize {
        CGSize(width: max(0, regionSize.width - frameGutter * 2),
               height: max(0, regionSize.height - frameRebate * 2))
    }
    /// The aperture's origin ON THE FULL SCREEN (top-left): the region's own origin plus the per-frame
    /// rebate/gutter inset. A screen-space touch maps into aperture-local space by subtracting this.
    private func apertureOrigin(region: CGRect) -> CGPoint {
        CGPoint(x: region.minX + frameGutter, y: region.minY + frameRebate)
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
    private func handlePhotoTap(_ location: CGPoint, fit: CGRect, aperture: CGSize) {
        guard editable, original != nil else { return }
        // THE ONE honest size again (item 22): the un-projection MUST measure against the SAME image the `fit`
        // rect was built from — `displayedImageSize` — not a separately-fetched `original.width/height`. The
        // obscurer preserves the original's extent, so this equals the original's pixel space (where `editFaces`
        // rects and `addManualFace`'s reverse-detect live); reading it from the drawn image instead means the
        // fit, the projection, and the hit-test can never silently disagree about the photo's dimensions.
        let imageSize = displayedImageSize
        let anchorPt = CGPoint(x: pinchAnchor.x * aperture.width, y: pinchAnchor.y * aperture.height)
        // Un-project the displayed aperture tap back to image pixels through the live zoom/pan + fit rect. nil
        // means the tap fell in the letterbox margin (off the picture). With the zoom anchored against the
        // APERTURE box (the item-33 draw/un-project basis fix above), this lands on the real pixel at any zoom.
        let imgPt = LoupeProjection.imagePoint(fromDisplay: location, fit: fit, imageSize: imageSize,
                                               zoom: zoom, pan: pan, anchorPt: anchorPt)
        // THE ROUTING DECISION is the pure, regression-checked `PhotoTapRouter` (item 33): a tap inside a
        // DETECTED region toggles reveal/re-obscure, a manual ellipse selects, a miss/empty tap deselects-or-adds
        // — the detected branch can no longer go silently dead. The view only MAPS each action onto its handler.
        let regions = editFaces.map { PhotoTapRouter.Region(id: $0.id, rect: $0.rect, isManual: $0.source == .manual) }
        let routed = PhotoTapRouter.route(imagePoint: imgPt, regions: regions, hasSelection: selectedFaceId != nil)
        // THE MANUAL-OBSCURE MODE GATE. `ManualPlacementGate.resolve` turns the raw routed action into the
        // EFFECTIVE one for the current mode: while OFF, an empty-space tap is suppressed (no stray mask while
        // browsing); while ON, a tap on EMPTY picture places a manual mask — except a tap on an existing manual
        // mask (which selects it) or INSIDE a detected face. A detected-face tap ALWAYS opens the "Who is this?"
        // identity menu regardless of Blur mode (AH29, superseding AH5) — the menu must never be unreachable just
        // because Blur happens to be on. The pure gate lives in `ToolPillModel` so the test covers this routing.
        let action = ManualPlacementGate.resolve(routed, modeOn: session.manualObscureMode)
        switch action {
        case .toggleDetected(let id): tapDetected(id: id)
        case .selectManual(let id):   select(id)
        case .deselect:               selectedFaceId = nil
        case .addManual:
            // Genuinely empty image tap -> add a face inside the photo bounds (router already proved imgPt is
            // on the picture; this re-guards the pixel bounds before the reverse-detect). Reached only with
            // the mode ON (the gate above).
            guard let imgPt, imgPt.x >= 0, imgPt.y >= 0, imgPt.x <= imageSize.width, imgPt.y <= imageSize.height else { return }
            if let newId = addManualFace(atImagePoint: imgPt) { selectedFaceId = newId }
        case .none:
            break
        }
    }

    private func select(_ id: UUID) {
        selectedFaceId = (selectedFaceId == id) ? nil : id
    }

    /// Reverse-detect a face at `imagePoint` and append the hidden, blur-only ReviewFace. Returns its id.
    private func addManualFace(atImagePoint imagePoint: CGPoint) -> UUID? {
        guard let original else { return nil }
        let face = manualCapture.face(atImagePoint: imagePoint, in: original)
        editFaces.append(face)
        refreshDisplay()
        return face.id
    }

    /// A tap on a DETECTED face (item 52 — the live-surface teach flow). An OBSCURED face routes to the
    /// "Who is this?" picker so the user can identify-and-teach the person rather than only blanket-revealing
    /// them — the §4.7 correction contract, now reachable on the live surface. Fallbacks keep a tap from ever
    /// being a dead end: with an EMPTY roster (nobody to offer) it falls straight through to the plain reveal
    /// toggle, exactly as `ReviewView`'s `onWhoIsThis` does; and a tap on an ALREADY-REVEALED face just
    /// re-obscures it (the picker is for revealing/identifying, not for hiding a kept face). Only acts while
    /// editable (the original decrypted), so a teach always has the in-memory frame to crop against.
    private func tapDetected(id: UUID) {
        guard editFaces.contains(where: { $0.id == id }) else { return }
        // AH21 — a tap on a detected face ALWAYS opens the menu (it carries the roster picker, the current
        // identity, AND the Blur/Unblur action), so a tap can never silently flip the blur. Only VIEW-ONLY (the
        // original couldn't decrypt) falls back to the plain toggle, since the menu's actions need the original.
        if editable {
            whoIsThisFaceId = id
        } else {
            toggleDetected(id: id)
        }
    }

    private func toggleDetected(id: UUID) {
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
            unblur(faceIndex: i, name: name)   // un-blurred and learned; nothing to surface.
        case .unblurredOnly:
            unblur(faceIndex: i, name: name)
            // Honest about the limit: kept in this photo, but too blurry to improve the saved profile.
            let who = name.isEmpty ? "this person's" : "\(name)'s"
            correctionNote = (title: "Added to this photo",
                              message: "Kept in this photo — too blurry to add to \(who) profile.")
        case .storageFailed:
            unblur(faceIndex: i, name: name)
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
    private func unblur(faceIndex i: Int, name: String) {
        guard editFaces.indices.contains(i) else { return }
        editFaces[i].isMatch = true
        editFaces[i].isHidden = false
        editFaces[i].name = name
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
    private func deleteSelected() {
        guard selectedFaceId != nil else { return }
        DispatchQueue.main.async {
            guard let id = selectedFaceId else { return }
            editFaces.removeAll { $0.id == id }
            selectedFaceId = nil
            refreshDisplay()
        }
    }

    // MARK: lifecycle (decrypt, re-obscure, persist — preserved)

    /// Seed the working copy + decrypt the original (loud on failure), then build the first edit render.
    /// Re-runnable: loupe-slide paging calls this for the newly-centred frame, so it clears the previous
    /// frame's display cache + resets the photo zoom/pan first (the FRAME stays full-screen across a slide).
    private func seed() {
        handleHaptics.prepare()   // AH22 — spin the haptic engine up the moment the loupe (tool surface) appears
        display = nil
        displayBlurKey = []
        original = nil
        selectedFaceId = nil
        // AH25 — clear the view-only latch for the fresh frame; only a genuine decrypt throw below sets it true.
        // The selected manual mask's action buttons gate on this (not on `editable`), so they paint with the
        // outline on a seeded auto-selection and only retract on a real view-only failure.
        decryptFailed = false
        zoom = fitZoom; committedZoom = fitZoom; pan = .zero; committedPan = .zero; pinchAnchor = .center
        editFaces = frame.faces.map(FaceBridge.face)
        // AH16 — if the loupe was opened to edit a just-placed strip mask, select it now (once editFaces exist)
        // so its dashed outline + handles show on open. A plain double-tap open has `initialSelection == nil`.
        selectedFaceId = editFaces.first(where: { $0.id == initialSelection })?.id
        seedFingerprint = editFaces.map(FaceFingerprint.init)
        do {
            original = try session.original(of: frame.id)
            refreshDisplay()
        } catch {
            original = nil
            decryptFailed = true   // AH25 — the genuine view-only path: hide the (non-functional) action buttons
            print("[LightTable] inspect: could not decrypt original for \(frame.id): \(error). Inspect is view-only.")
        }
    }

    /// Rebuild the cached re-obscured render from the original + the current hidden-face rects, but only
    /// when the blur set actually changed. No original -> nothing to render (view-only).
    private func refreshDisplay() {
        guard let original else { return }
        let rects = blurRects
        guard rects != displayBlurKey || display == nil else { return }
        #if DEBUG
        // LANE A rig hook (issue #153 item 14): count the REAL heavy renders — past the change-key guard, so a
        // no-op skip does not tick. The rig asserts this rises by exactly one across a continuous handle drag.
        ObscureInvocationCounter.record()
        #endif
        if let out = obscurer.obscure(original, blurring: rects) {
            display = out
            displayBlurKey = rects
        } else {
            print("[LightTable] inspect: re-obscure failed for \(frame.id) — keeping the previous render.")
        }
    }

    // MARK: persist on close / page

    /// Persist the face-fix if anything changed, then dismiss.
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
        guard let finalRender = obscurer.obscure(original, blurring: blurRects) else {
            print("[LightTable] inspect: final re-obscure failed for \(target.id) — face-fix NOT persisted.")
            return
        }
        do {
            try session.applyFaceFix(id: target.id, render: finalRender, faces: editFaces)
        } catch {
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
    private func writeDiagnosticIfReady(geo: GeometryProxy, region: CGRect) {
        guard !diagWritten else { return }
        // Wait until the photo layer has reported a frame (proof the picture has laid out) so the dump captures a
        // settled geometry, not a pre-layout zero state.
        guard diagChromeFrames[.photo] != nil else { return }
        diagWritten = true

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

        let snapshot = LoupeDiagnostic.Snapshot(
            capturedAt: isoFmt.string(from: Date()),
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
                "chromeTopPadding": Double(safeArea.top + safeEdgeMargin)
            ]
        )
        LoupeDiagnostic.write(snapshot)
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
                Text(caption)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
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

/// The kind of marker handle a container drag has grabbed — the move/resize routing key (item 14). Delete is
/// not here because it stays a discrete TAP (the container drag never owns it), but it shares the handle row.
enum MarkerHandleKind: Hashable {
    case move, resize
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
/// image space. DELETE stays a real tap (a discrete action the container drag never needs to own), so it keeps
/// its own `.onTapGesture` above the aperture's tap router.
private struct MarkerHandles: View {
    let rect: CGRect
    let zoom: CGFloat
    let space: AnyHashable
    let onDelete: () -> Void

    private let handleSize: CGFloat = 32
    private let rowGap: CGFloat = 10
    private let bottomGap: CGFloat = 10

    var body: some View {
        let inv = 1 / max(zoom, 0.0001)
        let s = handleSize * inv
        let gap = rowGap * inv
        // Row centred under the ellipse, in display space.
        let rowY = rect.maxY + (bottomGap + handleSize / 2) * inv
        let centreX = rect.midX
        HStack(spacing: gap) {
            // MOVE + RESIZE — visual only; the container drag owns them via the reported frames.
            handle("arrow.up.and.down.and.arrow.left.and.right", size: s)
                .background(frameReporter(.move))
                .allowsHitTesting(false)
            handle("arrow.up.left.and.arrow.down.right", size: s)
                .background(frameReporter(.resize))
                .allowsHitTesting(false)
            // DELETE — a discrete tap, owned here (not the container drag).
            handle("trash", size: s)
                .onTapGesture { onDelete() }
        }
        .position(x: centreX, y: rowY)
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
