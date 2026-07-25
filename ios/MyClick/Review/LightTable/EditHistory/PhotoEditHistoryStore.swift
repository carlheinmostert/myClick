import CoreGraphics
import Foundation

/// Per-photo edit-history bookkeeping for the Light Table session (ADR-0035 Phase 2).
///
/// Owns the in-memory `EditHistory` map + the runtime `EditCheckpointCache` map. Persistence of the
/// op-list (not checkpoints) goes through `EncryptedPocketStore.updateEditOps`. Burn / shred clear
/// both. The session calls into this after a successful Apply and when the photo-level Undo fires.
///
/// Undo is two-phase (fail-closed): `peekUndo` exposes the top op + its checkpoint WITHOUT mutating;
/// `commitUndo` truncates + persists ONLY after the caller has successfully restored pixels. That
/// way a failed re-derive never drops history while leaving the picture unchanged, and the
/// expensive-op checkpoint is still available during the restore.
@MainActor
final class PhotoEditHistoryStore: ObservableObject {
    /// Per-photo ordered histories. Absent key = empty (depth 0).
    @Published private(set) var histories: [UUID: EditHistory] = [:]

    /// Runtime checkpoints keyed by photo, then by expensive op id. Never persisted.
    private var checkpoints: [UUID: EditCheckpointCache] = [:]

    /// Stack depth for the photo-level Undo badge (ADR-0035 §5.3). 0 => button hidden.
    func depth(for photoID: UUID) -> Int { histories[photoID]?.depth ?? 0 }

    func isUndoAvailable(for photoID: UUID) -> Bool { depth(for: photoID) > 0 }

    /// Seed from sidecar on load / append. Checkpoints stay empty (rebuilt lazily on demand).
    func restore(photoID: UUID, ops: [EditOp]) {
        if ops.isEmpty {
            histories.removeValue(forKey: photoID)
        } else {
            histories[photoID] = EditHistory(ops: ops)
        }
        checkpoints[photoID] = nil
    }

    /// Seed every frame from a just-loaded pocket (call once from `LightTableSession.load`).
    func restoreAll(from frames: [LightTableFrame]) {
        histories = Dictionary(uniqueKeysWithValues: frames.compactMap { frame in
            frame.editOps.isEmpty ? nil : (frame.id, EditHistory(ops: frame.editOps))
        })
        checkpoints.removeAll()
    }

    /// Append one Applied op and persist the op-list. For expensive ops, `checkpointRender` is the
    /// PRE-op image used to make undoing that op instant (Phase 2 undo-only; a full forward-replay
    /// engine in a later phase may also keep post-op checkpoints). Fail-loud: persist throws propagate.
    func append(_ op: EditOp, for photoID: UUID, checkpointRender: CGImage? = nil,
                persist: (UUID, [EditOp]) throws -> Void) throws {
        var history = histories[photoID] ?? EditHistory()
        history.append(op)
        histories[photoID] = history
        if op.isExpensive, let render = checkpointRender {
            let cache = checkpoints[photoID] ?? EditCheckpointCache()
            cache.store(render, forOpID: op.id)
            checkpoints[photoID] = cache
        }
        try persist(photoID, history.ops)
    }

    /// Peek the top Applied op and its runtime checkpoint WITHOUT mutating. nil when empty.
    /// The checkpoint (if any) stays cached until `commitUndo` so the caller can restore from it.
    func peekUndo(for photoID: UUID) -> (op: EditOp, checkpoint: CGImage?)? {
        guard let op = histories[photoID]?.top else { return nil }
        return (op, checkpoints[photoID]?.image(forOpID: op.id))
    }

    /// Commit a successful undo: pop the top op, drop its checkpoint, persist the truncated list.
    /// Call ONLY after pixels have been restored. Returns the popped op (nil when empty).
    @discardableResult
    func commitUndo(photoID: UUID, persist: (UUID, [EditOp]) throws -> Void) throws -> EditOp? {
        guard var history = histories[photoID], let op = history.undo() else { return nil }
        histories[photoID] = history.isEmpty ? nil : history
        checkpoints[photoID]?.remove(opID: op.id)
        checkpoints[photoID]?.retainOnly(opIDs: Set(history.ops.map(\.id)))
        try persist(photoID, history.ops)
        return op
    }

    /// Burn / develop / discard: clear op-list + drop checkpoints for one photo.
    func burn(photoID: UUID, persist: (UUID, [EditOp]) throws -> Void) throws {
        histories.removeValue(forKey: photoID)
        checkpoints[photoID]?.removeAll()
        checkpoints.removeValue(forKey: photoID)
        try persist(photoID, [])
    }

    /// Drop in-memory history + checkpoints without touching disk (e.g. after the store already
    /// shredded the sidecar on develop/discard).
    func drop(photoID: UUID) {
        histories.removeValue(forKey: photoID)
        checkpoints[photoID]?.removeAll()
        checkpoints.removeValue(forKey: photoID)
    }

    /// Drop every photo's history (surface deactivate is NOT a burn — do not call this on close;
    /// histories must survive relaunch via the sidecar. Used when the whole session tears down).
    func dropAll() {
        histories.removeAll()
        checkpoints.removeAll()
    }

    func checkpoint(for photoID: UUID, opID: UUID) -> CGImage? {
        checkpoints[photoID]?.image(forOpID: opID)
    }
}
