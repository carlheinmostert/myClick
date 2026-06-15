import XCTest
import CoreGraphics
@testable import MyClick

/// The manual-obscure MODE GATE — the fix for the browse-time accidental-placement bug. Pure routing + gate
/// logic (no SwiftUI): an empty-space tap only PLACES a mask when the shared mode is ON; selecting / toggling
/// an existing region is unaffected by the mode.
final class ManualObscureModeTests: XCTestCase {
    private func region(_ rect: CGRect, manual: Bool) -> PhotoTapRouter.Region {
        PhotoTapRouter.Region(id: UUID(), rect: rect, isManual: manual)
    }

    func test_emptyTap_routesToAddManual() {
        // Sanity: an empty-space tap (no region under the finger, no selection) is `.addManual` — unchanged.
        let action = PhotoTapRouter.route(imagePoint: CGPoint(x: 5, y: 5), regions: [], hasSelection: false)
        XCTAssertEqual(action, .addManual)
    }

    func test_addManual_gatedByMode() {
        // OFF -> do NOT place (browse). ON -> place. This is the entire bug fix.
        XCTAssertFalse(ManualPlacementGate.shouldPlace(action: .addManual, modeOn: false))
        XCTAssertTrue(ManualPlacementGate.shouldPlace(action: .addManual, modeOn: true))
    }

    func test_existingRegionActions_unaffectedByMode() {
        let id = UUID()
        // Selecting / toggling / deselecting an EXISTING region is allowed whether the mode is on or off.
        for modeOn in [false, true] {
            XCTAssertTrue(ManualPlacementGate.shouldPlace(action: .toggleDetected(id), modeOn: modeOn))
            XCTAssertTrue(ManualPlacementGate.shouldPlace(action: .selectManual(id), modeOn: modeOn))
            XCTAssertTrue(ManualPlacementGate.shouldPlace(action: .deselect, modeOn: modeOn))
            XCTAssertTrue(ManualPlacementGate.shouldPlace(action: .none, modeOn: modeOn))
        }
    }

    func test_endToEnd_tapOnExistingFace_isToggle_notPlacement_evenModeOff() {
        // A tap landing inside an existing detected region toggles it (mode-independent), never a stray add.
        let r = region(CGRect(x: 0, y: 0, width: 10, height: 10), manual: false)
        let action = PhotoTapRouter.route(imagePoint: CGPoint(x: 5, y: 5), regions: [r], hasSelection: false)
        if case .toggleDetected = action {
            XCTAssertTrue(ManualPlacementGate.shouldPlace(action: action, modeOn: false))
        } else {
            XCTFail("expected .toggleDetected, got \(action)")
        }
    }
}
