import Foundation

/// Reads/writes opaque (already-encrypted) blobs as files in a directory inside the
/// app container. Applies complete file protection and excludes from backup, per
/// PROTOCOL.md §8.8. It does not encrypt — callers pass ciphertext.
struct EncryptedBlobStore {
    let directory: URL

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
    }

    func write(_ ciphertext: Data, name: String) throws {
        var url = directory.appendingPathComponent(name)
        try ciphertext.write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    func read(name: String) throws -> Data {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw StoreError.blobMissing(name)
        }
        return try Data(contentsOf: url)
    }

    func delete(name: String) throws {
        let url = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func exists(name: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
    }
}
