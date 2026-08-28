// MyClickTests/ReviewQueueTests.swift
import XCTest
import CoreGraphics
@testable import MyClick
import RecognitionKit

private final class FakeSaver: PhotoSaving {
    var saved: [CGImage] = []
    private(set) var lastStamp: ProvenanceStamp?
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws { saved.append(image); lastStamp = stamp }
}
private struct ThrowingSaver: PhotoSaving {
    struct Boom: Error {}
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws { throw Boom() }
}
private struct PassThroughObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
}
private struct FailingObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { nil }   // render failure
}
private struct NoFaceDetector: FaceDetecting {
    func detectFaces(in image: CGImage) throws -> [FaceBox] { [] }
}
private struct NoBodyDetector: HumanBodyDetecting {
    func detectBodies(in image: CGImage) -> [CGRect] { [] }
}
/// A fake correction that returns a pre-set outcome and records what it was asked to teach (slice d2),
/// so the queue's identify wiring is testable without Vision/CoreML.
private final class FakeCorrection: FaceCorrecting {
    var outcome: CorrectionService.TeachOutcome
    private(set) var taughtPersonID: UUID?
    private(set) var taughtCount = 0
    init(_ outcome: CorrectionService.TeachOutcome) { self.outcome = outcome }
    func teach(personID: UUID, faceRect: CGRect, in original: CGImage) -> CorrectionService.TeachOutcome {
        taughtPersonID = personID; taughtCount += 1; return outcome
    }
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

    func test_fallbackSave_stampsWithCaptureMode_countsFromItem_andLiveClickIDs() async throws {
        // DEGRADED fallback (the encrypted pocket couldn't open): the save never went through the pocket,
        // so there is no persisted mode/clickRefs to read. It must still stamp best-effort — mode .capture
        // (this path only runs for a live capture), counts from the in-memory item's final face set, and
        // Click ids from the live recognition context mirrored onto the queue. The stamp lands on the saver.
        let saver = FakeSaver()
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: saver)
        let click = UUID()
        q.contributingClickIDs = [click]
        let kept = ReviewFace(rect: CGRect(x: 0, y: 0, width: 2, height: 2), isMatch: true, isHidden: false)
        let hidden = ReviewFace(rect: CGRect(x: 2, y: 2, width: 2, height: 2), isMatch: false, isHidden: true)
        q.enqueue(ReviewItem(id: UUID(), original: solid(), faces: [kept, hidden]))
        let ok = await q.save()
        XCTAssertTrue(ok)
        let stamp = try XCTUnwrap(saver.lastStamp, "the fallback save passes a best-effort stamp (not nil)")
        XCTAssertEqual(stamp.mode, .capture)
        XCTAssertEqual(stamp.kept, 1)
        XCTAssertEqual(stamp.obscured, 1)
        XCTAssertEqual(stamp.clickIDs, [click])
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

    // MARK: - asynchronous capture pipeline (issue #40)

