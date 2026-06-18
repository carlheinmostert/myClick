// MyClick/Review/ZoomableImageView.swift
import SwiftUI
import UIKit

/// A native `UIScrollView` whose ZOOMING CONTENT is a CONTAINER holding the obscured review photo
/// (`UIImageView`) AND the marker/handle layer (`MarkerAnnotationView`) as siblings of equal bounds
/// (build 45). Because the scroll view zooms the CONTAINER, the photo AND the markers scale together
/// natively — markers track the photo for FREE, with no SwiftUI overlay chasing a UIKit transform. This
/// eliminates the whole class of overlay-sync bugs the SwiftUI marker overlay had on device (markers
/// lagging the zoom, a created blur landing offset up-and-right of the tap, no-add-while-zoomed, a
/// created marker blocking the pinch).
///
/// FEEL (unchanged from build 42/43): Apple-Photos pinch/pan/momentum/rubber-band, double-tap to toggle
/// fit <-> ~2.5x centred on the tap; at `minimumZoomScale == 1` the image aspect-fits the card,
/// `maximumZoomScale == 5`. The single-finger triage SWIPE (save / discard / skip / undo) stays a
/// coexisting `UIPanGestureRecognizer` ON the scroll view, gated to fit. Only the MARKER rendering +
/// marker gestures moved into the container; the model still lives in SwiftUI (`ReviewQueue`).
///
/// MARKER DATA FLOW. SwiftUI hands down `faces` (projected to `[MarkerSpec]`) + `selectedFaceId`; the
/// annotation view renders them in CONTAINER coords (single scale, no zoom maths) and counter-scales the
/// dashed stroke + handle buttons by `1/zoomScale` so they hold a constant screen size while their
/// positions ride the zoom. Marker interactions (tap-to-select, handle move/resize/delete, empty-tap
/// add/deselect, detected-toggle) are raised back through the `onMarker*` callbacks, which drive the
/// `ReviewQueue`; the refreshed faces flow back IN and the view re-renders. No transform-sync anywhere.
///
/// GESTURE OWNERSHIP. Pinch / pan / double-tap stay the scroll view's NATIVE recognisers, always
/// enabled. The single tap (face toggle / reverse-detect / deselect) is a `UITapGestureRecognizer` on
/// the scroll view that routes through the annotation view's hit-test logic in image-pixel space. The
/// triage pan coexists (single-finger, `shouldRecognizeSimultaneouslyWith == true`, acts only at fit).
struct ZoomableImageView: UIViewRepresentable {
    /// The obscured card render (the cached image ReviewView already computes). At fit it is pixel-
    /// identical to what every other path shows.
    let image: CGImage
    /// The image's intrinsic pixel size (top-left origin), the marker coordinate basis.
    let imageSize: CGSize
    /// The deepest pinch-in. Spec §2/§7: 5x.
    let maxZoom: CGFloat
    /// The zoom level a double-tap toggles to (centred on the tap), and fit otherwise.
    let doubleTapZoom: CGFloat
    /// Bump to command a fit reset (reset-zoom button, jump-to-card). The coordinator animates to fit.
    let resetToken: Int
    /// The faces to render as markers, projected by ReviewView from the current item's `ReviewFace`s.
    let markers: [MarkerSpec]
    /// The selected MANUAL ellipse id (shows its handle toolbar). nil when nothing selected.
    let selectedFaceId: UUID?
    /// True when zoomed past fit: while zoomed the marker layer stops hit-testing (selection + handles
    /// are a fit-mode action), so a manual ellipse can't intercept a pan. ReviewView passes `zoomed`.
    let markersInteractive: Bool

    /// Published live zoom so ReviewView can drive zoom-mode UI (fade triage controls, show reset). The
    /// marker geometry no longer needs the published frame — it lives in the zooming container — so this
    /// is now ONLY the scalar zoom, not the full transform.
    @Binding var zoomScale: CGFloat

    // Marker interaction callbacks -> ReviewQueue (model stays in SwiftUI).
    var onAddFace: (CGPoint) -> Void = { _ in }          // empty-image tap, IMAGE px
    var onSelectFace: (UUID) -> Void = { _ in }          // manual ellipse tapped
    var onToggleDetected: (UUID) -> Void = { _ in }      // detected marker tapped (kept/shown -> hide)
    var onWhoIsThis: (UUID) -> Void = { _ in }           // OBSCURED detected marker tapped -> "Who is this?"
    var onUpdateFace: (UUID, CGRect) -> Void = { _, _ in } // manual moved/resized, IMAGE px
    var onRemoveFace: (UUID) -> Void = { _ in }          // manual delete handle
    var onDeselect: () -> Void = {}                      // empty tap while a face is selected

