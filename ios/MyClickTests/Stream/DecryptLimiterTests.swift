import XCTest
@testable import MyClick

/// Tests for the bounded display-decrypt gate (Part b). Verify the in-flight cap holds, and that a
/// cancellation while waiting frees the gate (no leak / starvation).
final class DecryptLimiterTests: XCTestCase {

    func test_limiter_capsConcurrencyAtThree() async throws {
        let limiter = DecryptLimiter(limit: 3)
        let counter = ConcurrencyCounter()
        // Launch many tasks that each hold a permit briefly; the observed peak must never exceed 3.
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try? await limiter.withPermit {
                        await counter.enter()
                        // Hold the permit long enough that overlap is forced if the cap weren't enforced.
                        try? await Task.sleep(nanoseconds: 5_000_000)   // 5ms
                        await counter.leave()
                    }
                }
            }
        }
        let peak = await counter.peak
        XCTAssertGreaterThan(peak, 0)
        XCTAssertLessThanOrEqual(peak, 3, "more than 3 decrypts ran concurrently (gate cap == 3)")
    }

    func test_limiter_returnsToZeroAfterCancellation() async throws {
        let limiter = DecryptLimiter(limit: 2)
        // Saturate the 2 permits with two long-held tasks.
        let holdA = Task { try? await limiter.withPermit { try? await Task.sleep(nanoseconds: 60_000_000) } }
        let holdB = Task { try? await limiter.withPermit { try? await Task.sleep(nanoseconds: 60_000_000) } }
        // Give them a moment to acquire both permits.
        try await Task.sleep(nanoseconds: 10_000_000)
        var inFlight = await limiter.currentInFlight
        XCTAssertEqual(inFlight, 2)

        // A third task must WAIT (no permit free). Cancel it while it waits — it must leave the queue and NOT
        // leak a permit.
        let waiter = Task { try await limiter.withPermit { try? await Task.sleep(nanoseconds: 60_000_000) } }
        try await Task.sleep(nanoseconds: 10_000_000)   // ensure it is suspended in acquire()
        waiter.cancel()
        // The cancelled waiter resolves (throwing) without ever entering the body.
        let result = await waiter.result
        if case .success = result { XCTFail("cancelled waiter should have thrown") }

        // Let the two holders finish; the gate must drain back to 0 in-flight.
        _ = await holdA.value
        _ = await holdB.value
        inFlight = await limiter.currentInFlight
        XCTAssertEqual(inFlight, 0, "gate did not return to 0 in-flight after cancellation + drain")
    }
}

/// A small actor that tracks concurrent occupancy and the peak observed.
actor ConcurrencyCounter {
    private(set) var current = 0
    private(set) var peak = 0
    func enter() { current += 1; peak = max(peak, current) }
    func leave() { current -= 1 }
}
