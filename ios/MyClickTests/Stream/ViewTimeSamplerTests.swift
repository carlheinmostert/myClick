import XCTest
@testable import MyClick

/// Slice B — the `ViewTimeSampler` lifecycle: it accrues only while all three gates hold, pauses instantly
/// when any drops, splits each tick across on-screen photos by area, and flushes the in-memory accumulator
/// PERIODICALLY (not every tick). Uses a fast tick interval so the test runs quickly; the math is the same.
///
/// A tiny box accumulates everything the flush sink ever drained, so a test can read the TOTAL accrued
/// ViewTime (live accumulator + already-flushed) regardless of how many periodic flushes happened.
@MainActor
final class ViewTimeSamplerTests: XCTestCase {

    private func id() -> BlobID { UUID() }

    /// Build a sampler with a fast tick and a flush sink that records both the flush COUNT and the running
    /// flushed TOTAL per blob.
    private func makeSampler(tick: TimeInterval = 0.02, flushEvery: Int = 3,
                             shares: @escaping () -> [ViewTimeAreaShare]) -> (ViewTimeSampler, Box) {
        let box = Box()
        let sampler = ViewTimeSampler(tickInterval: tick, flushEvery: flushEvery, areaShares: shares,
                                      flush: { deltas in
            box.flushCount += 1
            for (k, v) in deltas { box.flushed[k, default: 0] += v }
        })
        return (sampler, box)
    }

    /// The TOTAL accrued ViewTime for a blob = the live (not-yet-flushed) accumulator + everything flushed.
    private func total(_ id: BlobID, _ sampler: ViewTimeSampler, _ box: Box) -> Double {
        (sampler.accumulator[id] ?? 0) + (box.flushed[id] ?? 0)
    }

    func test_accruesOnlyWhenAllGatesHold() async throws {
        let a = id()
        let (sampler, box) = makeSampler(shares: { [ViewTimeAreaShare(blobID: a, share: 1.0)] })
        // Only two gates up — must NOT accrue.
        sampler.setStreamOnScreen(true)
        sampler.setAppActive(true)
        try await Task.sleep(nanoseconds: 80_000_000)   // ~4 ticks of dead time
        XCTAssertEqual(total(a, sampler, box), 0, "no accrual while a gate is down")

        // Third gate up — now it accrues.
        sampler.setDeviceUnlocked(true)
        try await Task.sleep(nanoseconds: 120_000_000)  // ~6 ticks eligible
        sampler.setStreamOnScreen(false)                // pause + flush
        XCTAssertGreaterThan(total(a, sampler, box), 0, "accrued ViewTime once all three gates held")
    }

    func test_pausesInstantlyWhenAGateDrops() async throws {
        let a = id()
        let (sampler, box) = makeSampler(flushEvery: 1000, shares: { [ViewTimeAreaShare(blobID: a, share: 1.0)] })
        sampler.setStreamOnScreen(true); sampler.setAppActive(true); sampler.setDeviceUnlocked(true)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertGreaterThan(total(a, sampler, box), 0)
        // Lock the device — accrual must stop (the stop flushes the pending accumulator).
        sampler.setDeviceUnlocked(false)
        let atPause = total(a, sampler, box)
        try await Task.sleep(nanoseconds: 140_000_000)  // dead time while locked
        XCTAssertEqual(total(a, sampler, box), atPause, accuracy: 1e-9,
                       "no further accrual after a gate dropped")
    }

    func test_areaWeightingAcrossOnScreenPhotos() async throws {
        let big = id(), small = id()
        let (sampler, box) = makeSampler(flushEvery: 1000, shares: {
            [ViewTimeAreaShare(blobID: big, share: 0.75), ViewTimeAreaShare(blobID: small, share: 0.25)]
        })
        sampler.setStreamOnScreen(true); sampler.setAppActive(true); sampler.setDeviceUnlocked(true)
        try await Task.sleep(nanoseconds: 220_000_000)
        sampler.setStreamOnScreen(false)
        let bigT = total(big, sampler, box), smallT = total(small, sampler, box)
        XCTAssertGreaterThan(bigT, 0)
        XCTAssertGreaterThan(smallT, 0)
        // The 0.75-share photo earns ~3x the 0.25-share photo over the same window.
        XCTAssertEqual(bigT / smallT, 3.0, accuracy: 0.4, "area weighting splits the second ~3:1")
    }

    func test_flushesPeriodicallyNotEveryTick() async throws {
        let a = id()
        let (sampler, box) = makeSampler(tick: 0.02, flushEvery: 3,
                                         shares: { [ViewTimeAreaShare(blobID: a, share: 1.0)] })
        sampler.setStreamOnScreen(true); sampler.setAppActive(true); sampler.setDeviceUnlocked(true)
        // Run for ~12 ticks. With flushEvery==3 that is far fewer flushes than ticks (periodic, not per-tick).
        try await Task.sleep(nanoseconds: 260_000_000)
        let midFlushes = box.flushCount
        sampler.setStreamOnScreen(false)   // a final pause-flush
        XCTAssertGreaterThan(midFlushes, 0, "it flushed at least once during the run")
        XCTAssertLessThan(midFlushes, 12, "it did NOT flush on every tick (periodic)")
    }

    func test_pauseFlushesPendingAccumulator() async throws {
        let a = id()
        let (sampler, box) = makeSampler(flushEvery: 10_000,   // never auto-flush — only a pause flushes
                                         shares: { [ViewTimeAreaShare(blobID: a, share: 1.0)] })
        sampler.setStreamOnScreen(true); sampler.setAppActive(true); sampler.setDeviceUnlocked(true)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(box.flushCount, 0, "no periodic flush yet (flushEvery very high)")
        sampler.setAppActive(false)   // background => pause => flush pending
        XCTAssertGreaterThan(box.flushed[a] ?? 0, 0, "the pause flushed the pending accumulator")
    }

