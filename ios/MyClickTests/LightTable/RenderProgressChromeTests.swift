import XCTest
import SwiftUI
@testable import MyClick

/// The render chrome's geometry, pinned. There is no simulator preview of the Light Table, so a ring drawn
/// against the wrong rectangle or a control parked on a face would only surface on a device — which is how the
/// loupe's centre play disc survived long enough to make faces untappable (A-T50).
final class RenderProgressChromeTests: XCTestCase {

    // MARK: - The fraction the ring actually draws

    func test_drawableFraction_clampsToTheUnitRange() {
        XCTAssertEqual(RenderProgressChrome.drawableFraction(0.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(RenderProgressChrome.drawableFraction(-3), 0, accuracy: 0.0001)
        XCTAssertEqual(RenderProgressChrome.drawableFraction(42), 1, accuracy: 0.0001)
    }

    /// A worker that has not reported yet gives zero, and zero must draw NOTHING rather than a token sliver.
    /// "No work done" is the truth at that moment and the tile should say it.
    func test_drawableFraction_zeroDrawsNothing() {
        XCTAssertEqual(RenderProgressChrome.drawableFraction(0), 0, accuracy: 0.0001)
    }

    /// A NaN trim silently blanks the whole shape, which reads as FINISHED — the worst possible lie for this
    /// control. Non-finite input must collapse to zero, not to full.
    func test_drawableFraction_nonFiniteDrawsNothing_neverFull() {
        XCTAssertEqual(RenderProgressChrome.drawableFraction(.nan), 0, accuracy: 0.0001)
        XCTAssertEqual(RenderProgressChrome.drawableFraction(.infinity), 0, accuracy: 0.0001)
        XCTAssertEqual(RenderProgressChrome.drawableFraction(-.infinity), 0, accuracy: 0.0001)
    }

    // MARK: - Where the controls sit

    /// NOT the centre. This is the whole placement rule: the middle of a clip is where the subject is, and a
    /// control there is the A-T50 defect repeated on a new surface.
    func test_controlRow_isNotInTheMiddleOfThePicture() {
        let plate = CGSize(width: 320, height: 480)
        let centre = RenderProgressChrome.controlRowCentre(in: plate)
        XCTAssertEqual(centre.x, 160, accuracy: 0.01, "horizontally centred is fine — it is the VERTICAL middle that covers faces")
        XCTAssertGreaterThan(centre.y, plate.height * 0.75,
                             "the control row must sit low on the plate, well clear of the subject")
    }

    /// It must stay on the plate even when the plate is short, rather than sliding off the bottom edge where it
    /// cannot be pressed.
    func test_controlRow_staysOnAShortPlate() {
        let centre = RenderProgressChrome.controlRowCentre(in: CGSize(width: 200, height: 40))
        XCTAssertGreaterThanOrEqual(centre.y, RenderProgressChrome.controlDiameter / 2)
    }

    // MARK: - When the controls appear at all

    /// A far-end filmstrip thumbnail is a few dozen points across. Two 44pt buttons on it would cover the clip
    /// entirely, so the ring goes on alone and the controls wait for a plate that can hold them.
    func test_aTinyThumbnail_carriesTheRingButNotTheControls() {
        XCTAssertFalse(RenderProgressChrome.plateCanCarryControls(CGSize(width: 60, height: 80)))
        XCTAssertFalse(RenderProgressChrome.plateCanCarryControls(CGSize(width: 130, height: 100)))
    }

    func test_aFullPlate_carriesTheControls() {
        XCTAssertTrue(RenderProgressChrome.plateCanCarryControls(CGSize(width: 320, height: 480)))
        XCTAssertTrue(RenderProgressChrome.plateCanCarryControls(CGSize(width: 402, height: 700)))
    }

    /// The tap target is Apple's 44pt minimum and that is a floor, not a preference — these sit over a moving
    /// picture and get pressed in a hurry.
    func test_controlDiameter_meetsTheMinimumTapTarget() {
        XCTAssertGreaterThanOrEqual(RenderProgressChrome.controlDiameter, 44)
    }
}
