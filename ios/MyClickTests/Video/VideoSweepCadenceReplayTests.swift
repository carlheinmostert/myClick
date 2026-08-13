import XCTest
import CoreGraphics
@testable import MyClick

/// The sweep-cadence replay — the tool that answers "how small a face would a sweep-every-Nth-frame Pass 1
/// stop finding" from clips that have already been rendered.
///
/// THE WHOLE VALUE OF THE TOOL IS THAT ITS ANSWER IS RIGHT, so this file is written to fail if the two claims
/// it makes ever stop being true:
///
///   * a track the ensemble only ever saw BETWEEN sweep frames is reported LOST, and
///   * a track it saw ON a sweep frame is reported FOUND, with frames-late measured from that track's own
///     first sighting rather than from frame zero.
///
/// Both were checked by mutation: inverting the sweep membership test makes the first group fail, and
/// reporting the absolute sweep frame instead of the difference makes the second group fail.
final class VideoSweepCadenceReplayTests: XCTestCase {

    // MARK: - Fixtures

    private func obs(_ frame: Int, w: CGFloat = 40, h: CGFloat = 50,
                     x: CGFloat = 100, y: CGFloat = 100,
                     similarity: Double = 0.1, match: Bool = false) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: CGRect(x: x, y: y, width: w, height: h),
                              isMatch: match, similarity: similarity,
                              personID: nil, personName: nil, associationAmbiguous: false)
    }

    private func track(_ observations: [VideoTrackObservation]) -> VideoTrack {
        VideoTrack(id: UUID(), observations: observations, personID: nil, personName: nil, verdict: .obscure)
    }

    /// The synthetic whole-frame track `VideoTrackAnalyser.ingest` mints when the detector returns nil:
    /// one observation, box at the origin covering the frame, the `-1` no-score sentinel, no match.
    private func failClosedTrack(_ frame: Int, frameSize: CGSize) -> VideoTrack {
        track([VideoTrackObservation(frameIndex: frame,
                                     rect: CGRect(origin: .zero, size: frameSize),
                                     isMatch: false, similarity: -1, personID: nil, personName: nil,
                                     associationAmbiguous: false)])
    }

    // MARK: - Sweep frames

    func test_sweepFrames_startAtZero_andStrideByCadence() {
        XCTAssertEqual(VideoSweepCadenceReplay.sweepFrames(cadence: 5, frameCount: 12), [0, 5, 10])
        XCTAssertEqual(VideoSweepCadenceReplay.sweepFrames(cadence: 1, frameCount: 4), [0, 1, 2, 3])
        XCTAssertEqual(VideoSweepCadenceReplay.sweepFrames(cadence: 30, frameCount: 10), [0],
                       "frame 0 is always swept even when the cadence is longer than the clip")
        XCTAssertEqual(VideoSweepCadenceReplay.sweepFrames(cadence: 5, frameCount: 0), [])
    }

    // MARK: - LOST: the claim the whole tool rests on

    /// THE LOAD-BEARING CASE. A face seen only on frames that fall strictly between sweeps is never picked
    /// up. This is the fail-open Carl named: not a gap on somebody we found, but somebody we never find.
    func test_trackSeenOnlyBetweenSweepFrames_isLost() {
        // Cadence 10 sweeps 0, 10, 20, 30. This track lives on 11..14 and 16..19 — never on a sweep.
        let frames = [11, 12, 13, 14, 16, 17, 18, 19]
        let timeline = VideoTrackTimeline(tracks: [
            track(frames.map { obs($0, w: 31, h: 38) }),
            track([obs(30)]),   // keeps the clip's frame count at 31 so the sweep set is honest
        ])

        let outcomes = VideoSweepCadenceReplay.replay(timeline, cadence: 10)
        let lost = outcomes[0]
        XCTAssertFalse(lost.wasFound, "a track with no observation on any sweep frame must be LOST")
        XCTAssertNil(lost.framesLate)
        XCTAssertEqual(lost.firstObservedWidth, 31, accuracy: 0.001,
                       "the width reported for a lost face is the width it had when first seen")
        XCTAssertEqual(lost.firstObservedHeight, 38, accuracy: 0.001)
        XCTAssertEqual(lost.observationCount, 8)
        XCTAssertEqual(lost.firstObservedFrame, 11)
        XCTAssertEqual(lost.lastObservedFrame, 19)
    }

    /// A single-sighting track, the hardest case for a sweep: one frame, off-cadence, gone.
    func test_singleObservationOffSweep_isLost_andOnSweep_isFound() {
        let off = VideoTrackTimeline(tracks: [track([obs(7)])])
        XCTAssertFalse(VideoSweepCadenceReplay.replay(off, cadence: 5)[0].wasFound)

        let on = VideoTrackTimeline(tracks: [track([obs(10)])])
        let found = VideoSweepCadenceReplay.replay(on, cadence: 5)[0]
        XCTAssertTrue(found.wasFound)
        XCTAssertEqual(found.framesLate, 0, "seen first on a sweep frame is not late at all")
    }

    // MARK: - FOUND: and how late

    /// Frames-late is measured from the track's OWN first sighting, not from frame zero — the question is
    /// "how long would this person have been on screen before we noticed them".
    func test_framesLate_isMeasuredFromTheTracksOwnFirstSighting() {
        // Cadence 15 sweeps 0, 15, 30. The track appears at frame 8 and is next seen on a sweep at 15.
        let timeline = VideoTrackTimeline(tracks: [
            track((8...20).map { obs($0) }),
        ])
        let outcome = VideoSweepCadenceReplay.replay(timeline, cadence: 15)[0]
        XCTAssertTrue(outcome.wasFound)
        XCTAssertEqual(outcome.framesLate, 7, "first seen at 8, first swept at 15 — seven frames late")
    }

    /// A track present from frame 0 is found immediately at every cadence, because frame 0 is always swept.
    func test_trackPresentFromFrameZero_isNeverLate() {
        let timeline = VideoTrackTimeline(tracks: [track((0...60).map { obs($0) })])
        for n in [1, 5, 15, 45] {
            XCTAssertEqual(VideoSweepCadenceReplay.replay(timeline, cadence: n)[0].framesLate, 0,
                           "cadence \(n)")
        }
    }

    /// N=1 is the self-check the report prints: the ensemble on every frame is today's behaviour, so nothing
    /// can be lost and nothing can be late. A run whose N=1 row is dirty is a broken replay, not a finding.
    func test_cadenceOne_losesNothingAndIsNeverLate() {
        let timeline = VideoTrackTimeline(tracks: [
            track([obs(3)]), track([obs(7), obs(9)]), track((0...40).map { obs($0) }),
        ])
        let outcomes = VideoSweepCadenceReplay.replay(timeline, cadence: 1)
        XCTAssertTrue(outcomes.allSatisfy { $0.framesLate == 0 })
    }

    /// A longer cadence can only ever lose MORE, never fewer — the monotonicity that makes the table
    /// readable top to bottom.
    func test_lossIsMonotonicInCadence() {
        let timeline = VideoTrackTimeline(tracks: (0..<40).map { i in track([obs(i), obs(i + 1)]) })
        var previousLost = -1
        for n in [1, 2, 5, 10, 20, 45] {
            let lost = VideoSweepCadenceReplay.replay(timeline, cadence: n).filter { !$0.wasFound }.count
            XCTAssertGreaterThanOrEqual(lost, previousLost, "cadence \(n) lost fewer than a shorter cadence")
            previousLost = lost
        }
    }

    // MARK: - Widths

    func test_widestObservedWidth_isTheMaximumAcrossTheTrack_notTheFirst() {
        let timeline = VideoTrackTimeline(tracks: [
            track([obs(3, w: 22), obs(4, w: 61), obs(5, w: 30)]),
        ])
        let outcome = VideoSweepCadenceReplay.replay(timeline, cadence: 10)[0]
        XCTAssertEqual(outcome.firstObservedWidth, 22, accuracy: 0.001)
        XCTAssertEqual(outcome.widestObservedWidth, 61, accuracy: 0.001,
                       "\"consistently small\" cannot be judged from one frame's width")
    }

    /// Observations are appended in ascending frame order today, but the replay must not DEPEND on that —
    /// first-observed means lowest frame index, whatever order the array is in.
    func test_firstObserved_isLowestFrameIndex_notArrayOrder() {
        let timeline = VideoTrackTimeline(tracks: [
            track([obs(9, w: 90), obs(2, w: 20), obs(5, w: 50)]),
        ])
        let outcome = VideoSweepCadenceReplay.replay(timeline, cadence: 100)[0]
        XCTAssertEqual(outcome.firstObservedFrame, 2)
        XCTAssertEqual(outcome.firstObservedWidth, 20, accuracy: 0.001)
        XCTAssertEqual(outcome.lastObservedFrame, 9)
    }

    // MARK: - Degenerate input

    func test_emptyTimeline_yieldsNoOutcomes() {
        XCTAssertTrue(VideoSweepCadenceReplay.replay(VideoTrackTimeline(tracks: []), cadence: 5).isEmpty)
    }

    /// A track with no observations cannot come out of `VideoTrackAnalyser`, but if one ever did it must be
    /// reported LOST — a track we know nothing about is not evidence that a cadence works.
    func test_trackWithNoObservations_isReportedLost_notFound() {
        let timeline = VideoTrackTimeline(tracks: [track([])])
        let outcome = VideoSweepCadenceReplay.replay(timeline, cadence: 5)[0]
        XCTAssertFalse(outcome.wasFound)
        XCTAssertEqual(outcome.observationCount, 0)
        XCTAssertEqual(outcome.firstObservedWidth, 0, accuracy: 0.001)
    }

    // MARK: - Whole-frame fail-closed tracks

    func test_syntheticWholeFrameTrack_isFlagged() {
        let size = CGSize(width: 1920, height: 1080)
        let timeline = VideoTrackTimeline(tracks: [
            failClosedTrack(7, frameSize: size),
            track([obs(3, w: 40, x: 200, y: 200)]),
        ])
        let outcomes = VideoSweepCadenceReplay.replay(timeline, cadence: 5)
        XCTAssertTrue(outcomes[0].isWholeFrameFailClosed,
                      "a whole-frame obscure is not a face and must not enter the face-width numbers")
        XCTAssertFalse(outcomes[1].isWholeFrameFailClosed)
    }

    /// The clause that makes the heuristic safe: a REAL face that happens to sit at the origin, and happens
    /// to carry the -1 no-score an empty roster produces, is not flagged — because it does not enclose every
    /// other observation in the clip.
    func test_realFaceAtOriginWithEmptyRosterScore_isNotFlaggedAsFailClosed() {
        let timeline = VideoTrackTimeline(tracks: [
            track([obs(2, w: 40, h: 40, x: 0, y: 0, similarity: -1)]),
            track([obs(3, w: 40, h: 40, x: 900, y: 500, similarity: -1)]),
        ])
        let outcomes = VideoSweepCadenceReplay.replay(timeline, cadence: 5)
        XCTAssertFalse(outcomes[0].isWholeFrameFailClosed)
        XCTAssertFalse(outcomes[1].isWholeFrameFailClosed)
    }

    // MARK: - Aggregation

    func test_summarise_keepsFailClosedTracksOutOfTheFaceNumbers() {
        let size = CGSize(width: 1920, height: 1080)
        let timeline = VideoTrackTimeline(tracks: [
            failClosedTrack(7, frameSize: size),                     // off-sweep at cadence 10
            track([obs(11, w: 31), obs(12, w: 31)]),                 // off-sweep -> a genuine lost face
            track([obs(10, w: 80), obs(20, w: 80)]),                 // on-sweep -> found
        ])
        let outcomes = VideoSweepCadenceReplay.replay(timeline, cadence: 10)
        let summary = VideoSweepCadenceReplay.summarise(
            cadence: 10, clipOutcomes: [(frameCount: 21, outcomes: outcomes)])

        XCTAssertEqual(summary.trackCount, 2, "the whole-frame track is not a face track")
        XCTAssertEqual(summary.lostCount, 1)
        XCTAssertEqual(summary.lostWidths, [31])
        XCTAssertEqual(summary.failClosedTrackCount, 1)
        XCTAssertEqual(summary.failClosedLostCount, 1)
        XCTAssertEqual(summary.framesLate, [0])
        XCTAssertEqual(summary.clipCount, 1)
        XCTAssertEqual(summary.frameCount, 21)
    }

    func test_summarise_sumsAcrossClips() {
        let a = VideoTrackTimeline(tracks: [track([obs(3, w: 25)])])           // lost at cadence 10
        let b = VideoTrackTimeline(tracks: [track([obs(0, w: 70)])])           // found
        let summary = VideoSweepCadenceReplay.summarise(cadence: 10, clipOutcomes: [
            (frameCount: 4, outcomes: VideoSweepCadenceReplay.replay(a, cadence: 10)),
            (frameCount: 1, outcomes: VideoSweepCadenceReplay.replay(b, cadence: 10)),
        ])
        XCTAssertEqual(summary.clipCount, 2)
        XCTAssertEqual(summary.frameCount, 5)
        XCTAssertEqual(summary.trackCount, 2)
        XCTAssertEqual(summary.lostCount, 1)
        XCTAssertEqual(summary.lostWidths, [25])
    }

    // MARK: - Distribution helpers

    func test_median_andPercentile_andHistogram() {
        XCTAssertNil(VideoSweepCadenceReplay.median(sorted: []))
        XCTAssertEqual(VideoSweepCadenceReplay.median(sorted: [1, 2, 3]), 2)
        XCTAssertEqual(VideoSweepCadenceReplay.median(sorted: [1, 2, 3, 4]), 2.5)

        XCTAssertNil(VideoSweepCadenceReplay.percentile(sorted: [], 0.9))
        XCTAssertEqual(VideoSweepCadenceReplay.percentile(sorted: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.9), 9)
        XCTAssertEqual(VideoSweepCadenceReplay.percentile(sorted: [5], 0.9), 5)

        // Buckets: <20, 20-40, 40-60, 60-100, >=100. Edges belong to the bucket ABOVE them.
        XCTAssertEqual(VideoSweepCadenceReplay.widthHistogram([19, 20, 39.9, 40, 59, 60, 99, 100, 400]),
                       [1, 2, 2, 2, 2])
        XCTAssertEqual(VideoSweepCadenceReplay.widthHistogram([]).count,
                       VideoSweepCadenceReplay.widthBucketLabels.count,
                       "an empty histogram still prints every bucket")
    }
}