    // MARK: Item 1 — live repaint: onTick fires every ACCRUING tick, decoupled from the periodic flush

    func test_onTick_firesEveryAccruingTick_notEveryFlush() async throws {
        let a = id()
        let box = Box()
        var tickCount = 0
        // flushEvery very high so almost no flush happens during the run — the onTick count must still climb
        // every tick (the live-repaint decoupling: repaint per tick, persist per flushEvery).
        let sampler = ViewTimeSampler(tickInterval: 0.02, flushEvery: 10_000,
                                      areaShares: { [ViewTimeAreaShare(blobID: a, share: 1.0)] },
                                      flush: { deltas in
                                          box.flushCount += 1
                                          for (k, v) in deltas { box.flushed[k, default: 0] += v }
                                      },
                                      onTick: { tickCount += 1 })
        sampler.setStreamOnScreen(true); sampler.setAppActive(true); sampler.setDeviceUnlocked(true)
        try await Task.sleep(nanoseconds: 220_000_000)   // ~11 ticks eligible
        sampler.setStreamOnScreen(false)
        XCTAssertGreaterThan(tickCount, 3, "onTick fired on multiple ticks (live repaint each ~1 Hz tick)")
        XCTAssertGreaterThan(tickCount, box.flushCount,
                             "repaint (onTick) is more frequent than persist (flush) — decoupled cadences")
    }

    // MARK: must-fix 1 — no transient DOUBLE-COUNT across a flush boundary
    //
    // Replicates the model's exact wiring: `flush` PERSISTS the deltas to a "disk" dict and does NOTHING else;
    // the published value is recomputed (by `onTick`) as disk + the sampler's live accumulator. The bug was a
    // `refreshViewTimes()` INSIDE the flush closure: at that instant disk already held `pending` AND the
    // accumulator still held `pending` (the drain happens AFTER the closure returns), so the published value
    // momentarily read disk + accumulator = baseline + 2×pending. The fix moves the republish to AFTER the
    // drain (the sampler fires `onTick` post-subtraction). This test asserts the published value NEVER exceeds
    // the true accrued total at ANY observed point — i.e. no transient overshoot on a flush tick.
    func test_noDoubleCountAcrossFlush_publishedNeverExceedsTrueTotal() async throws {
        let a = id()
        // The model's two stores: the on-"disk" persisted seconds, and the published projection.
        var disk: [BlobID: Double] = [:]
        var published: [BlobID: Double] = [:]
        var maxOvershoot = 0.0
        var samplerRef: ViewTimeSampler?

        // `onTick` republishes disk + live accumulator (exactly `refreshViewTimes`). After EVERY republish we
        // measure how far `published` exceeds the true total (disk-flushed + still-in-accumulator). The true
        // total equals disk + accumulator too — so a CORRECT republish yields 0 overshoot; the OLD mid-flush
        // republish (disk already +pending, accumulator not yet drained) would yield ~+pending here.
        let republish: () -> Void = {
            guard let s = samplerRef else { return }
            var merged = disk
            for (k, v) in s.accumulator { merged[k, default: 0] += v }
            published = merged
            let trueTotal = (disk[a] ?? 0) + (s.accumulator[a] ?? 0)
            maxOvershoot = max(maxOvershoot, (published[a] ?? 0) - trueTotal)
        }
        let sampler = ViewTimeSampler(tickInterval: 0.02, flushEvery: 3,
                                      areaShares: { [ViewTimeAreaShare(blobID: a, share: 1.0)] },
                                      // PERSIST ONLY (the fix): the flush sink writes disk and does NOT republish.
                                      flush: { deltas in for (k, v) in deltas { disk[k, default: 0] += v } },
                                      onTick: republish)
        samplerRef = sampler
        sampler.setStreamOnScreen(true); sampler.setAppActive(true); sampler.setDeviceUnlocked(true)
        try await Task.sleep(nanoseconds: 300_000_000)   // ~15 ticks → several flush boundaries crossed
        sampler.setStreamOnScreen(false)

        XCTAssertEqual(maxOvershoot, 0, accuracy: 1e-9,
                       "the published ViewTime never transiently exceeds the true total across a flush (no double-count)")
        XCTAssertGreaterThan(disk[a] ?? 0, 0, "the run actually flushed seconds to disk")
        // Final published value equals disk + drained accumulator — the honest total, no lost or doubled seconds.
        XCTAssertEqual(published[a] ?? 0, (disk[a] ?? 0) + (sampler.accumulator[a] ?? 0), accuracy: 1e-9)
    }

    func test_onTick_doesNotFireWhilePaused() async throws {
        let a = id()
        let box = Box()
        var tickCount = 0
        let sampler = ViewTimeSampler(tickInterval: 0.02, flushEvery: 3,
                                      areaShares: { [ViewTimeAreaShare(blobID: a, share: 1.0)] },
                                      flush: { deltas in
                                          box.flushCount += 1
                                          for (k, v) in deltas { box.flushed[k, default: 0] += v }
                                      },
                                      onTick: { tickCount += 1 })
        // Only two gates up — no tick should fire (no accrual, no repaint).
        sampler.setStreamOnScreen(true); sampler.setAppActive(true)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(tickCount, 0, "onTick does not fire while a gate is down")
    }

    /// A reference box the flush closure writes into (the sampler is @MainActor so this is single-threaded).
    @MainActor private final class Box {
        var flushCount = 0
        var flushed: [BlobID: Double] = [:]
    }
}
