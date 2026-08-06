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

    /// THE RULE REVERSED, DELIBERATELY (A57, Carl 2026-08-06) — this test used to assert the opposite and is
    /// rewritten rather than deleted, because the reversal is the decision worth recording. Pause is centred on
    /// the picture like any video player's play control. The old rule ("never the middle, that is where faces
    /// are") was earned in the LOUPE, where faces are tapped to reveal or re-blur them; a RENDERING tile refuses
    /// to open and has no face interaction at all, so a centred control here blocks nothing that exists.
    func test_pause_sitsInTheCentreOfThePicture() {
        let picture = CGSize(width: 320, height: 480)
        let centre = RenderProgressChrome.pauseCentre(in: picture)
        XCTAssertEqual(centre.x, 160, accuracy: 0.01)
        XCTAssertEqual(centre.y, 240, accuracy: 0.01, "pause is the player control — dead centre of the picture")
    }

    /// Discard keeps the bottom until the swipe-up shred replaces it (A56). Low, so it is nowhere near pause and
    /// cannot be hit by mistake while reaching for it.
    func test_discard_staysLowAndClearOfPause() {
        let picture = CGSize(width: 320, height: 480)
        let discard = RenderProgressChrome.discardCentre(in: picture)
        let pause = RenderProgressChrome.pauseCentre(in: picture)
        XCTAssertEqual(discard.x, 160, accuracy: 0.01)
        XCTAssertGreaterThan(discard.y, picture.height * 0.75, "discard sits low on the picture")
        XCTAssertGreaterThan(discard.y - pause.y, RenderProgressChrome.controlDiameter,
                             "a full button's clearance between setting work aside and destroying a capture")
    }

    /// It must stay on the picture even when the picture is short, rather than sliding off the bottom edge where
    /// it cannot be pressed.
    func test_discard_staysOnAShortPicture() {
        let centre = RenderProgressChrome.discardCentre(in: CGSize(width: 200, height: 40))
        XCTAssertGreaterThanOrEqual(centre.y, RenderProgressChrome.controlDiameter / 2)
    }

    // MARK: - When the controls appear at all

    /// A far-end filmstrip thumbnail is a few dozen points across. A 44pt button on it would cover the clip
    /// entirely, so the ring goes on alone and the controls wait for a picture that can hold them.
    func test_aTinyThumbnail_carriesTheRingButNotTheControls() {
        XCTAssertFalse(RenderProgressChrome.pictureCanCarryControls(CGSize(width: 60, height: 80)))
        XCTAssertFalse(RenderProgressChrome.pictureCanCarryControls(CGSize(width: 130, height: 100)))
    }

    func test_aFullPicture_carriesTheControls() {
        XCTAssertTrue(RenderProgressChrome.pictureCanCarryControls(CGSize(width: 320, height: 480)))
        XCTAssertTrue(RenderProgressChrome.pictureCanCarryControls(CGSize(width: 402, height: 700)))
    }

    /// A55 — the measurement is the PICTURE, not the plate. A plate wide enough for the controls whose photo is
    /// not must refuse them, which the plate-space version got wrong in the admitting direction.
    func test_aPlateThatFits_butAPictureThatDoesNot_refusesTheControls() {
        let plate = CGSize(width: 140, height: 120)
        let picture = LightTableControlBandLayout.pictureAperture(
            plateSize: plate, gutter: 12, rebate: 14, isCentrePlate: true, bandVisible: false)
        XCTAssertTrue(plate.width >= RenderProgressChrome.controlDiameter * 3, "the PLATE is wide enough")
        XCTAssertFalse(RenderProgressChrome.pictureCanCarryControls(picture),
                       "but the picture inside it is not, and the picture is what the control sits on")
    }

    /// The tap target is Apple's 44pt minimum and that is a floor, not a preference — these sit over a moving
    /// picture and get pressed in a hurry.
    func test_controlDiameter_meetsTheMinimumTapTarget() {
        XCTAssertGreaterThanOrEqual(RenderProgressChrome.controlDiameter, 44)
    }
}
