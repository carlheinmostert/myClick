import Foundation
import CryptoKit
import os

/// Encrypted on-disk store for the Clicks Hub snapshot bundle (handover §6.1). One file per account at
/// `<ApplicationSupport>/clicks-hub/<accountID>/snapshot.enc`, sealed with AES-GCM under a device-bound
/// Keychain key — same posture as `RosterStore` / `NotifCache`.
final class ClicksHubSnapshotStore {
    enum StoreError: Error {
        case unreadableSnapshot
    }

    private let cryptoKey: RosterCryptoKey
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "app.myclick.clicks-hub-snapshot")

    /// In-memory cache of the last loaded snapshot for the active account (fast synchronous reads).
    private var cachedAccountID: UUID?
    private var cachedSnapshot: ClicksHubSnapshot?

    init(cryptoKey: RosterCryptoKey = RosterCryptoKey(account: "clicks-hub-snapshot.v1"),
         fileManager: FileManager = .default) {
        self.cryptoKey = cryptoKey
        self.fileManager = fileManager
    }

    static let shared = ClicksHubSnapshotStore()

    private static let log = Logger(subsystem: "camera.myclick", category: "ClicksHubSnapshot")

    // MARK: - Public API

    /// Load the snapshot for `accountID` from disk (or return the in-memory cache when it matches).
    func load(accountID: UUID) -> ClicksHubSnapshot? {
        queue.sync {
            if cachedAccountID == accountID, let cachedSnapshot { return cachedSnapshot }
            let url = Self.fileURL(for: accountID, fileManager: fileManager)
            guard fileManager.fileExists(atPath: url.path) else {
                cachedAccountID = accountID
                cachedSnapshot = nil
                return nil
            }
            do {
                let key = try cryptoKey.loadOrCreate()
                let snapshot = try Self.decryptSnapshot(at: url, key: key)
                guard snapshot.accountID == accountID else {
                    cachedAccountID = accountID
                    cachedSnapshot = nil
                    return nil
                }
                cachedAccountID = accountID
                cachedSnapshot = snapshot
                return snapshot
            } catch {
                Self.log.error(
                    "clicks hub snapshot unreadable for account (keeping nil): \(String(describing: error), privacy: .public)")
                cachedAccountID = accountID
                cachedSnapshot = nil
                return nil
            }
        }
    }

    /// Replace the on-disk snapshot atomically. Clears the in-memory cache when writing for another account.
    func save(_ snapshot: ClicksHubSnapshot) throws {
        try queue.sync {
            let key = try cryptoKey.loadOrCreate()
            let dir = Self.directory(for: snapshot.accountID, fileManager: fileManager)
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = Self.fileURL(for: snapshot.accountID, fileManager: fileManager)
            let plaintext = try JSONEncoder().encode(snapshot)
            let sealed = try AES.GCM.seal(plaintext, using: key)
            guard let combined = sealed.combined else { throw StoreError.unreadableSnapshot }
            try combined.write(to: url, options: [.atomic, .completeFileProtection])
            Self.excludeFromBackup(url)
            cachedAccountID = snapshot.accountID
            cachedSnapshot = snapshot
        }
    }

    /// Atomically read-modify-write the persisted snapshot for `accountID` (offline hardening write-
    /// through: a successful consent read / roster rehydrate folds its data into the bundle). NO-OP when
    /// no snapshot exists — a write-through never mints a bundle (only the hub sync knows the full fetch);
    /// with nothing persisted there is nothing to harden, and the next full sync writes the field anyway.
    /// Runs under the store queue so a concurrent `save`/`load` can never interleave mid-mutation.
    /// Fail-soft: an unreadable snapshot or a failed re-encrypt keeps the disk untouched and logs loudly.
    func updateIfPresent(accountID: UUID, mutate: (inout ClicksHubSnapshot) -> Void) {
        queue.sync {
            let url = Self.fileURL(for: accountID, fileManager: fileManager)
            guard fileManager.fileExists(atPath: url.path) else { return }
            do {
                let key = try cryptoKey.loadOrCreate()
                var snapshot = try Self.decryptSnapshot(at: url, key: key)
                guard snapshot.accountID == accountID else { return }
                mutate(&snapshot)
                let plaintext = try JSONEncoder().encode(snapshot)
                let sealed = try AES.GCM.seal(plaintext, using: key)
                guard let combined = sealed.combined else { throw StoreError.unreadableSnapshot }
                try combined.write(to: url, options: [.atomic, .completeFileProtection])
                Self.excludeFromBackup(url)
                cachedAccountID = accountID
                cachedSnapshot = snapshot
            } catch {
                Self.log.error(
                    "clicks hub snapshot update failed (disk copy untouched): \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Drop the persisted snapshot for one account (sign-out / account switch).
    func clear(accountID: UUID) {
        queue.sync {
            let url = Self.fileURL(for: accountID, fileManager: fileManager)
            try? fileManager.removeItem(at: url)
            if cachedAccountID == accountID {
                cachedAccountID = nil
                cachedSnapshot = nil
            }
        }
    }

    /// Invalidate the in-memory cache without touching disk (tests).
    func resetMemoryCache() {
        queue.sync {
            cachedAccountID = nil
            cachedSnapshot = nil
        }
    }

    // MARK: - Paths

    static func directory(for accountID: UUID, fileManager: FileManager = .default) -> URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("clicks-hub", isDirectory: true)
            .appendingPathComponent(accountID.uuidString, isDirectory: true)
    }

    static func fileURL(for accountID: UUID, fileManager: FileManager = .default) -> URL {
        directory(for: accountID, fileManager: fileManager).appendingPathComponent("snapshot.enc")
    }

    // MARK: - Crypto helpers

    private static func decryptSnapshot(at url: URL, key: SymmetricKey) throws -> ClicksHubSnapshot {
        let combined = try Data(contentsOf: url)
        let box = try AES.GCM.SealedBox(combined: combined)
        let plaintext = try AES.GCM.open(box, using: key)
        let snapshot = try JSONDecoder().decode(ClicksHubSnapshot.self, from: plaintext)
        guard snapshot.schemaVersion == ClicksHubSnapshot.currentSchemaVersion else {
            throw StoreError.unreadableSnapshot
        }
        return snapshot
    }

    private static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }
}

extension ClicksHubSnapshotStore {
    /// Convenience for callers that already know the signed-in account.
    func loadCurrent(accountID: UUID?) -> ClicksHubSnapshot? {
        guard let accountID else { return nil }
        return load(accountID: accountID)
    }
}
