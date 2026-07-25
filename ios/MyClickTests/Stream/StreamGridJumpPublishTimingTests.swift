import XCTest
import UIKit
@testable import MyClick

/// OCD14 — pins the UIKit LAYOUT-TIMING MECHANISM behind "tap the spine track and the photo feed jumps, but the
/// thumb stays put".
///
/// The Stream spine's thumb is driven by a FEED → THUMB feedback loop: the grid's `scrollViewDidScroll` runs
/// `publishAutoTrack`, which derives the published fraction from `visibleIndexRange` → the collection view's
/// `indexPathsForVisibleItems`. That is correct for a finger scroll. It is WRONG for a programmatic jump, and this
/// file proves why: `setContentOffset(_:animated: false)` invokes `scrollViewDidScroll` SYNCHRONOUSLY from the
/// bounds change, but the collection view has only been marked as needing layout — it has not re-laid-out. So
/// inside the delegate callback `indexPathsForVisibleItems` still returns the PRE-jump cells. The fraction derived
/// from them equals the fraction already on the bridge, `StreamSpineScrollBridge.publish`'s deadband rejects it as
/// "no change", and the thumb never moves.
///
/// The fix in `StreamGridView.Coordinator.scrollGrid(toFraction:)` is to settle the layout and publish AGAIN after
/// the offset change (via `publishSpineState`, which does exactly that `layoutIfNeeded`-then-publish).
///
/// TWO LAYERS, deliberately:
///   1. The first two tests pin UIKit's LAYOUT TIMING over a PLAIN `UICollectionView` + `UICollectionViewFlowLayout`
///      — no model, no decrypt supply, no camera, no sign-in. They explain WHY the bug exists, and would keep
///      passing even if the production fix were reverted.
///   2. `test_scrollGridToFraction_leavesTheSpineBridgeAtTheJumpedFraction` drives the REAL Coordinator and pins
///      the FIX: drop the re-publish and it fails with the thumb fraction parked at 0. That is the regression
///      guard; layer 1 is the explanation a future reader needs to understand the failure.
///
/// Both run on a bare simulator.
///
/// PRIVACY: pure UIKit layout timing — no protocol surface, no biometric, no network.
@MainActor
final class StreamGridJumpPublishTimingTests: XCTestCase {

    // MARK: Fixture

    private static let cellHeight: CGFloat = 100
    private static let viewportHeight: CGFloat = 800
    private static let viewportWidth: CGFloat = 400
    private static let itemCount = 400

    /// Records `indexPathsForVisibleItems` from INSIDE `scrollViewDidScroll` — the exact moment
    /// `publishAutoTrack` reads it on the real grid.
    private final class ScrollSpy: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        let count: Int
        /// One entry per `scrollViewDidScroll` call, each the sorted visible item indices seen at that instant.
        private(set) var seenDuringScroll: [[Int]] = []

        init(count: Int) { self.count = count }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { count }

        func collectionView(_ collectionView: UICollectionView,
                            cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let cv = scrollView as? UICollectionView else { return }
            seenDuringScroll.append(cv.indexPathsForVisibleItems.map(\.item).sorted())
        }

