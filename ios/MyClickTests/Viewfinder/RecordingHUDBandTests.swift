import XCTest
@testable import MyClick

/// A38 — THE RECORDING COUNTDOWN MUST STAY READABLE WHILE A CLIP ROLLS, IN BOTH ORIENTATIONS.
///
/// The defect was arithmetic, so the proof is arithmetic. Every number below is the production one:
/// `PillRest.defaultRest` for the toolbar's resting anchor, `PillFloat.resolveFrame` for where that anchor
/// lands, `RecordingHUDBand` for where the HUD sits, and 46 x 4 for the bar's height and drop margin (see
/// `FloatingToolPill.barHeight` / `dropMargin`, which are private to the view).
///
/// The device geometry is an iPhone 17 Pro, and every figure below was cross-checked against the live app on
/// that simulator (build 2361): 402 x 874 with a 59pt top safe inset portrait, and 874 x 402 with a ZERO top
/// safe inset landscape — the Dynamic Island moves to the side, which is the whole reason the old
/// top-inset-only safe frame collapsed. The bar's 348 x 46 came off the same accessibility dump.
final class RecordingHUDBandTests: XCTestCase {

    // MARK: - Fixtures, all production values

    private let barSize = CGSize(width: 348, height: 46)   // FloatingToolPill.barHeight, measured width
    private let dropMargin: CGFloat = 4                    // FloatingToolPill.dropMargin

    private let portraitGlass = CGSize(width: 402, height: 874)
    private let portraitTopInset: CGFloat = 59
    private let landscapeGlass = CGSize(width: 874, height: 402)
    private let landscapeTopInset: CGFloat = 0

    /// The production `ViewfinderView.pillSafeFrame`, reproduced here from its parts. Kept as one helper so a
    /// change to the reservation is exercised by every case below rather than by whichever one was updated.
    private func pillSafeFrame(glass: CGSize,
                               topSafeInset: CGFloat,
                               isRecording: Bool,
                               showsElapsedTimer: Bool = true) -> CGRect {
        let top = RecordingHUDBand.reservedTopInset(
            topSafeInset: topSafeInset,
            isRecording: isRecording,
            showsElapsedTimer: showsElapsedTimer,
            orientation: PillOrientation.from(safeFrame: CGRect(origin: .zero, size: glass)))
        return CGRect(x: 0, y: top, width: glass.width, height: max(0, glass.height - top))
    }

    /// Where the toolbar actually renders at its default rest, in that frame.
    private func restingBar(in safe: CGRect) -> CGRect {
        PillFloat.resolveFrame(anchorUnit: PillRest.defaultRest(for: .viewfinder).anchorUnit,
                               in: safe, size: barSize, margin: dropMargin)
    }

    /// The strip of glass the countdown capsule occupies.
    private func hudBand(topSafeInset: CGFloat) -> ClosedRange<CGFloat> {
        RecordingHUDBand.topPadding(topSafeInset: topSafeInset)
            ... RecordingHUDBand.band(topSafeInset: topSafeInset)
    }

    // MARK: - The band itself

    func test_topPadding_matchesTheHUDsOwnOffset() {
        // Portrait: the Island's inset carries it. Landscape: the 12pt floor does, since the inset is 0.
        XCTAssertEqual(RecordingHUDBand.topPadding(topSafeInset: 59), 67)
        XCTAssertEqual(RecordingHUDBand.topPadding(topSafeInset: 0), 20)
        XCTAssertEqual(RecordingHUDBand.topPadding(topSafeInset: 5), 20,
                       "a top inset under the floor must not pull the HUD up under the status bar")
    }

    func test_band_isThePaddingPlusTheCapsule() {
        XCTAssertEqual(RecordingHUDBand.band(topSafeInset: 59), 101)
        XCTAssertEqual(RecordingHUDBand.band(topSafeInset: 0), 54)
    }

    // MARK: - THE BUG: landscape, recording, default rest

