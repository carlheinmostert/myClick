import CryptoKit
import Darwin
import Foundation
import os

public struct NotifCacheEntry: Codable, Equatable, Sendable {
    public let clickID: UUID
    public let groupKeyVersionID: UUID
    public let wrappedGroupKeyB64: String
    public let clickNameCiphertextB64: String?
    /// The deployment world this entry's Click belongs to (PROTOCOL §2.1 / §11.2.1, ADR-0051) — the value
    /// the Notification Service Extension passes as `expectedWorldID` so a publication sealed in another
    /// world whose group key collided (the restored-dump case) fails closed there exactly as it does in the
    /// app. Added at `schemaVersion` 2; it is what ADR-0054 §5 records as the open gap.
    ///
    /// **Optional ONLY for the pre-2 entry.** The app is the sole writer, so an entry without this field is
    /// simply one written by an older build and not yet re-warmed. Readers MUST fail closed on `nil` — never
    /// pass `nil` down to the open, which would skip the cross-world check silently instead of declining to
    /// perform it. The degradation is bounded and self-healing: the banner stays text-only until the next
    /// cache warm rewrites the entry (every launch, plus every membership/key change).
    public let worldID: UUID?

    public init(
        clickID: UUID,
        groupKeyVersionID: UUID,
        wrappedGroupKeyB64: String,
        clickNameCiphertextB64: String?,
        worldID: UUID?
    ) {
        self.clickID = clickID
        self.groupKeyVersionID = groupKeyVersionID
        self.wrappedGroupKeyB64 = wrappedGroupKeyB64
        self.clickNameCiphertextB64 = clickNameCiphertextB64
        self.worldID = worldID
    }
}

public struct NotifCacheFile: Codable, Equatable, Sendable {
    /// Bumped to 2 when `NotifCacheEntry.worldID` landed (ADR-0054 §5). Purely additive: the app is the only
    /// writer and the field is optional, so a version-1 file still decodes — its entries simply carry no
    /// world and the extension declines the thumbnail for them until the next warm rewrites the file.
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var entries: [NotifCacheEntry]

    public init(schemaVersion: Int = currentSchemaVersion, entries: [NotifCacheEntry] = []) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }
}

public enum NotifCache {
    private static let log = Logger(subsystem: "camera.myclick", category: "notif-cache-file")

    public static let probeFileName = "warm.ok"
    private static let writeProtection: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    public struct ReadDiagnostics: Sendable {
        public let file: NotifCacheFile
        /// Non-nil when the cache file exists but could not be read/decoded (e.g. stale file protection).
        public let readError: String?

        public init(file: NotifCacheFile, readError: String? = nil) {
            self.file = file
            self.readError = readError
        }
    }

    public struct WriteOutcome: Sendable {
        public let ok: Bool
        public let stage: String
        public let errorMessage: String?
        public let expectedEntryCount: Int
        public let readBackEntryCount: Int
        public let fileExists: Bool

        public init(
            ok: Bool,
            stage: String,
            errorMessage: String? = nil,
            expectedEntryCount: Int = 0,
            readBackEntryCount: Int = 0,
            fileExists: Bool = false
        ) {
            self.ok = ok
            self.stage = stage
            self.errorMessage = errorMessage
            self.expectedEntryCount = expectedEntryCount
            self.readBackEntryCount = readBackEntryCount
            self.fileExists = fileExists
        }

