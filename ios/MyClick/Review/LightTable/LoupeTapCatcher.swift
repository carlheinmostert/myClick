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
/// recognizer (so it never fights SwiftUI's gestures) and (b) only BEGINS when `LoupeTapAdmission` says the touch
/// is the loupe's. Because it never sets `cancelsTouchesInView` and recognizes simultaneously, it is a pure
/// passive observer: SwiftUI's drag/magnify still recognize on the same touches, and a stationary tap fires our
/// handler while a pan/pinch fires theirs.
///
/// THE PRICE OF NEVER HIT-TESTING, and how C24 pays it. Because this recogniser observes the WINDOW, no SwiftUI
/// `contentShape`, `allowsHitTesting`, zIndex or overlay order can outrank it — a button drawn ON TOP of the
/// loupe gets its tap and the loupe gets the SAME tap. That is how tapping "Apply focus" also fired the face
/// marker underneath it. Chrome therefore has to say "this pixel is mine", and it does so by PLANTING A CLAIM as
/// part of painting itself (`ChromeTouchClaim`); `gestureRecognizerShouldBegin` reads the live claims and refuses.
/// Nothing downstream of the gate participates.
///
/// AND IT ASKS AS ITS OWN SURFACE (C24b). Observing the WINDOW also means observing chrome that belongs to
/// somebody else's screen: `RingNavShell` keeps `ViewfinderView` mounted under the Light Table, so the CAMERA's
/// floating toolbar — a second pill, at its own persisted rest — was claiming a full-width band over the picture
/// that no user could see, and dragging the camera pill dragged the dead band with it. So this catcher reads
/// `\.chromeTouchSurface` from where it is mounted (the Light Table) and asks the registry as that surface; a
/// claim drawn on the camera or the Stream no longer binds it. Unstamped hosts (the loupe rigs) read
/// `.anySurface` and behave exactly as they did at C24.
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
    /// C24b — the surface this observer lives on, read from where it is mounted rather than hardcoded, so the
    /// admission gate only respects chrome drawn on the SAME surface. `.anySurface` (an unstamped host) respects
    /// everything, which is the C24 behaviour.
    @Environment(\.chromeTouchSurface) private var chromeSurface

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
        context.coordinator.chromeSurface = chromeSurface
        context.coordinator.longPress?.isEnabled = livePressEnabled && onLivePressChanged != nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap, onDoubleTap: onDoubleTap,
                    onLivePressChanged: onLivePressChanged, livePressEnabled: livePressEnabled,
                    chromeSurface: chromeSurface)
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
        /// C24b — the surface this observer asks the claim registry as. See the type comment.
        var chromeSurface: ChromeTouchSurface
        weak var trackedView: PassThroughView?
        private weak var attachedWindow: UIWindow?
        private var singleTap: UITapGestureRecognizer?
        private var doubleTap: UITapGestureRecognizer?
        var longPress: UILongPressGestureRecognizer?

        init(onTap: @escaping (CGPoint) -> Void,
             onDoubleTap: @escaping (CGPoint) -> Void,
             onLivePressChanged: ((Bool) -> Void)?,
             livePressEnabled: Bool,
             chromeSurface: ChromeTouchSurface) {
            self.onTap = onTap
            self.onDoubleTap = onDoubleTap
            self.onLivePressChanged = onLivePressChanged
            self.livePressEnabled = livePressEnabled
            self.chromeSurface = chromeSurface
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

        /// THE LOUPE'S SINGLE ADMISSION GATE. Every recogniser on this coordinator — single tap, double tap and
        /// the Live long-press — passes through here, so a refusal is total: no handler downstream needs to know
        /// the surface exists.
        ///
        /// Three reasons to refuse, decided by the pure `LoupeTapAdmission`:
        ///   - X29 a sheet / dialog / alert is presented over the window (Import Photos, Hub, "Who is this?"): a
        ///     window-level recogniser is not silenced by SwiftUI `.allowsHitTesting` on the strip.
        ///   - C24 the touch landed on a DRAWN chrome surface that claimed it (`ChromeTouchClaimRegistry`). This
        ///     is the structural half of "if it is drawn, the tap belongs to it": the toolbar, its cascade, its
        ///     scrim, the loupe's own transport row and prompts all plant a claim as part of painting themselves,
        ///     and this gate reads them live. Without it a SwiftUI button ON TOP of the loupe still let the same
        ///     touch through to the photo, because this recogniser observes the window and never hit-tests —
        ///     device-proven ("Apply focus" fired the face marker underneath it). C24b scopes the ask to
        ///     `chromeSurface`, so chrome belonging to a surface that is NOT on screen (the camera's own pill,
        ///     mounted forever under the ring's Light Table) cannot claim a pixel of the picture.
        ///   - The touch landed outside the tracked view (off-glass). Checked LAST: the tracked view fills the
        ///     whole glass, so it is the weakest of the three tests, not the strongest.
        func gestureRecognizerShouldBegin(_ gr: UIGestureRecognizer) -> Bool {
            guard let v = trackedView, let window = v.window else { return false }
            if gr === longPress, !livePressEnabled { return false }
            let verdict = LoupeTapAdmission.verdict(
                point: gr.location(in: v),
                bounds: v.bounds,
                modalPresented: LightTableOverlayHitGate.windowHasPresentedModal(window),
                chromeClaim: ChromeTouchClaimRegistry.claim(at: gr.location(in: nil), in: window,
                                                            askedBy: chromeSurface))
            if case .refuseChrome(let label) = verdict {
                LoupeTapDiag.log("chrome-claim refuse label=\(label) loc=\(LoupeTapDiag.p(gr.location(in: v)))")
            }
            return verdict == .observe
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
