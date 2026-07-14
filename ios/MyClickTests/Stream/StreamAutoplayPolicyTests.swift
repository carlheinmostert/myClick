import XCTest
@testable import MyClick

/// The pure rolling-2-slot grid-autoplay rule (`StreamAutoplayPolicy`): at most two media cells play at once —
/// the two MOST-VISIBLE — and a tap on a third pauses the LEAST-VISIBLE of the two so the count is never above
/// two. No SwiftUI host, no `AVPlayer` — pure value logic over plain `Int` ids (the controller drives the real
/// players from the same decision).
final class StreamAutoplayPolicyTests: XCTestCase {

    private typealias Candidate = StreamAutoplayPolicy.Candidate<Int>

    private func cands(_ pairs: [(Int, CGFloat)]) -> [Candidate] {
        pairs.map { Candidate(id: $0.0, visibility: $0.1) }
    }

    // MARK: The hard cap

    func test_maxConcurrentIsTwo() {
        // Carl's exact decision — the cap that bounds the concurrent-decoder ceiling. A change here is a device
        // thermal decision, so pin it.
        XCTAssertEqual(StreamAutoplayPolicy.maxConcurrent, 2)
    }

    func test_neverExceedsTheCap_evenWithManyHighlyVisibleCells() {
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 1.0), (2, 1.0), (3, 1.0), (4, 1.0)]))
        XCTAssertEqual(result.count, 2, "never more than maxConcurrent play at once")
    }

    // MARK: Autoplay = the most-visible cells

    func test_emptyCandidates_nothingPlays() {
        let empty: [Candidate] = []
        XCTAssertTrue(StreamAutoplayPolicy.resolve(candidates: empty).isEmpty)
    }

    func test_fewerThanCap_allPlay() {
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 0.9)]))
        XCTAssertEqual(result, [1], "a lone on-screen media cell autoplays")
    }

    func test_moreThanCap_theTwoMostVisiblePlay() {
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 0.4), (2, 0.9), (3, 0.7)]))
        XCTAssertEqual(result, [2, 3], "the two most-visible (0.9, 0.7) play; the least-visible (0.4) does not")
    }

    // MARK: Off-screen never plays

    func test_offScreenCurrentPlayerIsDropped() {
        // id 9 was playing but is no longer a candidate (scrolled off) — it must not be selected.
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 0.9), (2, 0.8)]),
                                                  currentlyPlaying: [9])
        XCTAssertFalse(result.contains(9), "a cell scrolled off-screen pauses (absent from candidates ⇒ never plays)")
        XCTAssertEqual(result, [1, 2])
    }

    // MARK: The tap — force a third, evict the least-visible of the two

    func test_tapThird_evictsTheLeastVisibleOfTheTwoPlaying() {
        // A(0.9) + B(0.6) are playing; the user taps C(0.5). C must play; the least-visible playing (B) pauses.
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 0.9), (2, 0.6), (3, 0.5)]),
                                                  currentlyPlaying: [1, 2],
                                                  forced: 3)
        XCTAssertEqual(result, [1, 3], "the tapped cell + the MORE-visible current player; the least-visible pauses")
        XCTAssertEqual(result.count, 2, "still never above two")
    }

    func test_tapThird_evictionFollowsVisibilityNotInsertionOrder() {
        // Now A is the LESS visible of the two playing — so A is the one evicted when C is tapped.
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 0.5), (2, 0.9), (3, 0.4)]),
                                                  currentlyPlaying: [1, 2],
                                                  forced: 3)
        XCTAssertEqual(result, [2, 3], "the least-visible current player (A, 0.5) is the one that pauses")
    }

    func test_tapThird_evictsLeastVisibleEvenWhenTappedCellIsTheLeastVisibleOfAll() {
        // C is the least visible of everything, but a TAP still pins it and evicts the least-visible CURRENT
        // player — the rule is about the two playing, not the tapped cell's own rank.
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 0.95), (2, 0.90), (3, 0.10)]),
                                                  currentlyPlaying: [1, 2],
                                                  forced: 3)
        XCTAssertTrue(result.contains(3), "the tapped cell always plays")
        XCTAssertEqual(result, [1, 3], "the least-visible current player (B, 0.90) pauses; the most-visible (A) stays")
    }

    func test_tapAlreadyPlaying_isANoOpWithinTheCap() {
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 0.9), (2, 0.8), (3, 0.7)]),
                                                  currentlyPlaying: [1, 2],
                                                  forced: 1)
        XCTAssertTrue(result.contains(1), "the tapped (already-playing) cell keeps playing")
        XCTAssertEqual(result.count, 2, "no growth beyond the cap")
        XCTAssertEqual(result, [1, 2], "tapping a playing cell doesn't disturb the other slot")
    }

    func test_tapWithOneFreeSlot_playsTappedAndRetainsTheCurrentPlayer() {
        // Only A(0.5) is playing; tapping C leaves a free slot, so NOTHING is evicted — the tapped cell plays
        // and the already-playing A is RETAINED (a tap on C never stops A, and never starts a more-visible idle
        // cell like B: retain-before-top-up avoids needless decoder churn).
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 0.5), (2, 0.8), (3, 0.4)]),
                                                  currentlyPlaying: [1],
                                                  forced: 3)
        XCTAssertTrue(result.contains(3), "the tapped cell plays")
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result, [1, 3], "the current player A is retained; the more-visible idle B is NOT started by a tap on C")
    }

    func test_tapWithNothingPlaying_playsTappedPlusMostVisibleOther() {
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 0.9), (2, 0.3), (3, 0.6)]),
                                                  currentlyPlaying: [],
                                                  forced: 2)
        XCTAssertTrue(result.contains(2), "the tapped cell plays even from a cold (nothing-playing) start")
        XCTAssertEqual(result, [1, 2], "the other slot fills with the most-visible cell (A, 0.9)")
    }

    func test_forcedCellNotOnScreen_isIgnored() {
        // A tap id that isn't a candidate (raced off-screen) can't play — fall back to the plain most-visible pair.
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 0.9), (2, 0.8), (3, 0.7)]),
                                                  currentlyPlaying: [1, 2],
                                                  forced: 999)
        XCTAssertFalse(result.contains(999))
        XCTAssertEqual(result, [1, 2], "an off-screen forced id is ignored (fail-closed)")
    }

    // MARK: Deterministic tie-break (feed order)

    func test_visibilityTie_resolvesByFeedOrder() {
        // Three equally-visible cells — the first two in feed order win the two slots, deterministically.
        let result = StreamAutoplayPolicy.resolve(candidates: cands([(1, 0.5), (2, 0.5), (3, 0.5)]))
        XCTAssertEqual(result, [1, 2], "on an exact visibility tie the earliest-in-feed-order cells hold the slots")
    }

    // MARK: The transition (start / pause deltas)

    func test_transition_reportsStartAndPauseDeltas() {
        // A(0.9) + B(0.6) playing; tap C(0.5) ⇒ play {A,C}, start {C}, pause {B}.
        let t = StreamAutoplayPolicy.transition(candidates: cands([(1, 0.9), (2, 0.6), (3, 0.5)]),
                                                currentlyPlaying: [1, 2],
                                                forced: 3)
        XCTAssertEqual(t.play, [1, 3])
        XCTAssertEqual(t.start, [3], "only the newly-forced cell starts")
        XCTAssertEqual(t.pause, [2], "only the evicted least-visible current player pauses")
    }

    func test_transition_scrollSettleWithNoChange_hasNoDeltas() {
        let t = StreamAutoplayPolicy.transition(candidates: cands([(1, 0.9), (2, 0.6)]),
                                                currentlyPlaying: [1, 2])
        XCTAssertEqual(t.play, [1, 2])
        XCTAssertTrue(t.start.isEmpty, "an unchanged resolve starts nothing")
        XCTAssertTrue(t.pause.isEmpty, "an unchanged resolve pauses nothing (no needless decoder churn)")
    }

    func test_transition_scrollBringsAMoreVisibleCell_swapsTheLeastVisible() {
        // A(0.9) + B(0.5) playing; a scroll makes C(0.7) more visible than B — C takes B's slot on the settle.
        let t = StreamAutoplayPolicy.transition(candidates: cands([(1, 0.9), (2, 0.5), (3, 0.7)]),
                                                currentlyPlaying: [1, 2])
        XCTAssertEqual(t.play, [1, 3])
        XCTAssertEqual(t.start, [3])
        XCTAssertEqual(t.pause, [2])
    }
}
