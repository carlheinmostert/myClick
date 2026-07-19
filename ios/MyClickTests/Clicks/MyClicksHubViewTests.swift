import XCTest
@testable import MyClick

final class MyClicksHubViewTests: XCTestCase {
    func test_lastUpdatedCopyRecomputesAgainstTimelineDate() {
        let lastSynced = Date(timeIntervalSinceReferenceDate: 1_000_000)

        let atSync = MyClicksHubView.lastUpdatedCopy(
            lastSynced: lastSynced,
            relativeTo: lastSynced)
        let twoMinutesLater = MyClicksHubView.lastUpdatedCopy(
            lastSynced: lastSynced,
            relativeTo: lastSynced.addingTimeInterval(120))

        XCTAssertNotEqual(atSync, twoMinutesLater)
    }

    func test_rowMatrixMotionIsAnimatedSoIdleRainCanResume() {
        // Build 1598 permanently froze at t=0 — rain never resumed after scroll. Hub must keep
        // `.animated` and pause via `matrixAnimates(isScrolling:)` instead.
        let motion = MyClicksHubView.rowMatrixMotion

        XCTAssertTrue(motion.requiresAnimationClock)
        XCTAssertEqual(motion.resolvedTime(animationTime: 123), 123)
        XCTAssertEqual(motion.resolvedTime(animationTime: 456), 456)
    }

    func test_scrollDecorationPolicyKeepsRainVisibleAndPausesOnlyWhileScrolling() {
        // Rain stays mounted (no tear-down mid-drag); clocks pause only while scrolling.
        XCTAssertTrue(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: true,
                                                                isScrolling: false))
        XCTAssertTrue(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: true,
                                                                isScrolling: true))
        XCTAssertFalse(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: false,
                                                                 isScrolling: false))
        XCTAssertFalse(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: false,
                                                                 isScrolling: true))

        XCTAssertTrue(HubScrollDecorationPolicy.matrixAnimates(isScrolling: false),
                      "idle Hub must animate rain (Reduce Motion off)")
        XCTAssertFalse(HubScrollDecorationPolicy.matrixAnimates(isScrolling: true),
                       "active scroll must pause rain clocks")
        XCTAssertEqual(HubScrollDecorationPolicy.rainResumeDelay, 0.2,
                       "rain should resume ~0.2s after scroll idle")
    }
}

/// The hub's grouping verdict — Everywhere / a place / Checking / Unavailable.
///
/// The defect these lock down: with no placement yet, EVERY Click was reported as "Not at this Click's
/// place" — a location diagnosis for Clicks that may have no premises at all. It cost a debugging session
/// hunting a geofence bug that did not exist.
final class HubAvailabilityPolicyTests: XCTestCase {

    private func placement(reason: BackendRosterProvider.ClickPlacementReason,
                           label: String? = nil,
                           isUnrestricted: Bool = false) -> BackendRosterProvider.ClickPlacement {
        BackendRosterProvider.ClickPlacement(clickID: UUID(), reason: reason,
                                            premisesLabel: label, isUnrestricted: isUnrestricted)
    }

    // MARK: - the defect: no placement yet must not accuse the location

    func test_noPlacementYet_isChecking_neverBlamedOnPlace() {
        let verdict = HubAvailabilityPolicy.classify(placement: nil, isMuted: false, isRecognising: false)

        XCTAssertEqual(verdict, .checking, "an unresolved Click is 'we don't know yet', not 'wrong place'")
        if case .unavailable(let reason) = verdict {
            XCTFail("a Click with no placement must not be filed Unavailable, got: \(reason)")
        }
    }

    /// The exact over-claim: a Click with ZERO premises can never be at the wrong place, so the loading
    /// state must not carry the dormant place copy.
    func test_checkingCaption_isNotThePlaceBlameCopy() {
        XCTAssertNotEqual(HubAvailabilityPolicy.checkingCaption,
                          "Not at \(HubAvailabilityPolicy.unnamedPlace)",
                          "the checking caption and the dormant place copy must stay separate strings")
    }

