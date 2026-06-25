import Foundation
import Combine

// MARK: - ReadStateStore — the local-only per-photo read/downloaded projection
//
// This is the device's mirror of the `StreamBlobRead` entity (data-model §4.4 / §9.2). It is the ONE
// piece of stream state the server NEVER holds: per-photo, per-recipient, durable, local. It is NOT
// part of `StreamRelayApiClient` by design — it never travels over the relay seam, because routing it
// through the relay would make it a read-receipt, the exact surveillance pattern myClick rejects.
//
// The Stream's coverage heatmap is a pure *projection* of these flags onto the current feed layout —
// "read" is a property of the photo, never of a position on the bar. So when the feed reorders (a new
// arrival, a pinch, a filter), each photo's flag travels with it and the spine re-derives.
//
// Two durability rules from §9.2:
//   - `seen` is purged when its blob is crypto-shredded / ages out (the photo is gone).
//   - `downloaded` SURVIVES past crypto-shred / TTL, so the feed can still show "you saved this" for a
//     photo that has left the relay.
//
// In production this is backed by the encrypted on-device store. Here it is in-memory + an
// `ObservableObject` so the view-models can observe it. The protocol below lets a real store swap in.

@MainActor
public protocol ReadStateStoring: AnyObject {
    func isSeen(_ blob: BlobID) -> Bool
    func isDownloaded(_ blob: BlobID) -> Bool
    /// Mark a photo seen (idempotent). Records `seen_at`. No-op if already seen.
    func markSeen(_ blob: BlobID)
    /// Mark a photo downloaded (idempotent, durable past TTL). Records `downloaded_at`.
    func markDownloaded(_ blob: BlobID)
    /// Purge `seen` for a blob that has left the relay (TTL / shred). `downloaded` is retained.
    func purgeSeen(_ blob: BlobID)
    /// A change publisher so view-models can re-derive the heatmap when a flag flips.
    var objectWillChangePublisher: AnyPublisher<Void, Never> { get }
}

@MainActor
public final class ReadStateStore: ObservableObject, ReadStateStoring {
    private struct Row {
        var seen: Bool = false
        var seenAt: Date?
        var downloaded: Bool = false
        var downloadedAt: Date?
    }

    @Published private var rows: [BlobID: Row] = [:]

    public init(seenBlobs: Set<BlobID> = [], downloadedBlobs: Set<BlobID> = []) {
        for b in seenBlobs { rows[b, default: Row()].seen = true; rows[b]?.seenAt = Date() }
        for b in downloadedBlobs { rows[b, default: Row()].downloaded = true; rows[b]?.downloadedAt = Date() }
    }

    public func isSeen(_ blob: BlobID) -> Bool { rows[blob]?.seen ?? false }
    public func isDownloaded(_ blob: BlobID) -> Bool { rows[blob]?.downloaded ?? false }

    public func markSeen(_ blob: BlobID) {
        guard rows[blob]?.seen != true else { return }
        rows[blob, default: Row()].seen = true
        rows[blob]?.seenAt = Date()
    }

    public func markDownloaded(_ blob: BlobID) {
        guard rows[blob]?.downloaded != true else { return }
        rows[blob, default: Row()].downloaded = true
        rows[blob]?.downloadedAt = Date()
    }

    public func purgeSeen(_ blob: BlobID) {
        // Drop the seen state but keep the downloaded mark (the §9.2 retention rule).
        rows[blob]?.seen = false
        rows[blob]?.seenAt = nil
    }

    public var objectWillChangePublisher: AnyPublisher<Void, Never> {
        objectWillChange.map { _ in () }.eraseToAnyPublisher()
    }
}
