import XCTest
@testable import MyClick

/// A38 / A68 — THE RECORDING COUNTDOWN MUST STAY READABLE WHILE A CLIP ROLLS, IN BOTH ORIENTATIONS.
///
/// The defect was arithmetic, so the proof is arithmetic. Every number below is the production one:
/// `PillRest.defaultRest` for the toolbar's resting anchor, `PillFloat.resolveFrame` for where that anchor
/// lands, `RecordingHUDBand` for where the HUD sits, and 46 x 4 for the bar's height and drop margin (see
/// `FloatingToolPill.barHeight` / `dropMargin`, which are private to the view).
///
/// The device geometry is an iPhone 17 Pro, and every figure below was cross-checked against the live app on
/// that simulator (build 2361, re-measured on 2372): 402 x 874 with a 59pt top safe inset portrait, and
/// 874 x 402 with a ZERO top safe inset landscape — the Dynamic Island moves to the side, which is the whole
/// reason the old top-inset-only safe frame collapsed. The bar's 348 x 46 came off the same accessibility
/// dump.
///
/// A38 SHIPPED LANDSCAPE-ONLY, and this file pinned the portrait overlap as an unfixed known limit so that
/// nobody could re-derive "portrait is fine" from `RecordingHUDBand` alone. A68 fixed portrait. The portrait
/// assertions below are therefore INVERTED, not deleted — same fixtures, same device measurements, opposite
/// verdicts — so the history of the mistake stays legible in the thing that guards against repeating it.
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
            showsElapsedTimer: showsElapsedTimer)
        return CGRect(x: 0, y: top, width: glass.width, height: max(0, glass.height - top))
    }

    /// WHAT THE DEVICE ACTUALLY DREW, in PORTRAIT, with a clip rolling — the record this whole file is
    /// anchored on. Re-measured on build 2372 (iPhone 17 Pro simulator, 402 x 874) and byte-identical to the
    /// build-2361 reading in the file header. Every portrait claim below is asserted against THIS, not
    /// against `RecordingHUDBand`'s own arithmetic, so the model cannot mark its own homework.
    private let measuredPortraitHUD = CGRect(x: 135, y: 129, width: 132, height: 32.33)
    /// The toolbar's resting frame in that same reading, BEFORE A68 reserved the band.
    private let measuredPortraitBarBeforeA68 = CGRect(x: 27, y: 109.33, width: 348, height: 46)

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

    /// A68 — the band counts the safe inset TWICE, because the HUD is inset by it twice: once by the
    /// safe-area-respecting container its overlay hangs on, once by `topPadding`.
    func test_band_countsTheInsetTwice_becauseTheHUDIsInsetTwice() {
        XCTAssertEqual(RecordingHUDBand.band(topSafeInset: 59), 160,        // 59 + 67 + 34
                       "portrait: layout inset + the HUD's own pad + the capsule")
        XCTAssertEqual(RecordingHUDBand.band(topSafeInset: 0), 54,          // 0 + 20 + 34
                       "landscape is UNCHANGED by A68 — with a zero inset the first term vanishes and this "
                       + "is the same 54 the shipped, device-verified landscape path always reserved")
    }

    /// THE MODEL, HELD AGAINST THE DEVICE. The band is a RESERVE, so it is allowed to be approximate — but
    /// only within a bound somebody wrote down. It under-reports the measured HUD bottom by 1.33pt, for the
    /// reason the file header gives (`deviceSafeArea.top` reads 59 where the layout inset reads 62, and the
    /// 34pt `capsuleHeight` is 1.67pt of headroom over the measured 32.33).
    func test_band_isWithinAKnownBoundOfTheDeviceMeasuredHUD_inPortrait() {
        let modelled = RecordingHUDBand.band(topSafeInset: portraitTopInset)
        XCTAssertEqual(modelled, measuredPortraitHUD.maxY, accuracy: 1.5,
                       "the portrait band drifted from the device measurement by more than the 1.33pt the "
                       + "file header accounts for — re-measure before widening this tolerance")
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

    // MARK: - PORTRAIT: the half A38 left broken, and A68 fixed

    /// Portrait DOES move now, and only while a clip is rolling. This is the inverse of what this file used
    /// to assert (`test_portrait_isUntouchedByTheReservation_recordingOrNot`, A38): the reservation was
    /// landscape-scoped then, so portrait was pinned as unmoving. A68 widened the reservation because the
    /// device showed portrait overlapping by 26.33pt, so the pin is now on the OTHER side — portrait must
    /// move while recording, and must be byte-identical to the old geometry when it is not.
    func test_portrait_movesOnlyWhileRecording_andIsUnchangedOtherwise() {
        let idle = pillSafeFrame(glass: portraitGlass, topSafeInset: portraitTopInset, isRecording: false)
        XCTAssertEqual(idle.minY, portraitTopInset,
                       "outside a clip nothing about the toolbar's resting place may move — the reservation "
                       + "costs the photographer nothing in the overwhelmingly common case")
        XCTAssertEqual(idle.height, portraitGlass.height - portraitTopInset)

        let rolling = pillSafeFrame(glass: portraitGlass, topSafeInset: portraitTopInset, isRecording: true)
        XCTAssertGreaterThan(rolling.minY, idle.minY,
                             "A68: a rolling clip must reserve the countdown's band in PORTRAIT too")
        XCTAssertEqual(rolling.minY, RecordingHUDBand.band(topSafeInset: portraitTopInset))
    }

    /// **THE INVERTED TEST.** This assertion used to read the other way round, and it is the same fixture.
    ///
    /// It was written as `test_portrait_theHUDIsNotWhereAGlassRelativeModelPutsIt_soPortraitStillOverlaps`,
    /// pinning the overlap as an UNFIXED limit so that nobody could re-derive "portrait is fine" from
    /// `RecordingHUDBand`'s arithmetic — which is the mistake that scoped A38 to landscape in the first
    /// place. A68 fixed the thing it was guarding, so the guard is inverted rather than deleted: the same
    /// device measurements, the same reasoning, the opposite verdict.
    ///
    /// Measured live on an iPhone 17 Pro simulator (402 x 874, builds 2361 and 2372) with a clip rolling in
    /// PORTRAIT, BEFORE A68:
    ///
    ///     viewfinder.recording.timer   y 129.00, h 32.33   ->  129.00 .. 161.33
    ///     floating toolbar (46pt)      y 109.33, h 46.00   ->  109.33 .. 155.33     OVERLAP 26.33pt
    ///
    /// The toolbar number was exactly what the model predicts (59 + 0.09 * (874 - 59) = 132.35 centre, so a
    /// 46pt bar starts at 109.35 — observed 109.33). The HUD number was NOT: a SINGLE-inset model puts it at
    /// max(59, 12) + 8 = 67, and it is actually at 129, because the HUD's overlay hangs on a
    /// safe-area-RESPECTING view and the pad is then added on top of that inset. 129 = 62 + 67. `band` now
    /// counts the inset twice for exactly that reason.
    func test_portrait_theBarNowClearsTheDeviceMeasuredCountdown_theOverlapThisFilePinnedAsUnfixed() {
        // The finding that made A68 necessary, kept verbatim: at its old resting place the bar DID sit on
        // the countdown. If this ever stops being true the fixture no longer reproduces what was fixed.
        XCTAssertTrue(measuredPortraitHUD.intersects(measuredPortraitBarBeforeA68),
                      "the pre-A68 measurement no longer overlaps — this fixture has stopped reproducing "
                      + "the defect and the inversion below proves nothing")

        // The single-inset model still under-reports the HUD, and that has NOT been "fixed" — it is
        // ACCOUNTED FOR, in `band`, by adding the inset back.
        let singleInsetTop = RecordingHUDBand.topPadding(topSafeInset: portraitTopInset)
        XCTAssertEqual(singleInsetTop, 67, "the pad itself is unchanged by A68")
        XCTAssertNotEqual(singleInsetTop, measuredPortraitHUD.minY,
                          "if these ever agree, the HUD stopped being double-inset and `band` is now "
                          + "over-reserving — re-measure rather than adjust the tolerance")

        // AND THE VERDICT, INVERTED: with the reservation the resting bar clears the MEASURED band.
        let safe = pillSafeFrame(glass: portraitGlass, topSafeInset: portraitTopInset, isRecording: true)
        let bar = restingBar(in: safe)
        XCTAssertGreaterThanOrEqual(bar.minY, measuredPortraitHUD.maxY,
                                    "the toolbar must rest BELOW the device-measured countdown in portrait")
        XCTAssertFalse(bar.intersects(measuredPortraitHUD),
                       "bar \(bar) still intersects the measured countdown \(measuredPortraitHUD)")
    }

    /// THE MUTATION GUARD FOR PORTRAIT, the twin of the landscape one above. Without the reservation the
    /// safe frame is the un-inset glass and the very same resting bar lands ON the measured countdown — so a
    /// regression that drops the portrait reservation cannot pass the test above by accident.
    func test_portraitRecording_withoutTheReservation_theToolbarWouldSitOnTheCountdown() {
        let unreserved = CGRect(x: 0, y: portraitTopInset,
                                width: portraitGlass.width,
                                height: portraitGlass.height - portraitTopInset)
        let bar = restingBar(in: unreserved)
        XCTAssertEqual(bar.minY, measuredPortraitBarBeforeA68.minY, accuracy: 0.1,
                       "the un-reserved model must reproduce the measured pre-A68 bar, or this guard is "
                       + "asserting on something other than the defect")
        XCTAssertTrue(bar.intersects(measuredPortraitHUD),
                      "this is the A68 defect — if it stops overlapping, the fixture no longer reproduces it")
    }

    /// A DRAGGED rest in portrait — the worst case, and the one the 1.33pt modelling error is closest to
    /// biting. A bar parked hard at the top clamps to `band + dropMargin`; that has to be below the
    /// DEVICE-MEASURED countdown bottom, not merely below the modelled one.
    func test_portraitRecording_aRestDraggedToTheTop_isClampedBelowTheMeasuredCountdown() {
        let safe = pillSafeFrame(glass: portraitGlass, topSafeInset: portraitTopInset, isRecording: true)
        let bar = PillFloat.resolveFrame(anchorUnit: CGPoint(x: 0.5, y: 0),
                                         in: safe, size: barSize, margin: dropMargin)
        XCTAssertGreaterThanOrEqual(bar.minY, measuredPortraitHUD.maxY,
                                    "a bar dragged to the very top clamps to \(bar.minY), which is ABOVE the "
                                    + "measured countdown bottom \(measuredPortraitHUD.maxY) — the band's "
                                    + "headroom has been eaten")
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
        // keep the larger inset — `max`, not `+`, so the safe inset can never be lost.
        let inset: CGFloat = 200
        XCTAssertEqual(RecordingHUDBand.reservedTopInset(topSafeInset: inset,
                                                         isRecording: true,
                                                         showsElapsedTimer: true),
                       max(inset, RecordingHUDBand.band(topSafeInset: inset)))
        XCTAssertGreaterThanOrEqual(
            RecordingHUDBand.reservedTopInset(topSafeInset: inset, isRecording: true,
                                              showsElapsedTimer: true),
            inset)
    }

    /// PORTRAIT MUST NOT MOVE OUTSIDE A CLIP EITHER — the same promise the landscape idle case makes. This is
    /// the one thing A68 was NOT allowed to change: the toolbar's resting place for the 99% of the time
    /// nobody is recording.
    func test_notRecording_reservesNothing_inEitherOrientation() {
        XCTAssertEqual(RecordingHUDBand.reservedTopInset(topSafeInset: portraitTopInset,
                                                         isRecording: false,
                                                         showsElapsedTimer: true),
                       portraitTopInset)
        XCTAssertEqual(RecordingHUDBand.reservedTopInset(topSafeInset: landscapeTopInset,
                                                         isRecording: false,
                                                         showsElapsedTimer: true),
                       landscapeTopInset)
    }

    /// The Live gate holds in PORTRAIT too, not just landscape (the case the A38 test covered): Live draws no
    /// countdown, so widening the reservation must not start moving the toolbar for a HUD that is absent.
    func test_portraitRecording_withNoElapsedTimer_reservesNothing() {
        let safe = pillSafeFrame(glass: portraitGlass, topSafeInset: portraitTopInset,
                                 isRecording: true, showsElapsedTimer: false)
        XCTAssertEqual(safe.minY, portraitTopInset)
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