    func test_landscapeRecording_toolbarClearsTheCountdown() {
        let safe = pillSafeFrame(glass: landscapeGlass, topSafeInset: landscapeTopInset, isRecording: true)
        let bar = restingBar(in: safe)
        let hud = hudBand(topSafeInset: landscapeTopInset)

        XCTAssertGreaterThanOrEqual(bar.minY, hud.upperBound,
                                    "the toolbar must rest BELOW the countdown, not on it")
        XCTAssertFalse(bar.intersects(CGRect(x: 0, y: hud.lowerBound,
                                             width: landscapeGlass.width,
                                             height: hud.upperBound - hud.lowerBound)))
    }

    /// THE MUTATION GUARD. Without the reservation the safe frame is the un-inset glass, and the very same
    /// resting bar lands ON the countdown — this reproduces the defect from the production geometry, so a
    /// regression that drops the reservation cannot pass the test above by accident.
    func test_landscapeRecording_withoutTheReservation_theToolbarWouldSitOnTheCountdown() {
        let unreserved = CGRect(x: 0, y: landscapeTopInset,
                                width: landscapeGlass.width,
                                height: landscapeGlass.height - landscapeTopInset)
        let bar = restingBar(in: unreserved)
        let hud = hudBand(topSafeInset: landscapeTopInset)
        XCTAssertTrue(bar.intersects(CGRect(x: 0, y: hud.lowerBound,
                                            width: landscapeGlass.width,
                                            height: hud.upperBound - hud.lowerBound)),
                      "this is the A38 defect — if it stops overlapping, the fixture no longer reproduces it")
    }

    /// A DRAGGED rest, not just the default: anything the user parked at the very top of the glass must be
    /// pushed below the countdown too, because the clamp is what both go through.
    func test_landscapeRecording_aRestDraggedToTheTop_isClampedBelowTheCountdown() {
        let safe = pillSafeFrame(glass: landscapeGlass, topSafeInset: landscapeTopInset, isRecording: true)
        let bar = PillFloat.resolveFrame(anchorUnit: CGPoint(x: 0.5, y: 0),
                                         in: safe, size: barSize, margin: dropMargin)
        XCTAssertGreaterThanOrEqual(bar.minY, RecordingHUDBand.band(topSafeInset: landscapeTopInset))
    }

    // MARK: - What must NOT move

    /// Portrait geometry is byte-identical with and without a clip rolling. That is the whole of what is
    /// claimed: the reservation is landscape-scoped, so portrait must not move.
    func test_portrait_isUntouchedByTheReservation_recordingOrNot() {
        let idle = pillSafeFrame(glass: portraitGlass, topSafeInset: portraitTopInset, isRecording: false)
        let rolling = pillSafeFrame(glass: portraitGlass, topSafeInset: portraitTopInset, isRecording: true)
        XCTAssertEqual(idle, rolling, "the reservation is landscape-scoped; portrait must not move")
        XCTAssertEqual(idle.minY, portraitTopInset)
    }

