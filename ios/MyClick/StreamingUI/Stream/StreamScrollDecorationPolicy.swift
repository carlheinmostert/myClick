import CoreGraphics
import Foundation

// MARK: - Stream scroll decoration policy (X31)
//
// Device Fail @1595 + recording 2026-07-11 10:10: Stream feed scroll feels jittery on slow finger drags —
// the same class of problem as X12 Hub scroll (decorative clocks + SwiftUI invalidation starving
// `UIScrollView`). On Stream the grid path compounded it:
//   1. `MatrixBackdrop` mounted a live `TimelineView(.animation)` behind the feed during scroll.
//   2. The re-hosted spine called `expandSpine()` on every `gridScrollFraction` auto-track tick (~120 Hz),
//      re-arming width animations + ring-nav / bean-hide publishes while the collection view was still moving.
//   3. `scrollViewDidScroll` walked every section's `layoutAttributesForItem` to publish ViewTime block
//      shares/heights on every frame — layout churn on the main thread.
//   4. Those `@Published` scroll ticks invalidated the WHOLE Stream tree (pill + Matrix + representable host),
//      visible in the recording as freeze–jump frame deltas during an otherwise slow finger drag.
//
// Policy: freeze decorative clocks (paused TimelineView — no view-tree swap), kill chrome width/opacity
// animations during scroll, coalesce FEED→THUMB publishes onto a spine-only bridge, and defer ViewTime
// layout walks until deceleration end. Testable without SwiftUI hosting.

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

    /// Spine expand / bean-hide / width animations fight `UICollectionView` during slow drags (recording:
    /// toolbar vanishes + spine width eases mid-finger). Snap chrome instead while the feed is scrolling.
    static func chromeAnimatesDuringFeedScroll() -> Bool { false }

    /// Minimum seconds between FEED→THUMB `@Published` coalesced writes while scrolling. 0 = every qualifying
    /// deadband sample (idle / scrub). ~30 Hz keeps the thumb alive without 120 Hz SwiftUI invalidation.
    static func scrollPublishMinInterval(feedIsScrolling: Bool) -> CFTimeInterval {
        feedIsScrolling ? (1.0 / 30.0) : 0
    }

    /// Offset deadband (points) before publishing `offsetMinY`. Wider while scrolling — E1 reveal only needs
    /// "the feed moved", not sub-point precision.
    static func scrollOffsetPublishDeadband(feedIsScrolling: Bool) -> CGFloat {
        feedIsScrolling ? 8 : 2
    }

    /// Fraction deadband before publishing the spine thumb position.
    static func scrollFractionPublishDeadband(feedIsScrolling: Bool) -> CGFloat {
        feedIsScrolling ? 0.01 : 0.002
    }
}