    func test_enqueuePlaceholder_addsProcessingCard_countBumps() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let id = UUID()
        q.enqueuePlaceholder(id: id, original: solid())
        XCTAssertEqual(q.count, 1, "the placeholder lands in the tray immediately")
        XCTAssertEqual(q.current?.id, id)
        XCTAssertEqual(q.current?.status, .processing)
        XCTAssertTrue(q.current?.faces.isEmpty ?? false, "a placeholder carries no decided faces yet")
    }

    func test_resolve_turnsPlaceholderIntoReadyItem_byId() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let id = UUID()
        q.enqueuePlaceholder(id: id, original: solid())
        // The finished item the deferred obscure pass produced (note: same id).
        let finished = ReviewItem(id: id, original: solid(),
                                  faces: [ReviewFace(rect: CGRect(x: 0, y: 0, width: 2, height: 2),
                                                     isMatch: false, isHidden: true)])
        q.resolve(id: id, with: finished)
        XCTAssertEqual(q.count, 1, "resolve replaces in place — no extra card")
        XCTAssertEqual(q.current?.status, .ready, "the resolved card is ready to render/save")
        XCTAssertEqual(q.current?.faces.count, 1, "the decided faces are now present")
    }

    func test_resolve_isNoop_ifPlaceholderWasDiscardedMeanwhile() {
        // The photographer discards the placeholder while it processes; the late resolve must not
        // resurrect it. Fail-closed + idempotent: a resolve for a missing id does nothing.
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let id = UUID()
        q.enqueuePlaceholder(id: id, original: solid())
        q.discard()
        XCTAssertEqual(q.count, 0)
        q.resolve(id: id, with: ReviewItem(id: id, original: solid(), faces: []))
        XCTAssertEqual(q.count, 0, "a resolve for a discarded placeholder is a no-op")
    }

    func test_markFailed_setsFailedStatus_andReleasesOriginal() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let id = UUID()
        q.enqueuePlaceholder(id: id, original: solid())
        q.markFailed(id: id)
        XCTAssertEqual(q.current?.status, .failed)
        XCTAssertNil(q.current?.original, "an unobscurable frame is released, never held")
        XCTAssertEqual(q.count, 1, "the failed card is HELD in the tray (fail-loud, never a silent drop)")
    }

    func test_obscured_returnsNil_forProcessingPlaceholder_failClosed() {
        // FAIL-CLOSED: a placeholder has no safe render — the raw original must NEVER reach the screen
        // before the obscure pass has decided the faces. A pass-through obscurer would return the raw
        // image if it were ever called; the status guard means it is not.
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueuePlaceholder(id: UUID(), original: solid())
        XCTAssertNil(q.obscured(q.current!), "a processing placeholder produces no obscured render")
    }

    func test_obscured_returnsNil_forFailedCard_failClosed() {
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let id = UUID()
        q.enqueuePlaceholder(id: id, original: solid())
        q.markFailed(id: id)
        XCTAssertNil(q.obscured(q.current!), "a failed card produces no obscured render")
    }

    func test_save_refusesProcessingPlaceholder_failClosed() async {
        // FAIL-CLOSED: you cannot save a photo whose faces have not been decided. The save must refuse,
        // write nothing, keep the placeholder in the tray, and surface a message.
        let saver = FakeSaver()
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: saver)
        q.enqueuePlaceholder(id: UUID(), original: solid())
        let ok = await q.save()
        XCTAssertFalse(ok, "a processing placeholder is not saveable")
        XCTAssertEqual(saver.saved.count, 0, "nothing unobscured is ever written")
        XCTAssertEqual(q.count, 1, "the placeholder stays in the tray")
        XCTAssertNotNil(q.lastError)
    }

    func test_save_refusesFailedCard_failClosed() async {
        let saver = FakeSaver()
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: saver)
        let id = UUID()
        q.enqueuePlaceholder(id: id, original: solid())
        q.markFailed(id: id)
        let ok = await q.save()
        XCTAssertFalse(ok, "a failed card is not saveable")
        XCTAssertEqual(saver.saved.count, 0, "a failed pass never leaks")
        XCTAssertEqual(q.count, 1, "the failed card is held for the user to discard / retake")
    }

    func test_toggleFace_isNoop_onProcessingPlaceholder() {
        // A placeholder has no decided faces to toggle; the guard makes this a safe no-op.
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueuePlaceholder(id: UUID(), original: solid())
        q.toggleFace(0)   // must not crash / must not change anything
        XCTAssertTrue(q.current?.faces.isEmpty ?? false)
    }

    func test_addManualFace_isNoop_onProcessingPlaceholder() {
        // No held, decided card to reverse-detect against: addManualFace returns nil and adds nothing.
        let mc = ManualFaceCapture(faceDetector: NoFaceDetector(), bodyDetector: NoBodyDetector())
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(), manualCapture: mc)
        q.enqueuePlaceholder(id: UUID(), original: solid())
        XCTAssertNil(q.addManualFace(atImagePoint: CGPoint(x: 2, y: 2)))
        XCTAssertTrue(q.current?.faces.isEmpty ?? false)
    }

    func test_placeholder_resolvesWhileOnAnotherCard_currentIndexUnchanged() {
        // The photographer is reviewing card 0 when a background pass resolves a placeholder at index 1.
        // The resolve must not yank the current index off the card they are reviewing.
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let a = item()                       // a ready card, index 0
        q.enqueue(a)
        let pid = UUID()
        q.enqueuePlaceholder(id: pid, original: solid())   // index 1
        XCTAssertEqual(q.currentIndex, 0)
        q.resolve(id: pid, with: ReviewItem(id: pid, original: solid(), faces: []))
        XCTAssertEqual(q.currentIndex, 0, "resolving a back-of-tray placeholder leaves the focus put")
        XCTAssertEqual(q.items[1].status, .ready)
    }

    // MARK: - "Who is this?" correction (slice d2, PROTOCOL §4.7)

    private let alice = (id: UUID(), name: "Alice")

    /// A card with one OBSCURED stranger face (the wrongly-blurred face the user identifies).
    private func strangerItem() -> ReviewItem {
        ReviewItem(id: UUID(), original: solid(),
                   faces: [ReviewFace(rect: CGRect(x: 0, y: 0, width: 2, height: 2), isMatch: false, isHidden: true)])
    }

    func test_rosterMembers_offersExistingMembers_only() {
        // The picker source is the live roster snapshot — existing people only, never an "add new" entry.
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(),
                            correction: FakeCorrection(.taught),
                            rosterMembers: { [self.alice] })
        XCTAssertEqual(q.rosterMembers().map(\.id), [alice.id])
        XCTAssertEqual(q.rosterMembers().map(\.name), ["Alice"])
    }

    func test_identify_unblursAndTeaches_onSuccess() {
        let correction = FakeCorrection(.taught)
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(),
                            correction: correction, rosterMembers: { [self.alice] })
        q.enqueue(strangerItem())
        let faceId = q.current!.faces.first!.id
        XCTAssertEqual(q.current?.hiddenCount, 1)

        let outcome = q.identify(faceID: faceId, asPersonID: alice.id)

        XCTAssertEqual(outcome, .taughtAndUnblurred)
        // Un-blurred AND re-labelled as the named member (so the caption reads it and the obscure drops it).
        let face = q.current!.faces.first!
        XCTAssertFalse(face.isHidden, "the identified face is un-blurred in this photo")
        XCTAssertTrue(face.isMatch, "it is now a recognised member")
        XCTAssertEqual(face.name, "Alice", "the member name is stamped for the review caption")
        XCTAssertEqual(face.personID, alice.id,
                       "the ROSTER PERSON ID is stamped too (build-1518 lens ledger fix) — without it the "
                       + "publish/distribute path fail-closed obscures the identified member in every shared copy")
        XCTAssertEqual(q.current?.hiddenCount, 0, "it left the blur set")
        XCTAssertEqual(correction.taughtPersonID, alice.id, "the profile is taught for the SELECTED member")
    }

    func test_identify_unblursButReportsNote_whenCropTooPoor() {
        // The gate-refusal split (§4.7): the face still un-blurs here, but the profile is NOT taught and the
        // caller is told so (never silently swallowed).
        let correction = FakeCorrection(.tooPoorToLearn)
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(),
                            correction: correction, rosterMembers: { [self.alice] })
        q.enqueue(strangerItem())
        let faceId = q.current!.faces.first!.id

        let outcome = q.identify(faceID: faceId, asPersonID: alice.id)

        XCTAssertEqual(outcome, .unblurredOnly(name: "Alice"), "the un-blur stands; the note carries the name")
        XCTAssertFalse(q.current!.faces.first!.isHidden, "still un-blurred even when too poor to teach")
        XCTAssertTrue(q.current!.faces.first!.isMatch)
    }

    func test_identify_tooSmallToLearn_unblursButReportsItsOwnOutcome() {
        // G10 — the service's identification-floor refusal maps to a SEPARATE outcome from the too-poor
        // one, so the view can say "too far away", never "too blurry". Un-blur behaviour mirrors
        // `.tooPoorToLearn`: the proximity confirm passed and identity is the user's assertion.
        let correction = FakeCorrection(.tooSmallToLearn)
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(),
                            correction: correction, rosterMembers: { [self.alice] })
        q.enqueue(strangerItem())
        let faceId = q.current!.faces.first!.id

        let outcome = q.identify(faceID: faceId, asPersonID: alice.id)

        XCTAssertEqual(outcome, .unblurredOnlyTooSmall(name: "Alice"),
                       "the too-far refusal must not collapse into the too-blurry one")
        XCTAssertFalse(q.current!.faces.first!.isHidden, "still un-blurred — nothing was learned")
        XCTAssertTrue(q.current!.faces.first!.isMatch)
    }

    func test_identify_unknownPerson_stillUnblurs_reportsOutcome() {
        // Should never occur (the picker only offers existing members), but if the core's never-mint guard
        // fires we still un-blur and report it (fail-loud, no crash, no silent swallow).
        let correction = FakeCorrection(.unknownPerson)
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(),
                            correction: correction, rosterMembers: { [self.alice] })
        q.enqueue(strangerItem())
        let faceId = q.current!.faces.first!.id

        let outcome = q.identify(faceID: faceId, asPersonID: alice.id)

        XCTAssertEqual(outcome, .unblurredOnly(name: "Alice"))
        XCTAssertFalse(q.current!.faces.first!.isHidden)
    }

    func test_identify_notConfirmed_keepsBlur_teachesNothing() {
        // PROXIMITY GUARD (spec §14): when reverse-detection cannot confirm the face under the finger,
        // NOTHING is taught and NOTHING is un-blurred — a tap can never silently reveal (or teach) a
        // different face than the one the user indicated. The honest refusal carries the name for the copy.
        let correction = FakeCorrection(.faceNotConfirmed)
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(),
                            correction: correction, rosterMembers: { [self.alice] })
        q.enqueue(strangerItem())
        let faceId = q.current!.faces.first!.id

        let outcome = q.identify(faceID: faceId, asPersonID: alice.id)

        XCTAssertEqual(outcome, .notConfirmed(name: "Alice"))
        let face = q.current!.faces.first!
        XCTAssertTrue(face.isHidden, "an unconfirmed face STAYS blurred (fail-closed)")
        XCTAssertFalse(face.isMatch, "it was not re-labelled as a recognised member")
        XCTAssertEqual(face.name, "", "no name is stamped on a face we could not confirm")
        XCTAssertEqual(q.current?.hiddenCount, 1, "the face never left the blur set")
    }

    func test_identify_storageFailed_stillUnblurs_reportsStorageNotQuality() {
        // HONEST FAILURE (spec §14): a write failure un-blurs here (identity is the user's assertion) but
        // surfaces as a STORAGE failure — never dressed up as a quality refusal.
        let correction = FakeCorrection(.storageFailed)
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(),
                            correction: correction, rosterMembers: { [self.alice] })
        q.enqueue(strangerItem())
        let faceId = q.current!.faces.first!.id

        let outcome = q.identify(faceID: faceId, asPersonID: alice.id)

        XCTAssertEqual(outcome, .storageFailed(name: "Alice"), "storage is reported as storage")
        XCTAssertFalse(q.current!.faces.first!.isHidden, "the un-blur stands — the photo is the user's call")
        XCTAssertTrue(q.current!.faces.first!.isMatch)
    }

    func test_identify_noop_whenNoCorrectionWired() {
        // No correction collaborator: identify does nothing and the face stays obscured (the default
        // construction site is unchanged).
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(strangerItem())
        let faceId = q.current!.faces.first!.id
        XCTAssertEqual(q.identify(faceID: faceId, asPersonID: alice.id), .noop)
        XCTAssertTrue(q.current!.faces.first!.isHidden, "nothing changed without a correction collaborator")
    }

    func test_identify_noop_forUnknownFaceId() {
        let correction = FakeCorrection(.taught)
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(),
                            correction: correction, rosterMembers: { [self.alice] })
        q.enqueue(strangerItem())
        XCTAssertEqual(q.identify(faceID: UUID(), asPersonID: alice.id), .noop)
        XCTAssertEqual(correction.taughtCount, 0, "an unknown face id never reaches the teach path")
    }

    func test_identify_noop_onProcessingPlaceholder() {
        // A placeholder has no held, decided card to correct against: identify is a guarded no-op.
        let correction = FakeCorrection(.taught)
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver(),
                            correction: correction, rosterMembers: { [self.alice] })
        q.enqueuePlaceholder(id: UUID(), original: solid())
        XCTAssertEqual(q.identify(faceID: UUID(), asPersonID: alice.id), .noop)
        XCTAssertEqual(correction.taughtCount, 0)
    }

    // MARK: - releaseOriginal (burst-memory leak fix: drop the tray decode after pocket-persist succeeds)

    func test_releaseOriginal_nullsOriginal_keepsReadyAndFaces_andCounts() {
        // Once a `.ready` capture is durably in the pocket, the tray's in-RAM decoded original is
        // redundant and is released — but the item stays `.ready`, keeps its decided faces, and the
        // ring/badge counts (count + readyCount) must NOT change (only the ~48 MB decode is freed).
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let id = UUID()
        let ready = ReviewItem(id: id, original: solid(),
                               faces: [ReviewFace(rect: CGRect(x: 0, y: 0, width: 2, height: 2),
                                                  isMatch: false, isHidden: true)])
        q.enqueue(ready)
        let countBefore = q.count, readyBefore = q.readyCount
        q.releaseOriginal(id: id)
        XCTAssertNil(q.current?.original, "the decoded original is dropped once the pocket has the frame")
        XCTAssertEqual(q.current?.status, .ready, "the card stays ready — still a counted, saveable card")
        XCTAssertEqual(q.current?.faces.count, 1, "the decided faces are kept")
        XCTAssertEqual(q.count, countBefore, "releasing the original does not change the tray size")
        XCTAssertEqual(q.readyCount, readyBefore, "the ready ring/badge count is unaffected")
    }

    func test_releaseOriginal_preservesRecognitionUnavailableBanner() {
        // The "recognition was wholly unavailable" banner flag must survive the release (it drives a
        // review-screen banner; it is not recoverable from the pocket).
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let id = UUID()
        var ready = ReviewItem(id: id, original: solid(), faces: [])
        ready.recognitionUnavailable = true
        q.enqueue(ready)
        q.releaseOriginal(id: id)
        XCTAssertEqual(q.current?.recognitionUnavailable, true, "the banner state is preserved across release")
    }

    func test_releaseOriginal_isNoop_forAbsentId() {
        // Idempotent + fail-closed: a release for an id not in the tray does nothing (no crash, no
        // mutation). This covers the case where the card was discarded before the pocket write returned.
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        q.enqueue(item())
        let countBefore = q.count
        q.releaseOriginal(id: UUID())   // a different, absent id
        XCTAssertEqual(q.count, countBefore)
        XCTAssertNotNil(q.current?.original, "an unrelated card's original is untouched")
    }

    func test_releaseOriginal_isNoop_forNonReadyCard() {
        // Only a `.ready` card is ever released (the success path's persist-succeeded call). A
        // `.processing` placeholder keeps its original for the eventual resolve; release must skip it.
        let q = ReviewQueue(obscurer: PassThroughObscurer(), saver: FakeSaver())
        let id = UUID()
        q.enqueuePlaceholder(id: id, original: solid())
        q.releaseOriginal(id: id)
        XCTAssertEqual(q.current?.status, .processing)
        XCTAssertNotNil(q.current?.original, "a processing placeholder keeps its original for the resolve")
    }
}