    /// PORTRAIT STILL OVERLAPS, AND THIS TEST SAYS SO OUT LOUD.
    ///
    /// The scoping for A38 was landscape-only, on the stated ground that portrait already cleared the
    /// countdown "by ~6pt". The device disagrees. Measured live on an iPhone 17 Pro simulator (402 x 874,
    /// build 2361) with a clip rolling in PORTRAIT:
    ///
    ///     viewfinder.recording.timer   y 129.00, h 32.33   ->  129.00 .. 161.33
    ///     floating toolbar (46pt)      y 109.33, h 46.00   ->  109.33 .. 155.33     OVERLAP 26.33pt
    ///
    /// The toolbar number is exactly what the model predicts (59 + 0.09 * (874 - 59) = 132.35 centre, so a
    /// 46pt bar starts at 109.35 — observed 109.33). The HUD number is NOT: a glass-relative model puts it
    /// at max(59, 12) + 8 = 67, and it is actually at 129, because the HUD's overlay hangs on a
    /// safe-area-RESPECTING view and the pad is then added on top of that inset. 129 = 62 + 67.
    ///
    /// This test pins the DISCREPANCY rather than a fix, so nobody re-derives the "portrait is fine" claim
    /// from `RecordingHUDBand` alone. Fixing portrait means deciding to move the toolbar's resting place for
    /// every photographer on every clip — a product call, not a tidy-up.
    func test_portrait_theHUDIsNotWhereAGlassRelativeModelPutsIt_soPortraitStillOverlaps() {
        let glassRelativeTop = RecordingHUDBand.topPadding(topSafeInset: portraitTopInset)
        XCTAssertEqual(glassRelativeTop, 67, "the pad itself is unchanged by A38")

        // What the device actually reported, held here as the record of the finding.
        let measuredHUD = CGRect(x: 135, y: 129, width: 132, height: 32.33)
        let measuredBar = CGRect(x: 27, y: 109.33, width: 348, height: 46)
        XCTAssertTrue(measuredHUD.intersects(measuredBar),
                      "portrait overlaps on device — A38 does not fix this, and no comment may claim it does")

        // The toolbar half of the model is sound: predicted top matches the measurement.
        let predictedBarTop = portraitTopInset
            + 0.09 * (portraitGlass.height - portraitTopInset) - barSize.height / 2
        XCTAssertEqual(predictedBarTop, measuredBar.minY, accuracy: 0.1)

        // The HUD half is not: the glass-relative pad under-reports by the layout's own safe inset.
        XCTAssertNotEqual(glassRelativeTop, measuredHUD.minY,
                          "if these ever agree, the double-inset was fixed and this note is stale")
    }

    func test_landscapeNotRecording_isUntouched() {
        let idle = pillSafeFrame(glass: landscapeGlass, topSafeInset: landscapeTopInset, isRecording: false)
        XCTAssertEqual(idle.minY, landscapeTopInset)
        XCTAssertEqual(idle.height, landscapeGlass.height)
    }

    /// Live auto-stops and draws NO countdown (`CaptureModeRouting.showsRecordingElapsedTimer`), so reserving
    /// a band for it would move the toolbar to clear a HUD that is not mounted.
    func test_landscapeRecording_withNoElapsedTimer_reservesNothing() {
        let safe = pillSafeFrame(glass: landscapeGlass, topSafeInset: landscapeTopInset,
                                 isRecording: true, showsElapsedTimer: false)
        XCTAssertEqual(safe.minY, landscapeTopInset)
        XCTAssertFalse(CaptureModeRouting.showsRecordingElapsedTimer(modeRawValue: "live"),
                       "the gate above is only honest while Live still draws no countdown")
    }

    // MARK: - The reservation must never make things worse

    func test_reservation_neverPullsTheToolbarUp() {
        // A top inset larger than the whole band (a hypothetical device, or a future HUD that shrinks) must
        // keep the larger inset — `max`, not `+`, so the safe inset can never be double-counted or lost.
        let inset: CGFloat = 200
        XCTAssertEqual(RecordingHUDBand.reservedTopInset(topSafeInset: inset,
                                                         isRecording: true,
                                                         showsElapsedTimer: true,
                                                         orientation: .landscape),
                       max(inset, RecordingHUDBand.band(topSafeInset: inset)))
        XCTAssertGreaterThanOrEqual(
            RecordingHUDBand.reservedTopInset(topSafeInset: inset, isRecording: true,
                                              showsElapsedTimer: true, orientation: .landscape),
            inset)
    }

    /// The pill persists its rest PER ORIENTATION, keyed off the frame it is handed
    /// (`PillOrientation.from(safeFrame:)`). If the reservation ever shortened a landscape frame past square,
    /// the bar would silently start reading and writing the PORTRAIT rest mid-recording.
    func test_reservation_cannotFlipTheDerivedOrientation() {
        let rolling = pillSafeFrame(glass: landscapeGlass, topSafeInset: landscapeTopInset, isRecording: true)
        XCTAssertEqual(PillOrientation.from(safeFrame: rolling), .landscape)
        let portrait = pillSafeFrame(glass: portraitGlass, topSafeInset: portraitTopInset, isRecording: true)
        XCTAssertEqual(PillOrientation.from(safeFrame: portrait), .portrait)
    }
}
