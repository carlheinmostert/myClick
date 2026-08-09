import SwiftUI
import UIKit

/// An exclusive-touch slider so scrubbing cannot also drive the loupe's pan/slide gesture.
struct ExclusiveScrubSlider: UIViewRepresentable {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var onEditingChanged: (Bool) -> Void
    /// Delivers the UISlider's live value; AVPlayer seeking must not read a stale binding echo.
    var onValueChanged: (Double) -> Void = { _ in }

    func makeUIView(context: Context) -> UISlider {
        let slider = Self.makeConfiguredSlider(value: value, range: range)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.touchDown(_:)), for: .touchDown)
        slider.addTarget(
            context.coordinator,
            action: #selector(Coordinator.touchUp(_:)),
            for: [.touchUpInside, .touchUpOutside, .touchCancel]
        )
        return slider
    }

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

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.parent = self
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        if !context.coordinator.isEditing {
            let next = Float(value)
            if abs(slider.value - next) > 0.000_5 { slider.value = next }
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
            let value = Double(sender.value)
            parent.value = value
            parent.onValueChanged(value)
        }

        func applyValueForTest(_ sender: UISlider) {
            valueChanged(sender)
        }

        @objc func touchUp(_ sender: UISlider) {
            let value = Double(sender.value)
            parent.value = value
            parent.onValueChanged(value)
            isEditing = false
            parent.onEditingChanged(false)
        }
    }
}
