import SwiftUI
import UIKit

// MARK: - TapConsumingControl — a real UIKit `UIControl` the grid's tap arbitration can find (FIX 1)
//
// THE BUG this fixes: the Stream grid's single-tap recognizer yields the touch to any `UIControl` under it
// (`StreamGridView.Coordinator.gestureRecognizer(_:shouldReceive:)` walks up from the hit-tested view and returns
// `false` the moment it finds a `UIControl`). But the in-cell controls — the heart, the hide EYE, the play glyph —
// were SwiftUI `Button`s, and a SwiftUI `Button` (even `.buttonStyle(.plain)`) does NOT surface as a `UIControl`
// in the UIKit view hierarchy that hit-test walks. So the `is UIControl` check NEVER matched, the grid's tap
// always fired, and every tap on those controls opened 1-up instead of loving / hiding / playing.
//
// THE FIX: host each control's TAP AREA as a genuine `UIControl` via `UIViewRepresentable`. Now the hit-test
// finds a real `UIControl`, the grid's arbitration yields, and THIS control performs the action + consumes the
// tap. The visual glyph is drawn by SwiftUI behind the (transparent) control, so the look is unchanged. Because
// the control OWNS the touch, a tap on it never double-fires with the grid tap, while a tap ELSEWHERE in the cell
// still falls through to the grid and opens 1-up.
//
// This works in EVERY host (the grid `UICollectionView` cell AND the pure-SwiftUI one-up / Focus surfaces): a
// `UIControl` tracks its own `.touchUpInside` regardless of the surrounding gesture stack, exactly as the old
// `Button` did — so replacing the `Button` with a glyph + this control keeps the one-up controls working while
// fixing the grid. Pure on-device UI plumbing: no protocol, no server seam, no EXIF/XMP.
struct TapConsumingControl: UIViewRepresentable {
    /// The action to run on a tap-up inside the control's bounds.
    var onTap: () -> Void
    /// Mirrored onto the `UIControl` so VoiceOver still describes the (now non-`Button`) control.
    var accessibilityLabel: String? = nil

    func makeUIView(context: Context) -> UIControl {
        let control = UIControl()
        // A CLEAR background stays hit-testable (unlike `alpha == 0` / `isUserInteractionEnabled == false`, which
        // `hitTest` skips) — the whole point is that the grid's `cv.hitTest` FINDS this control under the touch.
        control.backgroundColor = .clear
        control.addTarget(context.coordinator, action: #selector(Coordinator.fire), for: .touchUpInside)
        if let accessibilityLabel {
            control.isAccessibilityElement = true
            control.accessibilityTraits = .button
            control.accessibilityLabel = accessibilityLabel
        }
        return control
    }

    func updateUIView(_ uiView: UIControl, context: Context) {
        // Keep the closure fresh across re-renders (the model's state — e.g. the heart's target id — is captured
        // in `onTap` and re-created every SwiftUI update).
        context.coordinator.onTap = onTap
        if let accessibilityLabel { uiView.accessibilityLabel = accessibilityLabel }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    final class Coordinator {
        var onTap: () -> Void
        init(onTap: @escaping () -> Void) { self.onTap = onTap }
        @objc func fire() { onTap() }
    }
}

extension View {
    /// Overlay a real `UIControl` tap target (FIX 1) of side `diameter`, centred over this glyph. The glyph stays
    /// a pure non-interactive visual; the transparent control on top OWNS + CONSUMES the tap so the grid's
    /// single-tap arbitration yields to it (it is a real `UIControl`). `diameter` sets the tap-zone size — see the
    /// call sites for the FIX 3 expansion (~2× the glyph, never below 44pt).
    func streamTapZone(diameter: CGFloat, accessibilityLabel: String? = nil,
                       onTap: @escaping () -> Void) -> some View {
        overlay(
            TapConsumingControl(onTap: onTap, accessibilityLabel: accessibilityLabel)
                .frame(width: diameter, height: diameter)
        )
    }
}
