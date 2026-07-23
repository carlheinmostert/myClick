import CoreGraphics
import Foundation

// MARK: - StreamSpotlightScrollIntent — AN-T8 sticky flick + freeze-while-moving (pure)
//
// Two gesture modes for the Stream current-group spotlight:
//
// 1) STICKY FLICK — velocity-on-release above `flickVelocityThreshold` snaps scroll to the NEXT
//    day-period bucket EDGE under the viewport-top guide (see GUIDE below), lights that bucket, and
//    the UIKit caller fires a selection haptic. Not a free coast through many thin buckets.
//
// 2) CONTINUOUS SCROLL — finger down / slow drag / slow lift: NO snap. Spotlight stays FROZEN while
//    moving; on settle (drag/decel end) the caller re-runs area-dominance (+ small-bucket stay floor
//    from `StreamBucketAreaDominance`).
//
// GUIDE (locked 2026-07-23): **viewport top** — the content Y at
// `contentOffset.y + adjustedContentInset.top`. Same edge `StreamGridView.scrollGrid(toFraction:)`
// lands a target cell against, and the same index-axis the spine / scrub strip use via
// `firstVisibleIndex` → `TimelineSpineGeometry.viewportTopFraction`. After a flick snap we set
// `currentTopGroupKey` to that bucket so the scrub caption (locked to the lit key) stays in step.
//
// VELOCITY UNITS (load-bearing — #933 / build 2113 vapor): `scrollViewWillEndDragging`'s velocity is
// **points per millisecond** (UIScrollView.h + Apple docs). Typical deliberate flicks land ~0.5…3.5.
// Threshold 400 (mistaken as points/second) is physically unreachable → every release classified
// continuous → free coast + freeze spotlight ("worse than ever"). Keep the threshold in pt/ms.
//
// Pure value logic — no UIKit. The grid Coordinator classifies release velocity, computes the snap
// item index, and decides whether mid-scroll publishes may refresh the spotlight.

enum StreamSpotlightScrollIntent {

    /// Release |velocity.y| at or above this ⇒ sticky flick.
    /// Unit: **points per millisecond** (`scrollViewWillEndDragging` velocity), NOT points/second.
    /// 0.4 pt/ms ≈ 400 pt/s — deliberate flick; slow scrub lift stays continuous.
    static let flickVelocityThreshold: CGFloat = 0.4

    /// Feed direction relative to newest-at-top Stream order.
    enum Direction: Equatable {
        /// Finger flicked up → contentOffset.y increases → older / higher item index.
        case towardOlder
        /// Finger flicked down → contentOffset.y decreases → newer / lower item index.
        case towardNewer
    }

    enum Kind: Equatable {
        case flick(Direction)
        case continuous
    }

    /// Classify a drag-end velocity. `velocityY` is UIScrollView's `willEndDragging` velocity.y
    /// (**points per millisecond**). Positive Y = toward older in our newest-first feed.
    static func classify(velocityY: CGFloat,
                         threshold: CGFloat = StreamSpotlightScrollIntent.flickVelocityThreshold) -> Kind {
        guard abs(velocityY) >= threshold else { return .continuous }
        return .flick(velocityY > 0 ? .towardOlder : .towardNewer)
    }

    /// Whether mid-scroll spotlight publishes may recompute `currentTopGroupKey`.
    /// Freeze while the feed is actively scrolling; allow on settle flush and when idle.
    static func shouldRefreshSpotlight(feedIsScrolling: Bool, isSettleFlush: Bool) -> Bool {
        if isSettleFlush { return true }
        return !feedIsScrolling
    }

    /// Flat item index of the NEXT bucket edge under the viewport-top guide, one step in `direction`.
    ///
    /// - `guideItemIndex`: flat index of the item currently under the viewport-top guide
    ///   (typically the smallest on-screen / top-most visible index).
    /// - `clusterCounts`: day-period bucket sizes in feed order (`model.clusters().map(\.entries.count)`).
    ///
    /// Returns nil when there is no next bucket in that direction (already at the end) or the
    /// target bucket is empty — caller must fail loud and leave UIKit's free coast alone.
    static func snapTargetItemIndex(guideItemIndex: Int,
                                    direction: Direction,
                                    clusterCounts: [Int]) -> Int? {
        guard !clusterCounts.isEmpty else { return nil }
        let guideBucket = StreamBucketBoundaries.bucketIndex(forItem: guideItemIndex,
                                                             clusterCounts: clusterCounts)
        let targetBucket: Int
        switch direction {
        case .towardOlder:
            targetBucket = guideBucket + 1
        case .towardNewer:
            targetBucket = guideBucket - 1
        }
        return StreamBucketBoundaries.startItemIndex(ofBucket: targetBucket,
                                                     clusterCounts: clusterCounts)
    }
}
