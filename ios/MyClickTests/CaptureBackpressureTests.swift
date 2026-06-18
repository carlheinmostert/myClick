import XCTest
@testable import MyClick

/// Unit coverage for `CaptureBackpressure` — the burst-memory permit pool that bounds how many captures hold
/// a full-res original in the active heavy pipeline at once. The invariants under test:
///   - at most `maxInFlight` holders run concurrently (the cap is real),
///   - NOTHING is dropped — every acquirer eventually proceeds once permits free (no shot lost),
///   - the permit count never leaks (releases return slots so the next burst isn't starved).
final class CaptureBackpressureTests: XCTestCase {

    /// With a cap of 1, two acquirers cannot both be inside at once: the second must wait for the first to
    /// release. We assert the peak concurrent holder count never exceeds the cap.
    func test_capOfOne_serialisesHolders() async {
        let gate = CaptureBackpressure(maxInFlight: 1)
        let counter = ConcurrencyPeak()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    await gate.acquire()
                    await counter.enter()
                    // Yield a few times so an over-permissive gate would let a second holder in here.
                    for _ in 0..<5 { await Task.yield() }
                    await counter.leave()
                    await gate.release()
                }
            }
            await group.waitForAll()
        }

        let peak = await counter.peak
        let total = await counter.total
        XCTAssertEqual(peak, 1, "a cap of 1 must never allow two concurrent holders")
        XCTAssertEqual(total, 8, "every acquirer must eventually proceed — nothing dropped")
    }

    /// With a cap of 3 and 12 acquirers, the peak concurrent holder count must be exactly the cap (3): more
    /// than 3 contend, so the gate should be saturated, and it must never exceed 3.
    func test_capOfThree_boundsPeakConcurrency() async {
        let cap = 3
        let gate = CaptureBackpressure(maxInFlight: cap)
        let counter = ConcurrencyPeak()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    await gate.acquire()
                    await counter.enter()
                    for _ in 0..<4 { await Task.yield() }
                    await counter.leave()
                    await gate.release()
                }
            }
            await group.waitForAll()
        }

        let peak = await counter.peak
        let total = await counter.total
        XCTAssertLessThanOrEqual(peak, cap, "the gate must never allow more than `cap` concurrent holders")
        XCTAssertEqual(peak, cap, "with 12 contenders the gate should saturate at the cap")
        XCTAssertEqual(total, 12, "every acquirer must eventually proceed — nothing dropped")
    }

    /// A misconfigured non-positive cap must not deadlock: it is clamped to at least one permit, so a single
    /// acquirer can still proceed (fail-safe, never a stuck capture path).
    func test_nonPositiveCap_clampsToOne_doesNotDeadlock() async {
        let gate = CaptureBackpressure(maxInFlight: 0)
        await gate.acquire()    // would hang forever if the clamp were missing
        await gate.release()
        // A second acquire/release proves the released permit returned to the pool (no leak).
        await gate.acquire()
        await gate.release()
    }
}

/// A tiny actor that tracks the peak and total of concurrent "enter"/"leave" calls, for asserting the gate's
/// concurrency bound deterministically without sleeps.
private actor ConcurrencyPeak {
    private(set) var current = 0
    private(set) var peak = 0
    private(set) var total = 0

    func enter() {
        current += 1
        total += 1
        if current > peak { peak = current }
    }

    func leave() {
        current -= 1
    }
}
