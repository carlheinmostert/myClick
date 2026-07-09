import XCTest
import UIKit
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
}
