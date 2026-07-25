import XCTest
@testable import MyClick

/// AN14 — the loupe tap router's privacy fail-safe. `handlePhotoTap`'s track-marker branch requires a
/// `videoTracks` timeline; when a render-movie surface is driving/parked on the picture WITHOUT one, the tap
/// would otherwise fall through to the still router and un-project against POSTER pixels under a MOVIE frame,
/// dropping a manual mask in the wrong place. `LoupeTapSafety.refusesMaskPlacement` is the guard that turns that
/// seam into a fail-closed refusal.
///
/// This state is UNREACHABLE in production (a scrubbable/parked movie always co-carries its timeline — the same
/// `setVideoRender` call seals both, and nothing clears the timeline while keeping the movie). These tests pin
/// the guard's truth table so a future regression that DID produce it would refuse the tap rather than mis-place
/// a privacy mask.
final class LoupeTapSafetyTests: XCTestCase {

    func test_movieDrivenSurface_withNoTimeline_refuses() {
        // THE ONE state AN14 is about: a render movie is parked/driving the picture, but the frame has no track
        // timeline, so the marker branch could not run. The tap must be refused, never routed to the still
        // placer against poster coordinates.
        XCTAssertTrue(LoupeTapSafety.refusesMaskPlacement(hasTrackingSurface: true, hasTimeline: false))
    }

    func test_movieDrivenSurface_withTimeline_isHandledNormally() {
        // The ordinary Live Photo / video case: a timeline is present, so the marker branch owns the tap. The
        // fail-safe must stay out of the way.
        XCTAssertFalse(LoupeTapSafety.refusesMaskPlacement(hasTrackingSurface: true, hasTimeline: true))
    }

    func test_plainStill_noSurface_noTimeline_isHandledNormally() {
        // A plain still (no render-movie surface) legitimately has no timeline. Mask placement is exactly what
        // the still router is for here — the guard must not refuse it.
        XCTAssertFalse(LoupeTapSafety.refusesMaskPlacement(hasTrackingSurface: false, hasTimeline: false))
    }

    func test_noSurface_withTimeline_isHandledNormally() {
        // A paused video/Live frame: the timeline exists but no surface is currently driving the picture (the
        // static re-obscured poster is drawn). The still router's own `editable`/`original` guards govern; the
        // fail-safe does not fire.
        XCTAssertFalse(LoupeTapSafety.refusesMaskPlacement(hasTrackingSurface: false, hasTimeline: true))
    }

    func test_onlyTheMovieWithoutTimelineCombination_refuses() {
        // Walk the whole 2x2 matrix: refusal happens for EXACTLY one input — a driving/parked surface with no
        // timeline — and never otherwise.
        for hasSurface in [true, false] {
            for hasTimeline in [true, false] {
                let refuses = LoupeTapSafety.refusesMaskPlacement(hasTrackingSurface: hasSurface,
                                                                  hasTimeline: hasTimeline)
                XCTAssertEqual(refuses, hasSurface && !hasTimeline,
                               "surface=\(hasSurface) timeline=\(hasTimeline)")
            }
        }
    }
}
