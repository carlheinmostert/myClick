import XCTest
@testable import MyClick

@MainActor
final class RemovalFlowControllerTests: XCTestCase {

    // MARK: - the select decision (spec c) — v2: NO zoom gate (change h)

    func testTapOnStrangerSelectsAtAnyZoom() {
        // v2 change h: a whole-body target is tappable at any zoom, so a tap on a stranger selects DIRECTLY —
        // there is no zoom step and no `.zoomIn` outcome anymore.
        let id = UUID()
        XCTAssertEqual(RemovalFlowController.tapOutcome(strangerUnderTap: id), .select(id))
    }

    func testTapOnClearPictureIgnores() {
        XCTAssertEqual(RemovalFlowController.tapOutcome(strangerUnderTap: nil), .ignore)
    }

    // MARK: - confirm bar centring (spec i) — the centred, modal-weight card

    func testConfirmBarIsCentredInRegion() {
        // v2 change i: the confirm affordance is anchored at the CENTRE of the frame region (not the bottom
        // corner), so it reads as a deliberate modal decision.
        let region = CGRect(x: 20, y: 100, width: 360, height: 720)
        let centre = RemovalFlowController.confirmBarCenter(in: region)
        XCTAssertEqual(centre.x, region.midX, accuracy: 0.0001)
        XCTAssertEqual(centre.y, region.midY, accuracy: 0.0001)
        // Explicitly NOT bottom-anchored (the old off-screen-bottom bug): the centre sits well above the region's
        // bottom edge.
        XCTAssertLessThan(centre.y, region.maxY - 100)
    }

    // MARK: - countdown maths (spec e)

    func testProgressDepletesFromOneToZero() {
        let total = RemovalFlowController.undoWindowSeconds
        XCTAssertEqual(RemovalFlowController.progress(elapsed: 0, total: total), 1, accuracy: 0.0001)
        XCTAssertEqual(RemovalFlowController.progress(elapsed: total / 2, total: total), 0.5, accuracy: 0.0001)
        XCTAssertEqual(RemovalFlowController.progress(elapsed: total, total: total), 0, accuracy: 0.0001)
    }

    func testProgressClampsBeyondTheWindow() {
        XCTAssertEqual(RemovalFlowController.progress(elapsed: -5, total: 10), 1, accuracy: 0.0001)
        XCTAssertEqual(RemovalFlowController.progress(elapsed: 999, total: 10), 0, accuracy: 0.0001)
        XCTAssertEqual(RemovalFlowController.progress(elapsed: 1, total: 0), 0, accuracy: 0.0001)
    }

    func testExpiryBoundary() {
        XCTAssertFalse(RemovalFlowController.isExpired(elapsed: 9.99, total: 10))
        XCTAssertTrue(RemovalFlowController.isExpired(elapsed: 10, total: 10))
        XCTAssertTrue(RemovalFlowController.isExpired(elapsed: 11, total: 10))
    }

    // MARK: - selection state (spec c)

    func testSelectAndCancel() {
        let sut = RemovalFlowController()
        XCTAssertFalse(sut.isSelecting)
        let id = UUID()
        sut.select(id)
        XCTAssertTrue(sut.isSelecting)
        XCTAssertEqual(sut.selectedFaceID, id)
        sut.cancelSelection()
        XCTAssertFalse(sut.isSelecting)
        XCTAssertNil(sut.selectedFaceID)
    }

    // MARK: - undo window state (spec d/e)

    func testArmUndoOpensWindowAndClearsSelection() {
        let sut = RemovalFlowController()
        let sel = UUID()
        sut.select(sel)
        let erased = UUID()
        sut.armUndo(for: erased, autostart: false)
        XCTAssertTrue(sut.isUndoAvailable)
        XCTAssertEqual(sut.undoFaceID, erased)
        XCTAssertEqual(sut.undoProgress, 1, accuracy: 0.0001)
        XCTAssertFalse(sut.isSelecting, "arming the undo window clears any live selection")
    }

    func testExpireClosesTheWindow() {
        let sut = RemovalFlowController()
        sut.armUndo(for: UUID(), autostart: false)
        sut.expireUndo()
        XCTAssertFalse(sut.isUndoAvailable)
        XCTAssertNil(sut.undoFaceID)
        XCTAssertEqual(sut.undoProgress, 0, accuracy: 0.0001)
    }

    func testReArmReplacesThePriorWindow() {
        let sut = RemovalFlowController()
        let first = UUID()
        let second = UUID()
        sut.armUndo(for: first, autostart: false)
        sut.armUndo(for: second, autostart: false)
        XCTAssertEqual(sut.undoFaceID, second, "a second removal re-arms the window on the new face")
        XCTAssertEqual(sut.undoProgress, 1, accuracy: 0.0001)
    }

    func testRequestUndoOnlyFiresWhileWindowOpen() {
        let sut = RemovalFlowController()
        sut.requestUndo()
        XCTAssertFalse(sut.undoRequested, "a toolbar undo with no open window is a no-op")
        sut.armUndo(for: UUID(), autostart: false)
        sut.requestUndo()
        XCTAssertTrue(sut.undoRequested, "with a window open the toolbar undo signals the editor")
    }

    func testClearUndoTearsDownWindowAndCommand() {
        let sut = RemovalFlowController()
        sut.armUndo(for: UUID(), autostart: false)
        sut.requestUndo()
        sut.clearUndo()
        XCTAssertFalse(sut.isUndoAvailable)
        XCTAssertFalse(sut.undoRequested)
        XCTAssertEqual(sut.undoProgress, 0, accuracy: 0.0001)
    }

    func testResetClearsEverything() {
        let sut = RemovalFlowController()
        sut.select(UUID())
        sut.armUndo(for: UUID(), autostart: false)
        sut.undoRequested = true
        sut.reset()
        XCTAssertFalse(sut.isSelecting)
        XCTAssertFalse(sut.isUndoAvailable)
        XCTAssertFalse(sut.undoRequested)
        XCTAssertEqual(sut.undoProgress, 0, accuracy: 0.0001)
    }
}
