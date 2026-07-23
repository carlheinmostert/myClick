import SwiftUI
import UIKit

/// Physical edge the shutter / bottom chrome hugs — ignore band lives on this edge so landscape
/// flips do not leave a dead zone on the wrong side of the glass.
enum ZoomChromeEdge: Equatable {
    case bottom
    case leading
    case trailing
}

/// Full-bleed viewfinder gestures: Variant G zoom (idle) + tap-to-focus / EV / AE-AF Lock.
///
/// Mount **above** `LivePreviewLayer` and **below** shutter / capsule / floating pill chrome so those
/// controls keep first hit rights. Peanut handles and `FloatingToolPill` live in `RingNavShell` above
/// `ViewfinderView`, so they naturally win over this overlay.
///
/// Drag ownership switches with focus chrome (`FocusController.ownsVerticalDrag`): idle → zoom;
/// reticle / lock → EV. Pinch + double-tap optical cycle are off while focus owns the drag.
struct ZoomGestureOverlay: UIViewRepresentable {
    let zoom: ZoomController
    let focus: FocusController
    var chromeEdge: ZoomChromeEdge = .bottom
    /// Shutter / bottom-chrome ignore band depth (mock ≈ 110 pt).
    var chromeBand: CGFloat = 110
    /// Extra ignore rects in this view's coordinates (zoom capsule frame, padded).
    var extraIgnoredRects: [CGRect] = []
    /// Preview image size for tap → device POI (letterbox-aware). Zero skips focus taps.
    var previewImageSize: CGSize = .zero
    /// Active Format aspect — drives presentation mapping for long-press POI (full-width preview).
    var formatAspect: CaptureAspectRatio? = nil
    var isFrontCamera: Bool = false
    /// Optional single-tap. Point + display size are this view's coordinates / bounds
    /// (same space as long-press → focus POI conversion).
    var onSingleTap: ((_ point: CGPoint, _ displaySize: CGSize) -> Void)? = nil
    /// When true, double-tap collapses presets only (no optical cycle). Single-tap / long-press
    /// collapse then still deliver focus / lock. Pan / pinch dismiss then continue as zoom / EV.
    var pullPresetsExpanded: Bool = false
    var onDismissPullExpand: (() -> Void)? = nil

