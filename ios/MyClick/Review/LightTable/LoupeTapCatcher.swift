import SwiftUI
import UIKit

/// K16 + K32, FIFTH FIX — a UIKit tap observer that catches the loupe's face-fix tap by attaching a
/// `UITapGestureRecognizer` to the WINDOW (not to a hit-testable overlay), so it OBSERVES every touch without
/// intercepting any — SwiftUI's pan/pinch/drag under it keep working, AND the tap fires reliably.
///
/// TWO BUGS THIS FIXES (device build 1419):
///
///  - K16 taps SPARSE / mostly MISSED. The fourth fix put a `UITapGestureRecognizer` on a HIT-TESTABLE overlay
///    (`isUserInteractionEnabled = true`, `allowsHitTesting(true)`). That overlay became the hit-test TARGET, so
///    touches were delivered to IT — and a recognizer sharing the window with SwiftUI's high-priority
///    drag/magnify gets `touchesCancelled` the instant that DragGesture(min:6)/MagnifyGesture begins (routine
///    finger drift), plus `require(toFail: doubleTap)` delayed/dropped the single. Net: most taps lost.
///
///  - K32 PINCH DEAD at 100%. The same hit-testable overlay SWALLOWED the touch before SwiftUI's `MagnifyGesture`
///    (attached to the sibling SwiftUI host UNDER the overlay) could see it — a sibling gesture recognizer is not
///    in the overlay's responder/hit chain, so `cancelsTouchesInView = false` did NOT hand it the touch. Pinch
///    never received touches, so it could not zoom.
///
/// THE FIX — OBSERVE FROM THE WINDOW, NEVER INTERCEPT. The representable's view returns `nil` from `hitTest`, so
/// it is completely transparent to hit-testing: every touch passes straight through to the SwiftUI host beneath,
/// which drives pan/pinch/drag exactly as before (pinch restored). To still SEE taps, we add ONE
/// `UITapGestureRecognizer` to the view's WINDOW when it mounts. A window-level recognizer observes all touches
/// in the window regardless of which view is hit; its delegate (a) recognizes SIMULTANEOUSLY with every other
/// recognizer (so it never fights SwiftUI's gestures) and (b) only BEGINS when the touch is inside our tracked
/// view's bounds (so a tap elsewhere — the pill, the strip — is ignored). Because it never sets
/// `cancelsTouchesInView` and recognizes simultaneously, it is a pure passive observer: SwiftUI's drag/magnify
/// still recognize on the same touches, and a stationary tap fires our handler while a pan/pinch fires theirs.
///
/// SINGLE vs DOUBLE. Both recognizers live on the window; the single `require(toFail:)`s the double so a
/// double-tap never leaks a single. This require-to-fail is safe HERE (unlike the fourth fix) because neither
/// recognizer competes with SwiftUI for the touch — they observe simultaneously — so there is no cross-graph
/// stall to delay the double's failure; a lone tap resolves after the brief system double-tap interval.
///
/// COORDINATES. We report the tap in the TRACKED VIEW's own space (`location(in: trackedView)`) — that view
/// fills the true-glass container, so the point is loupe-space, exactly what the SwiftUI side expects.
struct LoupeTapCatcher: UIViewRepresentable {
    let onTap: (CGPoint) -> Void
    let onDoubleTap: (CGPoint) -> Void
    /// X5 — optional Live Photo long-press. `true` while held after duration; `false` on release/cancel.
    var onLivePressChanged: ((Bool) -> Void)? = nil
    /// When false, the long-press recognizer is disabled (stills / plain video).
    var livePressEnabled: Bool = false

    func makeUIView(context: Context) -> PassThroughView {
        let view = PassThroughView()
        context.coordinator.trackedView = view
        view.onMoveToWindow = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateUIView(_ uiView: PassThroughView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onDoubleTap = onDoubleTap
        context.coordinator.onLivePressChanged = onLivePressChanged
        context.coordinator.livePressEnabled = livePressEnabled
        context.coordinator.longPress?.isEnabled = livePressEnabled && onLivePressChanged != nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap, onDoubleTap: onDoubleTap,
                    onLivePressChanged: onLivePressChanged, livePressEnabled: livePressEnabled)
    }

