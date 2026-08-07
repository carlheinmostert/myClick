import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// A67 — the fail-open on a frame the detector missed, and the bounded hold that closes it.
///
/// THE DEFECT. A track carries observations only for frames a face was actually detected on. Pass 2 asked
/// the timeline for boxes frame by frame, and on a frame with no observation it got none — so a frame the
/// detector blinked on shipped that face unblurred, in a clip whose whole-clip verdict was OBSCURE. That
/// inverts the project's fail-closed rule: a frame the pipeline could not decide is exactly the frame that
/// must obscure.
///
/// THE DIRECTION CONSTRAINT is what most of this file is about. The hold is only allowed to make output MORE
/// obscured. `test_keepTrack_*`, `test_editorialReveal_*` and `test_observedFrames_*` are the tests that fail
/// if it ever starts obscuring LESS, or starts covering a face that was previously shown clear on purpose.
final class VideoTrackTimelineHoldTests: XCTestCase {

    private let personA = UUID()

    private func obs(_ frame: Int, _ rect: CGRect, match: Bool = false,
                     ambiguous: Bool = false) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: rect, isMatch: match,
                              similarity: match ? 0.8 : 0.1,
                              personID: match ? personA : nil,
                              personName: match ? "A" : nil,
                              associationAmbiguous: ambiguous)
    }

    private func box(_ i: Int) -> CGRect { CGRect(x: 10 + i, y: 10, width: 20, height: 20) }

    /// A stranger track seen on `frames`, with a whole-clip obscure verdict.
    private func obscureTrack(frames: [Int]) -> VideoTrack {
        VideoTrack(id: UUID(), observations: frames.map { obs($0, box($0)) },
                   personID: nil, personName: nil, verdict: .obscure)
    }

    // MARK: - The defect, and that it is genuinely exercised

    /// THE CORE ASSERTION. Observed at 0 and 2, missed at 1. Frame 1 used to blur nothing.
    ///
    /// Restore the old fail-open (`blurBoxes` guarding on an observation existing, or `obscuringBox`
    /// returning nil when there is none) and this test fails — that is the mutation check.
    func test_missedInteriorFrame_holdsPreviousBox() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0, 2])])

        // GUARD AGAINST A VACUOUS PASS: frame 1 must genuinely have no observation, or this test is
        // asserting over the ordinary observed path and proving nothing about the defect.
        XCTAssertNil(timeline.tracks[0].observations.first(where: { $0.frameIndex == 1 }),
                     "frame 1 must have NO observation — otherwise this is not the missed-frame case")
        XCTAssertEqual(timeline.missedFrameStats().missedTrackFrames, 1,
                       "exactly one interior missed frame must be present for this test to mean anything")

        XCTAssertEqual(timeline.blurBoxes(onFrame: 1), [box(0)],
                       "a frame the detector missed must blur the last known box, not ship it clear")
    }

    /// The hold is the PREVIOUS box verbatim — it does not grow, pad or reshape. Blur shape is a separate,
    /// open question; this change must not pre-empt it.
    func test_heldBox_isThePreviousRectVerbatim() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [4, 8])])
        XCTAssertEqual(timeline.blurBoxes(onFrame: 5), [box(4)])
        XCTAssertEqual(timeline.blurBoxes(onFrame: 5).first?.size, box(4).size,
                       "the held box must be the same size as the one it was held from")
    }

    /// A whole-frame fail-closed synthetic track (detector threw) also holds across a following miss.
    func test_wholeFrameSyntheticObscure_holds() {
        let whole = CGRect(x: 0, y: 0, width: 80, height: 60)
        let track = VideoTrack(id: UUID(), observations: [obs(0, whole)],
                               personID: nil, personName: nil, verdict: .obscure)
        XCTAssertEqual(VideoTrackTimeline(tracks: [track]).blurBoxes(onFrame: 1), [whole])
    }

    // MARK: - The bound

    /// The hold is bounded. Pass 1 never closes a track, so an unbounded hold would blur a stale box across
    /// an arbitrarily long hole. Two frames covers the detector blink; frame 3 of a gap is clear again.
    func test_holdIsBounded_byMaxHeldMisses() {
        XCTAssertEqual(VideoTrack.maxHeldMisses, 2, "the bound this test is written against")
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0, 10])])

        XCTAssertEqual(timeline.blurBoxes(onFrame: 1), [box(0)], "miss 1 of the gap holds")
        XCTAssertEqual(timeline.blurBoxes(onFrame: 2), [box(0)], "miss 2 of the gap holds")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 3).isEmpty, "past the bound the hold stops")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 9).isEmpty)
        XCTAssertEqual(timeline.blurBoxes(onFrame: 10), [box(10)], "the real observation resumes")
    }

    /// A hold looks strictly BACKWARDS, so frame 0 can never hold — there is no earlier observation. This is
    /// what makes the Live Photo poster (which only ever asks for frame 0) provably unaffected.
    func test_frameZero_neverHolds() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [5])])
        XCTAssertTrue(timeline.blurBoxes(onFrame: 0).isEmpty,
                      "nothing precedes frame 0, so no hold can fire there")
        XCTAssertTrue(timeline.blurBoxes(onFrame: 0, nativeSize: CGSize(width: 100, height: 100),
                                         transform: .identity).isEmpty)
    }

    // MARK: - Direction: never LESS obscured, and never newly covering a kept face

    /// A recognised person's track has gaps too. Holding there would newly BLUR a face the product
    /// deliberately shows — more obscured, but in the wrong direction for the product. It must not.
    func test_keepTrack_missedFrame_staysClear() {
        let track = VideoTrack(id: UUID(),
                               observations: [obs(0, box(0), match: true), obs(2, box(2), match: true)],
                               personID: personA, personName: "A", verdict: .keep)
        let timeline = VideoTrackTimeline(tracks: [track])
        XCTAssertTrue(timeline.blurBoxes(onFrame: 1).isEmpty,
                      "a keep track must not start blurring the person it recognised")
        XCTAssertEqual(timeline.missedFrameStats().heldTrackFrames, 0,
                       "a keep track contributes nothing to the hold's blast radius")
    }

    /// An editorial reveal (Show-anyway) is an explicit user instruction to clear the track. The hold must
    /// not quietly re-cover it on the frames the detector missed.
    func test_editorialRevealTrack_missedFrame_staysClear() {
        var track = obscureTrack(frames: [0, 2])
        track.editorialReveal = true
        track.verdict = .keep
        XCTAssertTrue(VideoTrackTimeline(tracks: [track]).blurBoxes(onFrame: 1).isEmpty)
    }

    /// Every frame that HAS an observation must render exactly as it did before the hold existed. The hold
    /// is additive on missed frames only.
    func test_observedFrames_verdictPathUnchanged() {
        let stranger = obscureTrack(frames: [0, 1, 2])
        let known = VideoTrack(id: UUID(),
                               observations: [obs(0, box(50), match: true),
                                              obs(1, box(51), match: true, ambiguous: true),
                                              obs(2, box(52), match: true)],
                               personID: personA, personName: "A", verdict: .keep)
        let timeline = VideoTrackTimeline(tracks: [stranger, known])

        XCTAssertEqual(timeline.blurBoxes(onFrame: 0), [box(0)], "stranger blurs, known clear")
        XCTAssertEqual(Set(timeline.blurBoxes(onFrame: 1)), Set([box(1), box(51)]),
                       "an association-ambiguous frame on a keep track still blurs, as before")
        XCTAssertEqual(timeline.blurBoxes(onFrame: 2), [box(2)])
        XCTAssertEqual(timeline.missedFrameStats().missedTrackFrames, 0,
                       "no gaps here — this test is about the unchanged observed path")
    }

    // MARK: - The two overloads must agree

    /// Native (Pass 2) and display (poster) must produce the SAME box set on a held frame. They used to be
    /// tied together through `faces(onFrame:)`; they are now tied through `obscuringBox` instead, and this
    /// is what pins that they did not drift apart in the swap.
    func test_bothOverloads_agreeOnAHeldFrame() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0, 5])])
        let native = timeline.blurBoxes(onFrame: 1)
        let display = timeline.blurBoxes(onFrame: 1, nativeSize: CGSize(width: 100, height: 100),
                                         transform: .identity)
        XCTAssertEqual(native.count, 1)
        XCTAssertEqual(native, display, "under an identity transform the two spaces coincide")
    }

    /// The extracted `displayMapping` must be the same arithmetic the two-step form used, including on a
    /// rotated (portrait) clip — otherwise the refactor silently moved every poster box.
    func test_displayMapping_matchesTheTwoStepForm() {
        let native = CGSize(width: 1920, height: 1080)
        let transform = CGAffineTransform(rotationAngle: .pi / 2)
        let rect = CGRect(x: 100, y: 200, width: 50, height: 60)

        let displayRect = CGRect(origin: .zero, size: native).applying(transform)
        let normalize = CGAffineTransform(translationX: -displayRect.minX, y: -displayRect.minY)
        let expected = rect.applying(transform).applying(normalize)

        let actual = rect.applying(VideoTrackTimeline.displayMapping(nativeSize: native,
                                                                    transform: transform))
        XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.0001)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.0001)
        XCTAssertEqual(actual.width, expected.width, accuracy: 0.0001)
        XCTAssertEqual(actual.height, expected.height, accuracy: 0.0001)
    }

    // MARK: - Markers deliberately unchanged

    /// VANISH, NOT FREEZE stays true for the MARKER surface. The render now holds a box across a missed
    /// frame; the strip marker still disappears. That asymmetry is deliberate — whether the marker should
    /// freeze too is a separate open question, and this change does not answer it.
    func test_faces_stillEmptyOnAMissedFrame() {
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0, 5])])
        XCTAssertTrue(timeline.faces(onFrame: 1, nativeSize: CGSize(width: 100, height: 100),
                                     transform: .identity).isEmpty,
                      "markers still vanish on a missed frame — the render holding a box must not change that")
        XCTAssertFalse(timeline.blurBoxes(onFrame: 1).isEmpty,
                       "...while the render DOES hold — this is the intended asymmetry")
    }

    // MARK: - Sizing

    func test_missedFrameStats_countsInteriorGapsAndBlastRadius() {
        // Seen at 0,1 then 6 — a five-frame interior hole (2,3,4,5).
        let timeline = VideoTrackTimeline(tracks: [obscureTrack(frames: [0, 1, 6])])
        let stats = timeline.missedFrameStats()

        XCTAssertEqual(stats.trackCount, 1)
        XCTAssertEqual(stats.frameCount, 7)
        XCTAssertEqual(stats.missedTrackFrames, 4, "frames 2,3,4,5 were missed inside the span")
        XCTAssertEqual(stats.longestGap, 4)
        XCTAssertEqual(stats.heldTrackFrames, 2, "the bound closes 2 of those 4")
    }

    func test_missedFrameStats_emptyTimeline() {
        XCTAssertEqual(VideoTrackTimeline(tracks: []).missedFrameStats(),
                       VideoTrackTimeline.MissedFrameStats())
    }

    // MARK: - Reachable from Pass 1, not just from hand-built structs

    /// END TO END. The real `VideoTrackAnalyser`, fed a detector that finds a stranger, drops one frame,
    /// then finds them again close enough to continue the same track. This is the shape that produces the
    /// marker blinking Carl saw on the strip, and it proves the gap is something Pass 1 actually seals —
    /// not an artefact of the way the other tests build timelines by hand.
    func test_analyserProducedGap_isHeldByPass2() {
        let a = CGRect(x: 10, y: 10, width: 20, height: 20)
        let b = CGRect(x: 12, y: 11, width: 20, height: 20)   // IoU with `a` is well above continueIoU
        let script = HoldScriptedRecognizer(frames: [
            [RecognizedFace(rect: a, isMatch: false, personName: nil, similarity: 0.1, personID: nil)],
            [],   // the detector finds nothing this frame — a silent miss, not a throw
            [RecognizedFace(rect: b, isMatch: false, personName: nil, similarity: 0.1, personID: nil)],
        ])
        var analyser = VideoTrackAnalyser(recognizer: script)
        let img = solidImage()
        analyser.ingest(frame: img, roster: [])
        analyser.ingest(frame: img, roster: [])
        analyser.ingest(frame: img, roster: [])
        let timeline = analyser.finalize()

        XCTAssertEqual(timeline.tracks.count, 1, "the detection must rejoin the SAME track, leaving a gap")
        XCTAssertEqual(timeline.tracks[0].verdict, .obscure)
        XCTAssertEqual(timeline.missedFrameStats().missedTrackFrames, 1,
                       "Pass 1 sealed exactly one interior missed frame")
        XCTAssertEqual(timeline.blurBoxes(onFrame: 1), [a],
                       "the frame the detector silently missed must not ship the stranger in the clear")
    }

    private func solidImage(_ w: Int = 64, _ h: Int = 64) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }
}

/// Local scripted recognizer (the analyser suite's own is file-private). `nil` = the detector threw;
/// `[]` = it ran and found nothing, which is the silent-miss case A67 is about.
private final class HoldScriptedRecognizer: VideoFrameRecognizing, @unchecked Sendable {
    private let frames: [[RecognizedFace]?]
    private var index = 0
    init(frames: [[RecognizedFace]?]) { self.frames = frames }
    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]? {
        defer { index += 1 }
        return index < frames.count ? frames[index] : []
    }
}