        /// Drop the samples taken while the fixture was being laid out, so a test reads only the ones its own
        /// jump produced. (`seenDuringScroll` is `private(set)` — mutating it needs to happen in here.)
        func forgetSamples() { seenDuringScroll.removeAll() }
    }

    /// A laid-out collection view in a window, its spy delegate, and the window (returned so the caller keeps it
    /// alive for the test's duration — a deallocated window tears the layout down mid-test).
    private func makeLaidOutGrid() -> (cv: UICollectionView, spy: ScrollSpy, window: UIWindow) {
        let layout = UICollectionViewFlowLayout()
        layout.itemSize = CGSize(width: Self.viewportWidth, height: Self.cellHeight)
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0

        let frame = CGRect(x: 0, y: 0, width: Self.viewportWidth, height: Self.viewportHeight)
        let cv = UICollectionView(frame: frame, collectionViewLayout: layout)
        cv.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "cell")
        cv.contentInsetAdjustmentBehavior = .never

        let spy = ScrollSpy(count: Self.itemCount)
        cv.dataSource = spy
        cv.delegate = spy

        // A real window so the collection view actually lays out and vends cells (`indexPathsForVisibleItems` is
        // empty on a detached, never-laid-out view, which would make the assertions vacuous).
        let window = UIWindow(frame: frame)
        window.addSubview(cv)
        window.isHidden = false
        cv.layoutIfNeeded()

        return (cv, spy, window)
    }

    /// The fraction the spine bridge would receive for a given visible set — the same
    /// `firstVisibleIndex / total` the grid's `visibleIndexRange` → `publishAutoTrack` computes.
    private func spineFraction(forVisible items: [Int]) -> CGFloat {
        TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: items.min() ?? 0, total: Self.itemCount)
    }

    // MARK: Tests

    /// THE MECHANISM. Jump ~20 screens with `setContentOffset(animated: false)` and prove that the visible set
    /// observed from inside `scrollViewDidScroll` is the PRE-jump set, and only becomes the post-jump set after an
    /// explicit `layoutIfNeeded()`.
    func test_setContentOffsetJump_visibleItemsInsideDidScrollAreStale_untilLayoutIfNeeded() throws {
        let (cv, spy, window) = makeLaidOutGrid()
        defer { window.isHidden = true }

        let preJump = cv.indexPathsForVisibleItems.map(\.item).sorted()
        XCTAssertFalse(preJump.isEmpty, "Fixture broken: the grid vended no cells, so there is nothing to prove.")
        XCTAssertEqual(preJump.min(), 0, "The grid should start parked at the top.")

        // ~20 viewports down — far enough that the pre- and post-jump visible sets cannot overlap.
        let jumpY = Self.viewportHeight * 20
        spy.forgetSamples()
        cv.setContentOffset(CGPoint(x: 0, y: jumpY), animated: false)

        // 1. The offset change DID drive the delegate synchronously — the loop the production comment relied on.
        XCTAssertFalse(spy.seenDuringScroll.isEmpty,
                       "setContentOffset(animated: false) should fire scrollViewDidScroll synchronously.")

        // 2. ...but every visible set it saw is the PRE-jump one. This is the bug: a publish derived from
        //    indexPathsForVisibleItems here describes where the feed WAS, not where it just went.
        for seen in spy.seenDuringScroll {
            XCTAssertEqual(seen, preJump,
                           "indexPathsForVisibleItems inside scrollViewDidScroll should still be the PRE-jump set — "
                           + "the collection view is only marked as needing layout, it has not re-laid-out yet.")
        }

        // 3. Settling the layout is what makes the visible set real.
        cv.layoutIfNeeded()
        let postJump = cv.indexPathsForVisibleItems.map(\.item).sorted()
        XCTAssertFalse(postJump.isEmpty)
        XCTAssertTrue(Set(postJump).isDisjoint(with: Set(preJump)),
                      "After layoutIfNeeded the visible set should be the post-jump cells, sharing none with the "
                      + "pre-jump set (the jump was 20 viewports).")
        let expectedTopItem = Int(jumpY / Self.cellHeight)
        XCTAssertEqual(postJump.min(), expectedTopItem,
                       "The settled top-most visible item should be the one the offset actually lands on.")
    }

    /// THE CONSEQUENCE. Run the stale visible set through the same fraction maths `publishAutoTrack` uses and show
    /// it produces a fraction INDISTINGUISHABLE from the one already on the bridge — i.e. inside the idle deadband,
    /// so `StreamSpineScrollBridge.publish` drops it and the thumb holds still. The post-`layoutIfNeeded` fraction
    /// clears that deadband by a wide margin, which is why the re-publish moves the thumb.
    func test_staleVisibleSet_yieldsFractionInsideSpineDeadband_settledSetClearsIt() throws {
        let (cv, spy, window) = makeLaidOutGrid()
        defer { window.isHidden = true }

        let preJump = cv.indexPathsForVisibleItems.map(\.item).sorted()
        let fractionOnBridge = spineFraction(forVisible: preJump)

        let jumpY = Self.viewportHeight * 20
        spy.forgetSamples()
        cv.setContentOffset(CGPoint(x: 0, y: jumpY), animated: false)

        // The idle deadband — the feed is NOT in a user scroll during a programmatic jump, so this is the band the
        // bridge actually applies (`feedIsScrolling: false`).
        let deadband = StreamScrollDecorationPolicy.scrollFractionPublishDeadband(feedIsScrolling: false)

        let staleFraction = spineFraction(forVisible: try XCTUnwrap(spy.seenDuringScroll.last))
        XCTAssertLessThanOrEqual(abs(staleFraction - fractionOnBridge), deadband,
                                 "The fraction derived inside scrollViewDidScroll should be within the bridge "
                                 + "deadband of the fraction already published — which is exactly why the bridge "
                                 + "rejects it and the thumb never moves.")

        cv.layoutIfNeeded()
        let settledFraction = spineFraction(forVisible: cv.indexPathsForVisibleItems.map(\.item).sorted())
        XCTAssertGreaterThan(abs(settledFraction - fractionOnBridge), deadband,
                             "After the layout settles, the fraction should clear the deadband so the bridge "
                             + "publishes it and the thumb moves to the tapped spot.")
    }

    /// THE FIX ITSELF, over the REAL `StreamGridView.Coordinator`. The two tests above pin UIKit's timing; this
    /// one pins the production behaviour that depends on it — after `scrollGrid(toFraction:)` the spine bridge's
    /// published `fraction` must BE the jumped-to fraction, because that value is what paints the thumb.
    ///
    /// Delete the `publishSpineState()` re-publish from `scrollGrid(toFraction:)` and this test fails with the
    /// fraction still parked at 0 while `contentOffset` sits 200 items down — precisely the device symptom
    /// (feed jumps, thumb doesn't).
    func test_scrollGridToFraction_leavesTheSpineBridgeAtTheJumpedFraction() throws {
        let model = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        let coordinator = StreamGridView.Coordinator(model: model, onPeek: { _ in }, onFocus: { _ in })

        // One item per ROW (item width == viewport width), so a flat item index maps 1:1 onto a row: the
        // jumped-to item lands exactly at the viewport top and the published fraction is exactly index/total.
        let layout = UICollectionViewFlowLayout()
        layout.itemSize = CGSize(width: Self.viewportWidth, height: Self.cellHeight)
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0

        let frame = CGRect(x: 0, y: 0, width: Self.viewportWidth, height: Self.viewportHeight)
        let cv = UICollectionView(frame: frame, collectionViewLayout: layout)
        cv.contentInsetAdjustmentBehavior = .never
        cv.delegate = coordinator              // so the SYNCHRONOUS stale publish fires, exactly as in production
        coordinator.attach(collectionView: cv)
        coordinator.makeDataSource(for: cv)

        let window = UIWindow(frame: frame)
        window.addSubview(cv)
        window.isHidden = false
        defer { window.isHidden = true }

        // `model.visible` is left EMPTY on purpose. The cell registration then resolves no entry and vends a
        // cell with a nil contentConfiguration — no `UIHostingConfiguration`, no decrypt, no image supply — while
        // `appliedSections` (the ONLY thing the spine publish reads) carries the full synthetic feed. That keeps
        // this a scroll/publish test rather than a render test, and keeps it honest on a bare simulator.
        let click = UUID()
        let now = Date()
        let entries = (0..<Self.itemCount).map { i in
            StreamEntry(id: UUID(), clickID: click, side: .inbound,
                        uploadedAt: now.addingTimeInterval(Double(-i)),
                        expiresAt: now.addingTimeInterval(3600), faceCount: 1, renderSeed: 1)
        }
        coordinator.apply(entries, animatingDifferences: false)
        cv.layoutIfNeeded()

        XCTAssertEqual(coordinator.currentItems().count, Self.itemCount, "Fixture broken: the feed did not apply.")
        XCTAssertEqual(model.spineScroll.fraction, 0, accuracy: 0.0001,
                       "The feed should start parked at the top with the thumb at 0.")

        // Tap the middle of the track. `index(forFraction:count:)` maps 0.5 over 400 items onto item 200.
        coordinator.scrollGrid(toFraction: 0.5)

        XCTAssertEqual(cv.contentOffset.y, CGFloat(200) * Self.cellHeight, accuracy: 0.5,
                       "The feed itself should have jumped to item 200's top (this half always worked).")
        XCTAssertEqual(model.spineScroll.fraction, 0.5, accuracy: 0.01,
                       "The spine bridge must end up AT the jumped fraction. Parked at ~0 means the jump "
                       + "published only the stale pre-jump visible set and the thumb never moved (OCD14).")
    }
}
