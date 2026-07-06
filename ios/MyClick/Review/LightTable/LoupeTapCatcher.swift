import SwiftUI
import UIKit

/// K16, FOURTH FIX — a UIKit `UITapGestureRecognizer` overlay that catches the loupe's face-fix single tap
/// DETERMINISTICALLY, coexisting with SwiftUI's pan/pinch/double-tap via proper UIGestureRecognizer
/// simultaneous-recognition and require-to-fail relationships.
///
/// WHY UIKIT, AFTER THREE SwiftUI ATTEMPTS FAILED ON DEVICE.
///   1. 742197d5 — hit-slop inside the handler; the handler never ran (the tap never arrived).
///   2. 362f61b6 — a container-level `.highPriorityGesture(SpatialTapGesture(count:1))` beside the pan drag;
///      SwiftUI's arbitration never delivered it against the greedy drag+magnify set.
///   3. (third) — a raw-touch probe on a `.simultaneousGesture(DragGesture(minimumDistance:0))`. The device
///      `loupe-tap-diag.txt` proved the fatal flaw: that simultaneous min-0 drag's `.onEnded` is DROPPED
///      whenever SwiftUI's high-priority drag/magnify claims the touch sequence — the log shows isolated taps
///      with a `down` line and NO matching `up` line (the gesture was CANCELLED, not ended), and even the
///      `up verdict=tap` cases never advanced to routing because the whole SwiftUI-simultaneous channel is at
///      the mercy of the same arbitration. There is no reliable SwiftUI seam here.
///
/// A UIKit `UITapGestureRecognizer` on a sibling overlay is the correct robust tool: it has its OWN touch
/// delivery independent of SwiftUI's gesture graph, it fires `.recognized` EXACTLY on a stationary press-and-
/// lift (UIKit's own tap tolerance handles finger drift), and its delegate makes it coexist with the SwiftUI
/// pan/pinch (simultaneous) while yielding to a genuine double-tap (require-to-fail). It cannot be starved by
/// SwiftUI because it is not in SwiftUI's arbitration at all.
///
/// COORDINATES. The overlay fills the SAME true-glass container the SwiftUI loupe lays out in, so a tap's
/// `location(in:)` against the overlay's own view is already in true-glass-local points — exactly the space the
/// SwiftUI side calls `loupeSpace`. The Swift closure maps it into aperture-local space and routes, identical to
/// the retired probe. `allowsHitTesting`/`.contentShape` stay on the SwiftUI side; this overlay is transparent
/// and does NOT consume touches (its recognizer observes; `cancelsTouchesInView = false`), so the SwiftUI
/// pan/pinch/double-tap underneath keep working.
struct LoupeTapCatcher: UIViewRepresentable {
    /// Fires on a recognised single tap (double-tap already ruled out), with the point in the overlay's own
    /// local space (== the loupe true-glass space). The Swift side maps + routes it.
    let onTap: (CGPoint) -> Void
    /// Fires on a recognised double tap, with the point in the overlay's local space. Wired so the ONE double-tap
    /// recognizer lives here too — that makes the require-to-fail relationship real (the single waits for THIS to
    /// fail), instead of racing SwiftUI's own double-tap. The Swift side runs the K32 strip<->100% toggle.
    let onDoubleTap: (CGPoint) -> Void

    func makeUIView(context: Context) -> TapCatcherView {
        let view = TapCatcherView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true

        let doubleTap = UITapGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = context.coordinator
        doubleTap.cancelsTouchesInView = false
        doubleTap.delaysTouchesEnded = false
        view.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.delegate = context.coordinator
        singleTap.cancelsTouchesInView = false
        singleTap.delaysTouchesEnded = false
        // The single fires only once the double has FAILED — a real require-to-fail, so a double-tap never leaks
        // a single place/select and a lone tap still resolves after the brief double-tap window.
        singleTap.require(toFail: doubleTap)
        view.addGestureRecognizer(singleTap)

        context.coordinator.singleTap = singleTap
        return view
    }

    func updateUIView(_ uiView: TapCatcherView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onDoubleTap = onDoubleTap
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap, onDoubleTap: onDoubleTap) }

    /// A plain transparent view. It DOES enable interaction (so its recognizers receive touches) but the
    /// recognizers `cancelsTouchesInView = false`, so touches still flow through to the SwiftUI gestures
    /// underneath — the overlay observes taps without stealing pan/pinch/drag.
    final class TapCatcherView: UIView {}

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTap: (CGPoint) -> Void
        var onDoubleTap: (CGPoint) -> Void
        weak var singleTap: UITapGestureRecognizer?

        init(onTap: @escaping (CGPoint) -> Void, onDoubleTap: @escaping (CGPoint) -> Void) {
            self.onTap = onTap
            self.onDoubleTap = onDoubleTap
        }

        @objc func handleSingleTap(_ gr: UITapGestureRecognizer) {
            guard let v = gr.view else { return }
            onTap(gr.location(in: v))
        }

        @objc func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            guard let v = gr.view else { return }
            onDoubleTap(gr.location(in: v))
        }

        /// COEXIST WITH SWIFTUI. Return true for EVERY other recognizer so our taps run alongside SwiftUI's
        /// pan/pinch/drag (which live in a separate recognizer graph). Without this, UIKit could make our tap
        /// and a SwiftUI drag mutually exclusive on the same view hierarchy and one would starve the other —
        /// the very failure we are escaping. Simultaneous recognition is safe: a tap and a pan are disjoint
        /// motions, so only one actually fires per touch.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