        public var summary: String {
            var parts = [
                "stage=\(stage)",
                "ok=\(ok)",
                "exists=\(fileExists)",
                "expected=\(expectedEntryCount)",
                "readBack=\(readBackEntryCount)",
            ]
            if let errorMessage { parts.append("err=\(errorMessage)") }
            return parts.joined(separator: " ")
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
        switch writeData(data, to: url) {
        case .success:
            return true
        case .failure(let error):
            log.error("writeProbeFile failed: \(error.localizedDescription, privacy: .public)")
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
    /// If the file exists but cannot be read (stale protection), remove it so a fresh write can succeed.
    @discardableResult
    public static func reapplyProtectionIfPresent() -> Bool {
        guard let url = fileURL(), FileManager.default.fileExists(atPath: url.path) else { return true }
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(NotifCacheFile.self, from: data) else {
            log.notice("reapplyProtectionIfPresent: removing unreadable cache at \(pathFingerprint(), privacy: .public)")
            try? FileManager.default.removeItem(at: url)
            return true
        }
        return replaceAll(with: file.entries).ok
    }

    /// Merge `newEntries` into the on-disk cache by `(clickID, groupKeyVersionID)`; existing keys are replaced.
    @discardableResult
    public static func upsert(_ newEntries: [NotifCacheEntry]) -> Bool {
        upsertWithOutcome(newEntries).ok
    }

    public static func upsertWithOutcome(_ newEntries: [NotifCacheEntry]) -> WriteOutcome {
        guard !newEntries.isEmpty else {
            return WriteOutcome(ok: true, stage: "noop", expectedEntryCount: read().entries.count, readBackEntryCount: read().entries.count, fileExists: fileExistsOnDisk())
        }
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

    public static func replaceAll(with entries: [NotifCacheEntry]) -> WriteOutcome {
        guard let url = fileURL() else {
            let msg = "app group container unavailable"
            log.error("replaceAll: \(msg, privacy: .public)")
            return WriteOutcome(ok: false, stage: "container", errorMessage: msg)
        }

        let file = NotifCacheFile(schemaVersion: NotifCacheFile.currentSchemaVersion, entries: entries)
        let data: Data
        do {
            data = try JSONEncoder().encode(file)
        } catch {
            let msg = nsErrorDescription(error)
            log.error("replaceAll encode failed path=\(pathFingerprint(), privacy: .public): \(msg, privacy: .public)")
            return WriteOutcome(ok: false, stage: "encode", errorMessage: msg, expectedEntryCount: entries.count)
        }

        switch writeData(data, to: url) {
        case .failure(let error):
            let msg = nsErrorDescription(error)
            log.error("replaceAll write failed path=\(pathFingerprint(), privacy: .public): \(msg, privacy: .public)")
            return WriteOutcome(
                ok: false,
                stage: "write",
                errorMessage: msg,
                expectedEntryCount: entries.count,
                fileExists: fileExistsOnDisk())
        case .success:
            break
        }

        let exists = fileExistsOnDisk()
        guard exists else {
            let msg = "file missing immediately after write"
            log.error("replaceAll verify path=\(pathFingerprint(), privacy: .public): \(msg, privacy: .public)")
            return WriteOutcome(
                ok: false,
                stage: "exists",
                errorMessage: msg,
                expectedEntryCount: entries.count,
                fileExists: false)
        }

        let readBack = readWithDiagnostics()
        if let readError = readBack.readError {
            log.error("replaceAll read-back failed path=\(pathFingerprint(), privacy: .public): \(readError, privacy: .public)")
            return WriteOutcome(
                ok: false,
                stage: "readBack",
                errorMessage: readError,
                expectedEntryCount: entries.count,
                readBackEntryCount: 0,
                fileExists: true)
        }

        let readCount = readBack.file.entries.count
        guard readCount == entries.count else {
            let msg = "entry count mismatch wrote=\(entries.count) readBack=\(readCount)"
            log.error("replaceAll verify path=\(pathFingerprint(), privacy: .public): \(msg, privacy: .public)")
            return WriteOutcome(
                ok: false,
                stage: "verify",
                errorMessage: msg,
                expectedEntryCount: entries.count,
                readBackEntryCount: readCount,
                fileExists: true)
        }

        return WriteOutcome(
            ok: true,
            stage: "ok",
            expectedEntryCount: entries.count,
            readBackEntryCount: readCount,
            fileExists: true)
    }

    @discardableResult
    public static func clear() -> Bool {
        replaceAll(with: []).ok
    }

    private static func writeData(_ data: Data, to url: URL) -> Result<Void, Error> {
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Until-first-unlock (not Complete): the NSE must read this while the device is locked
            // after the user's first unlock of the day (ADR-0030). Payload is wrapped group keys only.
            try data.write(to: url, options: writeProtection)
            try fsyncFile(at: url)
            excludeFromBackup(url)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    /// fsync via read-only fd — `FileHandle(forWritingTo:)` can fail on freshly-written protected files.
    private static func fsyncFile(at url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else {
            throw posixError("open(O_RDONLY) failed")
        }
        defer { close(fd) }
        if fcntl(fd, F_FULLFSYNC) != 0, fsync(fd) != 0 {
            throw posixError("fcntl(F_FULLFSYNC)/fsync failed")
        }
    }

    private static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    private static func nsErrorDescription(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain) code=\(ns.code) \(ns.localizedDescription)"
    }

    private static func posixError(_ context: String) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(errno),
            userInfo: [NSLocalizedDescriptionKey: "\(context): \(String(cString: strerror(errno)))"])
    }
}
