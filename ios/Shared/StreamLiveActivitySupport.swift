import CryptoKit
import Foundation
import NotificationCryptoKit
import UIKit

/// Best-effort Click name from the wrapped group-key cache (extension-safe, ADR-0030).
enum StreamLiveActivityNameResolver {
    static func resolve(clickID: UUID, groupKeyVersionID: UUID? = nil) -> String? {
        let read = NotifCache.readWithDiagnostics()
        let entry: NotifCacheEntry?
        if let gkv = groupKeyVersionID {
            entry = read.file.entries.first { $0.clickID == clickID && $0.groupKeyVersionID == gkv }
        } else {
            entry = read.file.entries.first { $0.clickID == clickID }
        }
        guard let entry,
              let ciphertextB64 = entry.clickNameCiphertextB64,
              let ciphertext = Data(base64Encoded: ciphertextB64, options: .ignoreUnknownCharacters),
              let notifPriv = NotificationKey.privateKeyIfPresent(),
              let wrappedGroupKey = Data(base64Encoded: entry.wrappedGroupKeyB64, options: .ignoreUnknownCharacters),
              let groupKey = try? NotificationCryptoKit.KeyWrap.unwrap(wrappedGroupKey, with: notifPriv),
              let plaintext = try? NotificationCryptoKit.BlobCrypto.open(ciphertext, with: groupKey),
              let name = String(data: plaintext, encoding: .utf8),
              !name.isEmpty else {
            return nil
        }
        return name
    }
}

enum StreamLiveActivityThumbnailStore {
    static func load(blobID: String) -> UIImage? {
        guard let url = thumbnailURL(blobID: blobID),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return UIImage(data: data)
    }

    /// Loads thumbnails for the given blob ids (newest-first order preserved; skips missing files).
    static func loadImages(blobIDs: [String]) -> [UIImage] {
        blobIDs.compactMap { load(blobID: $0) }
    }

    /// Returns blob ids from `candidateIDs` that still have a JPEG on disk (order preserved).
    static func availableBlobIDs(from candidateIDs: [String]) -> [String] {
        candidateIDs.filter { blobID in
            guard let url = thumbnailURL(blobID: blobID) else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
    }

    static func thumbnailURL(blobID: String) -> URL? {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: NotifIdentifiers.appGroup) else {
            return nil
        }
        return container
            .appendingPathComponent(StreamLiveActivityConstants.thumbnailSubfolder, isDirectory: true)
            .appendingPathComponent("\(blobID).jpg")
    }
}
