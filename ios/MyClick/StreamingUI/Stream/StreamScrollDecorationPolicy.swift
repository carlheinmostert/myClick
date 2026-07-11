import Foundation

// MARK: - Stream scroll decoration policy (X31)
//
// Device Fail @1595: Stream feed scroll feels jittery on slow finger drags — the same class of problem as
// X12 Hub scroll (per-row `TimelineView` rain starving `UIScrollView`). On Stream the grid path compounded it:
//   1. `MatrixBackdrop` mounted a live `TimelineView(.animation)` behind the feed during scroll.
//   2. The re-hosted spine called `expandSpine()` on every `gridScrollFraction` auto-track tick (~120 Hz),
//      re-arming width animations + ring-nav publish while the collection view was still moving.
//   3. `scrollViewDidScroll` walked every section's `layoutAttributesForItem` to publish ViewTime block
//      shares/heights on every frame — layout churn on the main thread.
//
// Policy: freeze decorative clocks + defer expensive spine/ViewTime publishes while the feed is scrolling;
// catch up once on deceleration end. Testable without SwiftUI hosting.

enum StreamScrollDecorationPolicy {
    /// Whether the live Matrix rain backdrop should run its animation clock. Frozen (static frame) while
    /// the feed scrolls so `TimelineView` never competes with `UICollectionView` / `ScrollView` panning.
    static func matrixBackdropAnimates(sceneActive: Bool, feedIsScrolling: Bool) -> Bool {
        sceneActive && !feedIsScrolling
    }

    /// Whether `scrollViewDidScroll` should run the visible-block union pass (ViewTime area shares + measured
    /// spine mark heights). Deferred during active scroll; flushed on drag/deceleration end.
    static func publishesVisibleBlocksWhileScrolling() -> Bool { false }

    /// Whether a grid spine reveal should be driven from scroll-offset deltas (the eager path's
    /// `scrollRevealDecision`) rather than from every `gridScrollFraction` auto-track write.
    static func gridSpineRevealUsesScrollOffset() -> Bool { true }
}
