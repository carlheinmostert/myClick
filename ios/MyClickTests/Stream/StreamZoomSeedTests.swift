import XCTest
import CoreGraphics
@testable import MyClick

/// AS7 — the Stream zoom SEED: a fresh first run opens at 2 across, and a persisted EXACT column count
/// round-trips (store N → the seeded scale renders exactly N across), NOT a coarse bucket. Pure conversion —
/// no model instance, no grid, no `.standard` UserDefaults.
@MainActor
final class StreamZoomSeedTests: XCTestCase {

    /// A representative portrait feed width (the iPhone 17 Pro content-width band the dev rig uses).
    private let feedWidth: CGFloat = 382

    /// How many photos the seeded scale for `storedColumns` actually renders across `feedWidth`. Mirrors the
    /// runtime read: seed → scale → `visibleRungPosition` → `renderedColumns` (`itemsPerRow`).
    private func columnsAcross(atSeededScaleFor storedColumns: Int?) -> Int {
        let scale = StreamViewModel.seededZoomScale(storedColumns: storedColumns, feedWidth: feedWidth)
        let pos = StreamZoomScale.rungPosition(forScale: scale)
        return StreamLayoutEstimate.itemsPerRow(feedWidth: feedWidth, rungPosition: pos)
    }

    /// First run (no saved columns) seeds exactly 2 across — the new default (was 1-up / Feed).
    func test_firstRun_seeds2Across() {
        XCTAssertEqual(columnsAcross(atSeededScaleFor: nil), 2,
                       "with no saved column count the Stream opens at 2 across")
    }

    /// A stored column count round-trips through the seed at every reachable N — the whole point of persisting
    /// the EXACT count rather than a coarse bucket. This goes red if the seed collapses to a coarse rung.
    func test_storedColumns_roundTripExactly_notACoarseBucket() {
        for n in 1...6 {
            XCTAssertEqual(columnsAcross(atSeededScaleFor: n), n,
                           "a stored \(n)-across must seed back to exactly \(n) across")
        }
    }

    /// Saved columns WIN over the 2-across default — a saved 4 seeds 4, not 2.
    func test_savedColumnsWinOverTheDefault() {
        XCTAssertEqual(columnsAcross(atSeededScaleFor: 4), 4)
        XCTAssertNotEqual(columnsAcross(atSeededScaleFor: 4), 2)
    }

    /// A column count wider than this width can reach is clamped onto the coarsest reachable rung, never past it
    /// (a count carried over from a wider device).
    func test_overWideStoredColumns_clampToReachableMax() {
        let maxK = StreamViewModel.clampSeedColumns(9999, feedWidth: feedWidth)
        XCTAssertGreaterThanOrEqual(maxK, 2, "the coarsest rung reaches at least a few columns")
        XCTAssertEqual(columnsAcross(atSeededScaleFor: 9999), maxK,
                       "an unreachable count seeds the coarsest reachable column count, not beyond it")
    }

    /// The AppSettings store/read round-trips an EXACT count and reads nil when unset — via a private suite, so
    /// no coarse bucketing and no pollution of `.standard`.
    func test_appSettingsColumns_storeReadClearRoundTrip() {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertNil(AppSettings.storedStreamColumns(defaults: d), "an unset key reads nil, not 0")
        AppSettings.storeStreamColumns(4, defaults: d)
        XCTAssertEqual(AppSettings.storedStreamColumns(defaults: d), 4)
        AppSettings.clearStreamColumns(defaults: d)
        XCTAssertNil(AppSettings.storedStreamColumns(defaults: d), "a cleared key reads nil again")
    }
}
