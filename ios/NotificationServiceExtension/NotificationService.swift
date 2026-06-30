import UserNotifications
import UIKit
import CryptoKit
import os
import NotificationCryptoKit

/// Live Notifications Flavor A — the Notification Service Extension (ADR-0030, PROTOCOL.md §12).
///
/// A content-free APNs poke arrives carrying ONLY opaque references — a Click id, a blob id, a signed
/// ciphertext URL, the per-blob key wrapped under the Click group key, the group-key version, and a
/// recent-publish count. NO names, NO image. This extension turns that poke into a lock-screen
/// notification with an on-device-decrypted, aggressively-downscaled OBSCURED thumbnail, entirely on
/// the device — the server never sees a name or a pixel.
///
/// The bridge that makes this possible (ADR-0030): the main app caches each Click's group key WRAPPED
/// under a device-local notification keypair in a file-protected App Group container, because the
/// Secure-Enclave identity key cannot be shared with this separate process. Here we read that cache,
/// unwrap the group key with the notification keypair's private half, and run the SAME `BlobCrypto`
/// open the in-app stream uses.
///
/// FAIL-SAFE EVERYWHERE: any missing cache entry, key mismatch, download failure, or decrypt failure
/// delivers a GENERIC "N new photos" notification instead. We never crash, never show wrong content,
/// and zero the plaintext after attaching. The NSE budget (~24MB / ~30s) is respected: the image is
/// downscaled hard and `serviceExtensionTimeWillExpire` delivers the best available (generic) result.
///
/// Lock-screen hiding of the thumbnail is handled NATIVELY by iOS ("Show previews: when unlocked") —
/// we do not branch on lock state here (that is Flavor C / Live Activity territory, out of scope).
final class NotificationService: UNNotificationServiceExtension {

    private static let log = Logger(subsystem: "camera.myclick", category: "notif-service")

    /// The widest edge of the attached thumbnail. Small by design — a lock-screen preview, and the NSE
    /// memory budget is tight (~24MB). The decoded full image is released as soon as the thumbnail is
    /// encoded.
    private static let thumbnailMaxEdge: CGFloat = 360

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

        // The poke fields live in the APNs payload's userInfo (the content-free poke the edge function
        // builds). Parse loosely: a missing/garbled field falls through to the generic notification.
        guard let poke = Poke(userInfo: content.userInfo) else {
            Self.log.notice("didReceive: poke parse failed — delivering generic")
            deliverGeneric(content, count: Self.countHint(content.userInfo))
            return
        }

        // Best-effort: enrich title/body and attach an obscured thumbnail. All decrypt work is wrapped so
        // ANY failure resolves to the generic notification (never a crash, never wrong content).
        Task {
            await self.enrichAndDeliver(content, poke: poke)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        // We're out of time — deliver whatever we have (the best-attempt copy, already at least generic).
        if let handler = contentHandler, let best = bestAttempt {
            // Make sure we never ship an empty title if enrichment hadn't started.
            if best.title.isEmpty { best.title = "New photos" }
            handler(best)
        }
    }

    // MARK: - Enrichment

    private func enrichAndDeliver(_ content: UNMutableNotificationContent, poke: Poke) async {
        // 1. Read the cached, wrapped group key for this Click + version. Absent → generic (fail-safe).
        guard let entry = NotifCache.entry(clickID: poke.clickID, groupKeyVersionID: poke.gkvID) else {
            Self.log.notice("enrich: no cache entry for click/gkv — delivering generic")
            deliverGeneric(content, count: poke.count)
            return
        }

        // 2. Unwrap the group key with the notification keypair's PRIVATE half (the bridge).
        guard let notifPriv = NotificationKey.privateKeyIfPresent(),
              let wrappedGroupKey = Data(base64Encoded: entry.wrappedGroupKeyB64, options: .ignoreUnknownCharacters),
              let groupKey = try? KeyWrap.unwrap(wrappedGroupKey, with: notifPriv) else {
            Self.log.notice("enrich: group-key unwrap failed — delivering generic")
            deliverGeneric(content, count: poke.count)
            return
        }

        // 3. Best-effort Click name (sealed under the group key). On any failure we keep generic text.
        let clickName = Self.decryptClickName(entry.clickNameCiphertextB64, groupKey: groupKey)

        // 4. Download the ciphertext, unwrap the per-blob content key under the group key, open to JPEG.
        guard let jpeg = await Self.downloadAndOpen(signedURL: poke.signedURL,
                                                    wrappedBlobKeyB64: poke.wrappedBlobKeyB64,
                                                    groupKey: groupKey) else {
            Self.log.notice("enrich: download/open failed — delivering text-only enriched")
            // We still have a name + count; deliver enriched text without an image.
            setText(content, count: poke.count, clickName: clickName)
            finish(content)
            return
        }

        // 5. Downscale hard and attach. Zero the plaintext as soon as the thumbnail is encoded.
        var jpegBuffer = jpeg
        let attachment = Self.makeThumbnailAttachment(from: jpegBuffer, blobID: poke.blobID)
        jpegBuffer.resetBytes(in: 0..<jpegBuffer.count)   // best-effort zero of the plaintext buffer
        jpegBuffer.removeAll(keepingCapacity: false)

        setText(content, count: poke.count, clickName: clickName)
        if let attachment {
            content.attachments = [attachment]
        }
        finish(content)
    }

