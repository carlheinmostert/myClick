import CryptoKit
import Foundation
import NotificationCryptoKit
import os
import UIKit

/// Option A — parallel prefetch of a Stream poke blob into `StreamDisplayCacheStore` when the push arrives
/// (foreground banner or notification tap), so Stream opens with the photo already cached.
enum StreamPokePrefetcher {

    private static let log = Logger(subsystem: "camera.myclick", category: "stream-poke-prefetch")

    /// Fire-and-forget prefetch from a push `userInfo` dictionary (foreground delivery).
    nonisolated static func schedulePrefetch(userInfo: [AnyHashable: Any]) {
        guard StreamPokePayload(userInfo: userInfo) != nil else { return }
        Task { @MainActor in
            _ = await prefetchFromPush(userInfo: userInfo)
        }
    }

    /// Awaitable prefetch for notification taps — waits for launch-time crypto bootstrap when cold-started.
    @MainActor
    static func prefetchFromPush(userInfo: [AnyHashable: Any]) async -> Bool {
        guard let poke = StreamPokePayload(userInfo: userInfo) else { return false }
        await waitForCryptoBootstrap()
        return await prefetch(poke: poke)
    }

    /// Background remote-notification handler — returns `.newData` when a display-cache entry was written.
    @MainActor
    static func handleRemoteNotification(userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        let wrote = await prefetchFromPush(userInfo: userInfo)
        return wrote ? .newData : .noData
    }

