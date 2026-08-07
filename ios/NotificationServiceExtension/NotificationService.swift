import UserNotifications
import ImageIO
import CryptoKit
import os
import NotificationCryptoKit

/// Live Notifications Flavor A — Notification Service Extension (ADR-0030, PROTOCOL.md §12).
final class NotificationService: UNNotificationServiceExtension {

    private static let log = Logger(subsystem: "camera.myclick", category: "notif-service")
    /// Longest edge, in PIXELS, of the attachment ImageIO decodes straight to. A lock-screen attachment
    /// renders around 38-44 pt, so 360 px covers @3x. It is also the memory bound this whole path relies on:
    /// `StreamStillWire.maxEdge` admits a 16384-px still, which a full `UIImage` decode would expand to
    /// roughly a gigabyte against an extension budget commonly cited near 24 MB (ADR-0054 §2.4). It may not
    /// be raised until the measurement PROTOCOL §12.2 owes has landed and its constants passed review.
    private static let thumbnailMaxEdge = 360

    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttempt: UNMutableNotificationContent?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        let mutable = (request.content.mutableCopy() as? UNMutableNotificationContent)
        self.bestAttempt = mutable

        guard let content = mutable else {
            contentHandler(request.content)
            return
        }

        guard let poke = Poke(userInfo: content.userInfo) else {
            Self.log.notice("didReceive: poke parse failed — delivering generic")
            deliverGeneric(content, count: Self.countHint(content.userInfo), debugReason: "poke parse failed")
            return
        }

        Task {
            await self.enrichAndDeliver(content, poke: poke)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        if let handler = contentHandler, let best = bestAttempt {
            if best.title.isEmpty { best.title = "New photos" }
            handler(best)
        }
    }

    private func enrichAndDeliver(_ content: UNMutableNotificationContent, poke: Poke) async {
        let cacheRead = NotifCache.readWithDiagnostics()
        guard let entry = cacheRead.file.entries.first(where: {
            $0.clickID == poke.clickID && $0.groupKeyVersionID == poke.gkvID
        }) else {
            let cachedGKV = cacheRead.file.entries
                .filter { $0.clickID == poke.clickID }
                .map(\.groupKeyVersionID.uuidString)
                .joined(separator: ",")
            let pathFP = NotifCache.pathFingerprint()
            let exists = NotifCache.fileExistsOnDisk()
            let reason: String
            if let readError = cacheRead.readError {
                reason = "total=\(cacheRead.file.entries.count) path=\(pathFP) exists=\(exists) \(readError)"
            } else {
                reason = "total=\(cacheRead.file.entries.count) path=\(pathFP) exists=\(exists) no entry click=\(poke.clickID.uuidString) gkv=\(poke.gkvID.uuidString) cached=\(cachedGKV.isEmpty ? "none" : cachedGKV)"
            }
            Self.log.notice(
                "enrich: \(reason, privacy: .public); delivering generic"
            )
            deliverGeneric(content, count: poke.count, debugReason: reason)
            return
        }

        guard let notifPriv = NotificationKey.privateKeyIfPresent() else {
            Self.log.notice("enrich: notification private key missing in keychain — delivering generic")
            deliverGeneric(content, count: poke.count, debugReason: "notification key missing")
            return
        }
        guard let wrappedGroupKey = Data(base64Encoded: entry.wrappedGroupKeyB64, options: .ignoreUnknownCharacters),
              let groupKey = try? KeyWrap.unwrap(wrappedGroupKey, with: notifPriv) else {
            Self.log.notice("enrich: group-key unwrap failed — delivering generic")
            deliverGeneric(content, count: poke.count, debugReason: "group-key unwrap failed")
            return
        }

        let clickName = Self.decryptClickName(entry.clickNameCiphertextB64, groupKey: groupKey)

        let jpeg: Data
        switch await Self.downloadAndOpen(signedURL: poke.signedURL,
                                          wrappedBlobKeyB64: poke.wrappedBlobKeyB64,
                                          groupKey: groupKey,
                                          worldID: entry.worldID) {
        case .success(let data):
            jpeg = data
        case .failure(let error):
            // Text-only fallback: the keys resolved (so we have the Click name) but the image
            // step did not. Mark the banner the same way deliverGeneric does, or this is the one
            // failure that delivers silently and leaves nobody able to say why the image is missing.
            let reason = error.diagnosticSummary
            Self.log.notice("enrich: download/open failed (\(reason, privacy: .public)) — delivering text-only enriched")
            setText(content, count: poke.count, clickName: clickName)
            #if DEBUG || MYCLICK_STAGING
            content.body = "\(content.body) [\(reason)]"
            #endif
            finish(content)
            return
        }

        var jpegBuffer = jpeg
        let attachment = Self.makeThumbnailAttachment(from: jpegBuffer, blobID: poke.blobID)
        jpegBuffer.resetBytes(in: 0..<jpegBuffer.count)
        jpegBuffer.removeAll(keepingCapacity: false)

        setText(content, count: poke.count, clickName: clickName)
        if let attachment {
            content.attachments = [attachment]
        }
        finish(content)
    }

