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

    // MARK: - The ring traces the picture, whatever shape it is

    /// THE REGRESSION GUARD FOR THE BROKEN RING (Carl, build 2346). The previous implementation drew a rounded
    /// rectangle and applied a quarter-turn `.rotationEffect` to make the line start at the top. That is correct
    /// only on a SQUARE: on a 320x480 picture it produced a 480x320 ring lying across the photo, running
    /// perpendicular to the edges it was meant to trace and hanging out past the sides. A non-square rect is the
    /// case that catches it, so a non-square rect is what this asserts.
    func test_ring_staysInsideThePicture_whenItIsNotSquare() {
        let rect = CGRect(x: 0, y: 0, width: 320, height: 480)
        let bounds = RenderProgressRingShape(cornerRadius: 14).path(in: rect).boundingRect
        XCTAssertEqual(bounds.width, 320, accuracy: 0.5, "the ring must be as wide as the picture, not as tall")
        XCTAssertEqual(bounds.height, 480, accuracy: 0.5, "and as tall as the picture, not as wide")
    }

    /// The first work drawn must appear along the TOP edge, running rightward from the middle — that is what
    /// "starts at top-centre and fills clockwise" means, and it is why the shape exists at all.
    func test_ring_beginsAtTopCentreAndRunsClockwise() {
        let rect = CGRect(x: 0, y: 0, width: 320, height: 480)
        let head = RenderProgressRingShape(cornerRadius: 14).path(in: rect)
            .trimmedPath(from: 0, to: 0.02).boundingRect
        XCTAssertLessThan(head.maxY, rect.height * 0.1, "the first stroke lies along the top edge")
        XCTAssertGreaterThanOrEqual(head.minX, rect.midX - 1, "and runs rightward from the centre of it")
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

    // MARK: - A48: which rect the chrome traces on the LOUPE, before and after the first live frame

    /// CARL'S CALL, AND THE REASON IT IS NOT "just use the picture". Before the worker writes a frame, the only
    /// image a `.rendering` item has is the 256x256 grey SQUARE placeholder, so the loupe's aspect-fit measures a
    /// square that is neither the clip's shape nor the picture's. Tracing the aperture says something true until
    /// there is something true to measure.
    ///
    /// The square is built here the way the pocket's placeholder really is, so the test fails for the right
    /// reason if someone "fixes" this by trusting the fit rect.
    func test_beforeTheFirstLiveFrame_theRingTracesTheApertureNotThePlaceholderSquare() {
        let aperture = CGRect(x: 12, y: 60, width: 390, height: 700)
        // What `aspectFitRect` yields for a 256x256 placeholder in that aperture: a 390x390 square, way off the
        // real picture's shape and sitting high in the well.
        let placeholderFit = CGRect(x: 12, y: 215, width: 390, height: 390)

        let traced = RenderProgressChrome.chromeRect(picture: placeholderFit, aperture: aperture,
                                                     hasLiveFrame: false)
        XCTAssertEqual(traced, aperture)
        XCTAssertNotEqual(traced, placeholderFit,
                          "tracing the placeholder square is the A-T71 grey block wearing a ring")
    }

    /// And the instant a real frame exists, the ring belongs to the picture — the same rect the band scrim and
    /// the chrome stack read, so nothing in the loupe disagrees about where the photo is (A55's lesson).
    func test_onceALiveFrameLands_theRingSnapsToThePicture() {
        let aperture = CGRect(x: 12, y: 60, width: 390, height: 700)
        let picture = CGRect(x: 12, y: 191, width: 390, height: 219)   // a 16:9 clip letterboxed in that well

        XCTAssertEqual(RenderProgressChrome.chromeRect(picture: picture, aperture: aperture, hasLiveFrame: true),
                       picture)
    }

    /// A degenerate picture (mid-render, zero-extent image) falls back to the aperture even when a live frame is
    /// claimed. `loupePictureRect` returns `.zero` in exactly that case, and a ring drawn at `.zero` is invisible
    /// — which would read as "the chrome is broken again" rather than "the geometry is not ready".
    func test_aDegeneratePicture_fallsBackToTheAperture_evenWithALiveFrame() {
        let aperture = CGRect(x: 12, y: 60, width: 390, height: 700)
        XCTAssertEqual(RenderProgressChrome.chromeRect(picture: .zero, aperture: aperture, hasLiveFrame: true),
                       aperture)
    }
}
