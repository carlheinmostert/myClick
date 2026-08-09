import Foundation

/// Shared identifiers binding the app and NSE to the same App Group + keychain access group (ADR-0030).
public enum NotifIdentifiers {
    /// App Group for the wrapped-group-key cache. Same for dev (`camera.myclick.ios.dev`) and release
    /// (`camera.myclick.ios`) — ADR-0030 default; both bundle IDs must carry this entitlement in Apple
    /// Developer (one group, two host apps).
    public static let appGroup = "group.camera.myclick.ios"

    public static let keychainAccessGroup = "camera.myclick.shared"

    public static let notificationKeyService = "camera.myclick.notification-key"
    public static let notificationKeyAccount = "notification-key.v1"

    public static let cacheFileName = "notif-key-cache.json"

    /// Plaintext Click names for Live Activity lock-screen display (ADR-0029). Written by the main app
    /// when a name is known; read by the widget extension without keychain access while locked.
    public static let liveActivityClickNamesFileName = "live-activity-click-names.json"

    /// Pre-rendered 120px app icon for Live Activity tiles. Written by the main app on launch;
    /// read by the widget extension when bundle PNG decode fails on device.
    public static let liveActivityBrandIconFileName = "live-activity-brand-icon.png"

    /// Rolling newest-first blob ids per Click for Live Activity collage / Island (ids only, no JPEGs).
    public static let liveActivityRecentBlobIDsFileName = "live-activity-recent-blob-ids.json"

    /// App Group manifest of blob ids the main app is prefetching into StreamDisplayCacheStore (dedupes
    /// concurrent foreground + background prefetch tasks; the NSE does not write here).
    public static let streamPokePrefetchManifestFileName = "stream-poke-prefetch-inflight.json"

    /// Per-Click Live Activity quiet-end deadlines (A73). Written by the main app whenever a tile is started
    /// or poked; read on the next launch to decide whether a surviving tile has already outlived its gap.
    /// Durable precisely because the in-process timer that used to own this is not.
    public static let liveActivityQuietEndFileName = "live-activity-quiet-end.json"
}
