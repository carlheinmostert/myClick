import SwiftUI
import UIKit
import XCTest
@testable import MyClick

final class ExclusiveScrubSliderTests: XCTestCase {
    func test_configuredSlider_isExclusiveAndUsesRange() {
        let slider = ExclusiveScrubSlider.makeConfiguredSlider(value: 0.5, range: 0...1)
        XCTAssertTrue(slider.isExclusiveTouch)
        XCTAssertTrue(slider.isContinuous)
        XCTAssertEqual(slider.minimumValue, 0, accuracy: 0.0001)
        XCTAssertEqual(slider.maximumValue, 1, accuracy: 0.0001)
        XCTAssertEqual(slider.value, 0.5, accuracy: 0.0001)
    }

    @MainActor
    func test_valueChanged_forwardsLiveSeconds() {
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

        XCTAssertEqual(binding, 4.5, accuracy: 0.001)
        XCTAssertEqual(received, [4.5])
    }
}
