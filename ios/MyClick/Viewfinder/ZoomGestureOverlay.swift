import SwiftUI
import UIKit

/// Physical edge the shutter / bottom chrome hugs — ignore band lives on this edge so landscape
/// flips do not leave a dead zone on the wrong side of the glass.
enum ZoomChromeEdge: Equatable {
    case bottom
    case leading
    case trailing
}

/// Full-bleed viewfinder zoom gestures (Variant G): vertical drag, pinch, double-tap cycle.
///
/// Mount **above** `LivePreviewLayer` and **below** shutter / capsule / floating pill chrome so those
/// controls keep first hit rights. Peanut handles and `FloatingToolPill` live in `RingNavShell` above
/// `ViewfinderView`, so they naturally win over this overlay.
///
/// Single taps are intentionally **not** consumed — left free for future tap-to-focus. Drag arms only
/// after `ZoomMath.dragArmThreshold` of vertical travel; double-tap is a dedicated recognizer.
struct ZoomGestureOverlay: UIViewRepresentable {
    let zoom: ZoomController
    var chromeEdge: ZoomChromeEdge = .bottom
    /// Shutter / bottom-chrome ignore band depth (mock ≈ 110 pt).
    var chromeBand: CGFloat = 110
    /// Extra ignore rects in this view's coordinates (zoom capsule frame, padded).
    var extraIgnoredRects: [CGRect] = []
    /// Optional single-tap handler (coach tap-outside). Nil keeps single taps free for tap-to-focus.
    var onIdleTap: (() -> Void)? = nil

    func makeUIView(context: Context) -> ZoomGestureView {
        let view = ZoomGestureView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: ZoomGestureView, context: Context) {
        context.coordinator.zoom = zoom
        context.coordinator.chromeEdge = chromeEdge
        context.coordinator.chromeBand = chromeBand
        context.coordinator.extraIgnoredRects = extraIgnoredRects
        context.coordinator.onIdleTap = onIdleTap
        context.coordinator.syncIdleTapEnabled()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(zoom: zoom, chromeEdge: chromeEdge, chromeBand: chromeBand)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var zoom: ZoomController
        var chromeEdge: ZoomChromeEdge
        var chromeBand: CGFloat
        var extraIgnoredRects: [CGRect] = []
        var onIdleTap: (() -> Void)?

        private weak var view: ZoomGestureView?
        private var pan: UIPanGestureRecognizer!
        private var pinch: UIPinchGestureRecognizer!
        private var doubleTap: UITapGestureRecognizer!
        private var idleTap: UITapGestureRecognizer!
        private var dragArmed = false

        init(zoom: ZoomController, chromeEdge: ZoomChromeEdge, chromeBand: CGFloat) {
            self.zoom = zoom
            self.chromeEdge = chromeEdge
            self.chromeBand = chromeBand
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

            idleTap = UITapGestureRecognizer(target: self, action: #selector(handleIdleTap(_:)))
            idleTap.numberOfTapsRequired = 1
            idleTap.delegate = self
            idleTap.require(toFail: doubleTap)
            idleTap.isEnabled = false
            view.addGestureRecognizer(idleTap)
        }

        func syncIdleTapEnabled() {
            idleTap?.isEnabled = onIdleTap != nil
        }

        @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
            guard let view else { return }
            let loc = gr.location(in: view)
            switch gr.state {
            case .began:
                dragArmed = false
                if isIgnored(loc, in: view) {
                    gr.state = .cancelled
                    return
                }
            case .changed:
                if isIgnored(loc, in: view), !dragArmed { return }
                let t = gr.translation(in: view)
                if !dragArmed {
                    guard abs(t.y) >= ZoomMath.dragArmThreshold else { return }
                    guard abs(t.y) >= abs(t.x) else { return }
                    dragArmed = true
                    zoom.beginDrag(atY: loc.y)
                }
                zoom.updateDrag(atY: loc.y)
            case .ended, .cancelled, .failed:
                if dragArmed { zoom.endDrag() }
                dragArmed = false
            default:
                break
            }
        }

        @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
            switch gr.state {
            case .began:
                if let view, isIgnored(gr.location(in: view), in: view) {
                    gr.state = .cancelled
                    return
                }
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
            let loc = gr.location(in: view)
            guard !isIgnored(loc, in: view) else { return }
            zoom.cycleOpticalStop()
        }

        @objc private func handleIdleTap(_ gr: UITapGestureRecognizer) {
            guard gr.state == .ended, let view else { return }
            let loc = gr.location(in: view)
            guard !isIgnored(loc, in: view) else { return }
            onIdleTap?()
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
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldReceive touch: UITouch) -> Bool {
            guard let view else { return true }
            if gestureRecognizer === doubleTap
                || gestureRecognizer === pan
                || gestureRecognizer === idleTap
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
            return true
        }
    }
}

final class ZoomGestureView: UIView {}

/// Thin SwiftUI wrapper so `ViewfinderView` does not `@ObservedObject` the zoom engine (AF99c).
struct ViewfinderZoomGestureLayer: View {
    let zoom: ZoomController
    var chromeEdge: ZoomChromeEdge
    var extraIgnoredRects: [CGRect] = []
    var onIdleTap: (() -> Void)? = nil

    var body: some View {
        ZoomGestureOverlay(
            zoom: zoom,
            chromeEdge: chromeEdge,
            extraIgnoredRects: extraIgnoredRects,
            onIdleTap: onIdleTap)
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

/// Dismisses the zoom coach when a real drag/pinch arms — observes `ZoomController` in a zero-size
/// leaf so `ViewfinderView` body does not subscribe to factor ticks (AF99c).
struct ZoomCoachGestureDismiss: View {
    @ObservedObject var zoom: ZoomController
    @Binding var showCoach: Bool

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onChange(of: zoom.isGestureActive) { _, gesturing in
                if gesturing, showCoach { showCoach = false }
            }
    }
}
