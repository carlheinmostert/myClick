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
    /// 0 = newest/top, 1 = oldest/bottom.
    @Published var fraction: CGFloat = 0
    /// Viewport-proportional thumb height as a fraction of the spine track.
    @Published var thumbHeightFraction: CGFloat = 1
    /// Live offset in the `autoTrackFraction` convention (0 at top, negative as content scrolls up).
    @Published private(set) var offsetMinY: CGFloat = 0

    /// Last wall-clock publish while coalescing during an active feed scroll.
    private var lastPublishAt: CFTimeInterval = 0

    func publish(offsetMinY: CGFloat,
                 viewport: CGFloat,
                 content: CGFloat,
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

        let thumb = TimelineSpineGeometry.thumbHeightFraction(viewport: viewport, content: content)
        if thumb != thumbHeightFraction {
            thumbHeightFraction = thumb
            lastPublishAt = now
        }

        guard TimelineSpineGeometry.autoTrackAllowed(isDragging: isDraggingThumb) else { return }
        let f = TimelineSpineGeometry.autoTrackFraction(
            offsetMinY: offsetMinY, viewport: viewport, content: content)
        let fracBand = StreamScrollDecorationPolicy.scrollFractionPublishDeadband(feedIsScrolling: feedIsScrolling)
        if abs(f - fraction) > fracBand {
            fraction = f
            lastPublishAt = now
        }
    }

    /// Force a publish regardless of coalesce window (drag end / deceleration end).
    func flush(offsetMinY: CGFloat,
               viewport: CGFloat,
               content: CGFloat,
               isDraggingThumb: Bool) {
        lastPublishAt = 0
        publish(offsetMinY: offsetMinY,
                viewport: viewport,
                content: content,
                isDraggingThumb: isDraggingThumb,
                feedIsScrolling: false)
    }
}