    func makeUIView(context: Context) -> ZoomGestureView {
        let view = ZoomGestureView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: ZoomGestureView, context: Context) {
        context.coordinator.zoom = zoom
        context.coordinator.focus = focus
        context.coordinator.chromeEdge = chromeEdge
        context.coordinator.chromeBand = chromeBand
        context.coordinator.extraIgnoredRects = extraIgnoredRects
        context.coordinator.previewImageSize = previewImageSize
        context.coordinator.formatAspect = formatAspect
        context.coordinator.isFrontCamera = isFrontCamera
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.pullPresetsExpanded = pullPresetsExpanded
        context.coordinator.onDismissPullExpand = onDismissPullExpand
        context.coordinator.syncSingleTapEnabled()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(zoom: zoom, focus: focus, chromeEdge: chromeEdge, chromeBand: chromeBand)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var zoom: ZoomController
        var focus: FocusController
        var chromeEdge: ZoomChromeEdge
        var chromeBand: CGFloat
        var extraIgnoredRects: [CGRect] = []
        var previewImageSize: CGSize = .zero
        var formatAspect: CaptureAspectRatio? = nil
        var isFrontCamera: Bool = false
        var onSingleTap: ((_ point: CGPoint, _ displaySize: CGSize) -> Void)?
        var pullPresetsExpanded: Bool = false
        var onDismissPullExpand: (() -> Void)?

        private weak var view: ZoomGestureView?
        private var pan: UIPanGestureRecognizer!
        private var pinch: UIPinchGestureRecognizer!
        private var doubleTap: UITapGestureRecognizer!
        private var singleTap: UITapGestureRecognizer!
        private var longPress: UILongPressGestureRecognizer!
        private var dragArmed = false
        private var dragIsEV = false

        init(zoom: ZoomController, focus: FocusController,
             chromeEdge: ZoomChromeEdge, chromeBand: CGFloat) {
            self.zoom = zoom
            self.focus = focus
            self.chromeEdge = chromeEdge
            self.chromeBand = chromeBand
        }

        /// Collapse pull-expand chips + clear drag tip. Returns whether expand was up.
        @discardableResult
        private func dismissPullExpandIfNeeded() -> Bool {
            guard pullPresetsExpanded else { return false }
            onDismissPullExpand?()
            return true
        }

        func attach(to view: ZoomGestureView) {
            self.view = view

            pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            view.addGestureRecognizer(pan)

            pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
            pinch.delegate = self
            view.addGestureRecognizer(pinch)

            doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
            doubleTap.numberOfTapsRequired = 2
            doubleTap.delegate = self
            view.addGestureRecognizer(doubleTap)

            singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
            singleTap.numberOfTapsRequired = 1
            singleTap.delegate = self
            singleTap.require(toFail: doubleTap)
            view.addGestureRecognizer(singleTap)

            longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            longPress.minimumPressDuration = FocusMath.lockPressDuration
            longPress.allowableMovement = 12
            longPress.delegate = self
            view.addGestureRecognizer(longPress)

            // Long-press wins over single-tap when it fires; single-tap still requires double-tap to fail.
            singleTap.require(toFail: longPress)
        }

        func syncSingleTapEnabled() {
            singleTap?.isEnabled = onSingleTap != nil
        }

        @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
            guard let view else { return }
            let loc = gr.location(in: view)
            switch gr.state {
            case .began:
                dragArmed = false
                dragIsEV = false
                if isIgnored(loc, in: view) {
                    gr.state = .cancelled
                    return
                }
                // Collapse presets; allow this drag to continue as zoom / EV.
                dismissPullExpandIfNeeded()
            case .changed:
                if isIgnored(loc, in: view), !dragArmed { return }
                let t = gr.translation(in: view)
                if !dragArmed {
                    guard abs(t.y) >= ZoomMath.dragArmThreshold else { return }
                    guard abs(t.y) >= abs(t.x) else { return }
                    dragArmed = true
                    dismissPullExpandIfNeeded()
                    // Ownership sampled at arm time — a drag that armed as EV must not retarget focus on lift.
                    dragIsEV = focus.ownsVerticalDrag
                    if dragIsEV {
                        focus.beginEVDrag(atY: loc.y)
                    } else {
                        zoom.beginDrag(atY: loc.y)
                    }
                }
                if dragIsEV {
                    focus.updateEVDrag(atY: loc.y)
                } else {
                    zoom.updateDrag(atY: loc.y)
                }
            case .ended, .cancelled, .failed:
                if dragArmed {
                    if dragIsEV {
                        focus.endEVDrag()
                    } else {
                        zoom.endDrag()
                    }
                }
                dragArmed = false
                dragIsEV = false
            default:
                break
            }
        }

