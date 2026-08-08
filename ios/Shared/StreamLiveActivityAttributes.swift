import ActivityKit
import Foundation

/// ActivityKit attributes for ADR-0029 Flavor C — one Live Activity tile per Click.
///
/// ContentState is assembled on-device only. The server may send opaque routing fields
/// (`clickID`, `photoCount`) via Live Activity push; readable Click names and thumbnails
/// are resolved locally from the notification group-key cache (ADR-0030).
struct StreamLiveActivityAttributes: ActivityAttributes {
    /// Stable Click identity for deep links and cache lookup.
    public let clickID: String

    public struct ContentState: Codable, Hashable {
        /// Running photo count for this live window.
        var photoCount: Int
        /// Resolved on-device from NotifCache; empty when the server pushed an opaque update only.
        var clickName: String
        /// ADR-0029 §2.6: never true while the device is locked.
        var showThumbnail: Bool
        /// Up to four most-recent blob ids with JPEGs in App Group `live-activity-thumbs/`.
        /// **Sort contract:** index 0 = newest arrival (collage top-left / Island strip left).
        /// Empty while locked (privacy) even though ids may remain in App Group JSON.
        var recentBlobIDs: [String]
    }
}

enum StreamLiveActivityConstants {
    /// Tunable burst threshold (ADR-0029 §13 OPEN). Server and client share this default.
    static let burstThreshold = 3
    /// Flavor C collage / island strip capacity (mockup workshop 2026-07-05).
    static let maxRecentThumbnails = 4
    /// Quiet gap before the tile winds down (seconds), measured from the last poke.
    ///
    /// Carried by a DURABLE DEADLINE, not a countdown (A73). It used to be an in-process `Task.sleep` alone,
    /// which died with the app — and the app dying inside the gap is the normal end of a poke, so the tile it
    /// was meant to retire was simply left up. `StreamLiveActivityManager` now writes the deadline to the App
    /// Group, reconciles against it on the next launch (`StreamQuietEndPlan`), and hands it to ActivityKit as
    /// the content's `staleDate` so the system stops treating the tile as current even with the app gone.
    static let quietGapSeconds: TimeInterval = 15 * 60
    /// App Group subfolder for obscured thumbnails the widget may read when unlocked.
    static let thumbnailSubfolder = "live-activity-thumbs"
}