    // Triage swipe callbacks (vertical axis: down=save, up=discard).
    var onTriageChanged: (CGSize) -> Void = { _ in }
    var onTriageEnded: (CGSize) -> Void = { _ in }
    var onTriageCancelled: () -> Void = {}

    // Browse callbacks (horizontal axis: left/right scrolls the carousel, non-destructive).
    var onBrowseChanged: (CGFloat) -> Void = { _ in }   // horizontal offset during drag
    var onBrowseEnded: (CGFloat) -> Void = { _ in }     // committed horizontal swipe

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = FittingScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = maxZoom
        scroll.bouncesZoom = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .clear
        scroll.decelerationRate = .normal

        // The ZOOMING CONTENT is a CONTAINER sized to the aspect-fit rect, holding the photo + the marker
        // annotation layer as equal-bounds siblings. `viewForZooming` returns the container, so the
        // scroll view scales BOTH together — markers track the photo natively (build 45).
        let container = UIView()
        container.backgroundColor = .clear
        container.isUserInteractionEnabled = true

        let imageView = UIImageView(image: UIImage(cgImage: image))
        imageView.contentMode = .scaleToFill
        imageView.isUserInteractionEnabled = false   // the container's annotation sibling owns interaction
        container.addSubview(imageView)

        let annotation = MarkerAnnotationView()
        annotation.imageSize = imageSize
        annotation.delegate = context.coordinator
        // The scroll view's own pan must yield to a handle MOVE/RESIZE drag while zoomed (issue #70):
        // handles stay live past fit now, and the scroll pan is enabled past fit, so without this a
        // handle drag would also pan the photo. The annotation view re-applies the require(toFail:) on
        // every handle rebuild.
        annotation.scrollPanToYield = scroll.panGestureRecognizer
        container.addSubview(annotation)

        scroll.addSubview(container)
        context.coordinator.container = container
        context.coordinator.imageView = imageView
        context.coordinator.annotation = annotation
        context.coordinator.scrollView = scroll

        // Wire the layout callback so `layoutForFit` re-runs when UIKit assigns real bounds.
        scroll.onBoundsChanged = { [weak coord = context.coordinator] scroll in
            coord?.layoutIfNeeded(scroll: scroll)
        }

