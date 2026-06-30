import Foundation

/// One cached Click entry: everything the NSE needs to turn a content-free poke into an obscured
/// thumbnail WITHOUT touching the Secure-Enclave identity key (ADR-0030, PROTOCOL.md §12).
///
/// The group key is stored WRAPPED under the notification keypair's public half (so it is useless to
/// anyone without that device-local private key), and the Click name is stored as the SAME ciphertext
/// the server already holds (sealed under the group key — safe at rest, already opaque).
public struct NotifCacheEntry: Codable, Equatable, Sendable {
    /// The Click this entry is for.
    public let clickID: UUID
    /// The group-key version the wrapped key belongs to (the poke names a `gkv_id`; the NSE matches it
    /// against this so a post-rotation key mismatch fails safe to a generic notification).
    public let groupKeyVersionID: UUID
    /// The Click's group key, wrapped under the notification keypair's PUBLIC key (base64 of the
    /// `KeyWrap.wrap` output). The NSE unwraps it with the private half.
    public let wrappedGroupKeyB64: String
    /// The Click name as base64 ciphertext (sealed under the group key, migration 0023 / list_my_clicks
    /// `name_ciphertext`). Optional — a legacy un-named Click leaves it nil and the NSE shows generic text.
    public let clickNameCiphertextB64: String?

    public init(clickID: UUID, groupKeyVersionID: UUID, wrappedGroupKeyB64: String, clickNameCiphertextB64: String?) {
        self.clickID = clickID
        self.groupKeyVersionID = groupKeyVersionID
        self.wrappedGroupKeyB64 = wrappedGroupKeyB64
        self.clickNameCiphertextB64 = clickNameCiphertextB64
    }
}

/// The on-disk shape: a version stamp plus the per-Click entries. Versioned so a future field add is a
/// forward-compatible decode, never a crash.
public struct NotifCacheFile: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var entries: [NotifCacheEntry]
    public init(schemaVersion: Int = 1, entries: [NotifCacheEntry] = []) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }
}

/// Reader/writer for the wrapped-group-key cache in the shared App Group container.
///
/// The app's `NotifKeyCacheRefresher` WRITES it (on launch / group-key rotation / membership change);
/// the NSE READS it (per push). The file is written with `NSFileProtectionComplete` and excluded from
/// backup — the same posture every other at-rest secret in myClick carries. All operations are
/// best-effort and never throw across the process boundary in a way that could crash the NSE: a missing
/// or unreadable cache yields `nil`/empty and the NSE falls back to a generic notification.
public enum NotifCache {
    /// The cache file URL inside the shared App Group container, or `nil` if the container is
    /// unavailable (a misconfigured App Group entitlement — the caller treats this as "no cache").
    public static func fileURL() -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: NotifIdentifiers.appGroup)?
            .appendingPathComponent(NotifIdentifiers.cacheFileName)
    }

    /// Read the whole cache. Returns an empty file (not nil) when the cache has never been written, so
    /// callers can treat "no entries" and "no file" identically. Any decode error → empty (fail-safe).
    public static func read() -> NotifCacheFile {
        guard let url = fileURL(), let data = try? Data(contentsOf: url) else {
            return NotifCacheFile()
        }
        return (try? JSONDecoder().decode(NotifCacheFile.self, from: data)) ?? NotifCacheFile()
    }

    /// The cached entry for a Click matching BOTH the Click id and the group-key version id — the exact
    /// match the NSE requires before it will attempt a decrypt (a version mismatch means the cache is
    /// stale relative to the poke and the NSE falls back to generic, never decrypts under the wrong key).
    public static func entry(clickID: UUID, groupKeyVersionID: UUID) -> NotifCacheEntry? {
        read().entries.first { $0.clickID == clickID && $0.groupKeyVersionID == groupKeyVersionID }
    }

    /// Atomically replace the entire cache with `entries` (the app refresher rebuilds the whole set each
    /// run, so a full replace keeps the on-disk set exactly the user's current Clicks — a left Click's
    /// entry disappears). Writes with complete file protection + excluded-from-backup. Returns false on
    /// any failure (the refresher logs and carries on — the cache is a convenience, never load-bearing;
    /// an absent/stale cache only degrades to a generic notification).
    @discardableResult
    public static func replaceAll(with entries: [NotifCacheEntry]) -> Bool {
        guard let url = fileURL() else { return false }
        let file = NotifCacheFile(schemaVersion: 1, entries: entries)
        guard let data = try? JSONEncoder().encode(file) else { return false }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            excludeFromBackup(url)
            return true
        } catch {
            return false
        }
    }

    /// Best-effort clear (sign-out / account switch should drop a previous account's cached keys).
    @discardableResult
    public static func clear() -> Bool {
        replaceAll(with: [])
    }

    private static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }
}
