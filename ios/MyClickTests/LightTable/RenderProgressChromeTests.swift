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

    // MARK: - A46 / A47: what the tile SAYS it is doing

    private let counts = (current: 40, total: 100)

    /// THE WORKING CASE, and the whole of A47's first half: the sweep is NAMED and the frame count is kept.
    /// Both sweeps show a grey picture and used to carry the identical string, so a photographer could not tell
    /// the raw Pass-1 preview (nobody blurred yet, because no verdict exists) from the obscurer failing.
    func test_caption_namesTheSweepAndKeepsTheFrameCount() {
        XCTAssertEqual(RenderProgressChrome.caption(isPaused: false, pausedForBackground: false, isInFlight: true,
                                                    phase: .findingFaces, counts: counts),
                       "Finding faces · 40 / 100")
        XCTAssertEqual(RenderProgressChrome.caption(isPaused: false, pausedForBackground: false, isInFlight: true,
                                                    phase: .obscuring, counts: counts),
                       "Obscuring · 40 / 100")
    }

    /// The two sweeps must not be captioned the same thing — that is the entire defect.
    func test_caption_theTwoSweepsAreWordedDifferently() {
        XCTAssertNotEqual(RenderProgressChrome.name(of: .findingFaces),
                          RenderProgressChrome.name(of: .obscuring))
    }

    /// A46 — A CLIP QUEUED BEHIND ANOTHER. Renders are single-flight, so everything recorded during a long
    /// render is `.rendering` with no ticks: an empty ring, no caption, and a pause button, which is exactly what
    /// a render broken at 0% looks like. Carl was trapped by a 3758-frame clip doing precisely this.
    func test_caption_aClipThatHasNotStartedSaysItIsWaiting() {
        XCTAssertEqual(RenderProgressChrome.caption(isPaused: false, pausedForBackground: false, isInFlight: false,
                                                    phase: nil, counts: nil),
                       RenderProgressChrome.waitingCaption)
        XCTAssertEqual(RenderProgressChrome.waitingCaption, "Waiting")
    }

    /// MUTATION GUARD on the in-flight term: the SAME inputs with the worker actually turning this clip over
    /// must NOT say "Waiting". Drop `isInFlight` from the rule and the clip being worked on announces that it is
    /// queued behind itself.
    func test_caption_theClipInFlightIsNeverWaiting_evenBeforeItsFirstTick() {
        XCTAssertNil(RenderProgressChrome.caption(isPaused: false, pausedForBackground: false, isInFlight: true,
                                                  phase: nil, counts: nil),
                     "started but not yet reported: say nothing, exactly as before A46")
    }

    /// MUTATION GUARD on the counts term. It is what stops "Waiting" flashing in the sub-frame gap between the
    /// worker clearing its id and the main actor applying the finished render: a clip that has already reported
    /// a count is demonstrably being worked on.
    func test_caption_aClipThatHasAlreadyReportedIsNeverWaiting() {
        XCTAssertEqual(RenderProgressChrome.caption(isPaused: false, pausedForBackground: false, isInFlight: false,
                                                    phase: .obscuring, counts: counts),
                       "Obscuring · 40 / 100",
                       "a reported count outranks a momentarily-absent in-flight id")
    }

    /// A46 — PAUSED. It was expressed only by the glyph flipping to `play.fill` while the ring froze and the
    /// live picture was cleared, which reads as stalled-and-blanked rather than set aside on purpose.
    func test_caption_aPausedClipSaysSo() {
        XCTAssertEqual(RenderProgressChrome.caption(isPaused: true, pausedForBackground: false, isInFlight: false,
                                                    phase: nil, counts: nil),
                       RenderProgressChrome.pausedCaption)
        XCTAssertEqual(RenderProgressChrome.pausedCaption, "Paused")
    }

    /// MUTATION GUARD on the ordering: pause is the only one of these states the USER chose, so it outranks
    /// both of the others. A paused clip that still announced a sweep would be reporting work that has stopped.
    func test_caption_pauseOutranksEverythingElse() {
        for phase in [nil, .findingFaces, .obscuring] as [VideoRenderPhase?] {
            for inFlight in [true, false] {
                XCTAssertEqual(RenderProgressChrome.caption(isPaused: true, pausedForBackground: false, isInFlight: inFlight,
                                                            phase: phase, counts: counts),
                               RenderProgressChrome.pausedCaption,
                               "paused must win over phase \(String(describing: phase)), inFlight \(inFlight)")
            }
        }
    }

    /// A72 (repaired) — A CLIP iOS PARKED SAYS SO, AND SAYS WHAT HAPPENS NEXT.
    ///
    /// A bare "Paused" is right for a clip the photographer set aside and wrong for one they did not: it reads
    /// as their own doing, which sends them looking for a decision they never made. The second half is a fact
    /// rather than a reassurance — `LightTableSession.resumeRendersPausedForBackground()` restarts it on the
    /// next foreground, with nobody pressing anything.
    ///
    /// It is what stands in for A72's first cut, which said "Couldn't finish this video" and offered a Retry for
    /// the wholly ordinary act of putting a phone in a pocket.
    func test_caption_aClipTheSystemParkedSaysItWillPickUp() {
        XCTAssertEqual(RenderProgressChrome.caption(isPaused: true, pausedForBackground: true,
                                                    isInFlight: false, phase: nil, counts: nil),
                       RenderProgressChrome.pausedForBackgroundCaption)
        XCTAssertEqual(RenderProgressChrome.pausedForBackgroundCaption,
                       "Paused, picks up when you come back")
    }

    /// MUTATION GUARD on the two pauses being told apart. Word them the same and a clip the photographer never
    /// touched claims they paused it; word the deliberate one as picking itself up and the app promises to
    /// overrule them. Both readings are wrong, in the same sentence.
    func test_caption_theTwoPausesAreWordedDifferently() {
        XCTAssertNotEqual(RenderProgressChrome.pausedCaption, RenderProgressChrome.pausedForBackgroundCaption)
        XCTAssertEqual(RenderProgressChrome.caption(isPaused: true, pausedForBackground: false,
                                                    isInFlight: false, phase: nil, counts: nil),
                       RenderProgressChrome.pausedCaption,
                       "a pause the photographer chose must not promise to restart itself")
    }

    /// The system pause outranks a stale sweep exactly as the deliberate one does — a parked clip that still
    /// announced "Obscuring" would be reporting work that has stopped.
    func test_caption_theSystemPauseAlsoOutranksEverythingElse() {
        for phase in [nil, .findingFaces, .obscuring] as [VideoRenderPhase?] {
            for inFlight in [true, false] {
                XCTAssertEqual(RenderProgressChrome.caption(isPaused: true, pausedForBackground: true,
                                                            isInFlight: inFlight, phase: phase, counts: counts),
                               RenderProgressChrome.pausedForBackgroundCaption,
                               "parked must win over phase \(String(describing: phase)), inFlight \(inFlight)")
            }
        }
    }

    /// SAYING NOTHING IS A REAL STATE, not a fallback. A clip whose frame count cannot be estimated emits no
    /// progress tick at all — the worker fails loud and publishes nothing rather than fabricate a fraction — so
    /// there is no sweep to name and no count to print, and the ring carries it alone as it always did.
    func test_caption_isNilWhenThereIsGenuinelyNothingToSay() {
        XCTAssertNil(RenderProgressChrome.caption(isPaused: false, pausedForBackground: false,
                                                  isInFlight: true, phase: nil, counts: nil))
    }

    /// A tick with a phase but no usable total names the sweep on its own rather than printing "0 / 0".
    func test_caption_namesTheSweepEvenWithNoUsableFrameCount() {
        XCTAssertEqual(RenderProgressChrome.caption(isPaused: false, pausedForBackground: false, isInFlight: true,
                                                    phase: .obscuring, counts: nil),
                       "Obscuring")
        XCTAssertEqual(RenderProgressChrome.caption(isPaused: false, pausedForBackground: false, isInFlight: true,
                                                    phase: .obscuring, counts: (current: 0, total: 0)),
                       "Obscuring",
                       "a zero total is 'could not estimate', not a count worth printing")
    }

    /// The spoken label carries the caption too. "Finishing video, 0 percent" is exactly as ambiguous to a
    /// VoiceOver user as an empty ring is to a sighted one — waiting, paused and working all read as nought.
    func test_accessibilityLabel_speaksTheCaptionAndTheCount() {
        XCTAssertEqual(RenderProgressChrome.accessibilityLabel(fraction: 0.4, counts: counts,
                                                               caption: "Obscuring · 40 / 100"),
                       "Finishing video, 40 percent, Obscuring · 40 / 100, frame 40 of 100")
        XCTAssertEqual(RenderProgressChrome.accessibilityLabel(fraction: 0, counts: nil,
                                                               caption: RenderProgressChrome.waitingCaption),
                       "Finishing video, 0 percent, Waiting")
        XCTAssertEqual(RenderProgressChrome.accessibilityLabel(fraction: 0, counts: nil, caption: nil),
                       "Finishing video, 0 percent")
    }

    // MARK: - RenderFailureCopy (A13 + A-T91): the two failure shapes say two honest things

    /// The FIRST-render shape is the classic A13 tile, byte-for-byte: nothing reached Photos, Retry unless
    /// terminal, and NEVER a "keep" — there is no version to keep, and putting the notice down would leave a
    /// `.rendering` frame with no state at all.
    func test_failureCopy_firstRenderShape_isTheA13TileVerbatim() {
        let first = RenderFailureCopy.resolve(isFirstRender: true, terminal: false)
        XCTAssertEqual(first.title, "Couldn't finish this video")
        XCTAssertEqual(first.body, "Nothing was saved to Photos. Your clip is still here.")
        XCTAssertTrue(first.showsRetry)
        XCTAssertFalse(first.showsKeepCurrent, "a first render has no version to keep")

        let terminal = RenderFailureCopy.resolve(isFirstRender: true, terminal: true)
        XCTAssertEqual(terminal.title, "This video can't be finished")
        XCTAssertEqual(terminal.body,
                       "It failed the same way twice. Nothing was saved to Photos. Swipe up to cut it.")
        XCTAssertFalse(terminal.showsRetry, "a button that cannot work is the app pretending it has an answer")
        XCTAssertFalse(terminal.showsKeepCurrent)
    }

    /// The RE-development shape (A-T91 Render again / a #669 correction re-render) must NOT claim "nothing was
    /// saved to Photos" — the clip has a perfectly good render and kept it. It says so, and it ALWAYS offers
    /// keeping that version, because a terminal re-development failure with no button would cover a healthy
    /// clip forever.
    func test_failureCopy_reDevelopmentShape_keepsTheCurrentVersionReachable() {
        let again = RenderFailureCopy.resolve(isFirstRender: false, terminal: false)
        XCTAssertEqual(again.title, "Couldn't develop this clip again")
        XCTAssertEqual(again.body, "Your clip is unchanged — the version you have is still here.")
        XCTAssertTrue(again.showsRetry)
        XCTAssertTrue(again.showsKeepCurrent)

        let terminal = RenderFailureCopy.resolve(isFirstRender: false, terminal: true)
        XCTAssertEqual(terminal.title, "This clip can't be developed again")
        XCTAssertEqual(terminal.body,
                       "It failed the same way twice. Your clip is unchanged — the version you have is still here.")
        XCTAssertFalse(terminal.showsRetry)
        XCTAssertTrue(terminal.showsKeepCurrent,
                      "the way out must survive the terminal verdict — this is the button that ends the overlay")
        XCTAssertFalse(terminal.body.contains("Photos"),
                       "the re-development shape must never read as the clip being lost")
    }

    /// The spoken label is the drawn sentences plus the worker's raw reason — a device tester can name the
    /// failure they saw without the tile shouting AVFoundation at a parent.
    func test_failureCopy_accessibilityLabel_carriesTheReason() {
        let copy = RenderFailureCopy.resolve(isFirstRender: false, terminal: false)
        XCTAssertEqual(copy.accessibilityLabel(reason: "boom"),
                       "Couldn't develop this clip again. Your clip is unchanged — the version you have is "
                       + "still here. Reason: boom")
    }
}