    func test_noPlacementYet_butContributing_isEverywhere() {
        // A Click actively feeding recognition is applicable right now — group it, don't stall it.
        let verdict = HubAvailabilityPolicy.classify(placement: nil, isMuted: false, isRecognising: true)
        XCTAssertEqual(verdict, .everywhere)
    }

    // MARK: - resolved placements

    func test_unrestrictedClick_isEverywhere_notAPlaceVerdict() {
        // The founder's case: zero premises. It applies anywhere; location is irrelevant to it.
        let verdict = HubAvailabilityPolicy.classify(
            placement: placement(reason: .hereNoRoster, label: nil, isUnrestricted: true),
            isMuted: false, isRecognising: false)
        XCTAssertEqual(verdict, .everywhere)
    }

    func test_insideItsPremises_groupsUnderThatPlace() {
        let verdict = HubAvailabilityPolicy.classify(
            placement: placement(reason: .recognisingHere, label: "Greenfield"),
            isMuted: false, isRecognising: true)
        XCTAssertEqual(verdict, .atPlace("Greenfield"))
    }

    func test_locationUnavailable_saysWeCannotCheck_notThatYouAreElsewhere() {
        let verdict = HubAvailabilityPolicy.classify(
            placement: placement(reason: .locationUnavailable, label: "Greenfield"),
            isMuted: false, isRecognising: false)
        XCTAssertEqual(verdict, .unavailable(HubAvailabilityPolicy.locationUnavailableReason))
    }

    func test_orphaned_pointsAtTheRealFix_notAtThePlace() {
        let verdict = HubAvailabilityPolicy.classify(
            placement: placement(reason: .orphaned, label: "Greenfield"),
            isMuted: false, isRecognising: false)
        XCTAssertEqual(verdict, .unavailable(HubAvailabilityPolicy.orphanedReason))
    }

    func test_outOfPremises_namesThePlaceWhenItHasOne() {
        let verdict = HubAvailabilityPolicy.classify(
            placement: placement(reason: .outOfPremises, label: "Greenfield"),
            isMuted: false, isRecognising: false)
        XCTAssertEqual(verdict, .unavailable("Not at Greenfield"))
    }

    /// THE LEGITIMATE TWIN. A premises whose label is blank yields no name, so the honest sentence really
    /// is "Not at this Click's place" — the same words the loading state used to emit wrongly. This one is
    /// TRUE and must survive; it is why the two sites may never share a constant.
    func test_outOfPremises_withBlankLabel_keepsTheGenericPlaceCopy() {
        let verdict = HubAvailabilityPolicy.classify(
            placement: placement(reason: .outOfPremises, label: nil),
            isMuted: false, isRecognising: false)

        XCTAssertEqual(verdict, .unavailable("Not at this Click's place"))
        XCTAssertNotEqual(verdict, .checking, "a real out-of-premises verdict is not a loading state")
    }

    // MARK: - mute

    func test_mutedWins_evenBeforePlacementsLoad() {
        // The user's own choice is true regardless of place, so it is safe to state immediately.
        let verdict = HubAvailabilityPolicy.classify(placement: nil, isMuted: true, isRecognising: false)
        XCTAssertEqual(verdict, .unavailable(HubAvailabilityPolicy.mutedReason))
    }

    func test_mutedWins_overAResolvedPlacement() {
        let verdict = HubAvailabilityPolicy.classify(
            placement: placement(reason: .mutedHere, label: "Greenfield"),
            isMuted: true, isRecognising: false)
        XCTAssertEqual(verdict, .unavailable(HubAvailabilityPolicy.mutedReason))
    }

    /// Every distinct dormant reason must read differently — a shared string is how a cause gets
    /// mis-attributed in the first place.
    func test_everyUnavailableReasonIsDistinct() {
        let reasons = [HubAvailabilityPolicy.mutedReason,
                       HubAvailabilityPolicy.locationUnavailableReason,
                       HubAvailabilityPolicy.orphanedReason,
                       "Not at \(HubAvailabilityPolicy.unnamedPlace)",
                       HubAvailabilityPolicy.checkingCaption]
        XCTAssertEqual(Set(reasons).count, reasons.count)
        for reason in reasons { XCTAssertFalse(reason.isEmpty) }
    }
}
