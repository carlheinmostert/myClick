import XCTest
import CoreGraphics
@testable import MyClick

/// The manual-obscure MODE GATE — `ManualPlacementGate.resolve` turns a raw `PhotoTapRouter` action into the
/// EFFECTIVE one for the current mode. Two jobs: while OFF, suppress an empty-space tap (no stray mask while
/// browsing); while ON, place a mask on EVERY picture tap (even over a detected face — the AH5 fix), except a
/// tap on an existing manual mask, which still selects it.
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
        // OFF -> suppressed to `.none` (browse). ON -> places. The original browse-time guard.
        XCTAssertEqual(ManualPlacementGate.resolve(.addManual, modeOn: false), PhotoTapRouter.Action.none)
        XCTAssertEqual(ManualPlacementGate.resolve(.addManual, modeOn: true), .addManual)
    }

    func test_modeOff_passesNonAddActionsThrough() {
        // Browsing leaves every non-`addManual` action exactly as routed.
        let id = UUID()
        XCTAssertEqual(ManualPlacementGate.resolve(.toggleDetected(id), modeOn: false), .toggleDetected(id))
        XCTAssertEqual(ManualPlacementGate.resolve(.selectManual(id), modeOn: false), .selectManual(id))
        XCTAssertEqual(ManualPlacementGate.resolve(.deselect, modeOn: false), .deselect)
        XCTAssertEqual(ManualPlacementGate.resolve(.none, modeOn: false), PhotoTapRouter.Action.none)
    }

    func test_modeOn_placesEverywhereExceptOnExistingManualMask() {
        // THE AH5 FIX. With the mode ON, a tap on a detected face (or empty, or a deselect) PLACES a manual
        // mask — so the dashed outline + handles appear where Carl taps a person. Only a tap on an existing
        // manual mask selects it (to edit), and an off-picture `.none` stays a no-op.
        let id = UUID()
        XCTAssertEqual(ManualPlacementGate.resolve(.toggleDetected(id), modeOn: true), .addManual)
        XCTAssertEqual(ManualPlacementGate.resolve(.deselect, modeOn: true), .addManual)
        XCTAssertEqual(ManualPlacementGate.resolve(.addManual, modeOn: true), .addManual)
        XCTAssertEqual(ManualPlacementGate.resolve(.selectManual(id), modeOn: true), .selectManual(id))
        XCTAssertEqual(ManualPlacementGate.resolve(.none, modeOn: true), PhotoTapRouter.Action.none)
    }

    func test_endToEnd_tapOnDetectedFace_modeOn_becomesPlacement() {
        // A tap inside a detected region routes to `.toggleDetected`; with the mode ON the gate turns it into a
        // mask placement — the exact path that was failing on device.
        let r = region(CGRect(x: 0, y: 0, width: 10, height: 10), manual: false)
        let routed = PhotoTapRouter.route(imagePoint: CGPoint(x: 5, y: 5), regions: [r], hasSelection: false)
        XCTAssertEqual(routed, .toggleDetected(r.id))
        XCTAssertEqual(ManualPlacementGate.resolve(routed, modeOn: true), .addManual)
        XCTAssertEqual(ManualPlacementGate.resolve(routed, modeOn: false), .toggleDetected(r.id))
    }
}
