import NotificationCryptoKit
import XCTest
@testable import MyClick

/// A73 — the Live Activity quiet-gap wind-down, as a rule rather than as a timer.
///
/// The defect these pin is not subtle once stated: the gap was an in-process `Task.sleep` and nothing else,
/// so it died with the process — and the process dying is the NORMAL end of a Stream poke, not an edge case.
/// The tile then had nothing alive left to retire it, and the adopt-on-launch path made it worse by arming a
/// FRESH full gap for a tile it had just found, so the one action that could have cleared a stale tile
/// extended it instead.
///
/// None of that was checkable before, because the whole rule lived inside a fifteen-minute sleep. It is a
/// pure function now, so it is checkable in microseconds.
final class StreamQuietEndPlanTests: XCTestCase {

    private let gap: TimeInterval = StreamLiveActivityConstants.quietGapSeconds

    // MARK: - The decision

    /// THE BUG, STATED AS A TEST. A deadline in the past means this tile already outlived its gap while the
    /// app was dead, and the answer must be `.endNow` — not another wait of any length.
    func test_decide_aDeadlineAlreadyPast_endsNowRatherThanWaitingAgain() {
        let now = Date()
        for elapsed in [1.0, 60.0, gap, gap * 100] {
            let deadline = now.addingTimeInterval(-elapsed)
            XCTAssertEqual(StreamQuietEndPlan.decide(deadline: deadline, now: now, gap: gap), .endNow,
                           "a tile \(elapsed)s past its deadline must be retired, not given another gap")
        }
    }

    /// The boundary, stated rather than inferred: a deadline exactly at `now` has run.
    func test_decide_aDeadlineExactlyNow_countsAsElapsed() {
        let now = Date()
        XCTAssertEqual(StreamQuietEndPlan.decide(deadline: now, now: now, gap: gap), .endNow)
    }

    /// A tile still inside its gap waits out WHAT IS LEFT of it, not a whole fresh one. This is the other half
    /// of the same defect: relaunching two minutes into a gap used to re-arm the full fifteen.
    func test_decide_aLiveDeadline_waitsOnlyTheRemainder() {
        let now = Date()
        for remaining in [1.0, 60.0, gap / 2, gap - 1] {
            let deadline = now.addingTimeInterval(remaining)
            XCTAssertEqual(StreamQuietEndPlan.decide(deadline: deadline, now: now, gap: gap),
                           .wait(remaining),
                           "a tile with \(remaining)s left must wait exactly that, not a fresh gap")
        }
    }

    /// MUTATION GUARD for the two above. If `decide` ignored `deadline` and always returned a full gap — which
    /// is precisely what the old resume path did — the remainder assertions would have to disagree with a
    /// whole gap for at least one case. Stated explicitly so the guard cannot be satisfied by a stopped clock.
    func test_decide_aLiveDeadlineIsNotSilentlyRoundedUpToAWholeGap() {
        let now = Date()
        let deadline = now.addingTimeInterval(60)
        let decision = StreamQuietEndPlan.decide(deadline: deadline, now: now, gap: gap)
        XCTAssertNotEqual(decision, .wait(gap),
                          "arming a whole fresh gap for a tile already 14 minutes into one IS the A73 bug")
        XCTAssertEqual(decision, .wait(60))
    }

    /// No stored deadline is NOT evidence of staleness — a push-to-start tile can exist before this app has
    /// ever run. It gets a full gap, because ending a tile we know nothing about would retire live tiles on a
    /// fresh install, which is the worse failure of the two.
    func test_decide_noStoredDeadline_armsAFullGapRatherThanEnding() {
        XCTAssertEqual(StreamQuietEndPlan.decide(deadline: nil, now: Date(), gap: gap), .wait(gap))
    }

    /// A deadline further out than a whole gap cannot have been written by this app (a backwards clock, or a
    /// hand-edited file). Clamp it: trusting it would pin a tile to the Lock Screen for as long as the bogus
    /// stamp claims, which is the exact failure A73 exists to remove.
    func test_decide_anImpossiblyDistantDeadlineIsClamped_notTrusted() {
        let now = Date()
        let bogus = now.addingTimeInterval(gap * 50)
        XCTAssertEqual(StreamQuietEndPlan.decide(deadline: bogus, now: now, gap: gap), .wait(gap))
    }