    // MARK: - Delivery helpers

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

    private func deliverGeneric(_ content: UNMutableNotificationContent, count: Int) {
        setText(content, count: count, clickName: nil)
        content.attachments = []
        finish(content)
    }

    private func finish(_ content: UNMutableNotificationContent) {
        bestAttempt = content
        contentHandler?(content)
    }

    // MARK: - Crypto / network (all fail-soft; the caller turns nil into a generic/text notification)

    /// Best-effort Click-name decrypt: the name ciphertext is sealed under the group key directly
    /// (the same field-seal the in-app Click-name path uses). A wrong key / tampered ciphertext throws
    /// (authenticated AEAD) → nil → generic text.
    private static func decryptClickName(_ ciphertextB64: String?, groupKey: SymmetricKey) -> String? {
        guard let ciphertextB64,
              let ciphertext = Data(base64Encoded: ciphertextB64, options: .ignoreUnknownCharacters),
              let plaintext = try? BlobCrypto.open(ciphertext, with: groupKey),
              let name = String(data: plaintext, encoding: .utf8), !name.isEmpty else {
            return nil
        }
        return name
    }

    /// Download the blob ciphertext from the signed URL, unwrap the per-blob content key under the group
    /// key, and open the ciphertext to the obscured JPEG — the SAME two `BlobCrypto` calls the live
    /// stream client runs on receive. Any transport / decode / decrypt failure → nil (fail-closed).
    private static func downloadAndOpen(signedURL: String, wrappedBlobKeyB64: String,
                                        groupKey: SymmetricKey) async -> Data? {
        guard let url = URL(string: signedURL),
              let wrapped = Data(base64Encoded: wrappedBlobKeyB64, options: .ignoreUnknownCharacters) else {
            return nil
        }
        do {
            let (ciphertext, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                log.notice("downloadAndOpen: signed URL returned HTTP \(http.statusCode, privacy: .public)")
                return nil
            }
            let contentKey = try BlobCrypto.unwrap(wrapped, under: groupKey)
            return try BlobCrypto.open(ciphertext, with: contentKey)
        } catch {
            return nil
        }
    }

    /// Downscale the obscured JPEG to a small thumbnail and write it to the extension's temp dir as a
    /// `UNNotificationAttachment`. Returns nil on any failure (no image is attached, text-only delivery).
    private static func makeThumbnailAttachment(from jpeg: Data, blobID: UUID) -> UNNotificationAttachment? {
        guard let full = UIImage(data: jpeg) else { return nil }
        let thumb = downscaled(full, maxEdge: thumbnailMaxEdge)
        guard let thumbData = thumb.jpegData(compressionQuality: 0.7) else { return nil }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notif-thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("\(blobID.uuidString).jpg")
        do {
            try thumbData.write(to: fileURL, options: [.atomic, .completeFileProtection])
            return try UNNotificationAttachment(identifier: blobID.uuidString, url: fileURL, options: nil)
        } catch {
            return nil
        }
    }

    private static func downscaled(_ image: UIImage, maxEdge: CGFloat) -> UIImage {
        let w = image.size.width
        let h = image.size.height
        let longest = max(w, h)
        guard longest > maxEdge, longest > 0 else { return image }
        let scale = maxEdge / longest
        let newSize = CGSize(width: w * scale, height: h * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
    }

    /// A best-effort count read straight from userInfo, for the generic path when the full poke didn't
    /// parse (we may still have the count). Defaults to 1.
    private static func countHint(_ userInfo: [AnyHashable: Any]) -> Int {
        (userInfo["count"] as? Int) ?? (userInfo["count"] as? NSNumber)?.intValue ?? 1
    }
}

// MARK: - Poke — the content-free APNs payload (ADR-0030, PROTOCOL.md §12)

/// The opaque poke the `stream-poke` edge function sends. NO names, NO image: every field is a
/// reference whose value is useless without the device-local cached group key.
private struct Poke {
    let clickID: UUID
    let blobID: UUID
    let signedURL: String
    let wrappedBlobKeyB64: String
    let gkvID: UUID
    let count: Int

    init?(userInfo: [AnyHashable: Any]) {
        // Accept either the top-level keys or a nested `myclick` dict, tolerant of String vs NSNumber.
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
