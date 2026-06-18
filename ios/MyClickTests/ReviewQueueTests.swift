// MyClickTests/ReviewQueueTests.swift
import XCTest
import CoreGraphics
@testable import MyClick
import RecognitionKit

private final class FakeSaver: PhotoSaving {
    var saved: [CGImage] = []
    func save(_ image: CGImage) async throws { saved.append(image) }
}
private struct ThrowingSaver: PhotoSaving {
    struct Boom: Error {}
    func save(_ image: CGImage) async throws { throw Boom() }
}
private struct PassThroughObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? { image }
}
private struct FailingObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? { nil }   // render failure
}
private struct NoFaceDetector: FaceDetecting {
    func detectFaces(in image: CGImage) throws -> [FaceBox] { [] }
}
private struct NoBodyDetector: HumanBodyDetecting {
    func detectBodies(in image: CGImage) -> [CGRect] { [] }
}

@MainActor
final class ReviewQueueTests: XCTestCase {
    private func solid() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }
    private func item() -> ReviewItem {
        ReviewItem(id: UUID(), original: solid(),
                   faces: [ReviewFace(rect: CGRect(x: 0, y: 0, width: 2, height: 2), isMatch: false, isHidden: true)])
    }

    func test_enqueue_increasesCount() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item()); q.enqueue(item())
        XCTAssertEqual(q.count, 2)
        XCTAssertNotNil(q.current)
        XCTAssertEqual(q.currentIndex, 0)
    }

    func test_save_writesObscuredAndRemovesCurrent() async {
        let saver = FakeSaver()
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: saver)
        q.enqueue(item())
        let ok = await q.save()
        XCTAssertTrue(ok, "a successful write reports true")
        XCTAssertEqual(saver.saved.count, 1)
        XCTAssertEqual(q.count, 0)
        XCTAssertEqual(q.currentIndex, 0)
        XCTAssertNil(q.lastError)
    }

    func test_save_onWriteThrow_returnsFalse_keepsItem_setsError() async {
        // A Photos write failure must report false, leave the item in the tray (so the view does not
        // advance the counter or animate it away), and set lastError for the screen to surface (FIX 6).
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: ThrowingSaver())
        q.enqueue(item())
        let ok = await q.save()
        XCTAssertFalse(ok, "a failed write reports false")
        XCTAssertEqual(q.count, 1, "the item stays in the tray on failure")
        XCTAssertNotNil(q.lastError, "the failure is surfaced via lastError")
    }

    func test_save_onRenderFailure_returnsFalse_keepsItem_setsError() async {
        // If the obscured render fails, nothing can be written: report false, keep the item, set the
        // error (FIX 6). A nil-returning obscurer simulates a render failure.
        let q = ReviewQueue(obscurer: FailingObscurer(), saver: FakeSaver())
        q.enqueue(item())
        let ok = await q.save()
        XCTAssertFalse(ok, "a render failure reports false")
        XCTAssertEqual(q.count, 1, "the item stays in the tray on a render failure")
        XCTAssertNotNil(q.lastError)
    }

    func test_discard_removesWithoutSaving_andUndoRestores() async {
        let saver = FakeSaver()
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: saver)
        let it = item(); q.enqueue(it)
        q.discard()
        XCTAssertEqual(q.count, 0)
        XCTAssertEqual(saver.saved.count, 0)
        await q.undo()
        XCTAssertEqual(q.count, 1)
        XCTAssertEqual(q.current?.id, it.id)
    }

    func test_skip_movesToBack() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let a = item(); let b = item(); q.enqueue(a); q.enqueue(b)
        q.skip()
        XCTAssertEqual(q.current?.id, b.id)   // a went to the back; index 0 now points at b
        XCTAssertEqual(q.count, 2)
        XCTAssertEqual(q.currentIndex, 0)
    }

    func test_toggleFace_flipsHiddenOnCurrent() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item())
        XCTAssertEqual(q.current?.hiddenCount, 1)
        q.toggleFace(0)
        XCTAssertEqual(q.current?.hiddenCount, 0)
    }

    // MARK: - manual face capture (step F)

    func test_addManualFace_appendsHiddenManualFaceToCurrent() {
        // Tier 3 fake (no detectors find anything) -> a default ellipse is added.
        let mc = ManualFaceCapture(faceDetector: NoFaceDetector(), bodyDetector: NoBodyDetector())
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(), manualCapture: mc)
        q.enqueue(item())
        let before = q.current!.faces.count
        q.addManualFace(atImagePoint: CGPoint(x: 2, y: 2))
        XCTAssertEqual(q.current?.faces.count, before + 1)
        let added = q.current!.faces.last!
        XCTAssertEqual(added.source, .manual)
        XCTAssertTrue(added.isHidden)
        XCTAssertFalse(added.isMatch)
        XCTAssertEqual(added.shape, .ellipse)
        XCTAssertEqual(q.current?.hiddenCount, before + 1)   // it is in the blur set
    }

    func test_addManualFace_returnsNewFaceId_forAutoSelect() {
        // Issue D: a created blur is born SELECTED, so addManualFace returns the new face's id for the
        // view to set as selectedManualFaceId (3-handle toolbar shows immediately, no second tap).
        let mc = ManualFaceCapture(faceDetector: NoFaceDetector(), bodyDetector: NoBodyDetector())
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(), manualCapture: mc)
        q.enqueue(item())
        let returnedId = q.addManualFace(atImagePoint: CGPoint(x: 2, y: 2))
        XCTAssertNotNil(returnedId)
        XCTAssertEqual(returnedId, q.current?.faces.last?.id, "returns the id of the face it just added")
    }

    func test_addManualFace_returnsNil_whenNoCurrentItem() {
        // No item in the tray: nothing is added, so there is no id to auto-select.
        let mc = ManualFaceCapture(faceDetector: NoFaceDetector(), bodyDetector: NoBodyDetector())
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(), manualCapture: mc)
        XCTAssertNil(q.addManualFace(atImagePoint: CGPoint(x: 2, y: 2)))
    }

    func test_updateManualFace_movesRectById() {
        let mc = ManualFaceCapture(faceDetector: NoFaceDetector(), bodyDetector: NoBodyDetector())
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(), manualCapture: mc)
        q.enqueue(item())
        q.addManualFace(atImagePoint: CGPoint(x: 2, y: 2))
        let id = q.current!.faces.last!.id
        let newRect = CGRect(x: 1, y: 1, width: 3, height: 3)
        q.updateManualFace(id: id, rect: newRect)
        XCTAssertEqual(q.current?.faces.last?.rect, newRect)
    }

    func test_updateManualFace_ignoresDetectedFaces() {
        // The seeded face is .detected; updateManualFace must not move it (only manual faces adjust).
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item())
        let detected = q.current!.faces.first!
        q.updateManualFace(id: detected.id, rect: CGRect(x: 99, y: 99, width: 1, height: 1))
        XCTAssertEqual(q.current?.faces.first?.rect, detected.rect)   // unchanged
    }

    func test_undoAfterSave_isNoop() async {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item())
        await q.save()
        await q.undo()
        XCTAssertEqual(q.count, 0)   // save is not undoable in v1
    }

    // MARK: current-index model (CHANGE 2)

    func test_jumpTo_setsCurrentIndex() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let a = item(); let b = item(); let c = item()
        q.enqueue(a); q.enqueue(b); q.enqueue(c)
        q.jumpTo(2)
        XCTAssertEqual(q.currentIndex, 2)
        XCTAssertEqual(q.current?.id, c.id)
    }

    func test_jumpTo_clampsAboveRange() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item()); q.enqueue(item())
        q.jumpTo(99)
        XCTAssertEqual(q.currentIndex, 1)   // clamped to count-1
    }

    func test_jumpTo_clampsBelowRange() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item()); q.enqueue(item())
        q.jumpTo(-5)
        XCTAssertEqual(q.currentIndex, 0)   // clamped to 0
    }

    func test_jumpTo_doesNotReorder() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let a = item(); let b = item(); let c = item()
        q.enqueue(a); q.enqueue(b); q.enqueue(c)
        q.jumpTo(2)
        XCTAssertEqual(q.items.map(\.id), [a.id, b.id, c.id])   // tray order unchanged
    }

    func test_save_actsOnJumpedToIndex_andClamps() async {
        let saver = FakeSaver()
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: saver)
        let a = item(); let b = item(); let c = item()
        q.enqueue(a); q.enqueue(b); q.enqueue(c)
        q.jumpTo(1)            // point at b
        await q.save()         // saves b
        XCTAssertEqual(saver.saved.count, 1)
        XCTAssertEqual(q.items.map(\.id), [a.id, c.id])   // b removed, no reorder of the rest
        XCTAssertEqual(q.currentIndex, 1)                 // still valid; now points at c
        XCTAssertEqual(q.current?.id, c.id)
    }

    func test_discard_actsOnJumpedToIndex_andClampsAtEnd() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let a = item(); let b = item(); let c = item()
        q.enqueue(a); q.enqueue(b); q.enqueue(c)
        q.jumpTo(2)            // point at the last item
        q.discard()            // discards c
        XCTAssertEqual(q.items.map(\.id), [a.id, b.id])
        XCTAssertEqual(q.currentIndex, 1)   // clamped from 2 -> 1 (now points at b)
        XCTAssertEqual(q.current?.id, b.id)
    }

    func test_skip_atJumpedToIndex_keepsIndex_pointsAtNext() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let a = item(); let b = item(); let c = item()
        q.enqueue(a); q.enqueue(b); q.enqueue(c)
        q.jumpTo(1)            // point at b
        q.skip()              // b -> back; index 1 now points at c
        XCTAssertEqual(q.items.map(\.id), [a.id, c.id, b.id])
        XCTAssertEqual(q.currentIndex, 1)
        XCTAssertEqual(q.current?.id, c.id)
    }

    // MARK: canUndo observable (CHANGE 2)

    func test_canUndo_falseInitially() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item())
        XCTAssertFalse(q.canUndo)
    }

    func test_canUndo_trueAfterDiscard() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item())
        q.discard()
        XCTAssertTrue(q.canUndo)
    }

    func test_canUndo_trueAfterSkip() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item()); q.enqueue(item())
        q.skip()
        XCTAssertTrue(q.canUndo)
    }

    func test_canUndo_falseAfterSave() async {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item())
        await q.save()
        XCTAssertFalse(q.canUndo, "a save is not undoable")
    }

    func test_canUndo_falseAfterUndoConsumesIt() async {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item())
        q.discard()
        XCTAssertTrue(q.canUndo)
        await q.undo()
        XCTAssertFalse(q.canUndo, "the restorable card was consumed by the undo")
    }

    func test_canUndo_falseAfterSaveFollowingADiscard() async {
        // A discard makes undo available; a subsequent successful save (of another card) clears it,
        // because a save is not undoable and must not leave a stale undo target.
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item()); q.enqueue(item())
        q.discard()
        XCTAssertTrue(q.canUndo)
        await q.save()
        XCTAssertFalse(q.canUndo)
    }

    func test_discardAtIndex_undoRestoresAtIndex() async {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let a = item(); let b = item(); let c = item()
        q.enqueue(a); q.enqueue(b); q.enqueue(c)
        q.jumpTo(1)            // point at b
        q.discard()            // remove b; index clamps to 1 (points at c)
        XCTAssertEqual(q.items.map(\.id), [a.id, c.id])
        await q.undo()         // restore b at currentIndex (1)
        XCTAssertEqual(q.items.map(\.id), [a.id, b.id, c.id])
        XCTAssertEqual(q.currentIndex, 1)
        XCTAssertEqual(q.current?.id, b.id)
    }

    func test_skipAtIndex_undoRestoresAtCurrentIndex() async {
        // Skip moves a card to the back; undo must pull it back FROM the back to the current index.
        // This exercises the "skipped" branch of undo(), which locates the item by id in the array
        // rather than trusting a stale index.
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let a = item(); let b = item(); let c = item()
        q.enqueue(a); q.enqueue(b); q.enqueue(c)
        q.jumpTo(1)            // point at b
        q.skip()               // b -> back: [a, c, b]; index 1 now points at c
        XCTAssertEqual(q.items.map(\.id), [a.id, c.id, b.id])
        XCTAssertEqual(q.current?.id, c.id)
        XCTAssertTrue(q.canUndo)
        await q.undo()         // b must be pulled FROM the back to currentIndex (1)
        XCTAssertEqual(q.items.map(\.id), [a.id, b.id, c.id])
        XCTAssertEqual(q.currentIndex, 1)
        XCTAssertEqual(q.current?.id, b.id)
        XCTAssertFalse(q.canUndo, "undo stack consumed")
    }
}
