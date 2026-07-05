import Foundation

/// Rolling newest-first blob ids per Click for Live Activity collage / Island strip (ADR-0029).
///
/// Persisted in the App Group so unlock backfill and Activity updates survive process death,
/// suspension, and remote Live Activity pushes that clear in-memory state. Stores ids only — no JPEGs.
public struct LiveActivityRecentBlobFile: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    /// Lowercase Click UUID string → blob ids. **Index 0 is always the newest arrival.**
    public var recentByClick: [String: [String]]

    public init(schemaVersion: Int = 1, recentByClick: [String: [String]] = [:]) {
        self.schemaVersion = schemaVersion
        self.recentByClick = recentByClick
    }
}

public enum LiveActivityRecentBlobCache {
    /// Sort contract shared by poke append, list_stream backfill, collage grid, and Island strip.
    public static let newestFirstContract = "index 0 = newest blob id"

    private static let writeProtection: Data.WritingOptions = [
        .atomic,
        .completeFileProtectionUntilFirstUserAuthentication,
    ]

    public static func fileURL() -> URL? {
        NotifCache.appGroupContainerURL()?
            .appendingPathComponent(NotifIdentifiers.liveActivityRecentBlobIDsFileName)
    }

    public static func read() -> LiveActivityRecentBlobFile {
        guard let url = fileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(LiveActivityRecentBlobFile.self, from: data) else {
            return LiveActivityRecentBlobFile()
        }
        return file
    }

    public static func recentBlobIDs(for clickID: UUID) -> [String] {
        let key = clickID.uuidString.lowercased()
        return read().recentByClick[key] ?? []
    }

    public static func loadAllByClick() -> [UUID: [String]] {
        var out: [UUID: [String]] = [:]
        for (key, ids) in read().recentByClick {
            guard let clickID = UUID(uuidString: key), !ids.isEmpty else { continue }
            out[clickID] = ids
        }
        return out
    }

    /// Insert `blobID` at the front (newest-first), dedupe, cap at `maxCount`, persist.
    @discardableResult
    public static func prepend(blobID: String, for clickID: UUID, maxCount: Int) -> [String] {
        let trimmed = blobID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return recentBlobIDs(for: clickID) }

        var file = read()
        let key = clickID.uuidString.lowercased()
        var list = file.recentByClick[key] ?? []
        list.removeAll { $0 == trimmed }
        list.insert(trimmed, at: 0)
        if list.count > maxCount {
            list = Array(list.prefix(maxCount))
        }
        file.recentByClick[key] = list
        _ = write(file)
        return list
    }

    @discardableResult
    public static func replace(blobIDs: [String], for clickID: UUID, maxCount: Int) -> [String] {
        var seen = Set<String>()
        var normalized: [String] = []
        for raw in blobIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            normalized.append(trimmed)
            if normalized.count >= maxCount { break }
        }

        var file = read()
        let key = clickID.uuidString.lowercased()
        if normalized.isEmpty {
            file.recentByClick.removeValue(forKey: key)
        } else {
            file.recentByClick[key] = normalized
        }
        _ = write(file)
        return normalized
    }

    @discardableResult
    public static func remove(clickID: UUID) -> Bool {
        var file = read()
        let key = clickID.uuidString.lowercased()
        guard file.recentByClick.removeValue(forKey: key) != nil else { return true }
        return write(file)
    }

    @discardableResult
    private static func write(_ file: LiveActivityRecentBlobFile) -> Bool {
        guard let url = fileURL() else { return false }
        guard let data = try? JSONEncoder().encode(file) else { return false }
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: writeProtection)
            return true
        } catch {
            return false
        }
    }
}
