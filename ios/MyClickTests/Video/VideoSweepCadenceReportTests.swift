import XCTest
import CoreGraphics
@testable import MyClick

/// The text the sweep-cadence replay writes to the phone.
///
/// The report is the only thing that comes off the device — the timelines it is built from stay sealed in the
/// encrypted pocket — so a number that is right in `VideoSweepCadenceReplay` and wrong in the file is
/// indistinguishable from a wrong measurement. These tests check the two halves separately: that a human can
/// read the answer out of the table, and that the machine-readable lines carry every cadence's verdict for
/// every track so the same run can be charted without re-running it.
final class VideoSweepCadenceReportTests: XCTestCase {

    private let epoch = Date(timeIntervalSince1970: 1_760_000_000)

    private func obs(_ frame: Int, w: CGFloat, x: CGFloat = 100) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: CGRect(x: x, y: 100, width: w, height: w + 8),
                              isMatch: false, similarity: 0.1, personID: nil, personName: nil,
                              associationAmbiguous: false)
    }

    private func track(_ observations: [VideoTrackObservation]) -> VideoTrack {
        VideoTrack(id: UUID(), observations: observations, personID: nil, personName: nil, verdict: .obscure)
    }

    /// One clip: a big face present throughout, and a small face that only ever appears between sweeps at the
    /// coarser cadences.
    private func sampleClip() -> VideoSweepCadenceReport.ClipInput {
        VideoSweepCadenceReport.ClipInput(
            id: UUID(), createdAt: epoch,
            timeline: VideoTrackTimeline(tracks: [
                track((0...30).map { obs($0, w: 120) }),        // always in shot, always swept
                track([obs(11, w: 31), obs(12, w: 33)]),        // lost at cadence 10, 15, 20, 30
            ]))
    }

    // MARK: - The readable half

    func test_report_carriesTotals_andASummaryRowPerCadence() {
        let text = VideoSweepCadenceReport.build(clips: [sampleClip()], cadences: [1, 10],
                                                 generatedAt: epoch, buildNumber: "2396")
        XCTAssertTrue(text.contains("=== myClick sweep-cadence replay ==="))
        XCTAssertTrue(text.contains("build 2396"))
        XCTAssertTrue(text.contains("clips with a sealed timeline   1"))
        XCTAssertTrue(text.contains("face tracks                    2"))
        XCTAssertTrue(text.contains("frames (sum of per-clip)       31"))
        XCTAssertTrue(text.contains("N=1 —"))
        XCTAssertTrue(text.contains("N=10 —"))
    }

    /// The sentence the tool exists to let somebody say: at this cadence we lose this many faces, and they
    /// were this wide.
    func test_report_namesTheLostTrack_itsWidth_andTheFramesItLivedOn() {
        let text = VideoSweepCadenceReport.build(clips: [sampleClip()], cadences: [10],
                                                 generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("face tracks 2   found 1   lost 1"))
        XCTAssertTrue(text.contains("lost face width px (at first sighting): min 31.0 median 31.0 max 31.0"))
        XCTAssertTrue(text.contains("lost face width px (widest ever seen):  min 33.0 median 33.0 max 33.0"))
        XCTAssertTrue(text.contains("<20px:0"))
        XCTAssertTrue(text.contains("20-40px:1"))
        XCTAssertTrue(text.contains("lost tracks:"))
        XCTAssertTrue(text.contains("frames 11..12"), "a lost track names the frames it was actually on")
    }

    /// N=1 is the self-check. If this row is ever dirty the replay is broken, so the report has to make it
    /// visible rather than bury it.
    func test_report_cadenceOneRowIsClean() {
        let text = VideoSweepCadenceReport.build(clips: [sampleClip()], cadences: [1],
                                                 generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("nothing lost at this cadence"))
        XCTAssertTrue(text.contains("CADENCE n=1 clips=1 frames=31 tracks=2 lost=0"))
    }

    /// An empty distribution prints "-", never "0.0". A report that says a lost face was 0px wide is a report
    /// that says something false about a face that does not exist.
    func test_report_printsDashForAnAbsentDistribution_notZero() {
        let text = VideoSweepCadenceReport.build(clips: [sampleClip()], cadences: [1],
                                                 generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("lostWidthMin=- lostWidthMed=- lostWidthMax=-"))
    }

    // MARK: - The machine-readable half

    func test_machineLines_carryEveryCadencesVerdictForEveryTrack() throws {
        let clip = sampleClip()
        let text = VideoSweepCadenceReport.build(clips: [clip], cadences: [1, 10, 30],
                                                 generatedAt: epoch, buildNumber: nil)
        let trackLines = text.split(separator: "\n").filter { $0.hasPrefix("TRACK ") }
        XCTAssertEqual(trackLines.count, 2, "one TRACK line per track, not per track per cadence")

        let small = try XCTUnwrap(trackLines.first { $0.contains("w=31.0") })
        XCTAssertTrue(small.contains("at=1:0,10:LOST,30:LOST"),
                      "the small face is picked up when the ensemble runs every frame and lost otherwise")
        XCTAssertTrue(small.contains("obs=2 first=11 last=12"))
        XCTAssertTrue(small.contains("widest=33.0"))
        XCTAssertTrue(small.contains("failClosed=0"))

        let big = try XCTUnwrap(trackLines.first { $0.contains("w=120.0") })
        XCTAssertTrue(big.contains("at=1:0,10:0,30:0"))
    }

    func test_machineLines_haveOneClipLinePerClip_andOneCadenceLinePerCadence() {
        let text = VideoSweepCadenceReport.build(clips: [sampleClip(), sampleClip()], cadences: [5, 15],
                                                 generatedAt: epoch, buildNumber: nil)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.filter { $0.hasPrefix("CLIP ") }.count, 2)
        XCTAssertEqual(lines.filter { $0.hasPrefix("CADENCE ") }.count, 2)
        XCTAssertEqual(lines.filter { $0.hasPrefix("TRACK ") }.count, 4)
    }

    /// Widths are written with a dot, on every device. `String(format:)` in the C locale guarantees it; a
    /// locale-aware formatter on a European phone would emit "31,0" and break every downstream parse.
    func test_report_usesADotDecimalSeparator() {
        let text = VideoSweepCadenceReport.build(clips: [sampleClip()], cadences: [10],
                                                 generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("w=31.0"))
        XCTAssertFalse(text.contains("w=31,0"))
    }

    // MARK: - Degenerate input

    /// A pocket with no clips must not produce a report that reads like a clean result. It reports zero
    /// clips, which is the only honest thing it can say.
    func test_report_withNoClips_saysZeroClipsRatherThanZeroLosses() {
        let text = VideoSweepCadenceReport.build(clips: [], cadences: [15],
                                                 generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("clips with a sealed timeline   0"))
        XCTAssertTrue(text.contains("face tracks                    0"))
        XCTAssertFalse(text.split(separator: "\n").contains { $0.hasPrefix("TRACK ") })
    }

    /// A clip whose timeline has no tracks is still counted as examined — dropping it would understate how
    /// much footage the run actually looked at.
    func test_report_countsAClipWithAnEmptyTimeline() {
        let empty = VideoSweepCadenceReport.ClipInput(id: UUID(), createdAt: epoch,
                                                      timeline: VideoTrackTimeline(tracks: []))
        let text = VideoSweepCadenceReport.build(clips: [empty], cadences: [15],
                                                 generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("clips with a sealed timeline   1"))
        XCTAssertTrue(text.contains("CLIP "))
    }

    func test_report_isDeterministic_forTheSameInput() {
        let clip = sampleClip()
        let a = VideoSweepCadenceReport.build(clips: [clip], cadences: [5, 15],
                                              generatedAt: epoch, buildNumber: "1")
        let b = VideoSweepCadenceReport.build(clips: [clip], cadences: [5, 15],
                                              generatedAt: epoch, buildNumber: "1")
        XCTAssertEqual(a, b)
    }
}