    /// A wait is never negative, whatever it was handed — a negative sleep is a nonsense the timer would have
    /// to interpret.
    func test_decide_neverReturnsANegativeWait() {
        let now = Date()
        let cases: [Date?] = [nil, now.addingTimeInterval(-1), now.addingTimeInterval(gap)]
        for deadline in cases {
            if case .wait(let interval) = StreamQuietEndPlan.decide(deadline: deadline, now: now, gap: gap) {
                XCTAssertGreaterThanOrEqual(interval, 0, "a negative wait is not a duration")
            }
        }
    }

    // MARK: - The durable record the decision reads

    /// Round-trips through `Codable`, because the whole mechanism rests on this file surviving a process that
    /// does not. A deadline that cannot be decoded reads as "never recorded", which silently restores the old
    /// always-a-fresh-gap behaviour.
    func test_file_roundTripsThroughCodable() throws {
        let clickID = UUID()
        let deadline = Date(timeIntervalSince1970: 1_800_000_000)
        var file = LiveActivityQuietEndFile()
        file.setDeadline(deadline, for: clickID)

        let decoded = try JSONDecoder().decode(
            LiveActivityQuietEndFile.self, from: try JSONEncoder().encode(file))

        XCTAssertEqual(decoded, file)
        XCTAssertEqual(decoded.deadline(for: clickID)?.timeIntervalSince1970 ?? -1,
                       deadline.timeIntervalSince1970, accuracy: 0.001)
    }

    /// Click ids are keyed case-insensitively, matching the two sibling App Group caches. A `UUID` round-trips
    /// through `uuidString` as UPPERCASE, so a store that keyed verbatim would write one casing and read
    /// another back as a miss — which degrades to "no deadline recorded", the silent-fresh-gap failure again.
    func test_file_isNotCaseSensitiveOnTheClickKey() {
        let clickID = UUID()
        var file = LiveActivityQuietEndFile()
        file.setDeadline(Date(timeIntervalSince1970: 1_800_000_000), for: clickID)

        XCTAssertEqual(Set(file.deadlinesByClick.keys), [clickID.uuidString.lowercased()])
        XCTAssertNotNil(file.deadline(for: clickID))
        XCTAssertNotNil(file.deadline(for: UUID(uuidString: clickID.uuidString.lowercased())!))
    }

    /// A fresh poke overwrites rather than accumulating — the gap moves, it does not fork.
    func test_file_aSecondDeadlineForOneClickReplacesTheFirst() {
        let clickID = UUID()
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let second = first.addingTimeInterval(gap)
        var file = LiveActivityQuietEndFile()
        file.setDeadline(first, for: clickID)
        file.setDeadline(second, for: clickID)

        XCTAssertEqual(file.deadlinesByClick.count, 1)
        XCTAssertEqual(file.deadline(for: clickID)?.timeIntervalSince1970 ?? -1,
                       second.timeIntervalSince1970, accuracy: 0.001)
    }

    /// Removing one Click's deadline leaves every other Click's alone. One tile ending must not retire the
    /// rest — there is one tile per Click and they wind down independently.
    func test_file_removingOneClickLeavesTheOthers() {
        let ending = UUID()
        let surviving = UUID()
        var file = LiveActivityQuietEndFile()
        file.setDeadline(Date(timeIntervalSince1970: 1_800_000_000), for: ending)
        file.setDeadline(Date(timeIntervalSince1970: 1_800_000_500), for: surviving)

        file.removeDeadline(for: ending)

        XCTAssertNil(file.deadline(for: ending))
        XCTAssertNotNil(file.deadline(for: surviving))
    }

    /// The prune keeps exactly the Clicks that still have a tile. A tile ended by the SYSTEM or swiped away by
    /// the user never runs through `endActivity`, so this is the ONLY path by which those entries leave.
    func test_file_retainOnlyDropsDeadlinesWithNoLiveTile() {
        let live = UUID()
        let gone = UUID()
        var file = LiveActivityQuietEndFile()
        file.setDeadline(Date(timeIntervalSince1970: 1_800_000_000), for: live)
        file.setDeadline(Date(timeIntervalSince1970: 1_800_000_500), for: gone)

        file.retain(only: [live])

        XCTAssertNotNil(file.deadline(for: live), "a Click with a live tile must keep its deadline")
        XCTAssertNil(file.deadline(for: gone))
        XCTAssertEqual(file.deadlinesByClick.count, 1)
    }

