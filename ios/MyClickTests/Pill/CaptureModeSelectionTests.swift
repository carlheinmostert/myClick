import XCTest
@testable import MyClick

/// Pure capture-mode selection + expanding-row helpers (#666 / #667). No SwiftUI host.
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

    func test_expandStyles_returnsStylesRow() {
        XCTAssertEqual(CaptureModeSelection.expandStyles(collapsing: .captureMode), .styles)
        XCTAssertEqual(CaptureModeSelection.expandStyles(collapsing: nil), .styles)
    }

    func test_accessibilityNames_areDistinct() {
        let names = Set(CaptureMode.allCases.map(\.accessibilityName))
        XCTAssertEqual(names.count, 3)
    }
}

/// Style rack family-chip selection still holds after the #667 in-pill migration.
final class StyleRackEmbeddedTests: XCTestCase {
    func test_familySelection_unchanged() {
        XCTAssertTrue(StyleRackSelection.isSelected(chip: .mosaic(.square), selected: .mosaic(.hex)))
        XCTAssertTrue(StyleRackSelection.isSelected(chip: .sticker(.smiley), selected: .sticker(.heart)))
        XCTAssertFalse(StyleRackSelection.isSelected(chip: .mosaic(.square), selected: .sticker(.smiley)))
    }
}
