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
        /// Latest blob id whose thumbnail is in the App Group `live-activity-thumbs/` folder.
        var latestBlobID: String?
    }
}

enum StreamLiveActivityConstants {
    /// Tunable burst threshold (ADR-0029 §13 OPEN). Server and client share this default.
    static let burstThreshold = 3
    /// Quiet gap before the tile winds down (seconds). Client-side end for foundation slice.
    static let quietGapSeconds: TimeInterval = 15 * 60
    /// App Group subfolder for obscured thumbnails the widget may read when unlocked.
    static let thumbnailSubfolder = "live-activity-thumbs"
}