    @MainActor
    private static func prefetch(poke: StreamPokePayload) async -> Bool {
        guard Backend.crypto.isBootstrapped else {
            log.notice("prefetch: crypto not bootstrapped blob=\(poke.blobID.uuidString, privacy: .public)")
            return false
        }

        guard let cache = StreamDisplayCacheStore.openDefault() else {
            log.notice("prefetch: display cache unavailable blob=\(poke.blobID.uuidString, privacy: .public)")
            return false
        }

        if cache.allBlobIDs().contains(poke.blobID) {
            return false
        }

        guard beginInflight(poke.blobID) else { return false }
        defer { endInflight(poke.blobID) }

        let groupKey: SymmetricKey
        do {
            guard let key = try await Backend.crypto.heldGroupKey(forClick: poke.clickID, versionID: poke.gkvID) else {
                log.notice(
                    "prefetch: no held group key click=\(poke.clickID.uuidString, privacy: .public) gkv=\(poke.gkvID.uuidString, privacy: .public)"
                )
                return false
            }
            groupKey = key
        } catch {
            log.notice("prefetch: held group key error — \(String(describing: error), privacy: .public)")
            return false
        }

        guard let plaintextJPEG = await downloadAndDecrypt(poke: poke, groupKey: groupKey) else {
            return false
        }

        let downJPEG = await StreamViewModel.downsampledJPEG(jpeg: plaintextJPEG, maxPixel: 1024)
            ?? plaintextJPEG

        do {
            try cache.store(blobID: poke.blobID,
                            displayJPEG: downJPEG,
                            expiresAt: nil,
                            version: StreamPokePayload.prefetchVersion)
            log.notice("prefetch: cached blob=\(poke.blobID.uuidString, privacy: .public)")
            return true
        } catch {
            log.notice("prefetch: store failed — \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Download the poked object and open it to JPEG bytes.
    ///
    /// ADR-0054: the SAME sidecar-free still open the Notification Service Extension uses
    /// (`StreamEnvelopeCrypto.openStillJPEGWithoutSidecar`), because this path is handed the identical poke
    /// payload and it carries no observation sidecar either. Every check of the §11.2.1 receive order runs
    /// except step 6, the sidecar digest check; a non-still media kind fails closed. This code was dead from
    /// 2026-07-11 (`364cdd20`) until now — it still spoke the retired pre-envelope `BlobCrypto` format, threw
    /// on every publication, and left Stream to fall back to the normal relay path with no visible symptom.
    private static func downloadAndDecrypt(poke: StreamPokePayload, groupKey: SymmetricKey) async -> Data? {
        guard let url = URL(string: poke.signedURL),
              let wrapped = Data(base64Encoded: poke.wrappedBlobKeyB64, options: .ignoreUnknownCharacters) else {
            log.notice("prefetch: invalid signed URL or wrapped_blob_key")
            return nil
        }
        do {
            // The world this client binds — the same one the publisher's seal bound. Resolved on demand so a
            // fresh install that has not pinned yet still prefetches; a genuinely unobtainable world throws
            // and the prefetch declines rather than opening with the cross-world check disabled.
            let expectedWorld = try await StreamCryptoWorld.resolved()
            let (ciphertext, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                log.notice("prefetch: signed URL HTTP \(http.statusCode, privacy: .public)")
                return nil
            }
            return try StreamEnvelopeCrypto.openStillJPEGWithoutSidecar(
                payloadEnvelope: ciphertext,
                transportWrap: wrapped,
                groupKey: groupKey,
                expectedWorldID: expectedWorld)
        } catch {
            log.notice("prefetch: download/decrypt failed — \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: - App Group in-flight dedup

    private struct InflightManifest: Codable {
        var blobIDs: [UUID]
    }

    private static func beginInflight(_ blobID: UUID) -> Bool {
        var manifest = readInflightManifest()
        if manifest.blobIDs.contains(blobID) { return false }
        manifest.blobIDs.append(blobID)
        writeInflightManifest(manifest)
        return true
    }

    private static func endInflight(_ blobID: UUID) {
        var manifest = readInflightManifest()
        manifest.blobIDs.removeAll { $0 == blobID }
        writeInflightManifest(manifest)
    }

    private static func readInflightManifest() -> InflightManifest {
        guard let url = inflightManifestURL(),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(InflightManifest.self, from: data) else {
            return InflightManifest(blobIDs: [])
        }
        return decoded
    }

    private static func writeInflightManifest(_ manifest: InflightManifest) {
        guard let url = inflightManifestURL() else { return }
        guard let data = try? JSONEncoder().encode(manifest) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func inflightManifestURL() -> URL? {
        NotifCache.appGroupContainerURL()?
            .appendingPathComponent(NotifIdentifiers.streamPokePrefetchManifestFileName)
    }

    /// Cold-launch tap can arrive before `refreshAndProvision()` finishes; wait briefly so group-key unwrap works.
    @MainActor
    private static func waitForCryptoBootstrap(maxAttempts: Int = 100) async {
        for attempt in 0..<maxAttempts where !Backend.crypto.isBootstrapped {
            if attempt == maxAttempts - 1 {
                log.notice("prefetch: crypto still not bootstrapped after \(maxAttempts * 100, privacy: .public)ms")
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}

/// Parsed Stream poke metadata — same keys the NSE and edge function emit.
struct StreamPokePayload: Equatable {
    let clickID: UUID
    let blobID: UUID
    let signedURL: String
    let wrappedBlobKeyB64: String
    let gkvID: UUID
    let count: Int

    /// Version stored on poke prefetch before the feed listing supplies the relay CAS version. A mismatch
    /// after reload shreds and re-fetches via the normal path; until then the cached bytes still paint.
    static let prefetchVersion = 1

    init?(userInfo: [AnyHashable: Any]) {
        if ApprovalDeepLink.parse(userInfo: userInfo) != nil { return nil }

        func str(_ key: String) -> String? { userInfo[key] as? String }
        guard let clickStr = str("click_id"), let clickID = UUID(uuidString: clickStr),
              let blobStr = str("blob_id"), let blobID = UUID(uuidString: blobStr),
              let signedURL = str("signed_url"),
              let wrapped = str("wrapped_blob_key"),
              let gkvStr = str("gkv_id"), let gkvID = UUID(uuidString: gkvStr) else {
            return nil
        }
        self.clickID = clickID
        self.blobID = blobID
        self.signedURL = signedURL
        self.wrappedBlobKeyB64 = wrapped
        self.gkvID = gkvID
        self.count = (userInfo["count"] as? Int) ?? (userInfo["count"] as? NSNumber)?.intValue ?? 1
    }
}
