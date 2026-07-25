import Foundation

/// Per-photo ordered edit history (ADR-0035). Undo-only: append on Apply, pop on Undo, clear on burn.
/// Checkpoints are NOT stored here — see `EditCheckpointCache`. The durable form of `ops` rides the
/// pocket sidecar as `PocketRecord.editOps` (PROTOCOL §8.9).
struct EditHistory: Equatable {
    private(set) var ops: [EditOp]

    init(ops: [EditOp] = []) { self.ops = ops }

    /// Stack depth — the badge on the photo-level Undo control (ADR-0035 §5.3).
    var depth: Int { ops.count }

    var isEmpty: Bool { ops.isEmpty }

    /// The most recent Applied op, if any.
    var top: EditOp? { ops.last }

    /// Apply committed — push one op. One Applied tool-action = exactly one stack entry.
    mutating func append(_ op: EditOp) { ops.append(op) }

    /// One physical undo: remove and return the most recent op. nil when empty (no-op).
    @discardableResult
    mutating func undo() -> EditOp? {
        guard !ops.isEmpty else { return nil }
        return ops.removeLast()
    }

    /// Burn / develop collapses history (ADR-0035 §5.3 / PROTOCOL §8.9). Also used on discard shred.
    mutating func burn() { ops.removeAll() }

    /// Replace the whole list (sidecar restore on load). Does not touch checkpoints.
    mutating func replace(with newOps: [EditOp]) { ops = newOps }
}