    /// MUTATION GUARD for the prune: an empty live set must clear everything rather than being treated as
    /// "nothing to do". A `guard !clickIDs.isEmpty else { return }` would pass a test that only ever pruned a
    /// non-empty set, and would leak every deadline on the common case of no tiles at all.
    func test_file_retainOnlyNothing_clearsTheWholeFile() {
        var file = LiveActivityQuietEndFile()
        file.setDeadline(Date(timeIntervalSince1970: 1_800_000_000), for: UUID())
        file.setDeadline(Date(timeIntervalSince1970: 1_800_000_500), for: UUID())
        XCTAssertEqual(file.deadlinesByClick.count, 2, "guard against a vacuous prune over an empty file")

        file.retain(only: [])

        XCTAssertTrue(file.deadlinesByClick.isEmpty)
    }

    // MARK: - A73 (repair): a poke is evidence the tile is ALIVE

    /// A TILE THAT IS RECEIVING PHOTOS MUST NOT BE RETIRED BY A RECORD OF AN OLDER SILENCE.
    ///
    /// `handleStreamPoke` adopted running tiles BEFORE pushing the gap out, so on the first poke of a process
    /// the adopt ran against the PREVIOUS run's deadline. The server can keep feeding a tile by Live Activity
    /// push with no app running at all, so that stored deadline can be hours stale while the tile is perfectly
    /// current — and the poke that was about to add a photo to it retired it instead. The arm now runs first;
    /// this rule is what makes that an invariant rather than a line order somebody could move back.
    func test_anExpiredStoredDeadline_doesNotRetireATileThisRunHasJustArmed() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let longDead = now.addingTimeInterval(-3 * 3600)
        let justArmed = now.addingTimeInterval(900)

        XCTAssertEqual(StreamQuietEndPlan.decide(deadline: longDead, now: now, gap: 900), .endNow,
                       "precondition: on the file alone this tile reads as long expired")
        XCTAssertEqual(StreamQuietEndPlan.decide(storedDeadline: longDead, inProcessDeadline: justArmed,
                                                 now: now, gap: 900),
                       .wait(900),
                       "a poke that landed moments ago is the strongest evidence there is that the tile is "
                       + "alive; retiring it against an older record kills the tile the user is looking at")
    }

    /// MUTATION GUARD in the other direction: the in-process record must not RESCUE a tile that is genuinely
    /// stale. Take the LATER of the two and this holds; take the in-process one unconditionally and a tile
    /// armed early in a long-running session is never retired at all.
    func test_aStaleInProcessDeadline_doesNotRescueATileTheFileSaysIsDone() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(StreamQuietEndPlan.decide(storedDeadline: now.addingTimeInterval(-60),
                                                 inProcessDeadline: now.addingTimeInterval(-3600),
                                                 now: now, gap: 900),
                       .endNow,
                       "both records are expired, so the tile is expired")
    }

    /// With nothing armed in this run the two-source rule must behave exactly as the one-source rule did —
    /// otherwise it is a new policy rather than a widening of the evidence.
    func test_withNothingArmedThisRun_theRuleIsUnchanged() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for stored in [nil, now.addingTimeInterval(-1), now.addingTimeInterval(300)] as [Date?] {
            XCTAssertEqual(StreamQuietEndPlan.decide(storedDeadline: stored, inProcessDeadline: nil,
                                                     now: now, gap: 900),
                           StreamQuietEndPlan.decide(deadline: stored, now: now, gap: 900),
                           "stored \(String(describing: stored))")
        }
    }

    /// And with nothing recorded ANYWHERE it still refuses to end a tile it knows nothing about — retiring
    /// those would clear live tiles on a fresh install, which is worse than one extra gap.
    func test_withNoEvidenceAtAll_itWaitsAFullGap() {
        XCTAssertEqual(StreamQuietEndPlan.decide(storedDeadline: nil, inProcessDeadline: nil,
                                                 now: Date(timeIntervalSince1970: 1_800_000_000), gap: 900),
                       .wait(900))
    }

    /// The two App Group filenames must not collide, or one Live Activity cache would overwrite another's
    /// file wholesale.
    func test_theQuietEndFileHasItsOwnAppGroupName() {
        let names = [NotifIdentifiers.liveActivityQuietEndFileName,
                     NotifIdentifiers.liveActivityClickNamesFileName,
                     NotifIdentifiers.liveActivityRecentBlobIDsFileName,
                     NotifIdentifiers.streamPokePrefetchManifestFileName,
                     NotifIdentifiers.cacheFileName]
        XCTAssertEqual(Set(names).count, names.count)
    }
}