    private func setText(_ content: UNMutableNotificationContent, count: Int, clickName: String?) {
        let n = max(count, 1)
        let photos = n == 1 ? "1 new photo" : "\(n) new photos"
        if let clickName, !clickName.isEmpty {
            content.title = clickName
            content.body = photos
        } else {
            content.title = "New photos"
            content.body = photos
        }
    }

    private func deliverGeneric(_ content: UNMutableNotificationContent, count: Int, debugReason: String? = nil) {
        setText(content, count: count, clickName: nil)
        // MYCLICK_STAGING as well as DEBUG: the dev TestFlight build is release-optimised and does
        // NOT define DEBUG (ios/project.yml, NotificationServiceExtension > ReleaseDev), so under a
        // bare #if DEBUG every reason string below was compiled out of the exact builds the test
        // team runs — and os_log from an NSE is not readable there either. Production Release
        // defines neither symbol, so the shipped banner is unchanged.
        #if DEBUG || MYCLICK_STAGING
        if let debugReason {
            content.body = "\(content.body) [\(debugReason)]"
        }
        #endif
        content.attachments = []
        finish(content)
    }

    private func finish(_ content: UNMutableNotificationContent) {
        bestAttempt = content
        contentHandler?(content)
    }

    private static func decryptClickName(_ ciphertextB64: String?, groupKey: SymmetricKey) -> String? {
        guard let ciphertextB64,
              let ciphertext = Data(base64Encoded: ciphertextB64, options: .ignoreUnknownCharacters),
              let plaintext = try? BlobCrypto.open(ciphertext, with: groupKey),
              let name = String(data: plaintext, encoding: .utf8), !name.isEmpty else {
            return nil
        }
        return name
    }

    /// Why the image step failed. Carried back so the text-only fallback can name the branch on
    /// the banner itself (see enrichAndDeliver) — the NSE's os_log is unreadable on a TestFlight
    /// build, so a reason that only reaches the log reaches nobody.
    private enum ImageFetchFailure: Error {
        case malformedPayload
        case http(Int)
        case network(Int)
        /// The cached key entry predates `NotifCacheEntry.worldID` (`NotifCache` schema 1), so the
        /// cross-world check could not be performed. Fail closed rather than open with no world and pretend
        /// the check ran — ADR-0054 §5. Self-heals on the next cache warm.
        case worldUnavailable
        /// `stream-envelope-v1` open failed. Carries only the envelope error's short case tag.
        case envelopeOpen(String)
        /// The manifest declared video or a Live aggregate. PROTOCOL §12.2: the extension has no
        /// moving-media path at all, so this fails closed to text (ADR-0054 §2.3).
        case notAStill
        /// The `still-component-v1` inside the opened manifest would not decode to image bytes.
        case stillWire
        case decryptFailed

        /// Compact, non-sensitive summary safe to render on a lock-screen banner.
        /// Deliberately omits the signed URL (a bearer capability), the wrapped key, and the
        /// underlying NSError description, which carries the failing URL for URLSession errors.
        /// The envelope tag is a fixed case name — never bytes, ids, sizes or key material.
        var diagnosticSummary: String {
            switch self {
            case .malformedPayload: return "malformed poke payload"
            case .http(let status): return "HTTP \(status)"
            case .network(let code): return "network \(code)"
            case .worldUnavailable: return "no world in key cache"
            case .envelopeOpen(let tag): return "envelope \(tag)"
            case .notAStill: return "not a still"
            case .stillWire: return "still wire decode failed"
            case .decryptFailed: return "decrypt failed"
            }
        }

        /// Short, fixed tag per envelope-error case. Deliberately hand-written rather than taken from
        /// `Error.description`, so nothing that grows a value later can leak onto a lock screen.
        static func from(envelope error: StreamEnvelopeCrypto.Error) -> ImageFetchFailure {
            switch error {
            case .stillOnlyRequired: return .notAStill
            case .unsupportedMediaKind: return .notAStill
            case .invalidRecord: return .envelopeOpen("record")
            case .unsupportedVersion: return .envelopeOpen("version")
            case .capExceeded: return .envelopeOpen("cap")
            case .authenticationFailed: return .envelopeOpen("auth")
            case .contextMismatch: return .envelopeOpen("context")
            case .malformedTransport: return .envelopeOpen("transport")
            case .videoOnlyRequired: return .envelopeOpen("video-only")
            case .liveOnlyRequired: return .envelopeOpen("live-only")
            case .worldMismatch: return .envelopeOpen("world mismatch")
            }
        }
    }

