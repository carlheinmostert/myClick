import Foundation

/// Plaintext Click names in the App Group for Live Activity lock-screen display (ADR-0029).
///
/// Click names are not biometric; Carl approved storing them readable in the App Group so the
/// widget extension can show the real name while the device is locked without reading the
/// notification private key (which the Live Activity extension cannot reliably access on lock screen).
public struct LiveActivityClickNameFile: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    /// Lowercase UUID string → display name.
    public var names: [String: String]

    public init(schemaVersion: Int = 1, names: [String: String] = [:]) {
        self.schemaVersion = schemaVersion
        self.names = names
    }
}

public enum LiveActivityClickNameCache {
    private static let writeProtection: Data.WritingOptions = [
        .atomic,
        .completeFileProtectionUntilFirstUserAuthentication,
    ]

    public static func fileURL() -> URL? {
        NotifCache.appGroupContainerURL()?
            .appendingPathComponent(NotifIdentifiers.liveActivityClickNamesFileName)
    }

    public static func read() -> LiveActivityClickNameFile {
        guard let url = fileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(LiveActivityClickNameFile.self, from: data) else {
            return LiveActivityClickNameFile()
        }
        return file
    }

    public static func name(for clickID: UUID) -> String? {
        let key = clickID.uuidString.lowercased()
        guard let raw = read().names[key] else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Upsert one Click name. No-op on empty strings.
    @discardableResult
    public static func remember(clickID: UUID, name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var file = read()
        let key = clickID.uuidString.lowercased()
        if file.names[key] == trimmed { return true }
        file.names[key] = trimmed
        return write(file)
    }

    /// Merge many names at once (e.g. after `ClickNameCache.load()`).
    @discardableResult
    public static func rememberAll(_ names: [UUID: String]) -> Bool {
        guard !names.isEmpty else { return true }
        var file = read()
        var changed = false
        for (clickID, raw) in names {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = clickID.uuidString.lowercased()
            if file.names[key] != trimmed {
                file.names[key] = trimmed
                changed = true
            }
        }
        guard changed else { return true }
        return write(file)
    }

    @discardableResult
    public static func remove(clickID: UUID) -> Bool {
        var file = read()
        let key = clickID.uuidString.lowercased()
        guard file.names.removeValue(forKey: key) != nil else { return true }
        return write(file)
    }

    @discardableResult
    private static func write(_ file: LiveActivityClickNameFile) -> Bool {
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
