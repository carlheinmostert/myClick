import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI

// MARK: - StreamSpineScrollBridge (X31)
//
// High-frequency FEED → THUMB scroll publishes used to live as `@Published` fields on `StreamViewModel`.
// Every `scrollViewDidScroll` tick then invalidated the WHOLE Stream SwiftUI tree (Matrix backdrop, floating
// pill, UIViewRepresentable grid host) — visible as freeze–jump stutter on slow finger drags in the 2026-07-11
// device recording. This bridge is a nested `ObservableObject` observed ONLY by the spine chrome, so thumb
// tracking stays live without re-diffing the feed.

final class StreamSpineScrollBridge: ObservableObject {
    /// FIX 3 — the handle/box TOP as a content fraction (0 = newest/top, 1 = oldest/bottom): firstVisibleIndex/total.
    @Published var fraction: CGFloat = 0
    /// FIX 3 — the white viewport BOX length as a content fraction (visibleCount/total). NO LONGER the handle's
    /// SIZE (the handle is a fixed grab now); it is the on-screen extent + the source of the handle's centre.
    @Published var thumbHeightFraction: CGFloat = 1
    /// Live offset in the `autoTrackFraction` convention (0 at top, negative as content scrolls up) — still drives
    /// the E1 reveal detector + the scroll coalesce timing.
    @Published private(set) var offsetMinY: CGFloat = 0

    /// Last wall-clock publish while coalescing during an active feed scroll.
    private var lastPublishAt: CFTimeInterval = 0

    /// FIX 3 — the spine handle + white viewport box now live on the INDEX/COUNT axis (the SAME axis the marks
    /// use), fed by the top-most VISIBLE item's index + the on-screen item count (which the grid reads exactly
    /// from `indexPathsForVisibleItems`), NOT the scroll-offset-in-points fraction that drifted off the marks
    /// whenever tile heights varied. `offsetMinY` is still published for the reveal detector + coalesce timing.
    func publish(offsetMinY: CGFloat,
                 firstVisibleIndex: Int,
                 visibleCount: Int,
                 total: Int,
                 isDraggingThumb: Bool,
                 feedIsScrolling: Bool) {
        let minInterval = StreamScrollDecorationPolicy.scrollPublishMinInterval(feedIsScrolling: feedIsScrolling)
        let now = CACurrentMediaTime()
        if minInterval > 0, (now - lastPublishAt) < minInterval {
            return
        }

        let offsetBand = StreamScrollDecorationPolicy.scrollOffsetPublishDeadband(feedIsScrolling: feedIsScrolling)
        if abs(self.offsetMinY - offsetMinY) > offsetBand {
            self.offsetMinY = offsetMinY
            lastPublishAt = now
        }

        // FIX 3 — the white viewport BOX length is the on-screen item-count fraction (visibleCount/total), NOT a
        // viewport/content POINTS ratio. The handle no longer reads this for its SIZE (it is fixed); this is the
        // box's extent and, with the top fraction below, the source of the handle's centre.
        let boxLength = TimelineSpineGeometry.viewportLengthFraction(visibleCount: visibleCount, total: total)
        if boxLength != thumbHeightFraction {
            thumbHeightFraction = boxLength
            lastPublishAt = now
        }

        guard TimelineSpineGeometry.autoTrackAllowed(isDragging: isDraggingThumb) else { return }
        // FIX 3 — the handle/box TOP is the top-most VISIBLE item's index fraction (firstVisibleIndex/total), on
        // the SAME index axis the marks use — NOT the scroll-offset-in-points fraction that drifted off the marks.
        let f = TimelineSpineGeometry.viewportTopFraction(firstVisibleIndex: firstVisibleIndex, total: total)
        let fracBand = StreamScrollDecorationPolicy.scrollFractionPublishDeadband(feedIsScrolling: feedIsScrolling)
        if abs(f - fraction) > fracBand {
            fraction = f
            lastPublishAt = now
        }
    }

    /// Force a publish regardless of coalesce window (drag end / deceleration end).
    func flush(offsetMinY: CGFloat,
               firstVisibleIndex: Int,
               visibleCount: Int,
               total: Int,
               isDraggingThumb: Bool) {
        lastPublishAt = 0
        publish(offsetMinY: offsetMinY,
                firstVisibleIndex: firstVisibleIndex,
                visibleCount: visibleCount,
                total: total,
                isDraggingThumb: isDraggingThumb,
                feedIsScrolling: false)
    }
}
