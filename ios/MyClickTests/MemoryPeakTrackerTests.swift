// MyClickTests/MemoryPeakTrackerTests.swift
#if DEBUG
import XCTest
@testable import MyClick

/// Unit coverage for the session memory watchdog's PURE peak-tracking logic (wave-suspend-detect — the
/// measurement instrument). `MemoryPeakTracker` is the accounting the watchdog defers to: the peak only ever
/// goes UP on a sample, and a reset lowers it to the current footprint. This pins those two invariants with
/// no timer, no Mach call, and no file IO — independent of the watchdog's plumbing. `#if DEBUG` because the
/// type itself is DEBUG-only (matching the watchdog).
final class MemoryPeakTrackerTests: XCTestCase {

    /// A fresh tracker seeds its peak from the construction value (the launch footprint), so the first
    /// persisted value is honest rather than a fabricated zero.
    func test_seedsPeakFromConstructionValue() {
        XCTAssertEqual(MemoryPeakTracker(seed: 120).peakMB, 120, accuracy: 1e-9)
        XCTAssertEqual(MemoryPeakTracker().peakMB, 0, accuracy: 1e-9)   // default seed
    }

    /// The peak RISES to a higher sample and the change is reported; it does NOT fall to a lower sample, and
    /// a lower/equal sample reports no change (so the watchdog can skip a redundant write).
    func test_peakOnlyRises_neverFalls() {
        var t = MemoryPeakTracker(seed: 100)
        XCTAssertTrue(t.record(150))            // higher -> rises, reports a change
        XCTAssertEqual(t.peakMB, 150, accuracy: 1e-9)
        XCTAssertFalse(t.record(120))           // lower -> peak held, no change
        XCTAssertEqual(t.peakMB, 150, accuracy: 1e-9)
        XCTAssertFalse(t.record(150))           // equal -> no change
        XCTAssertEqual(t.peakMB, 150, accuracy: 1e-9)
        XCTAssertTrue(t.record(200))            // a new high -> rises again
        XCTAssertEqual(t.peakMB, 200, accuracy: 1e-9)
    }

    /// A monotonic-up sequence ends at the maximum; the order of samples never matters to the final peak.
    func test_peakIsTheMaxOfAllSamples_regardlessOfOrder() {
        var t = MemoryPeakTracker(seed: 0)
        for mb in [80.0, 60.0, 200.0, 50.0, 199.0, 130.0] { t.record(mb) }
        XCTAssertEqual(t.peakMB, 200, accuracy: 1e-9)
    }

    /// Reset lowers the tracked peak to the current footprint — the ONLY way the peak goes down — so a stale
    /// high-water mark is cleared and a fresh measurement starts from now. After a reset, the peak rises
    /// again only on a sample above the new floor.
    func test_resetLowersPeakToCurrentFootprint() {
        var t = MemoryPeakTracker(seed: 100)
        t.record(500)
        XCTAssertEqual(t.peakMB, 500, accuracy: 1e-9)
        t.reset(to: 90)                          // a Reset tap at a much lower current footprint
        XCTAssertEqual(t.peakMB, 90, accuracy: 1e-9)
        XCTAssertFalse(t.record(85))             // below the new floor -> no change
        XCTAssertEqual(t.peakMB, 90, accuracy: 1e-9)
        XCTAssertTrue(t.record(140))             // above the new floor -> rises from the reset baseline
        XCTAssertEqual(t.peakMB, 140, accuracy: 1e-9)
    }
}
#endif
