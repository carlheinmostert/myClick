import CryptoKit
import Foundation
import os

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
    private static let log = Logger(subsystem: "camera.myclick", category: "notif-cache-file")

    public static let probeFileName = "warm.ok"

    public struct ReadDiagnostics: Sendable {
        public let file: NotifCacheFile
        /// Non-nil when the cache file exists but could not be read/decoded (e.g. stale file protection).
        public let readError: String?

        public init(file: NotifCacheFile, readError: String? = nil) {
            self.file = file
            self.readError = readError
        }
    }

    public static func appGroupContainerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: NotifIdentifiers.appGroup)
    }

    public static func fileURL() -> URL? {
        appGroupContainerURL()?.appendingPathComponent(NotifIdentifiers.cacheFileName)
    }

    public static func probeFileURL() -> URL? {
        appGroupContainerURL()?.appendingPathComponent(probeFileName)
    }

    /// Writes a tiny probe file so Stream entry can verify the App Group is writable from the app process.
    @discardableResult
    public static func writeProbeFile() -> Bool {
        guard let url = probeFileURL() else {
            log.error("writeProbeFile: app group container unavailable")
            return false
        }
        let stamp = ISO8601DateFormatter().string(from: Date())
        guard let data = stamp.data(using: .utf8) else { return false }
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            log.error("writeProbeFile failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Short stable fingerprint of the cache path for cross-process DEBUG (app vs NSE).
    public static func pathFingerprint() -> String {
        guard let path = fileURL()?.path else { return "no-container" }
        let digest = SHA256.hash(data: Data(path.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    public static func fileExistsOnDisk() -> Bool {
        guard let url = fileURL() else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    public static func read() -> NotifCacheFile {
        readWithDiagnostics().file
    }

    public static func readWithDiagnostics() -> ReadDiagnostics {
        guard let url = fileURL() else {
            return ReadDiagnostics(file: NotifCacheFile(), readError: "app group container unavailable")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ReadDiagnostics(file: NotifCacheFile())
        }
        do {
            let data = try Data(contentsOf: url)
            let file = try JSONDecoder().decode(NotifCacheFile.self, from: data)
            return ReadDiagnostics(file: file)
        } catch {
            return ReadDiagnostics(file: NotifCacheFile(), readError: "cache read failed: \(error)")
        }
    }

    public static func entry(clickID: UUID, groupKeyVersionID: UUID) -> NotifCacheEntry? {
        read().entries.first { $0.clickID == clickID && $0.groupKeyVersionID == groupKeyVersionID }
    }

    /// Re-write an on-disk cache that still carries Complete protection from an older build.
    @discardableResult
    public static func reapplyProtectionIfPresent() -> Bool {
        guard let url = fileURL(), FileManager.default.fileExists(atPath: url.path) else { return true }
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(NotifCacheFile.self, from: data) else {
            return false
        }
        return replaceAll(with: file.entries)
    }

    /// Merge `newEntries` into the on-disk cache by `(clickID, groupKeyVersionID)`; existing keys are replaced.
    @discardableResult
    public static func upsert(_ newEntries: [NotifCacheEntry]) -> Bool {
        guard !newEntries.isEmpty else { return true }
        var merged = read().entries
        for entry in newEntries {
            if let idx = merged.firstIndex(where: {
                $0.clickID == entry.clickID && $0.groupKeyVersionID == entry.groupKeyVersionID
            }) {
                merged[idx] = entry
            } else {
                merged.append(entry)
            }
        }
        return replaceAll(with: merged)
    }

    @discardableResult
    public static func replaceAll(with entries: [NotifCacheEntry]) -> Bool {
        guard let url = fileURL() else { return false }
        let file = NotifCacheFile(schemaVersion: 1, entries: entries)
        guard let data = try? JSONEncoder().encode(file) else { return false }
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Until-first-unlock (not Complete): the NSE must read this while the device is locked
            // after the user's first unlock of the day (ADR-0030). Payload is wrapped group keys only.
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try fsync(at: url)
            excludeFromBackup(url)
            return true
        } catch {
            log.error("replaceAll write failed path=\(pathFingerprint(), privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
    }

    private static func fsync(at url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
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
