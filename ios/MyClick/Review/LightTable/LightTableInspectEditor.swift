import SwiftUI

/// The full-screen LOUPE — the Light Table's inspect + manual face-fix surface for one persisted frame.
///
/// REBUILT (issue #153, build-361 device feedback). The previous loupe leaned on the review screen's
/// `ZoomableImageView` (a `UIScrollView`) and was dysfunctional on device: the table chrome bled through,
/// the backdrop was opaque black, the negative lost its bottom perforation row, pinch was dead, double-tap
/// could not exit (the user was trapped), and left/right swipes leaked to the strip paging behind the
/// overlay. This rebuild owns EVERY gesture in SwiftUI — one continuous hand-driven zoom axis, a pinch-to-
/// dismiss that flows into the photo shrinking back to plate size, a guaranteed double-tap escape, and a
/// 1:1 loupe-slide to the neighbouring negatives — so nothing can leak to the strip and no state can trap
/// the user. The face-fix model (decrypt-on-demand original, re-obscure-per-edit, the marker add / toggle /
/// move / resize / delete machinery) is preserved verbatim against the SAME `editFaces` working copy, the
/// SAME `SegmentationObscurer`, and the SAME `ManualFaceCapture` the review tray uses — only its rendering /
/// hit-testing moved from the UIKit `MarkerAnnotationView` into SwiftUI here, reusing the pure, unit-tested
/// image<->display coordinate helpers (`aspectFitRect`, `ellipseContains`, …).
///
/// PRESENTATION. A frosted live-viewfinder backdrop (the same `FrostedViewfinderBackdrop` the table floats
/// over) shows through; the photo is a COMPLETE film negative (`NegativeTrimFrame`, both perforation rows,
/// never `trimHidden`). The host (`LightTableView`) hides the washing line, power switch, and drag hints
/// while inspecting, so the loupe stands alone.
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
    var onClose: () -> Void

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
    private let maxInspectZoom: CGFloat = 8
    /// Below this the pinch flows into an interactive DISMISS (the photo shrinks back toward its in-strip
    /// plate size). At fit a further pinch-in crosses below 1 and starts the dismiss.
    private let fitZoom: CGFloat = 1
    /// Release the dismiss below this residual scale -> exit to the table; above it -> spring back to fit.
    /// ~0.8 == "you pulled it most of the way closed" (iOS-Photos close-into-grid feel).
    private let dismissReleaseThreshold: CGFloat = 0.8
    /// The smallest the live dismiss lets the plate shrink to before release decides (so the photo doesn't
    /// vanish under the finger). It still reads as heading back to the small in-strip plate.
    private let dismissFloorScale: CGFloat = 0.55
    /// A double-tap above this is treated as "zoomed" and animates to fit; at/under it, double-tap EXITS.
    private let doubleTapFitEpsilon: CGFloat = 1.05
    /// The zoom a double-tap (from fit) springs INTO, anchored on the tap.
    private let doubleTapZoom: CGFloat = 2.5
    /// Loupe-slide: travel past this fraction of the screen width (1:1 with the finger) commits the page;
    /// short of it the neighbour snaps back. ~28% reads as a deliberate flick, not a twitch.
    private let slideCommitFraction: CGFloat = 0.28
    /// End-of-strip rubber-band: a drag past the first/last negative tracks the finger at this reduced
    /// rate so the reel resists but still gives (iOS over-scroll feel).
    private let slideRubberBand: CGFloat = 0.35
    /// Spring used to settle every committed/sprung-back hand gesture. Quick, lightly damped.
    private let settleResponse: Double = 0.34
    private let settleDamping: Double = 0.82
    /// The dismiss-exit travel: after release past the threshold the plate shrinks toward its in-strip size
    /// over this beat, then the overlay is removed. Short enough that the exit feels decisive.
    private let dismissExitDuration: Double = 0.22
    /// Reduce Motion swaps every spring for this near-instant cross-fade.
    private let reduceMotionDuration: Double = 0.18

    // MARK: zoom / pan / dismiss / slide state (hand-driven; one continuous axis)

    /// The live zoom relative to fit. 1 == fit; > 1 == zoomed in (pan enabled); < 1 == the interactive
    /// dismiss is in progress (the whole plate shrinks toward its in-strip size). Pinch drives it directly.
    @State private var zoom: CGFloat = 1
    /// The zoom committed at the START of the current pinch — `zoom` is `gestureZoom * committedZoom`, so a
    /// pinch resumes from where the last one left off rather than snapping to 1.
    @State private var committedZoom: CGFloat = 1
    /// The pan translation of the zoomed photo, in screen points, clamped to the content so the image can't
    /// be dragged off its own edges. Zero at fit.
    @State private var pan: CGSize = .zero
    /// Pan committed at the START of the current one-finger drag, so a drag resumes from the last position.
    @State private var committedPan: CGSize = .zero
    /// The pinch's anchor in the plate's local space (unit coords, 0...1), captured on the first pinch tick
    /// so the zoom grows AROUND the pinch point rather than the centre.
    @State private var pinchAnchor: UnitPoint = .center

    /// The loupe-slide page drag, in screen points (1:1 with the finger at fit). Negative slides toward the
    /// NEXT negative (finger left), positive toward the PREVIOUS. Settles to 0 on release after the index
    /// moves (the reel re-centres on the new frame), or springs back to 0 if short / rubber-banded.
    @State private var slide: CGFloat = 0

    // MARK: face-fix state (preserved from the previous editor)

    @State private var editFaces: [ReviewFace] = []
    @State private var seedFingerprint: [FaceFingerprint] = []
    @State private var original: CGImage?
    @State private var display: CGImage?
    @State private var displayBlurKey: [CGRect] = []
    @State private var selectedFaceId: UUID?

    // The SAME obscurer + reverse-detector the review tray uses.
    private let obscurer: ImageObscuring = SegmentationObscurer()
    private let manualCapture = ManualFaceCapture()

    /// Editing is only possible once the original decrypted. Without it there is nothing to re-obscure
    /// against, so markers render for context but do not accept taps/handles (fail-loud, not fake).
    private var editable: Bool { original != nil }

    /// The blur rects (hidden faces) — the obscurer input, and the change key for the display cache.
    private var blurRects: [CGRect] { editFaces.filter { $0.isHidden }.map { $0.rect } }

    /// True while the interactive dismiss is in progress (a pinch crossed below fit and hasn't released).
    private var dismissing: Bool { zoom < fitZoom - 0.001 }
    /// Backdrop dim fades out as the dismiss progresses, so the table reads as coming back UP behind the
    /// shrinking plate. 0 dismiss -> full frost; full dismiss -> nearly clear.
    private var backdropOpacity: Double {
        guard dismissing else { return 1 }
        let t = (zoom - dismissFloorScale) / (fitZoom - dismissFloorScale)   // 1 at fit -> 0 at floor
        return max(0.15, min(1, Double(t)))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // FROSTED BACKDROP — never opaque black. It dims toward clear as a dismiss develops so the
                // table behind reads as rising back up. Full-screen; the plate floats over it.
                FrostedViewfinderBackdrop(frame: liveFrame)
                    .opacity(backdropOpacity)

                // The plate(s). At fit the loupe-slide reveals the neighbouring negatives alongside the
                // centred one; while zoomed only the centred plate is mounted (no neighbours to slide).
                plateReel(in: geo.size)

                // Chrome: the close control is pinned in the safe area below; the reset-to-fit control
                // floats trailing only while zoomed. Both ride above the plate.
                chrome
            }
            .frame(width: geo.size.width, height: geo.size.height)
            // GESTURE EXCLUSIVITY. A full-screen hit shape under a high-priority gesture set means the
            // overlay owns EVERY touch — nothing leaks to the strip's pan/hit-band underneath while the
            // loupe is up. The host also stops mounting the strip's gesture while `inspecting != nil`, so
            // this is belt-and-braces: even the empty backdrop swallows the touch here.
            //
            // ONE drag gesture (not two): the slide and the pan are the SAME one-finger drag, branched on
            // the live `zoom` inside the handler (at fit -> loupe-slide; zoomed -> pan). Two competing
            // high-priority `DragGesture`s would let whichever recognised last STARVE the other — at fit the
            // pan-gated drag would still claim the stream and the slide would never fire, and vice versa. A
            // single drag combined SIMULTANEOUSLY with the magnify keeps pinch + drag both alive; the
            // double-tap is independent so it always resolves regardless of pinch/drag state.
            .contentShape(Rectangle())
            .highPriorityGesture(dragAndPinchGesture(in: geo.size))
            .highPriorityGesture(doubleTapGesture(in: geo.size))
        }
        .ignoresSafeArea()
        .onAppear { seed() }
        // Loupe-slide paging swaps `frame` (a new id). Re-seed the working copy + decrypt the new original
        // for the frame now centred. The previous frame's pending edit was persisted in `commitSlide`
        // BEFORE the index advanced, so this only ever seeds a clean new frame.
        .onChange(of: frame.id) { _, _ in seed() }
    }

    // MARK: the plate reel (centred negative + sliding neighbours)

    /// The negative reel: the centred plate plus, at fit, its immediate neighbours peeking in as the
    /// loupe-slide drags. Each plate is a COMPLETE `NegativeTrimFrame` (both perforation rows). The centred
    /// plate carries the zoom/pan/dismiss transform AND the interactive markers; the neighbours are static
    /// renders that only exist to be dragged into view (no markers, no zoom). While zoomed the neighbours
    /// are not mounted — there is no paging while zoomed (a horizontal drag pans instead).
    @ViewBuilder
    private func plateReel(in size: CGSize) -> some View {
        let plate = plateSize(in: size)
        let step = plate.width + neighbourGap
        ZStack {
            if !dismissing, zoom <= fitZoom + 0.001 {
                // Neighbours only matter at fit, where the slide can reveal them.
                if let prev = neighbour(at: session.currentIndex - 1) {
                    staticPlate(prev, at: session.currentIndex - 1, size: plate)
                        .offset(x: -step + slide)
                }
                if let next = neighbour(at: session.currentIndex + 1) {
                    staticPlate(next, at: session.currentIndex + 1, size: plate)
                        .offset(x: step + slide)
                }
            }
            centrePlate(size: plate)
                .offset(x: slide)
        }
        // The reel is centred on the screen; the dismiss shrink is anchored at centre too (the plate heads
        // back toward its small in-strip footprint, which lives centred on this surface).
        .frame(width: size.width, height: size.height)
    }

    /// The CENTRED negative — the interactive one. It hosts the live re-obscured render inside a complete
    /// negative frame, the SwiftUI marker layer, and carries the continuous zoom/pan/dismiss transform.
    @ViewBuilder
    private func centrePlate(size plate: CGSize) -> some View {
        // Until the original decrypts, fall back to the persisted render so the frame is never blank.
        let shown = display ?? frame.render
        NegativeTrimFrame(frameNumber: frameNumber, positionLabel: positionLabel) {
            GeometryReader { imgGeo in
                // The aspect-fit rect of the photo inside the negative's image well — the marker basis.
                let fit = aspectFitRect(imageSize: CGSize(width: shown.width, height: shown.height),
                                        in: imgGeo.size)
                ZStack {
                    // ASPECT-FIT (not fill): the whole photo must be inspectable, and the marker basis is
                    // `aspectFitRect`, so the displayed geometry MUST match it — a `scaledToFill` would crop
                    // and the markers would drift off their faces. The negative well letterboxes the photo.
                    Image(decorative: shown, scale: 1, orientation: .up)
                        .resizable()
                        .scaledToFit()
                    // The SwiftUI marker layer, in the photo's display space. Interactive only once the
                    // original is in hand (fail-loud on decrypt — no fake editor).
                    markerLayer(fit: fit)
                }
                // Tap routing for face-fix lives on the image well, NOT the whole plate, so a tap in the
                // film rebate never adds a face. Single-tap = toggle detected / deselect / add; it is a
                // descendant gesture and only fires when the zoom/pan/double-tap above it don't claim the
                // touch (a stationary tap).
                .contentShape(Rectangle())
                .onTapGesture { location in handlePhotoTap(location, fit: fit) }
            }
        }
        .frame(width: plate.width, height: plate.height)
        // ONE CONTINUOUS ZOOM AXIS. Above fit -> zoom + pan (anchored at the pinch point); at/below fit ->
        // the dismiss shrink. `scaleEffect` with the captured anchor grows the plate around the pinch.
        .scaleEffect(zoom, anchor: dismissing ? .center : pinchAnchor)
        .offset(pan)
    }

    /// A non-interactive neighbour negative — a static render in a complete negative frame, mounted only so
    /// the loupe-slide has something to drag into view. No markers, no zoom, no decrypt (it shows the
    /// persisted render, exactly as it hangs in the strip).
    @ViewBuilder
    private func staticPlate(_ f: LightTableFrame, at index: Int, size plate: CGSize) -> some View {
        NegativeTrimFrame(frameNumber: frameNumberFor(f), positionLabel: positionLabelFor(f)) {
            Image(decorative: f.render, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
        }
        .frame(width: plate.width, height: plate.height)
    }

    /// The plate's resting size inside the loupe — a generous aspect-stable footprint that leaves room for
    /// the neighbours to peek at the screen edges during a slide. Derived from the surface so it scales with
    /// the device. Matches the 320x444 feel of the table plate, capped to the screen.
    private func plateSize(in size: CGSize) -> CGSize {
        let w = min(size.width - 24, 360)
        let h = min(size.height - 120, w * 444 / 320)
        return CGSize(width: w, height: h)
    }
    /// Horizontal gap between the centred plate and a peeking neighbour during a slide.
    private let neighbourGap: CGFloat = 16

    private func neighbour(at index: Int) -> LightTableFrame? {
        let f = session.negativeFrames
        guard index >= 0, index < f.count else { return nil }
        return f[index]
    }

    // MARK: markers (SwiftUI; preserves the face-fix interaction model)

    /// The marker overlay in the photo's DISPLAY space (`fit` is the aspect-fit rect of the photo inside
    /// the image well). Each face projects from image pixels to display points via the fit rect. Detected
    /// faces draw a solid outline (white obscured / green kept) and caption recognised people; manual
    /// ellipses draw a dashed white oval and, when selected, a move/resize/delete handle row. Counter-
    /// scaled by the live zoom so the strokes + handles hold a constant on-screen size.
    @ViewBuilder
    private func markerLayer(fit: CGRect) -> some View {
        let imageSize = CGSize(width: (display ?? frame.render).width, height: (display ?? frame.render).height)
        ZStack(alignment: .topLeading) {
            ForEach(editFaces) { face in
                let r = displayRect(face.rect, imageSize: imageSize, fit: fit)
                MarkerShape(face: face,
                            rect: r,
                            selected: selectedFaceId == face.id,
                            zoom: zoom,
                            caption: caption(for: face))
                    // Manual ellipses are selectable; detected faces toggle on the photo tap. Markers stay
                    // interactive only while editable.
                    .allowsHitTesting(editable && face.source == .manual)
                    .onTapGesture { if editable { select(face.id) } }
            }
            if editable, let sel = selectedFace {
                let r = displayRect(sel.rect, imageSize: imageSize, fit: fit)
                MarkerHandles(rect: r,
                              zoom: zoom,
                              onMove: { delta in moveSelected(by: delta, imageSize: imageSize, fit: fit) },
                              onResize: { delta in resizeSelected(by: delta, imageSize: imageSize, fit: fit) },
                              onDelete: { deleteSelected() })
            }
        }
        // The layer's frame IS the aspect-fit photo rect. `aspectFitRect` centres the photo inside the image
        // well, and a `.frame(fit.width x fit.height)` is centred in that same well by default — so the two
        // coincide and the marker positions (`displayRect` returns fit-LOCAL coords) land on their faces with
        // no extra offset. (An `.offset(fit.minX, fit.minY)` here would DOUBLE-shift off the centred frame.)
        .frame(width: fit.width, height: fit.height)
    }

    private var selectedFace: ReviewFace? { editFaces.first { $0.id == selectedFaceId } }

    /// Project an image-pixel rect to the photo's DISPLAY space (inside the fit rect). The marker layer is
    /// already offset to the fit origin, so this returns fit-local coordinates.
    private func displayRect(_ imageRect: CGRect, imageSize: CGSize, fit: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let sx = fit.width / imageSize.width
        let sy = fit.height / imageSize.height
        return CGRect(x: imageRect.minX * sx, y: imageRect.minY * sy,
                      width: imageRect.width * sx, height: imageRect.height * sy)
    }
    /// The inverse: a display-space delta (points) -> an image-pixel delta.
    private func imageDelta(_ delta: CGSize, imageSize: CGSize, fit: CGRect) -> CGSize {
        guard fit.width > 0, fit.height > 0 else { return .zero }
        return CGSize(width: delta.width * imageSize.width / fit.width,
                      height: delta.height * imageSize.height / fit.height)
    }

    /// The caption for a recognised person (a kept, detected, matched face) — the only faces captioned,
    /// mirroring the review screen. Strangers / obscured / manual blurs get none.
    private func caption(for face: ReviewFace) -> String {
        (face.source == .detected && face.isMatch && !face.isHidden) ? face.name : ""
    }

    // MARK: chrome

    @ViewBuilder
    private var chrome: some View {
        VStack {
            HStack {
                // The way OUT — a high-contrast dark circle + white xmark, pinned top-leading in the safe
                // area so it can NEVER tuck behind the status bar / Dynamic Island. Always tappable: a
                // guaranteed escape that never depends on a gesture landing.
                Button { close() } label: {
                    Image(systemName: "xmark")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(.black.opacity(0.5), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1))
                }
                Spacer()
                // Reset-to-fit, only while zoomed past fit. Mirrors the close control; never tucks under
                // the Dynamic Island.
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
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            Spacer()
        }
    }

    // MARK: gestures

    /// The loupe's primary touch surface: ONE drag branched on zoom, combined SIMULTANEOUSLY with the
    /// continuous pinch, so a one-finger drag and a two-finger pinch are both live without two competing
    /// drag recognisers starving each other.
    ///
    ///   - PINCH (magnify): ONE CONTINUOUS ZOOM AXIS. Drives `zoom` directly from `committedZoom` (so a
    ///     pinch resumes, never snaps), anchored at the pinch point. Pinching IN below fit flows into the
    ///     dismiss — the plate shrinks toward its in-strip size; release decides exit vs spring-back.
    ///   - DRAG (one finger), branched on the live zoom:
    ///       * AT FIT -> the LOUPE-SLIDE: 1:1 horizontal travel to the prev/next negative, the neighbour
    ///         dragging in alongside; release past the threshold commits the page (and updates
    ///         `session.currentIndex` so the strip underneath stays synced), else snaps back; rubber-bands
    ///         at the ends. A clearly-vertical drag at fit is ignored (no vertical action in the loupe).
    ///       * ZOOMED -> a PAN of the photo, clamped to content so it can't be dragged off its own edges.
    private func dragAndPinchGesture(in size: CGSize) -> some Gesture {
        // `MagnifyGesture` (iOS 17+) reports `startAnchor` — the pinch's centroid as a UnitPoint in the
        // gesture view's (the full-screen container's) space — so we can anchor the zoom AT the pinch point
        // (the spec's anchored zoom), not the plate centre. `magnification` is the scalar (1 at the start).
        let magnify = MagnifyGesture()
            .onChanged { value in
                if reduceMotion { return }   // RM: zoom is a discrete double-tap action, not a live pinch
                let raw = committedZoom * value.magnification
                // Anchor the growth at the pinch point while zooming IN; a dismiss (below fit) always
                // shrinks toward centre (where the small in-strip plate lives). The pinch anchor is in the
                // CONTAINER's unit space but `scaleEffect`'s anchor is the PLATE's unit space — both centred
                // — so map the screen offset-from-centre into the plate's, exact because they share a centre.
                pinchAnchor = raw >= fitZoom ? plateAnchor(fromScreen: value.startAnchor, in: size) : .center
                // Clamp: never past maxInspectZoom; allow below fit for the dismiss, floored so the plate
                // doesn't vanish under the finger.
                zoom = min(maxInspectZoom, max(dismissFloorScale, raw))
                clampPan(in: size)
            }
            .onEnded { value in
                if reduceMotion { return }
                let raw = committedZoom * value.magnification
                if raw < dismissReleaseThreshold {
                    exitFromDismiss()           // pulled most of the way closed -> exit to the table
                } else if raw < fitZoom {
                    springToFit()               // released short of the dismiss threshold -> back to fit
                } else {
                    committedZoom = min(maxInspectZoom, raw)
                    zoom = committedZoom
                    clampPan(in: size)
                }
            }

        let drag = DragGesture(minimumDistance: 6)
            .onChanged { value in
                if zoom > fitZoom + 0.001 {
                    // ZOOMED -> pan the photo (clamped).
                    pan = CGSize(width: committedPan.width + value.translation.width,
                                 height: committedPan.height + value.translation.height)
                    clampPan(in: size)
                } else if !dismissing {
                    // AT FIT -> the loupe-slide. Horizontal only; ignore a clearly-vertical drag.
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    slide = rubberBanded(value.translation.width)
                }
            }
            .onEnded { value in
                if zoom > fitZoom + 0.001 {
                    committedPan = pan
                } else if !dismissing {
                    guard abs(value.translation.width) > abs(value.translation.height) else { snapSlideBack(); return }
                    let commit = size.width * slideCommitFraction
                    if value.translation.width <= -commit, neighbour(at: session.currentIndex + 1) != nil {
                        commitSlide(direction: 1, in: size)
                    } else if value.translation.width >= commit, neighbour(at: session.currentIndex - 1) != nil {
                        commitSlide(direction: -1, in: size)
                    } else {
                        snapSlideBack()
                    }
                }
            }

        return magnify.simultaneously(with: drag)
    }

    /// DOUBLE-TAP — the discrete zoom toggle, and the ONLY zoom-IN path under Reduce Motion (where the live
    /// pinch is suppressed). Zoomed past ~1.05 -> animate back to fit; at fit -> zoom IN to `doubleTapZoom`,
    /// anchored on the tap location so the spot you tapped grows under the finger (iOS-Photos double-tap
    /// feel). Both legs route through `animateToZoom`, which has a working RM instant branch, so a
    /// Reduce-Motion user can still zoom in and out — the loupe's whole reason to exist (close inspection /
    /// manual face-fix on small faces) is reachable without a live pinch. `SpatialTapGesture` (not plain
    /// `TapGesture`) reports the tap point so the zoom-in can anchor on it; the point is in the full-screen
    /// container's space, mapped into the plate's anchor space exactly as the pinch anchor is. A separate
    /// high-priority gesture so it always resolves regardless of the pinch/slide state. Close is NOT on this
    /// gesture anymore (it used to exit at fit) — the always-present xmark button is the guaranteed escape, so
    /// double-tap is free to be the zoom toggle on both axes.
    private func doubleTapGesture(in size: CGSize) -> some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in
                if zoom > doubleTapFitEpsilon {
                    animateToFit()
                } else {
                    let anchor = plateAnchor(fromScreen: unitPoint(of: value.location, in: size), in: size)
                    animateToZoom(doubleTapZoom, anchor: anchor, in: size)
                }
            }
    }

    /// Convert a tap location (points, full-screen container space) to a UnitPoint in that same space, so it
    /// can be threaded into `plateAnchor(fromScreen:in:)` exactly like the pinch's `startAnchor`.
    private func unitPoint(of location: CGPoint, in size: CGSize) -> UnitPoint {
        guard size.width > 0, size.height > 0 else { return .center }
        return UnitPoint(x: location.x / size.width, y: location.y / size.height)
    }

    // MARK: zoom / dismiss / slide mechanics

    /// Rubber-band the slide at the ends: a drag toward a missing neighbour (start/end of the strip) tracks
    /// the finger at the reduced `slideRubberBand` rate so the reel resists but still gives.
    private func rubberBanded(_ dx: CGFloat) -> CGFloat {
        let goingNext = dx < 0
        let blocked = goingNext ? neighbour(at: session.currentIndex + 1) == nil
                                : neighbour(at: session.currentIndex - 1) == nil
        return blocked ? dx * slideRubberBand : dx
    }

    /// Commit a loupe-slide page: settle the reel one step in the swipe direction, then advance the index
    /// and re-centre. The pending face-fix on the current frame is persisted FIRST (against the id we're
    /// STILL on), so an edit is never lost when the user slides to the next photo. Updating
    /// `session.currentIndex` keeps the strip underneath synced — exiting lands on the photo being viewed.
    private func commitSlide(direction d: Int, in size: CGSize) {
        let step = plateSize(in: size).width + neighbourGap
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

    /// Animate the zoom back to fit (double-tap when zoomed, or the reset control). Clears the pan.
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

    /// Animate the zoom IN to a target scale, anchored on a point (the symmetric counterpart of
    /// `animateToFit`). Double-tap-from-fit uses it, and it is the loupe's only zoom-IN path under Reduce
    /// Motion — so it carries the same RM instant branch `animateToFit` has: set `zoom`/`committedZoom`
    /// directly (no spring), with the pan reset and clamped, so a Reduce-Motion user lands at the zoomed
    /// scale instantly rather than getting no zoom at all. `pinchAnchor` is committed so the displayed
    /// `scaleEffect` grows around the tapped spot, and so a subsequent pinch resumes from this scale/anchor.
    private func animateToZoom(_ target: CGFloat, anchor: UnitPoint, in size: CGSize) {
        let clamped = min(maxInspectZoom, max(fitZoom, target))
        pinchAnchor = anchor
        pan = .zero; committedPan = .zero
        if reduceMotion {
            zoom = clamped; committedZoom = clamped
            clampPan(in: size)
            return
        }
        withAnimation(.spring(response: settleResponse, dampingFraction: settleDamping)) {
            zoom = clamped
        }
        committedZoom = clamped
        clampPan(in: size)
    }

    /// Released a dismiss short of the exit threshold -> spring the plate back up to fit.
    private func springToFit() {
        if reduceMotion { zoom = fitZoom; committedZoom = fitZoom; return }
        withAnimation(.spring(response: settleResponse, dampingFraction: settleDamping)) { zoom = fitZoom }
        committedZoom = fitZoom
    }

    /// Released a dismiss past the exit threshold -> let the plate finish shrinking toward its in-strip size
    /// and exit. The host removes the overlay; the photo it returns to is the one being viewed
    /// (`session.currentIndex` already tracks any loupe-slide), so the strip lands where the loupe was.
    private func exitFromDismiss() {
        if reduceMotion { close(); return }
        // Persist before leaving (the dismiss is an exit, like the close button).
        persistIfChanged(for: frame)
        withAnimation(.spring(response: settleResponse, dampingFraction: settleDamping)) {
            zoom = dismissFloorScale
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + dismissExitDuration) { onClose() }
    }

    /// Map a pinch anchor from the CONTAINER's unit space (full screen) into the PLATE's unit space. Both
    /// rects are centred on the surface, so a unit offset-from-centre in screen space scales to the plate's
    /// by the ratio of their sizes: `0.5 + (u - 0.5) * (screen / plate)` per axis. Exact (shared centre),
    /// clamped to [0,1] so a pinch started in the surrounding frost still anchors at the nearest plate edge.
    private func plateAnchor(fromScreen u: UnitPoint, in size: CGSize) -> UnitPoint {
        let plate = plateSize(in: size)
        guard plate.width > 0, plate.height > 0 else { return .center }
        let x = 0.5 + (u.x - 0.5) * (size.width / plate.width)
        let y = 0.5 + (u.y - 0.5) * (size.height / plate.height)
        return UnitPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    /// Clamp the pan so the zoomed photo can't be dragged off its own edges. At fit (or below) the pan is
    /// always zero. The clamp is approximate (plate-space, not pixel-perfect) — enough that the content
    /// stays under the finger without floating away.
    private func clampPan(in size: CGSize) {
        guard zoom > fitZoom + 0.001 else { pan = .zero; committedPan = .zero; return }
        let plate = plateSize(in: size)
        let overflowX = max(0, (plate.width * zoom - plate.width) / 2)
        let overflowY = max(0, (plate.height * zoom - plate.height) / 2)
        pan.width = min(overflowX, max(-overflowX, pan.width))
        pan.height = min(overflowY, max(-overflowY, pan.height))
    }

    // MARK: face-fix editing (mirrors ReviewQueue's surface, against editFaces)

    /// A single tap on the photo: a detected marker under the finger -> toggle hide/show; a selection
    /// present -> deselect; otherwise -> reverse-detect-add at the image point. Manual-ellipse taps are
    /// claimed by the marker's own tap (select). Only acts while editable.
    private func handlePhotoTap(_ location: CGPoint, fit: CGRect) {
        guard editable, let original else { return }
        let imageSize = CGSize(width: original.width, height: original.height)
        // The tap is in the image-well's local space; map into the fit rect, then to image pixels.
        guard fit.contains(location) else {
            // Tapped the letterbox margin: deselect if anything was selected, else nothing.
            if selectedFaceId != nil { selectedFaceId = nil }
            return
        }
        let imgPt = CGPoint(x: (location.x - fit.minX) / fit.width * imageSize.width,
                            y: (location.y - fit.minY) / fit.height * imageSize.height)
        // Detected marker under the finger? Toggle it (topmost first).
        if let hit = editFaces.reversed().first(where: { $0.source == .detected && $0.rect.contains(imgPt) }) {
            toggleDetected(id: hit.id)
            return
        }
        // A selection present -> deselect (swallow the add).
        if selectedFaceId != nil { selectedFaceId = nil; return }
        // Empty image tap -> add a face inside the photo bounds.
        guard imgPt.x >= 0, imgPt.y >= 0, imgPt.x <= imageSize.width, imgPt.y <= imageSize.height else { return }
        if let newId = addManualFace(atImagePoint: imgPt) { selectedFaceId = newId }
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

    private func toggleDetected(id: UUID) {
        guard let i = editFaces.firstIndex(where: { $0.id == id }) else { return }
        editFaces[i].isHidden.toggle()
        refreshDisplay()
    }

    /// Move the selected MANUAL ellipse by a display-space delta. Detected faces are not adjustable.
    private func moveSelected(by delta: CGSize, imageSize: CGSize, fit: CGRect) {
        guard let id = selectedFaceId,
              let i = editFaces.firstIndex(where: { $0.id == id }), editFaces[i].source == .manual else { return }
        let d = imageDelta(delta, imageSize: imageSize, fit: fit)
        var r = editFaces[i].rect
        r.origin.x += d.width; r.origin.y += d.height
        editFaces[i].rect = ManualFaceCapture.clamp(r, into: imageSize)
        refreshDisplay()
    }

    /// Resize the selected MANUAL ellipse by a display-space delta (grow from the top-left corner held).
    private func resizeSelected(by delta: CGSize, imageSize: CGSize, fit: CGRect) {
        guard let id = selectedFaceId,
              let i = editFaces.firstIndex(where: { $0.id == id }), editFaces[i].source == .manual else { return }
        let d = imageDelta(delta, imageSize: imageSize, fit: fit)
        let minSide: CGFloat = 24
        var r = editFaces[i].rect
        r.size.width = max(minSide, r.width + d.width)
        r.size.height = max(minSide, r.height + d.height)
        editFaces[i].rect = ManualFaceCapture.clamp(r, into: imageSize)
        refreshDisplay()
    }

    private func deleteSelected() {
        guard let id = selectedFaceId else { return }
        editFaces.removeAll { $0.id == id }
        selectedFaceId = nil
        refreshDisplay()
    }

    // MARK: lifecycle (decrypt, re-obscure, persist — preserved)

    /// Seed the working copy + decrypt the original (loud on failure), then build the first edit render.
    /// Re-runnable: loupe-slide paging calls this for the newly-centred frame, so it clears the previous
    /// frame's display cache + resets zoom/pan first.
    private func seed() {
        display = nil
        displayBlurKey = []
        original = nil
        selectedFaceId = nil
        zoom = fitZoom; committedZoom = fitZoom; pan = .zero; committedPan = .zero; pinchAnchor = .center
        editFaces = frame.faces.map(FaceBridge.face)
        seedFingerprint = editFaces.map(FaceFingerprint.init)
        do {
            original = try session.original(of: frame.id)
            refreshDisplay()
        } catch {
            original = nil
            print("[LightTable] inspect: could not decrypt original for \(frame.id): \(error). Inspect is view-only.")
        }
    }

    /// Rebuild the cached re-obscured render from the original + the current hidden-face rects, but only
    /// when the blur set actually changed. No original -> nothing to render (view-only).
    private func refreshDisplay() {
        guard let original else { return }
        let rects = blurRects
        guard rects != displayBlurKey || display == nil else { return }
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
                Text(caption)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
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

/// The move / resize / delete handle row for the selected MANUAL ellipse — a white circle + black glyph
/// each (no coral, per issue #135). Counter-scaled by the live zoom so the handles hold a constant on-
/// screen size. A drag reports the NET display-space delta ONCE on release (mirroring the UIKit
/// `commitSelectedManual`): `DragGesture.translation` is cumulative from the drag's start, so applying it
/// only on `.onEnded` writes the move/resize exactly once instead of compounding every tick.
private struct MarkerHandles: View {
    let rect: CGRect
    let zoom: CGFloat
    let onMove: (CGSize) -> Void
    let onResize: (CGSize) -> Void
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
            handle("arrow.up.and.down.and.arrow.left.and.right", size: s)
                .gesture(DragGesture().onEnded { onMove($0.translation) })
            handle("arrow.up.left.and.arrow.down.right", size: s)
                .gesture(DragGesture().onEnded { onResize($0.translation) })
            handle("trash", size: s)
                .onTapGesture { onDelete() }
        }
        .position(x: centreX, y: rowY)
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
