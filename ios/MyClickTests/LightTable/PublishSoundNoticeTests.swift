import XCTest
@testable import MyClick

/// A80 — the publish-time sound line.
///
/// Publishing carries the audio track (`StreamVideoTrimmer` copies it through, `StreamVideoWire` seals it) and
/// nothing said so at the moment of sending. The capture-time line beside the mic chip is a different moment
/// with different stakes: recording a room is not the same as sending other people's voices to other people's
/// phones.
final class PublishSoundNoticeTests: XCTestCase {

    /// The only condition that speaks is a POSITIVE answer about this clip.
    func test_onlyAPositiveAudioAnswerSpeaks() {
        XCTAssertEqual(PublishSoundNotice.message(hasAudio: true), PublishSoundNotice.line)
    }

    /// A muted clip carries no sound and gets no line. This is the half Carl named explicitly: a parent who
    /// muted the microphone must never see it.
    func test_mutedClipSaysNothing() {
        XCTAssertNil(PublishSoundNotice.message(hasAudio: false))
    }

    /// UNKNOWN is not "yes". A still, a clip mid-render, and a probe that has not landed all resolve to nil,
    /// and claiming sound on any of them would be a false statement about the user's own recording.
    func test_unknownSaysNothing() {
        XCTAssertNil(PublishSoundNotice.message(hasAudio: nil))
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
            XCTAssertEqual(PublishSoundNotice.message(hasAudio: true), PublishSoundNotice.line)
        }
    }
}