        // Manual-ellipse SELECT tap lives ON the annotation view (its hitTest claims only the ellipse
        // shapes, so this fires only when a manual ellipse is under the finger). Empty / detected taps
        // fall through the annotation view to the scroll view's own single-tap recogniser below.
        let selectTap = UITapGestureRecognizer(target: annotation,
                                               action: #selector(MarkerAnnotationView.handleSelectTap(_:)))
        selectTap.numberOfTapsRequired = 1
        annotation.addGestureRecognizer(selectTap)

        // Double-tap toggles fit <-> doubleTapZoom centred on the tap, native + animated.
        let doubleTap = UITapGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        context.coordinator.doubleTap = doubleTap

        // Single tap on EMPTY image / a DETECTED marker: reverse-detect-add / deselect / toggle. Hit-test
        // happens in IMAGE-pixel space in the coordinator. Required to wait for the double-tap to FAIL.
        let singleTap = UITapGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.delegate = context.coordinator
        scroll.addGestureRecognizer(singleTap)
        context.coordinator.singleTap = singleTap

        // Triage swipe (build 43): single-finger pan ON the scroll view, coexists with the pinch, acts
        // only at fit. Unchanged.
        let triagePan = UIPanGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleTriagePan(_:)))
        triagePan.maximumNumberOfTouches = 1
        triagePan.delegate = context.coordinator
        scroll.addGestureRecognizer(triagePan)
        context.coordinator.triagePan = triagePan

        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        scroll.maximumZoomScale = maxZoom
        context.coordinator.update(parent: self, image: image, imageSize: imageSize,
                                   doubleTapZoom: doubleTapZoom, resetToken: resetToken,
                                   markers: markers, selectedFaceId: selectedFaceId,
                                   markersInteractive: markersInteractive)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate, MarkerAnnotationDelegate {
        private var parent: ZoomableImageView
        weak var scrollView: UIScrollView?
        var container: UIView?
        var imageView: UIImageView?
        var annotation: MarkerAnnotationView?
        var doubleTap: UITapGestureRecognizer?
        var singleTap: UITapGestureRecognizer?
        var triagePan: UIPanGestureRecognizer?
        private var triageActive = false
        /// True only while a SwiftUI view-update pass runs, so a synchronous zoom publish defers.
        private var isInViewUpdate = false

        private var lastResetToken: Int
        private var lastImageSize: CGSize = .zero
        private var lastBoundsSize: CGSize = .zero
        private var doubleTapZoom: CGFloat

        init(_ parent: ZoomableImageView) {
            self.parent = parent
            self.lastResetToken = parent.resetToken
            self.doubleTapZoom = parent.doubleTapZoom
        }

        /// Called from `updateUIView`. Swaps the bitmap, relays out on a size/image change, honours a
        /// reset-token bump, and hands the markers + selection down to the annotation layer.
        func update(parent: ZoomableImageView, image: CGImage, imageSize: CGSize, doubleTapZoom: CGFloat,
                    resetToken: Int, markers: [MarkerSpec], selectedFaceId: UUID?, markersInteractive: Bool) {
            self.parent = parent
            self.doubleTapZoom = doubleTapZoom
            guard let scroll = scrollView, let imageView = imageView, let annotation = annotation else { return }
            isInViewUpdate = true
            defer { isInViewUpdate = false }

            let imageChanged = imageView.image?.cgImage !== image
            if imageChanged { imageView.image = UIImage(cgImage: image) }

            annotation.imageSize = imageSize

            let sizeChanged = imageSize != lastImageSize
            let boundsChanged = scroll.bounds.size != lastBoundsSize

            if sizeChanged || boundsChanged {
                lastImageSize = imageSize
                lastBoundsSize = scroll.bounds.size
                layoutForFit(scroll: scroll)
            }

            if resetToken != lastResetToken {
                lastResetToken = resetToken
                scroll.setZoomScale(1, animated: true)
            }

            // Hand the markers + selection down; the annotation view re-renders only when they changed.
            annotation.isUserInteractionEnabled = markersInteractive
            annotation.apply(markers: markers, selectedId: selectedFaceId)
            annotation.applyZoom(scroll.zoomScale)

            publishZoom()
        }

        /// Called from `FittingScrollView.layoutSubviews` via the `onBoundsChanged` callback. Re-runs
        /// `layoutForFit` whenever UIKit assigns (or changes) the scroll view's real bounds — guaranteeing
        /// the photo opens fit-to-screen even on first appearance, when `updateUIView` may have fired
        /// before the frame was known.
        func layoutIfNeeded(scroll: UIScrollView) {
            guard scroll.bounds.size != lastBoundsSize else { return }
            lastBoundsSize = scroll.bounds.size
            layoutForFit(scroll: scroll)
        }

        /// Size the CONTAINER (and its photo + annotation children) to the aspect-fit rect of the bitmap
        /// inside the card and pin the zoom to 1. The container IS the drawn image at zoom 1; the scroll
        /// view then scales it. Content size == the fit rect; the centring inset floats it centred.
        private func layoutForFit(scroll: UIScrollView) {
            scroll.setZoomScale(1, animated: false)
            scroll.contentInset = .zero
            let bounds = scroll.bounds.size
            guard bounds.width > 0, bounds.height > 0 else { return }
            let fit = aspectFitRect(imageSize: lastImageSize, in: bounds)
            let frame = CGRect(origin: .zero, size: fit.size)
            container?.frame = frame
            imageView?.frame = frame
            annotation?.frame = frame
            annotation?.setNeedsLayout()
            scroll.contentSize = fit.size
            centreContent(scroll)
            syncScrollEnabled(scroll)
        }

        /// FIT/ZOOM ownership of the single-finger drag: at fit the scroll view's OWN pan is disabled so
        /// the triage swipe owns the 1-finger drag; the moment the card zooms past fit, scrolling
        /// re-enables and the triage pan bails. PINCH is independent of `isScrollEnabled`.
        private func syncScrollEnabled(_ scroll: UIScrollView) {
            scroll.isScrollEnabled = scroll.zoomScale > scroll.minimumZoomScale + 0.001
        }

        // MARK: UIScrollViewDelegate

        /// The ZOOMING VIEW is the CONTAINER (photo + markers), so both scale together (build 45).
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { container }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centreContent(scrollView)
            syncScrollEnabled(scrollView)
            annotation?.applyZoom(scrollView.zoomScale)   // counter-scale stroke + handles to constant screen size
            publishZoom()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            // Markers ride the container natively, so a pan needs no marker work. Nothing to publish.
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            syncScrollEnabled(scrollView)
            annotation?.applyZoom(scrollView.zoomScale)
            publishZoom()
        }

        /// Standard content-inset centring.
        private func centreContent(_ scroll: UIScrollView) {
            let viewport = scroll.bounds.size
            let content = scroll.contentSize
            let insetX = max(0, (viewport.width - content.width) / 2)
            let insetY = max(0, (viewport.height - content.height) / 2)
            scroll.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        }

        /// Publish the live zoom scalar so ReviewView's zoom-mode UI updates. Equality-guarded; deferred
        /// during a view-update pass to avoid mutating SwiftUI state mid-update.
        private func publishZoom() {
            guard let scroll = scrollView else { return }
            let z = scroll.zoomScale
            guard z != parent.zoomScale else { return }
            if isInViewUpdate {
                DispatchQueue.main.async { [weak self] in self?.parent.zoomScale = z }
            } else {
                parent.zoomScale = z
            }
        }

        @objc func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            guard let scroll = scrollView, let container = container else { return }
            if scroll.zoomScale > scroll.minimumZoomScale + 0.001 {
                scroll.setZoomScale(scroll.minimumZoomScale, animated: true)
            } else {
                let target = min(scroll.maximumZoomScale, doubleTapZoom)
                let point = gr.location(in: container)
                scroll.zoom(to: zoomRect(scroll: scroll, scale: target, center: point), animated: true)
            }
        }

        private func zoomRect(scroll: UIScrollView, scale: CGFloat, center: CGPoint) -> CGRect {
            let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
            return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                          width: size.width, height: size.height)
        }

        // MARK: single tap (empty add / deselect / detected toggle)

        /// A single tap that fell through the annotation view (empty image, letterbox, or a detected
        /// marker). Map it into the CONTAINER's coordinate space (the marker basis), convert to image px,
        /// and route: a detected marker under the finger -> toggle; a selection present -> deselect;
        /// otherwise -> reverse-detect-add at the image point. Manual-ellipse taps never reach here (the
        /// annotation view's own select recogniser claims them). Works at ANY zoom because the tap is
        /// taken in the zoomed CONTAINER space, then divided by the container size — no transform-sync.
        @objc func handleSingleTap(_ gr: UITapGestureRecognizer) {
            guard let container = container else { return }
            let p = gr.location(in: container)
            let containerSize = container.bounds.size
            let imgPt = imagePoint(fromContainerPoint: p, imageSize: parent.imageSize, containerSize: containerSize)
            // Belt-and-braces (issue #70, symptom 2): if the tap lands inside a selected ellipse's handle
            // (move / resize / DELETE), bail unconditionally — at ANY zoom — so a delete tap can never be
            // read as "add a new blur". The handle's own recognisers own the interaction; this just stops
            // the superview's single-tap from also firing. The annotation view's frame equals the
            // container's, so the container-space tap point is already in the annotation view's space.
            if let annotation = annotation, annotation.pointHitsHandle(p) { return }
            // A MANUAL ellipse under the finger is owned by the annotation view's OWN select recogniser
            // (it claimed the touch in `hitTest`). Both recognisers can fire for the same tap (the
            // scroll-view singleTap also gets touches that land on subviews), so bail here when a manual
            // ellipse is hit — otherwise a select would also be read as a deselect/add. Tests the drawn
            // OVAL (not the bounding rect) in image space so it agrees with the annotation view's hit-test
            // (issue #70, symptom 4): a corner tap can't select-then-deselect. Runs at ANY zoom now that
            // the marker layer stays interactive past fit (issue #70, symptom 1) — editing zones while
            // zoomed is the point of inspect mode, so the bail must hold there too.
            if parent.markers.reversed().first(where: { $0.isManual && ellipseContains(imgPt, in: $0.imageRect) }) != nil {
                return
            }
            // Detected marker under the finger? Hit-test in image px (the markers are in image space).
            // Route by state (slice d2): an OBSCURED detected face (a stranger / fail-closed / head-fallback
            // blur) offers "Who is this?" — the correction entry point. A SHOWN (kept) detected face keeps the
            // plain toggle-to-hide. The "Who is this?" sheet itself still offers "Show anyway" so revealing a
            // stranger without identifying remains one tap away.
            if let detected = parent.markers.reversed().first(where: { !$0.isManual && $0.imageRect.contains(imgPt) }) {
                if detected.isHidden {
                    parent.onWhoIsThis(detected.id)
                } else {
                    parent.onToggleDetected(detected.id)
                }
                return
            }
            // A selection present -> a tap on empty space deselects first (swallows the add).
            if parent.selectedFaceId != nil {
                parent.onDeselect()
                return
            }
            // Empty image tap -> add a face, but only inside the drawn photo (ignore letterbox margins).
            guard imgPt.x >= 0, imgPt.y >= 0, imgPt.x <= parent.imageSize.width, imgPt.y <= parent.imageSize.height else { return }
            parent.onAddFace(imgPt)
        }

        // MARK: triage swipe (build 43, unchanged)

        /// Axis enum to lock the drag direction once determined on .began / first .changed.
        private enum DragAxis { case undetermined, horizontal, vertical }
        private var dragAxis: DragAxis = .undetermined

        @objc func handleTriagePan(_ gr: UIPanGestureRecognizer) {
            guard let scroll = scrollView else { return }
            guard scroll.zoomScale <= scroll.minimumZoomScale + 0.001 else { return }
            let t = gr.translation(in: scroll)
            let offset = CGSize(width: t.x, height: t.y)

            switch gr.state {
            case .began:
                dragAxis = .undetermined
                triageActive = false
            case .changed:
                // Lock axis once we have enough movement to distinguish horizontal vs vertical.
                if dragAxis == .undetermined, (abs(t.x) > 4 || abs(t.y) > 4) {
                    dragAxis = abs(t.x) > abs(t.y) ? .horizontal : .vertical
                }
                switch dragAxis {
                case .horizontal:
                    parent.onBrowseChanged(t.x)
                case .vertical:
                    triageActive = true
                    parent.onTriageChanged(offset)
                case .undetermined:
                    break
                }
            case .ended:
                switch dragAxis {
                case .horizontal:
                    parent.onBrowseEnded(t.x)
                case .vertical:
                    if triageActive { parent.onTriageEnded(offset) }
                case .undetermined:
                    parent.onTriageCancelled()
                }
                triageActive = false
                dragAxis = .undetermined
            case .cancelled, .failed:
                if triageActive { parent.onTriageCancelled() }
                // For a cancelled horizontal browse, call onBrowseEnded with 0 to spring back.
                if dragAxis == .horizontal { parent.onBrowseEnded(0) }
                triageActive = false
                dragAxis = .undetermined
            default:
                break
            }
        }

        // MARK: UIGestureRecognizerDelegate

        /// Let the tap + triage pan coexist with the scroll view's OWN recognisers (critically the
        /// PINCH), so a 2-finger pinch is never blocked. Returning true keeps native zoom alive.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        /// Don't let the single-finger TRIAGE swipe or the SINGLE TAP start on a marker HANDLE. A handle
        /// drag (move/resize) must own the gesture, not fire a save/discard swipe. Equally, a delete-handle
        /// tap must NOT also fire the scroll-view's singleTap (which would immediately re-add the blur that
        /// was just deleted). The handle's own recognisers live on the handle subview inside the annotation
        /// layer; the triage pan and singleTap live on the scroll view and (because recognisers on a
        /// superview get subview touches) would otherwise also fire. Rejecting both here when the touch
        /// lands on a handle keeps the delete and drag interactions clean. Empty-image / detected-marker /
        /// ellipse-body touches return true so the triage swipe and tap still work everywhere else.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard (gestureRecognizer === triagePan || gestureRecognizer === singleTap),
                  let annotation = annotation, annotation.isUserInteractionEnabled else { return true }
            // hitTest returns a handle (or the annotation view for a manual ellipse) only on a marker;
            // nil on empty space. Reject the triage pan only when it would start ON a handle, so a
            // 1-finger drag of a handle resizes/moves rather than swiping the card away.
            let p = touch.location(in: annotation)
            let hit = annotation.hitTest(p, with: nil)
            // A handle is a small subview of the annotation view; the annotation view itself (a manual
            // ellipse body) should NOT block the triage swipe (you can still swipe-triage from over an
            // ellipse). So reject only when the hit is a descendant of the annotation view (a handle).
            if let hit, hit !== annotation, hit.isDescendant(of: annotation) { return false }
            return true
        }

        // MARK: MarkerAnnotationDelegate (on-marker interactions -> ReviewQueue via the parent closures)

        func annotationDidTapManual(id: UUID) { parent.onSelectFace(id) }
        func annotationDidUpdateManual(id: UUID, imageRect: CGRect) { parent.onUpdateFace(id, imageRect) }
        func annotationDidRemoveManual(id: UUID) { parent.onRemoveFace(id) }
    }
}

// MARK: - FittingScrollView

/// A `UIScrollView` subclass that fires a callback in `layoutSubviews`, giving the coordinator a chance
/// to call `layoutForFit` after UIKit assigns the scroll view's real frame. Without this, `updateUIView`
/// can fire before the bounds are known and `layoutForFit` bails on the zero-bounds guard, leaving the
/// photo fully zoomed-in on first appearance.
private final class FittingScrollView: UIScrollView {
    var onBoundsChanged: ((UIScrollView) -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onBoundsChanged?(self)
    }
}
