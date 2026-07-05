import UserNotifications
import UIKit
import CryptoKit
import os
import NotificationCryptoKit

/// Live Notifications Flavor A — Notification Service Extension (ADR-0030, PROTOCOL.md §12).
final class NotificationService: UNNotificationServiceExtension {

    private static let log = Logger(subsystem: "camera.myclick", category: "notif-service")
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

        guard let jpeg = await Self.downloadAndOpen(signedURL: poke.signedURL,
                                                    wrappedBlobKeyB64: poke.wrappedBlobKeyB64,
                                                    groupKey: groupKey) else {
            Self.log.notice("enrich: download/open failed — delivering text-only enriched")
            setText(content, count: poke.count, clickName: clickName)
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
        #if DEBUG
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

    private static func downloadAndOpen(signedURL: String, wrappedBlobKeyB64: String,
                                        groupKey: SymmetricKey) async -> Data? {
        guard let url = URL(string: signedURL),
              let wrapped = Data(base64Encoded: wrappedBlobKeyB64, options: .ignoreUnknownCharacters) else {
            log.notice("downloadAndOpen: invalid signed URL or wrapped_blob_key")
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
            log.notice("downloadAndOpen: decrypt failed — \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private static func makeThumbnailAttachment(from jpeg: Data, blobID: UUID) -> UNNotificationAttachment? {
        guard let full = UIImage(data: jpeg) else { return nil }
        let thumb = downscaled(full, maxEdge: thumbnailMaxEdge)
        guard let thumbData = thumb.jpegData(compressionQuality: 0.7) else { return nil }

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
