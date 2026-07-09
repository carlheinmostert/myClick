import XCTest
import UIKit
import SwiftUI
@testable import MyClick

/// Gesture-steal guard for loupe scrubbers (#679 follow-on): the UIKit slider must
/// claim exclusive touch so the loupe pan/slide cannot co-drive the same finger.
final class ExclusiveScrubSliderTests: XCTestCase {

    func test_configuredSlider_setsExclusiveTouch() {
        let slider = ExclusiveScrubSlider.makeConfiguredSlider(value: 0.5, range: 0...1)
        XCTAssertTrue(slider.isExclusiveTouch,
                      "scrub slider must own the finger so loupe pan cannot steal the drag")
        XCTAssertEqual(slider.minimumValue, 0, accuracy: 0.0001)
        XCTAssertEqual(slider.maximumValue, 1, accuracy: 0.0001)
        XCTAssertEqual(slider.value, 0.5, accuracy: 0.0001)
    }

    @MainActor
    func test_valueChanged_forwardsLiveSeconds_viaOnValueChanged() {
        // ORTU 1566: seek must use the UISlider's live value from onValueChanged —
        // not a stale binding read inside onEditingChanged.
        var received: [Double] = []
        var binding = 0.0
        let representable = ExclusiveScrubSlider(
            value: Binding(get: { binding }, set: { binding = $0 }),
            range: 0...10,
            onEditingChanged: { _ in },
            onValueChanged: { received.append($0) })
        let coordinator = representable.makeCoordinator()
        let slider = ExclusiveScrubSlider.makeConfiguredSlider(value: 0, range: 0...10)
        slider.value = 4.5
        coordinator.applyValueForTest(slider)
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0], 4.5, accuracy: 0.001)
        XCTAssertEqual(binding, 4.5, accuracy: 0.001)
    }
}