    /// Download the published object and open it to JPEG bytes.
    ///
    /// ADR-0054: this is the sidecar-free still open. The poke payload carries no observation sidecar (the
    /// claim RPC returns none, and §3 refuses to put one in an APNs payload because its length reveals the
    /// recognised-face count), so the extension calls `openStillJPEGWithoutSidecar` — every check of the
    /// §11.2.1 receive order except step 6, the sidecar digest check. It shares that opener with the in-app
    /// poke prefetch (`StreamPokePrefetcher`), which is handed the identical payload.
    ///
    /// `worldID` is the world recorded against this Click in the NSE key cache. A `nil` — an entry written
    /// before schema 2 — fails closed instead of opening with the check disabled.
    private static func downloadAndOpen(signedURL: String, wrappedBlobKeyB64: String,
                                        groupKey: SymmetricKey,
                                        worldID: UUID?) async -> Result<Data, ImageFetchFailure> {
        guard let url = URL(string: signedURL),
              let wrapped = Data(base64Encoded: wrappedBlobKeyB64, options: .ignoreUnknownCharacters) else {
            log.notice("downloadAndOpen: invalid signed URL or wrapped_blob_key")
            return .failure(.malformedPayload)
        }
        guard let worldID else {
            log.notice("downloadAndOpen: cached entry carries no world — declining the thumbnail")
            return .failure(.worldUnavailable)
        }
        do {
            let (ciphertext, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                log.notice("downloadAndOpen: signed URL returned HTTP \(http.statusCode, privacy: .public)")
                return .failure(.http(http.statusCode))
            }
            return .success(try StreamEnvelopeCrypto.openStillJPEGWithoutSidecar(
                payloadEnvelope: ciphertext,
                transportWrap: wrapped,
                groupKey: groupKey,
                expectedWorldID: worldID))
        } catch let urlError as URLError {
            log.notice("downloadAndOpen: transport failed — URLError \(urlError.code.rawValue, privacy: .public)")
            return .failure(.network(urlError.code.rawValue))
        } catch let envelope as StreamEnvelopeCrypto.Error {
            log.notice("downloadAndOpen: envelope open failed — \(envelope.description, privacy: .public)")
            return .failure(.from(envelope: envelope))
        } catch is StreamStillWire.WireError {
            log.notice("downloadAndOpen: still-component decode failed")
            return .failure(.stillWire)
        } catch {
            log.notice("downloadAndOpen: decrypt failed — \(String(describing: error), privacy: .public)")
            return .failure(.decryptFailed)
        }
    }

    private static func makeThumbnailAttachment(from jpeg: Data, blobID: UUID) -> UNNotificationAttachment? {
        guard let thumbData = thumbnailJPEG(from: jpeg) else { return nil }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notif-thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("\(blobID.uuidString).jpg")
        do {
            // Until-first-unlock: lock-screen/banner must read the attachment while the device is locked
            // (after first unlock of the day). Complete protection hides the thumbnail from the NSE path.
            try thumbData.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return try UNNotificationAttachment(identifier: blobID.uuidString, url: fileURL, options: nil)
        } catch {
            log.notice("makeThumbnailAttachment: write/attach failed — \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Encoded image bytes → a `thumbnailMaxEdge`-bounded JPEG, allocating ONE bitmap at the final size.
    ///
    /// ADR-0054 §2.4. `UIImage(data:)` + `UIGraphicsImageRenderer` decoded the full source first: an ordinary
    /// 4032x3024 frame is ~48 MB of backing store and the 16384-px still `StreamStillWire` admits is ~1 GB,
    /// against an extension budget commonly cited near 24 MB. The extension would be killed, not degraded,
    /// and the user would see nothing. `CGImageSourceCreateThumbnailAtIndex` decodes straight to the
    /// requested size, so peak working set is one 360-px surface plus the encoded bytes — independent of the
    /// source dimensions. Caching is off on both the source and the thumbnail so ImageIO never keeps a
    /// full-size decode alive behind us.
    private static func thumbnailJPEG(from encoded: Data) -> Data? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(encoded as CFData, sourceOptions as CFDictionary) else {
            log.notice("thumbnailJPEG: image source create failed")
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            // Bake EXIF orientation into the pixels — the banner draws the CGImage with no orientation of its own.
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxEdge,
            kCGImageSourceShouldCache: false,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            log.notice("thumbnailJPEG: thumbnail decode failed")
            return nil
        }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else {
            log.notice("thumbnailJPEG: JPEG destination create failed")
            return nil
        }
        CGImageDestinationAddImage(
            destination, thumb, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            log.notice("thumbnailJPEG: JPEG encode failed")
            return nil
        }
        return out as Data
    }

    private static func countHint(_ userInfo: [AnyHashable: Any]) -> Int {
        (userInfo["count"] as? Int) ?? (userInfo["count"] as? NSNumber)?.intValue ?? 1
    }
}

private struct Poke {
    let clickID: UUID
    let blobID: UUID
    let signedURL: String
    let wrappedBlobKeyB64: String
    let gkvID: UUID
    let count: Int

    init?(userInfo: [AnyHashable: Any]) {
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
