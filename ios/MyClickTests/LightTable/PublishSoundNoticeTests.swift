import XCTest
@testable import MyClick

/// A80 — the publish-time sound line.
///
/// Publishing carries the audio track (`StreamVideoTrimmer` copies it through, `StreamVideoWire` seals it) and
/// nothing said so at the moment of sending. The capture-time line beside the mic chip is a different moment
/// with different stakes: recording a room is not the same as sending other people's voices to other people's
/// phones.
final class PublishSoundNoticeTests: XCTestCase {

    /// The only condition that CLAIMS SOUND is a positive answer about this clip.
    func test_onlyAPositiveAudioAnswerClaimsSound() {
        XCTAssertEqual(PublishSoundNotice.message(hasAudio: true, isVideo: true), PublishSoundNotice.line)
    }

    /// A muted clip carries no sound and gets no line. This is the half Carl named explicitly: a parent who
    /// muted the microphone must never see it.
    func test_mutedClipSaysNothing() {
        XCTAssertNil(PublishSoundNotice.message(hasAudio: false, isVideo: true))
    }

    /// A PHOTO SAYS NOTHING. There is no sound to have, so there is nothing true to say — and this is the case
    /// that has to stay separate from "we could not check", or every published photo would carry a sound
    /// warning and the line would be worth nothing on the clips that need it.
    func test_aPhotoSaysNothing() {
        for answer in [true, false, nil] as [Bool?] {
            XCTAssertNil(PublishSoundNotice.message(hasAudio: answer, isVideo: false),
                         "a photo must be silent whatever the probe says; answer \(String(describing: answer))")
        }
    }

    /// UNKNOWN IS THE CASE A80's FIRST CUT LET THROUGH IN SILENCE, and it is the one that matters most.
    ///
    /// The probe is a tri-state: yes, no, and NOT YET — a clip whose playback surfaces were torn down (viewing a
    /// destination lens does exactly that, which is precisely when somebody is about to publish) and whose
    /// session probe has not landed. On that answer a sound-bearing clip published with its voices and the app
    /// said nothing at all. It now names the uncertainty.
    ///
    /// AND IT STILL DOES NOT CLAIM SOUND — that rule was right and is kept. Telling a parent who muted the
    /// microphone that their silent clip has voices is a false statement about their own recording.
    func test_anUnresolvedProbeNamesTheUncertainty_ratherThanSayingNothing() throws {
        let message = try XCTUnwrap(PublishSoundNotice.message(hasAudio: nil, isVideo: true),
                                    "an unresolved probe on a CLIP is exactly the case where a sound-bearing "
                                    + "clip publishes with its voices; saying nothing there is the defect")
        XCTAssertEqual(message, PublishSoundNotice.uncertainLine)
        XCTAssertNotEqual(message, PublishSoundNotice.line,
                          "an unknown answer must not be reported as a clip that definitely has sound")
        XCTAssertFalse(message.localizedCaseInsensitiveContains("has sound"),
                       "it must not assert sound the clip may not have: \(message)")
        XCTAssertTrue(message.localizedCaseInsensitiveContains("voices aren't obscured"),
                      "but it must still carry the limit, which is true either way: \(message)")
    }

    /// The sentence must state the fact AND the limit. "This clip has sound" alone reads as a playback note;
    /// the second clause is the part that is actually about privacy, and it must not overclaim in either
    /// direction — faces obscured, voices not.
    func test_lineNamesBothTheSoundAndTheLimit() {
        let line = PublishSoundNotice.line
        XCTAssertTrue(line.localizedCaseInsensitiveContains("sound"), line)
        XCTAssertTrue(line.localizedCaseInsensitiveContains("faces are obscured"), line)
        XCTAssertTrue(line.localizedCaseInsensitiveContains("voices aren't"), line)
    }

    /// PER CLIP, NOT PER LIFETIME. The decision function takes ONE input — this clip's audio — and holds no
    /// state, so there is nowhere for a "already shown once" flag to live. Asked the same question twice it
    /// answers the same way, which is what makes the notice fire on every publish of a sound-bearing clip.
    func test_theDecisionIsStatelessSoItCannotBecomeShowOnce() {
        for _ in 0..<5 {
            XCTAssertEqual(PublishSoundNotice.message(hasAudio: true, isVideo: true), PublishSoundNotice.line)
        }
    }

    /// MUTATION GUARD on the whole point of the repair: a CLIP is never silent. Whatever the probe managed to
    /// answer, a video publish says something — the claim when it knows, the uncertainty when it does not, and
    /// nothing only when it knows there is nothing. Fold unknown back into "say nothing" and this fails.
    func test_noSoundBearingClipCanEverPublishInSilence() {
        XCTAssertNotNil(PublishSoundNotice.message(hasAudio: true, isVideo: true))
        XCTAssertNotNil(PublishSoundNotice.message(hasAudio: nil, isVideo: true),
                        "the unknown case is the one where a clip WITH sound goes out; silence there is the bug")
    }
}
