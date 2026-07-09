import CoreGraphics
import Foundation

/// Runtime-only checkpoint cache for expensive edit ops (ADR-0035 §5.1 / PROTOCOL §8.9).
///
/// After an expensive Apply (today: person removal / LaMa), the post-op render is held here keyed by
/// that op's id so undo across it is instant. Checkpoints are NEVER persisted — on relaunch they are
/// rebuilt lazily by replaying up to the nearest needed expensive op once. Evictable under memory
/// pressure; a missing checkpoint falls back to re-running the expensive op (correct, just slower).
final class EditCheckpointCache {
    private var images: [UUID: CGImage] = [:]

    /// Store the post-op render for an expensive op.
    func store(_ image: CGImage, forOpID id: UUID) { images[id] = image }

    /// The cached post-op render, if still held.
    func image(forOpID id: UUID) -> CGImage? { images[id] }

    /// Drop one op's checkpoint (e.g. after that op is undone off the stack).
    func remove(opID id: UUID) { images.removeValue(forKey: id) }

    /// Drop every checkpoint for a photo (burn / develop, or discard).
    func removeAll() { images.removeAll() }

    /// Drop checkpoints whose op ids are no longer on the history (after an undo truncates the list).
    func retainOnly(opIDs: Set<UUID>) {
        images = images.filter { opIDs.contains($0.key) }
    }

    var count: Int { images.count }
}
