import XCTest
@testable import MyClick

/// Pure capture-mode selection helpers (#666). Styles-in-pill expand helpers from #667 were removed
/// when that requirement was pulled (founder device feedback on build 1531).
final class CaptureModeSelectionTests: XCTestCase {

    func test_allModes_arePhotoVideoLive() {
        XCTAssertEqual(CaptureMode.allCases.map(\.rawValue), ["photo", "video", "live"])
    }

    func test_tappingDifferentMode_selectsAndCollapses() {
        let result = CaptureModeSelection.resolveTap(current: .photo, tapped: .video)
        XCTAssertEqual(result.mode, .video)
        XCTAssertFalse(result.keepExpanded)
    }

    func test_tappingSameMode_keepsModeAndCollapses() {
        let result = CaptureModeSelection.resolveTap(current: .live, tapped: .live)
        XCTAssertEqual(result.mode, .live)
        XCTAssertFalse(result.keepExpanded)
    }

    func test_expandMode_returnsCaptureModeRow() {
        XCTAssertEqual(CaptureModeSelection.expandMode(collapsing: .styles), .captureMode)
        XCTAssertEqual(CaptureModeSelection.expandMode(collapsing: nil), .captureMode)
    }

    func test_accessibilityNames_areDistinct() {
        let names = Set(CaptureMode.allCases.map(\.accessibilityName))
        XCTAssertEqual(names.count, 3)
    }
}

/// Style rack family-chip selection still holds after the #667 revert (detached slab restored).
final class StyleRackSelectionTests: XCTestCase {
    func test_familySelection_unchanged() {
        XCTAssertTrue(StyleRackSelection.isSelected(chip: .mosaic(.square), selected: .mosaic(.hex)))
        XCTAssertTrue(StyleRackSelection.isSelected(chip: .sticker(.smiley), selected: .sticker(.heart)))
        XCTAssertFalse(StyleRackSelection.isSelected(chip: .mosaic(.square), selected: .sticker(.smiley)))
    }
}