        @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
            // Spec: pinch off while focus chrome owns the vertical drag.
            if focus.ownsVerticalDrag {
                if gr.state == .began { gr.state = .cancelled }
                return
            }
            switch gr.state {
            case .began:
                if let view, isIgnored(gr.location(in: view), in: view) {
                    gr.state = .cancelled
                    return
                }
                dismissPullExpandIfNeeded()
                zoom.beginPinch()
                zoom.updatePinch(magnification: gr.scale)
            case .changed:
                zoom.updatePinch(magnification: gr.scale)
            case .ended, .cancelled, .failed:
                if zoom.isGestureActive { zoom.endPinch() }
            default:
                break
            }
        }

        @objc private func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            guard gr.state == .ended, let view else { return }
            guard !focus.ownsVerticalDrag else { return }
            let loc = gr.location(in: view)
            guard !isIgnored(loc, in: view) else { return }
            // Outside tap while expanded collapses only (no optical cycle).
            if dismissPullExpandIfNeeded() { return }
            zoom.cycleOpticalStop()
        }

        @objc private func handleSingleTap(_ gr: UITapGestureRecognizer) {
            guard gr.state == .ended, let view else { return }
            let loc = gr.location(in: view)
            guard !isIgnored(loc, in: view) else { return }
            // Outside tap while expanded: collapse chips, then still deliver tap-to-focus.
            // Do not swallow the viewfinder tap.
            dismissPullExpandIfNeeded()
            onSingleTap?(loc, view.bounds.size)
        }

        @objc private func handleLongPress(_ gr: UILongPressGestureRecognizer) {
            guard gr.state == .began, let view else { return }
            let loc = gr.location(in: view)
            guard !isIgnored(loc, in: view) else { return }
            // Collapse chips if needed, then still lock at this point (same as single-tap).
            dismissPullExpandIfNeeded()
            guard previewImageSize.width > 0, previewImageSize.height > 0 else { return }
            let displaySize = view.bounds.size
            let presented: CGRect = {
                guard let formatAspect else { return .zero }
                return CaptureAspectMaskGeometry.presentation(
                    imageSize: previewImageSize,
                    viewSize: displaySize,
                    aspect: formatAspect
                ).presentedImage
            }()
            focus.handleLongPress(
                at: loc,
                imageSize: previewImageSize,
                displaySize: displaySize,
                isFrontCamera: isFrontCamera,
                presentedImageRect: presented)
        }

        private func isIgnored(_ point: CGPoint, in view: UIView) -> Bool {
            let bounds = view.bounds
            switch chromeEdge {
            case .bottom:
                if point.y > bounds.maxY - chromeBand { return true }
            case .leading:
                if point.x < bounds.minX + chromeBand { return true }
            case .trailing:
                if point.x > bounds.maxX - chromeBand { return true }
            }
            for rect in extraIgnoredRects where rect.contains(point) {
                return true
            }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === pan && other === pinch { return false }
            if gestureRecognizer === pinch && other === pan { return false }
            if gestureRecognizer === longPress || other === longPress { return false }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldReceive touch: UITouch) -> Bool {
            guard let view else { return true }
            if gestureRecognizer === doubleTap
                || gestureRecognizer === pan
                || gestureRecognizer === singleTap
                || gestureRecognizer === longPress
            {
                return !isIgnored(touch.location(in: view), in: view)
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === pan,
               let pan = gestureRecognizer as? UIPanGestureRecognizer,
               let view {
                let t = pan.translation(in: view)
                if t == .zero { return true }
                return abs(t.y) >= abs(t.x)
            }
            if gestureRecognizer === pinch {
                return !focus.ownsVerticalDrag
            }
            if gestureRecognizer === doubleTap {
                return !focus.ownsVerticalDrag
            }
            return true
        }
    }
}

final class ZoomGestureView: UIView {}

/// Thin SwiftUI wrapper so `ViewfinderView` does not `@ObservedObject` the zoom / focus engines (AF99c).
struct ViewfinderZoomGestureLayer: View {
    let zoom: ZoomController
    let focus: FocusController
    var chromeEdge: ZoomChromeEdge
    var extraIgnoredRects: [CGRect] = []
    var previewImageSize: CGSize = .zero
    var formatAspect: CaptureAspectRatio? = nil
    var isFrontCamera: Bool = false
    var onSingleTap: ((_ point: CGPoint, _ displaySize: CGSize) -> Void)? = nil
    var pullPresetsExpanded: Bool = false
    var onDismissPullExpand: (() -> Void)? = nil

    var body: some View {
        ZoomGestureOverlay(
            zoom: zoom,
            focus: focus,
            chromeEdge: chromeEdge,
            extraIgnoredRects: extraIgnoredRects,
            previewImageSize: previewImageSize,
            formatAspect: formatAspect,
            isFrontCamera: isFrontCamera,
            onSingleTap: onSingleTap,
            pullPresetsExpanded: pullPresetsExpanded,
            onDismissPullExpand: onDismissPullExpand)
            .allowsHitTesting(true)
            .accessibilityIdentifier("viewfinder.zoom.gesture")
    }
}

/// Capsule frame in the shared viewfinder zoom coordinate space — fed to the gesture
/// overlay as an ignore rect so drag/double-tap never steal capsule taps.
enum ZoomCapsuleFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Dismisses the zoom / exposure coach when a real drag/pinch arms — observes engines in a zero-size
/// leaf so `ViewfinderView` body does not subscribe to factor ticks (AF99c).
struct ZoomCoachGestureDismiss: View {
    @ObservedObject var zoom: ZoomController
    @ObservedObject var focus: FocusController
    @Binding var showCoach: Bool

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onChange(of: zoom.isGestureActive) { _, gesturing in
                if gesturing, showCoach { showCoach = false }
            }
            .onChange(of: focus.isEVGestureActive) { _, gesturing in
                if gesturing, showCoach { showCoach = false }
            }
    }
}
