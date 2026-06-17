import XCTest
import CoreGraphics
@testable import MyClick

/// The manual-obscure MODE GATE — `ManualPlacementGate.resolve` turns a raw `PhotoTapRouter` action into the
/// EFFECTIVE one for the current mode. Its jobs: while OFF, suppress an empty-space tap (no stray mask while
/// browsing); while ON, place a mask on an EMPTY picture tap, except a tap on an existing manual mask (which
/// still selects it) or inside a DETECTED face — which, per AH29 (superseding AH5), ALWAYS opens the identity
/// menu regardless of Blur mode, so `.toggleDetected` passes through in both modes.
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

    func test_modeOn_placesOnEmptyPictureButNotOverDetectedFace() {
        // AH29 (supersedes AH5). With the mode ON, an EMPTY-picture tap (`.addManual`/`.deselect`) places a
        // manual mask, but a tap on a DETECTED face ALWAYS opens its identity menu — `.toggleDetected` passes
        // through, never rewritten to a placement. A tap on an existing manual mask still selects it (to edit),
        // and an off-picture `.none` stays a no-op.
        let id = UUID()
        XCTAssertEqual(ManualPlacementGate.resolve(.toggleDetected(id), modeOn: true), .toggleDetected(id))
        XCTAssertEqual(ManualPlacementGate.resolve(.deselect, modeOn: true), .addManual)
        XCTAssertEqual(ManualPlacementGate.resolve(.addManual, modeOn: true), .addManual)
        XCTAssertEqual(ManualPlacementGate.resolve(.selectManual(id), modeOn: true), .selectManual(id))
        XCTAssertEqual(ManualPlacementGate.resolve(.none, modeOn: true), PhotoTapRouter.Action.none)
    }

    func test_endToEnd_tapOnDetectedFace_opensMenu_inBothModes() {
        // A tap inside a detected region routes to `.toggleDetected`; the gate passes it through UNCHANGED in
        // both modes (AH29 — the identity menu is reachable regardless of Blur mode), so the editor opens the
        // "Who is this?" menu rather than dropping a manual mask over the recognised face.
        let r = region(CGRect(x: 0, y: 0, width: 10, height: 10), manual: false)
        let routed = PhotoTapRouter.route(imagePoint: CGPoint(x: 5, y: 5), regions: [r], hasSelection: false)
        XCTAssertEqual(routed, .toggleDetected(r.id))
        XCTAssertEqual(ManualPlacementGate.resolve(routed, modeOn: true), .toggleDetected(r.id))
        XCTAssertEqual(ManualPlacementGate.resolve(routed, modeOn: false), .toggleDetected(r.id))
    }
}