    /// A fully hit-transparent view: `hitTest` always returns nil, so it NEVER intercepts a touch — the SwiftUI
    /// host beneath receives every touch and drives pan/pinch/drag. It exists only to (a) define the region the
    /// window recognizer filters to, and (b) hand us the window on mount so we can attach the observers.
    final class PassThroughView: UIView {
        var onMoveToWindow: ((UIWindow?) -> Void)?
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onMoveToWindow?(window)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTap: (CGPoint) -> Void
        var onDoubleTap: (CGPoint) -> Void
        var onLivePressChanged: ((Bool) -> Void)?
        var livePressEnabled: Bool
        weak var trackedView: PassThroughView?
        private weak var attachedWindow: UIWindow?
        private var singleTap: UITapGestureRecognizer?
        private var doubleTap: UITapGestureRecognizer?
        var longPress: UILongPressGestureRecognizer?

        init(onTap: @escaping (CGPoint) -> Void,
             onDoubleTap: @escaping (CGPoint) -> Void,
             onLivePressChanged: ((Bool) -> Void)?,
             livePressEnabled: Bool) {
            self.onTap = onTap
            self.onDoubleTap = onDoubleTap
            self.onLivePressChanged = onLivePressChanged
            self.livePressEnabled = livePressEnabled
        }

        /// Attach the observer recognizers to the window once (idempotent). Detach from a previous window if the
        /// view moved (loupe re-mount) or unmounted (window nil), so we never leak a recognizer on a dead window.
        func attach(to window: UIWindow?) {
            if attachedWindow === window { return }
            if let old = attachedWindow {
                if let s = singleTap { old.removeGestureRecognizer(s) }
                if let d = doubleTap { old.removeGestureRecognizer(d) }
                if let lp = longPress { old.removeGestureRecognizer(lp) }
            }
            singleTap = nil
            doubleTap = nil
            longPress = nil
            attachedWindow = window
            guard let window else { return }

            let dbl = UITapGestureRecognizer(target: self, action: #selector(handleDouble(_:)))
            dbl.numberOfTapsRequired = 2
            dbl.delegate = self
            window.addGestureRecognizer(dbl)

            let sgl = UITapGestureRecognizer(target: self, action: #selector(handleSingle(_:)))
            sgl.numberOfTapsRequired = 1
            sgl.delegate = self
            sgl.require(toFail: dbl)
            window.addGestureRecognizer(sgl)

            let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            lp.minimumPressDuration = LivePhotoApertureChrome.minimumPressDuration
            lp.allowableMovement = LivePhotoApertureChrome.maximumMovement
            lp.delegate = self
            // X34 (Carl 2026-07-14) — do NOT cancel touches when the Live motion-preview long-press recognises, so a
            // key-photo scrub that starts with a brief dwell isn't stolen from the loupe scrubber's UISlider (matches
            // the strip's `StripLivePressCatcher`, which sets this false for exactly this reason).
            lp.cancelsTouchesInView = false
            lp.isEnabled = livePressEnabled && onLivePressChanged != nil
            window.addGestureRecognizer(lp)

            singleTap = sgl
            doubleTap = dbl
            longPress = lp
        }

        @objc private func handleSingle(_ gr: UITapGestureRecognizer) {
            guard let v = trackedView else { return }
            onTap(gr.location(in: v))
        }

        @objc private func handleDouble(_ gr: UITapGestureRecognizer) {
            guard let v = trackedView else { return }
            onDoubleTap(gr.location(in: v))
        }

        @objc private func handleLongPress(_ gr: UILongPressGestureRecognizer) {
            guard livePressEnabled, onLivePressChanged != nil else { return }
            switch gr.state {
            case .began:
                onLivePressChanged?(true)
            case .ended, .cancelled, .failed:
                onLivePressChanged?(false)
            default:
                break
            }
        }

        // MARK: UIGestureRecognizerDelegate

        /// Only begin when the touch lands inside our tracked view's bounds — a tap on the pill / strip / chrome
        /// elsewhere in the window is ignored. This is what scopes the window-level observer to the loupe photo.
        /// X29 — also refuse while any sheet/alert is presented over the window (Import Photos, Hub, etc.):
        /// a window-level recognizer is not silenced by SwiftUI `.allowsHitTesting` on the strip.
        func gestureRecognizerShouldBegin(_ gr: UIGestureRecognizer) -> Bool {
            guard let v = trackedView, let window = v.window else { return false }
            if LightTableOverlayHitGate.windowHasPresentedModal(window) { return false }
            if gr === longPress, !livePressEnabled { return false }
            let p = gr.location(in: v)
            return v.bounds.contains(p)
        }

        /// Recognize SIMULTANEOUSLY with every other recognizer (crucially SwiftUI's pan/pinch/drag), so the
        /// observer never fights them for the touch — they all see it, and a stationary tap resolves here while a
        /// pan/pinch resolves there. This is what keeps the catcher a pure passive observer.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
