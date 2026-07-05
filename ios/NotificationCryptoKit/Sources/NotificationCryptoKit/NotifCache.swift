import Foundation

public struct NotifCacheEntry: Codable, Equatable, Sendable {
    public let clickID: UUID
    public let groupKeyVersionID: UUID
    public let wrappedGroupKeyB64: String
    public let clickNameCiphertextB64: String?

    public init(clickID: UUID, groupKeyVersionID: UUID, wrappedGroupKeyB64: String, clickNameCiphertextB64: String?) {
        self.clickID = clickID
        self.groupKeyVersionID = groupKeyVersionID
        self.wrappedGroupKeyB64 = wrappedGroupKeyB64
        self.clickNameCiphertextB64 = clickNameCiphertextB64
    }
}

public struct NotifCacheFile: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var entries: [NotifCacheEntry]

    public init(schemaVersion: Int = 1, entries: [NotifCacheEntry] = []) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }
}

public enum NotifCache {
    public static func fileURL() -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: NotifIdentifiers.appGroup)?
            .appendingPathComponent(NotifIdentifiers.cacheFileName)
    }

    public static func read() -> NotifCacheFile {
        guard let url = fileURL(), let data = try? Data(contentsOf: url) else {
            return NotifCacheFile()
        }
        return (try? JSONDecoder().decode(NotifCacheFile.self, from: data)) ?? NotifCacheFile()
    }

    public static func entry(clickID: UUID, groupKeyVersionID: UUID) -> NotifCacheEntry? {
        read().entries.first { $0.clickID == clickID && $0.groupKeyVersionID == groupKeyVersionID }
    }

    @discardableResult
    public static func replaceAll(with entries: [NotifCacheEntry]) -> Bool {
        guard let url = fileURL() else { return false }
        let file = NotifCacheFile(schemaVersion: 1, entries: entries)
        guard let data = try? JSONEncoder().encode(file) else { return false }
        do {
            // Until-first-unlock (not Complete): the NSE must read this while the device is locked
            // after the user's first unlock of the day (ADR-0030). Payload is wrapped group keys only.
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            excludeFromBackup(url)
            return true
        } catch {
            return false
        }
    }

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
