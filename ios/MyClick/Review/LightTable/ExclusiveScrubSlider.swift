import SwiftUI
import UIKit

/// UIKit `UISlider` with `isExclusiveTouch = true` so a finger on the scrub thumb cannot also
/// drive a sibling SwiftUI pan/slide (loupe photo drag). Used by Live Photo key-photo scrub and
/// video Show-anyway mid-clip scrub — both sit above the loupe's high-priority drag host.
///
/// `onValueChanged` fires with the slider's live value on every tick (and on touch-up). Callers
/// that seek an AVPlayer MUST use this — not `onEditingChanged` alone — because updating a
/// `@Binding` and then reading it in the same coordinator turn still sees the stale value
/// (ORTU 1566: scrub moved the label but never sought the visible frame).
struct ExclusiveScrubSlider: UIViewRepresentable {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var onEditingChanged: (Bool) -> Void
    /// Live value from the UISlider (authoritative during drag). Prefer this for seek.
    var onValueChanged: (Double) -> Void = { _ in }
    /// X34 — when false the UISlider is a VISUAL track only (no touch handling), driven by an ancestor
    /// `.highPriorityGesture`. The loupe Live key-photo scrub uses this: its bare UIKit touch lost the arbitration
    /// to the loupe container's SwiftUI high-priority pan (the photo panned instead of the scrubber, X34/1616), so
    /// a SwiftUI high-priority drag on the frontmost track drives the value and this slider only shows it.
    var isInteractive: Bool = true

    func makeUIView(context: Context) -> UISlider {
        let slider = Self.makeConfiguredSlider(value: value, range: range)
        slider.isUserInteractionEnabled = isInteractive
        slider.addTarget(context.coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.touchDown(_:)), for: .touchDown)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.touchUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return slider
    }

    /// Shared UISlider setup (exclusive touch is the load-bearing anti-steal flag for loupe pan).
    static func makeConfiguredSlider(value: Double, range: ClosedRange<Double>) -> UISlider {
        let slider = UISlider()
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.value = Float(value)
        slider.isExclusiveTouch = true
        slider.isContinuous = true
        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.35)
        return slider
    }

    func updateUIView(_ uiView: UISlider, context: Context) {
        context.coordinator.parent = self
        uiView.isUserInteractionEnabled = isInteractive
        uiView.minimumValue = Float(range.lowerBound)
        uiView.maximumValue = Float(range.upperBound)
        // Avoid fighting an in-flight drag with binding echoes from the parent.
        if !context.coordinator.isEditing {
            let next = Float(value)
            if abs(uiView.value - next) > 0.000_5 {
                uiView.value = next
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: ExclusiveScrubSlider
        var isEditing = false

        init(_ parent: ExclusiveScrubSlider) { self.parent = parent }

        @objc func touchDown(_ sender: UISlider) {
            isEditing = true
            parent.onEditingChanged(true)
        }

        @objc func valueChanged(_ sender: UISlider) {
            let v = Double(sender.value)
            parent.value = v
            parent.onValueChanged(v)
        }

        /// Test seam — same as the @objc valueChanged target (ORTU 1566 seek wiring).
        func applyValueForTest(_ sender: UISlider) {
            valueChanged(sender)
        }

        @objc func touchUp(_ sender: UISlider) {
            let v = Double(sender.value)
            parent.value = v
            parent.onValueChanged(v)
            isEditing = false
            parent.onEditingChanged(false)
        }
    }
}
