import XCTest
import CoreGraphics
@testable import MyClick

final class EditHistoryTests: XCTestCase {

    private func blank(_ side: Int = 8) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    // MARK: - append / undo / depth

    func test_empty_depthZero_undoIsNil() {
        var h = EditHistory()
        XCTAssertEqual(h.depth, 0)
        XCTAssertTrue(h.isEmpty)
        XCTAssertNil(h.undo())
        XCTAssertEqual(h.depth, 0)
    }

    func test_append_incrementsDepth_andTopIsLast() {
        var h = EditHistory()
        let a = EditOp.doF(id: UUID(), enabled: true)
        let b = EditOp.style(id: UUID(), styleToken: "painterly.watercolor",
                             previousStyleToken: "mosaic.square")
        h.append(a)
        h.append(b)
        XCTAssertEqual(h.depth, 2)
        XCTAssertEqual(h.top, b)
    }

    func test_undo_popsMostRecent_acrossTools() {
        // The ADR worked example: DoF → FocusStroke → Removal → undo, undo, undo.
        var h = EditHistory()
        let dof = EditOp.doF(id: UUID(), enabled: true)
        let stroke = EditOp.focusStroke(
            id: UUID(),
            brush: PersonBrushMask(strokes: [
                .init(points: [CGPoint(x: 0.5, y: 0.5)], radius: 0.05)
            ]),
            previous: nil)
        let removal = EditOp.removal(id: UUID(), faceID: UUID())
        h.append(dof)
        h.append(stroke)
        h.append(removal)

        XCTAssertEqual(h.undo(), removal)
        XCTAssertEqual(h.depth, 2)
        XCTAssertEqual(h.undo(), stroke)
        XCTAssertEqual(h.depth, 1)
        XCTAssertEqual(h.undo(), dof)
        XCTAssertEqual(h.depth, 0)
        XCTAssertNil(h.undo())
    }

    func test_burn_clearsHistory() {
        var h = EditHistory(ops: [
            .doF(id: UUID(), enabled: true),
            .style(id: UUID(), styleToken: "mosaic.square", previousStyleToken: nil)
        ])
        h.burn()
        XCTAssertTrue(h.isEmpty)
        XCTAssertEqual(h.depth, 0)
        XCTAssertNil(h.undo())
    }

    // MARK: - persist round-trip (op-list only)

    func test_editOp_codableRoundTrip_allKinds() throws {
        let brush = PersonBrushMask(strokes: [
            .init(points: [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.3, y: 0.4)], radius: 0.08)
        ])
        let ops: [EditOp] = [
            .doF(id: UUID(), enabled: true),
            .focusStroke(id: UUID(), brush: brush, previous: nil),
            .blurStroke(id: UUID(), brush: brush, previous: brush),
            .removal(id: UUID(), faceID: UUID()),
            .style(id: UUID(), styleToken: "sticker.smiley", previousStyleToken: "mosaic.square"),
            .style(id: UUID(), styleToken: nil, previousStyleToken: "painterly.watercolor"),
            .lensTweak(id: UUID(), clickID: UUID())
        ]
        let data = try JSONEncoder().encode(ops)
        let decoded = try JSONDecoder().decode([EditOp].self, from: data)
        XCTAssertEqual(decoded, ops)
    }

    func test_editHistory_persistRoundTrip_viaReplace() throws {
        var h = EditHistory()
        h.append(.doF(id: UUID(), enabled: true))
        h.append(.removal(id: UUID(), faceID: UUID()))
        let data = try JSONEncoder().encode(h.ops)
        let restored = try JSONDecoder().decode([EditOp].self, from: data)
        var next = EditHistory()
        next.replace(with: restored)
        XCTAssertEqual(next.ops, h.ops)
        XCTAssertEqual(next.depth, 2)
    }

    // MARK: - checkpoint cache (runtime only; not persisted)

    func test_checkpointCache_storesAndDropsOnUndoRetain() {
        let cache = EditCheckpointCache()
        let expensiveID = UUID()
        let cheapID = UUID()
        cache.store(blank(), forOpID: expensiveID)
        cache.store(blank(), forOpID: cheapID)
        XCTAssertEqual(cache.count, 2)
        XCTAssertNotNil(cache.image(forOpID: expensiveID))

        // After undoing the expensive op, retain only what's still on the stack.
        cache.retainOnly(opIDs: [cheapID])
        XCTAssertNil(cache.image(forOpID: expensiveID))
        XCTAssertNotNil(cache.image(forOpID: cheapID))
        XCTAssertEqual(cache.count, 1)
    }

    func test_checkpointCache_burnClearsAll() {
        let cache = EditCheckpointCache()
        cache.store(blank(), forOpID: UUID())
        cache.store(blank(), forOpID: UUID())
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
    }

    func test_expensiveFlag_onlyRemoval() {
        XCTAssertTrue(EditOp.removal(id: UUID(), faceID: UUID()).isExpensive)
        XCTAssertFalse(EditOp.doF(id: UUID(), enabled: true).isExpensive)
        XCTAssertFalse(EditOp.style(id: UUID(), styleToken: "mosaic.square",
                                     previousStyleToken: nil).isExpensive)
        XCTAssertFalse(EditOp.focusStroke(id: UUID(), brush: PersonBrushMask(),
                                           previous: nil).isExpensive)
    }

    // MARK: - two-phase undo (peek then commit) — fail-closed + checkpoint survives restore

    @MainActor
    func test_peekUndo_exposesCheckpoint_withoutEvicting() throws {
        let store = PhotoEditHistoryStore()
        let photoID = UUID()
        let opID = UUID()
        let pre = blank(8)
        var persisted: [EditOp] = []
        try store.append(.removal(id: opID, faceID: UUID()), for: photoID,
                         checkpointRender: pre, persist: { _, ops in persisted = ops })
        let peeked = store.peekUndo(for: photoID)
        XCTAssertEqual(peeked?.op.id, opID)
        XCTAssertNotNil(peeked?.checkpoint)
        // Still available after peek — commit has not run yet.
        XCTAssertNotNil(store.checkpoint(for: photoID, opID: opID))
        XCTAssertEqual(store.depth(for: photoID), 1)
        XCTAssertEqual(persisted.count, 1)
    }

    @MainActor
    func test_commitUndo_afterPeek_evictsCheckpoint_andTruncates() throws {
        let store = PhotoEditHistoryStore()
        let photoID = UUID()
        let opID = UUID()
        var persisted: [EditOp] = []
        try store.append(.removal(id: opID, faceID: UUID()), for: photoID,
                         checkpointRender: blank(8), persist: { _, ops in persisted = ops })
        _ = store.peekUndo(for: photoID)
        let popped = try store.commitUndo(photoID: photoID, persist: { _, ops in persisted = ops })
        XCTAssertEqual(popped?.id, opID)
        XCTAssertEqual(store.depth(for: photoID), 0)
        XCTAssertNil(store.checkpoint(for: photoID, opID: opID))
        XCTAssertTrue(persisted.isEmpty)
    }

    @MainActor
    func test_peekWithoutCommit_leavesStackIntact() throws {
        // Simulates a failed inverse: caller peeks, restore fails, never commits.
        let store = PhotoEditHistoryStore()
        let photoID = UUID()
        try store.append(.doF(id: UUID(), enabled: true), for: photoID,
                         persist: { _, _ in })
        XCTAssertNotNil(store.peekUndo(for: photoID))
        XCTAssertEqual(store.depth(for: photoID), 1)
        XCTAssertNotNil(store.peekUndo(for: photoID))
    }
}
