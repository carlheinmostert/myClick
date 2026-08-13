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
///
/// The `FRAGMENTATION` tests at the bottom cover a THIRD block that rides along in the same file (A82): how
/// badly the tracker splits one person into several tracks. It is not a cadence measurement — it is the
/// BEFORE number for the tracker rewrite, taken from clips already shot, because the per-render diag line
/// cannot produce one (a re-render is handed its stored timeline and never re-runs Pass 1).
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

    // MARK: - The fragmentation block (A82)

    /// A clip with ONE long track — nobody was split — and a clip the tracker cut into three, one of them a
    /// single observation, with one adjacent handoff and one three-frame gap. The long clip is what makes the
    /// pooled-versus-per-clip median distinction visible: its twenty observations drag the pool.
    private func unfragmentedClip() -> VideoSweepCadenceReport.ClipInput {
        VideoSweepCadenceReport.ClipInput(
            id: UUID(), createdAt: epoch,
            timeline: VideoTrackTimeline(tracks: [track((0...19).map { obs($0, w: 100) })]))
    }

    private func fragmentedClip() -> VideoSweepCadenceReport.ClipInput {
        VideoSweepCadenceReport.ClipInput(
            id: UUID(), createdAt: epoch,
            timeline: VideoTrackTimeline(tracks: [
                track((0...2).map { obs($0, w: 100) }),      // obs=3, frames 0..2
                track([obs(3, w: 100)]),                     // obs=1, frames 3..3   -> gap 3 to the next
                track((7...8).map { obs($0, w: 100) }),      // obs=2, frames 7..8   -> no successor
            ]))
    }

    /// The block exists, says what it measures, and states the one thing nobody must "fix" later.
    func test_fragmentationBlock_statesThatTheHandoffRuleIsPurelyTemporal() {
        let text = VideoSweepCadenceReport.build(clips: [unfragmentedClip(), fragmentedClip()], cadences: [1],
                                                 generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("FRAGMENTATION (A82)"))
        XCTAssertTrue(text.contains("THE DEFINITION IS PURELY TEMPORAL"),
                      "the preamble must say so, or the next reader couples the meter to geometry")
        XCTAssertTrue(text.contains("successor.first - T.last - 1"),
                      "the gap arithmetic must be stated, not left to be re-derived")
    }

    /// **THE ROW AND THE TOTAL, CELL BY CELL.** Asserted on the whitespace-split cells rather than on a
    /// padded substring, so a column-width change is not a test failure but a wrong NUMBER always is.
    func test_fragmentationBlock_perClipRowsAndAPooledTotal() throws {
        let text = VideoSweepCadenceReport.build(clips: [unfragmentedClip(), fragmentedClip()],
                                                 cadences: [1], generatedAt: epoch, buildNumber: nil)
        let rows = text.split(separator: "\n").map(String.init)

        func cells(_ line: String) -> [String] { line.split(separator: " ").map(String.init) }

        let header = try XCTUnwrap(rows.first { $0.contains("clip") && $0.contains("handoffs") })
        XCTAssertEqual(cells(header), ["clip", "tracks", "obs1", "obs2to5", "obs6to30", "obs31plus",
                                       "handoffs", "zeroGap", "medGap", "medObs"])

        // Row order follows `clips`, so the un-fragmented clip is the first data row after the header. The
        // leading cell is the clip's short id, which is a fresh UUID per run — dropped, not asserted.
        let headerIndex = try XCTUnwrap(rows.firstIndex(of: header))
        XCTAssertEqual(Array(cells(rows[headerIndex + 1]).dropFirst()),
                       ["1", "0", "0", "1", "0", "0", "0", "-", "20.0"],
                       "one 20-observation track: no handoff at all, so the median gap is \"-\", not 0")
        XCTAssertEqual(Array(cells(rows[headerIndex + 2]).dropFirst()),
                       ["3", "1", "2", "0", "0", "2", "1", "1.5", "2.0"],
                       "three tracks, one seen once, two handoffs of which one is zero-gap (gaps 0 and 3)")

        // `first == "TOTAL"`, not `contains("TOTAL")` — the cadence report's own `TOTALS` heading sits above
        // this block and would match a substring test.
        let total = try XCTUnwrap(rows.first { $0.split(separator: " ").first == "TOTAL" })
        XCTAssertEqual(cells(total),
                       ["TOTAL", "4", "1", "2", "1", "0", "2", "1", "1.5", "2.5"],
                       "the totals are the two clips' distributions POOLED, not a re-walk of a merged timeline")
    }

    /// **BOTH MEDIANS, BECAUSE THEY DISAGREE.** The 20-observation single-track clip drags the pooled figure
    /// (2.5) while the mean of per-clip medians lets it count once (11.0). Printing only one of the two is how
    /// an argument about which number the file meant starts.
    func test_fragmentationBlock_printsPooledMedianAndMeanOfPerClipMedians() {
        let text = VideoSweepCadenceReport.build(clips: [unfragmentedClip(), fragmentedClip()],
                                                 cadences: [1], generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("observations per track: pooled median 2.5"
                                    + "   mean of per-clip medians 11.0"
                                    + "   (2 of 2 clips have a track)"),
                      "got:\n\(text)")
        XCTAssertTrue(text.contains("handoff gap:            pooled median 1.5"
                                    + "   mean of per-clip medians 1.5"
                                    + "   (1 of 2 clips have a handoff)"),
                      "only the fragmented clip has a handoff, so only it contributes a per-clip median")
        XCTAssertTrue(text.contains("non-zero handoff gaps (frames): 3"))
    }

    /// A pocket of clips that never fragment must not read like a pocket that fragments with adjacent
    /// handoffs. Zero handoffs says so in words rather than printing a median of zero.
    func test_fragmentationBlock_noHandoffsSaysSo_ratherThanPrintingAZeroMedian() {
        let text = VideoSweepCadenceReport.build(clips: [unfragmentedClip()], cadences: [1],
                                                 generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("no handoffs: no track in any clip is followed by a later-starting track"))
        XCTAssertFalse(text.contains("non-zero handoff gaps"))
    }

    /// A pocket with no clips reports an empty fragmentation table rather than a clean-looking result.
    func test_fragmentationBlock_withNoClips_reportsNothingCounted() throws {
        let text = VideoSweepCadenceReport.build(clips: [], cadences: [15],
                                                 generatedAt: epoch, buildNumber: nil)
        let rows = text.split(separator: "\n").map(String.init)
        let total = try XCTUnwrap(rows.first { $0.split(separator: " ").first == "TOTAL" })
        XCTAssertEqual(total.split(separator: " ").map(String.init),
                       ["TOTAL", "0", "0", "0", "0", "0", "0", "0", "-", "-"])
        XCTAssertTrue(text.contains("(0 of 0 clips have a track)"))
    }

    /// **THE PRE-REWRITE FAILURE SIGNATURE, WHICH IS THE WHOLE REASON THE BLOCK EXISTS.** Device clip
    /// `2a1dcc0b` — one person walking toward the camera, cut into six tracks, every successor starting the
    /// very frame after its predecessor ended — has handoffs but NOT ONE non-zero gap, so it takes a branch
    /// no other fixture reaches. It has to say so in words: an empty list after "non-zero handoff gaps:"
    /// reads like a clean clip, and this is the least clean clip in the baseline.
    func test_fragmentationBlock_everyHandoffZeroGap_saysSo_ratherThanPrintingAnEmptyList() {
        // The real fragmentation of 2a1dcc0b: 6 tracks, 5 handoffs, all of them adjacent.
        let allAdjacent = VideoSweepCadenceReport.ClipInput(
            id: UUID(), createdAt: epoch,
            timeline: VideoTrackTimeline(tracks: [
                track((17...22).map { obs($0, w: 38) }),
                track((23...27).map { obs($0, w: 66) }),
                track((28...33).map { obs($0, w: 107) }),
                track([obs(34, w: 223)]),
                track([obs(35, w: 276)]),
                track([obs(36, w: 386)]),
            ]))
        let text = VideoSweepCadenceReport.build(clips: [allAdjacent], cadences: [1],
                                                 generatedAt: epoch, buildNumber: nil)

        XCTAssertTrue(text.contains("every handoff is zero-gap: each successor began the very frame after "
                                    + "its predecessor"),
                      "the all-adjacent case must be named; got:\n\(text)")
        XCTAssertFalse(text.contains("non-zero handoff gaps"),
                       "there are none, so the list must not be printed empty")
        XCTAssertFalse(text.contains("no handoffs:"), "there are five — that is the other branch entirely")
    }

    /// **THE CAP TRUNCATES, AND SAYS HOW MUCH IT TRUNCATED.** One pathological pocket must not make the line
    /// unreadable, and the count after "and ... more" is the reader's only signal that anything was left out
    /// — an off-by-a-whole-list there (printing the total rather than the remainder) reads as forty missing
    /// gaps that are in fact listed right above it.
    func test_fragmentationBlock_capsTheNonZeroGapList_andCountsOnlyTheRemainder() throws {
        // 42 single-observation tracks, one every third frame: 41 handoffs, every gap 2, one over the cap.
        let many = VideoSweepCadenceReport.ClipInput(
            id: UUID(), createdAt: epoch,
            timeline: VideoTrackTimeline(tracks: (0..<42).map { track([obs($0 * 3, w: 40)]) }))
        let text = VideoSweepCadenceReport.build(clips: [many], cadences: [1],
                                                 generatedAt: epoch, buildNumber: nil)
        let line = try XCTUnwrap(text.split(separator: "\n").map(String.init)
            .first { $0.contains("non-zero handoff gaps") })

        let listed = line.replacingOccurrences(of: "  non-zero handoff gaps (frames): ", with: "")
            .components(separatedBy: " ... and ")
        XCTAssertEqual(listed.first?.components(separatedBy: ", ").count,
                       VideoSweepCadenceReport.nonZeroGapListCap,
                       "exactly the cap is listed in full; got:\n\(line)")
        XCTAssertEqual(listed.last, "1 more",
                       "41 gaps against a cap of 40 leaves ONE unlisted — a count of 41 here would be the "
                       + "whole distribution reported as omitted; got:\n\(line)")
    }

    /// The report's decimals are C-locale, exactly as the diag line's are, and pinned the same way and for the
    /// same reason: whether an assertion on the report TEXT can see a device-locale formatter depends on the
    /// region the host is set to (a default en_US simulator prints a dot under the bug; a ZA-region one prints
    /// a comma), and a verdict that changes with the machine is not a verdict. The locale is named so it can
    /// be asserted, and `dec` must honour the one it is handed so the named default is provably the one in use.
    func test_fragmentationBlock_decimalsAreCLocale_whateverTheDeviceRegion() {
        XCTAssertNil(VideoSweepCadenceReport.decimalLocale,
                     "a device-locale default writes medObs 13,5 on a European phone and breaks the "
                     + "machine-readable half of this file")
        XCTAssertEqual(VideoSweepCadenceReport.dec(13.5), "13.5")
        XCTAssertEqual(VideoSweepCadenceReport.dec(nil), "-", "an absent distribution is not a zero")
        XCTAssertEqual(VideoSweepCadenceReport.dec(13.5, locale: Locale(identifier: "de_DE")), "13,5",
                       "a comma locale must reach the output — otherwise the constant above is asserting on "
                       + "a value the formatter never reads")

        let text = VideoSweepCadenceReport.build(clips: [unfragmentedClip(), fragmentedClip()],
                                                 cadences: [1], generatedAt: epoch, buildNumber: nil)
        XCTAssertTrue(text.contains("pooled median 2.5"), "and the block is formatted by it")
        XCTAssertFalse(text.contains("pooled median 2,5"))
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
