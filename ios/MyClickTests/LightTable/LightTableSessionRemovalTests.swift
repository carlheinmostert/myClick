import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

@MainActor
final class LightTableSessionRemovalTests: XCTestCase {
    private var defaults: UserDefaults!
    private var storeDir: URL!
    private let key = InMemoryStoreKeyProvider()

    private final class RecordingObscurer: ImageObscuring {
        var lastBoxes: [CGRect] = []
        var callCount = 0
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            lastBoxes = boxes; callCount += 1; return image
        }
    }

    private final class SpyRemover: PersonRemoving {
        var result: RemovalOutcome
        var calls: [(target: CGRect, kept: [CGRect])] = []
        var maskCalls = 0
        init(result: RemovalOutcome) { self.result = result }
        func remove(targetFaceRect: CGRect, keptFaceRects: [CGRect], from image: CGImage) -> RemovalOutcome {
            calls.append((targetFaceRect, keptFaceRects)); return result
        }
        func remove(targetMask: CIImage, keptUnionMask: CIImage?, from image: CGImage) -> RemovalOutcome {
            maskCalls += 1; return result
        }
    }

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "LightTableSessionRemovalTests")
        defaults.removePersistentDomain(forName: "LightTableSessionRemovalTests")
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lt-removal-tests-\(UUID().uuidString)")
    }
    override func tearDown() {
        defaults.removePersistentDomain(forName: "LightTableSessionRemovalTests")
        try? FileManager.default.removeItem(at: storeDir)
        super.tearDown()
    }

    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private let keptRect = CGRect(x: 5, y: 5, width: 16, height: 16)
    private let strangerRect = CGRect(x: 30, y: 10, width: 14, height: 14)

    /// The stranger's STABLE face id. Seeded explicitly because `FaceBridge.face` mints a fresh UUID for any
    /// record whose `id` is nil (the legacy path), which would make a face id unusable across two reads.
    private let strangerFaceID = UUID()

    private func seedFrame(in store: EncryptedPocketStore) throws -> UUID {
        let img = blank(64)
        let kept = FaceRecord(rect: keptRect, isMatch: true, isHidden: false,
                              source: "detected", shape: "rect", name: "Mia")
        let stranger = FaceRecord(id: strangerFaceID, rect: strangerRect, isMatch: false, isHidden: true,
                                  source: "detected", shape: "rect")
        return try store.putUndecided(original: img, render: img, faces: [kept, stranger])
    }

    // MARK: - tool mode

    func test_removeMode_resetsOnSurfaceDeactivate() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let session = LightTableSession(store: store, defaults: defaults)
        session.removeMode = true
        session.setSurfaceActive(true)
        session.setSurfaceActive(false)
        XCTAssertFalse(session.removeMode, "removal mode must reset when the surface closes")
    }

    func test_removableStrangers_excludesKeptAndRemoved() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seedFrame(in: store)
        let session = LightTableSession(store: store, remover: SpyRemover(result: .removed(blank(64))),
                                        defaults: defaults)
        try session.load()
        let removable = session.removableStrangers(for: id)
        XCTAssertEqual(removable.count, 1)                 // the stranger only, not the kept subject
        XCTAssertEqual(removable.first?.rect, strangerRect)
    }

    // MARK: - gesture precedence (item 6)

    func test_editToolArmed_reflectsArmedBrushes_andGatesTheStripScroll() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let session = LightTableSession(store: store, defaults: defaults)
        XCTAssertFalse(session.editToolArmed, "idle: the strip scroll is live")
        session.removeBrushMode = true
        XCTAssertFalse(session.editToolArmed,
                       "remove brush alone must not freeze the strip — removeMode is also required")
        session.removeMode = true
        XCTAssertTrue(session.editToolArmed, "the removal erase brush arms the gate (strip scroll disabled)")
        session.removeBrushMode = false
        XCTAssertFalse(session.editToolArmed)
        session.dofBrushMode = true
        XCTAssertTrue(session.editToolArmed, "the DoF refine brush arms the gate too")
        session.dofBrushMode = false
        XCTAssertFalse(session.editToolArmed)
        // Manual-obscure is a TAP, not a drag — it must NOT gate the strip scroll.
        session.manualObscureMode = true
        XCTAssertFalse(session.editToolArmed, "manual-obscure (a tap) does not disable the strip scroll")
    }

    // MARK: - brush size (item 4)

    func test_brushRadiusFraction_defaultsFine_andClamps() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let session = LightTableSession(store: store, defaults: defaults)
        XCTAssertEqual(session.brushRadiusFraction, PersonBrushOverlay.defaultRadiusFraction, accuracy: 0.0001)
        // Below the floor clamps up.
        session.brushRadiusFraction = 0.0001
        XCTAssertEqual(session.brushRadiusFraction, PersonBrushOverlay.minRadiusFraction, accuracy: 0.0001)
        // Above the ceiling clamps down.
        session.brushRadiusFraction = 10
        XCTAssertEqual(session.brushRadiusFraction, PersonBrushOverlay.maxRadiusFraction, accuracy: 0.0001)
        // An in-range value is kept as-is.
        session.brushRadiusFraction = 0.04
        XCTAssertEqual(session.brushRadiusFraction, 0.04, accuracy: 0.0001)
    }

    // MARK: - the render router

    func test_router_inpaintsRemovedThenObscuresRest() throws {
        let obscurer = RecordingObscurer()
        let remover = SpyRemover(result: .removed(blank(64)))
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let session = LightTableSession(store: store, obscurer: obscurer, remover: remover, defaults: defaults)

        let removedStranger = ReviewFace(rect: strangerRect, isMatch: false, isHidden: false, isRemoved: true)
        let keptSubject = ReviewFace(rect: keptRect, isMatch: true, isHidden: false)
        let otherStranger = ReviewFace(rect: CGRect(x: 45, y: 45, width: 12, height: 12),
                                       isMatch: false, isHidden: true)

        let out = session.rerender(original: blank(64),
                                   faces: [removedStranger, keptSubject, otherStranger],
                                   style: .factoryDefault, for: UUID())
        XCTAssertNotNil(out)
        XCTAssertEqual(remover.calls.count, 1)                       // the removed stranger was inpainted
        XCTAssertEqual(remover.calls.first?.target, strangerRect)
        XCTAssertEqual(remover.calls.first?.kept, [keptRect])        // kept subject protected, removed excluded
        XCTAssertEqual(obscurer.lastBoxes, [otherStranger.rect])    // only the OTHER stranger is obscured
    }

    func test_router_traceErase_inpaintsTracedPersonThenObscuresRest() throws {
        // Brush-to-trace (v2): a traced UNDETECTED person is erased via the MASK entry, then the rest is obscured.
        let obscurer = RecordingObscurer()
        let remover = SpyRemover(result: .removed(blank(64)))
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let session = LightTableSession(store: store, obscurer: obscurer, remover: remover, defaults: defaults)
        let otherStranger = ReviewFace(rect: CGRect(x: 45, y: 45, width: 12, height: 12),
                                       isMatch: false, isHidden: true)
        let extent = CGRect(x: 0, y: 0, width: 64, height: 64)
        let mask = CIImage(color: .white).cropped(to: CGRect(x: 10, y: 10, width: 20, height: 20))
            .composited(over: CIImage(color: .black).cropped(to: extent)).cropped(to: extent)

        let out = session.rerender(original: blank(64), faces: [otherStranger], style: .factoryDefault,
                                   for: UUID(), traceErase: (mask, nil))
        XCTAssertNotNil(out)
        XCTAssertEqual(remover.maskCalls, 1, "the traced person was erased via the mask entry")
        XCTAssertEqual(obscurer.lastBoxes, [otherStranger.rect], "the remaining stranger is still obscured")
    }

    func test_router_traceErase_refusedFailsClosed() throws {
        let obscurer = RecordingObscurer()
        let remover = SpyRemover(result: .refused(reason: "entangled"))
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let session = LightTableSession(store: store, obscurer: obscurer, remover: remover, defaults: defaults)
        let extent = CGRect(x: 0, y: 0, width: 64, height: 64)
        let mask = CIImage(color: .white).cropped(to: extent)
        let out = session.rerender(original: blank(64), faces: [], style: .factoryDefault,
                                   for: UUID(), traceErase: (mask, nil))
        XCTAssertNil(out, "a refused traced erase fails the whole render closed")
        XCTAssertEqual(obscurer.callCount, 0, "obscuring never runs when the traced erase refuses")
    }

    func test_router_refusedRemovalFailsClosed() throws {
        let obscurer = RecordingObscurer()
        let remover = SpyRemover(result: .refused(reason: "entangled"))
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let session = LightTableSession(store: store, obscurer: obscurer, remover: remover, defaults: defaults)
        let removedStranger = ReviewFace(rect: strangerRect, isMatch: false, isHidden: false, isRemoved: true)
        let out = session.rerender(original: blank(64), faces: [removedStranger], style: .factoryDefault, for: UUID())
        XCTAssertNil(out, "a refused removal fails the whole render closed — the caller keeps the prior render")
        XCTAssertEqual(obscurer.callCount, 0, "obscuring never runs when a removal refuses")
    }

    // MARK: - confirmStripRemoval (fail-closed + persist)
    //
    // THE LIVE ERASE PATH. These laws used to be pinned on `removeStranger`, a session entry with no production
    // caller left after #676 moved the strip erase onto `stripPendingRemoval` -> `confirmStripRemoval`; that
    // entry (and its tests) is deleted, and the same laws are asserted here against the code that actually runs.

    func test_confirmStripRemoval_clean_erasesAndPersists() async throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seedFrame(in: store)
        let session = LightTableSession(store: store, remover: SpyRemover(result: .removed(blank(64))),
                                        defaults: defaults)
        try session.load()

        session.stripPendingRemoval = .face(photoID: id, faceID: strangerFaceID)
        await session.confirmStripRemoval()
        XCTAssertNil(session.lastError, "a clean erase surfaces no error")
        XCTAssertTrue(session.isRemoved(id))
        XCTAssertTrue(session.removedPhotos.contains(id))
        // The stranger's persisted face is now removed + no longer hidden.
        let reloaded = LightTableSession(store: store, defaults: defaults)
        try reloaded.load()
        XCTAssertTrue(reloaded.isRemoved(id), "the erase survives a reload")
        XCTAssertTrue(reloaded.removableStrangers(for: id).isEmpty,
                      "the erased stranger is no longer a removal target")
    }

    func test_confirmStripRemoval_refused_failsClosed() async throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seedFrame(in: store)
        let session = LightTableSession(store: store, remover: SpyRemover(result: .refused(reason: "entangled")),
                                        defaults: defaults)
        try session.load()

        session.stripPendingRemoval = .face(photoID: id, faceID: strangerFaceID)
        await session.confirmStripRemoval()
        XCTAssertNotNil(session.lastError)
        XCTAssertFalse(session.isRemoved(id))
        XCTAssertFalse(session.removedPhotos.contains(id))
        // The stranger is still a removal target (unchanged, still obscured).
        XCTAssertEqual(session.removableStrangers(for: id).count, 1)
        XCTAssertEqual(session.editUndoDepth(for: id), 0, "a refused erase pushes nothing onto the stack")
    }

    func test_confirmStripRemoval_missingFace_isNoOp_surfacesMessage() async throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seedFrame(in: store)
        let session = LightTableSession(store: store, remover: SpyRemover(result: .removed(blank(64))),
                                        defaults: defaults)
        try session.load()
        session.stripPendingRemoval = .face(photoID: id, faceID: UUID())   // a face that isn't on this photo
        await session.confirmStripRemoval()
        // Item 3 — no silent nothing: a confirm that resolves to no removable stranger tells the user why.
        XCTAssertNotNil(session.lastError, "a no-op removal must surface a plain-English message")
        XCTAssertFalse(session.isRemoved(id))
    }

    /// THE UNDO CHECKPOINT MUST NEVER BE A THUMBNAIL. `undoRemoval` persists the checkpoint VERBATIM as the
    /// restored render, so on a dehydrated frame (no full-res `render` in memory) the erase must checkpoint
    /// NOTHING and let undo re-derive from the encrypted original. The old `render ?? displayRender` quietly
    /// checkpointed the strip-plate THUMBNAIL — take-back would then have installed a ~400px image as the photo.
    func test_confirmStripRemoval_onDehydratedFrame_checkpointsNothingRatherThanTheThumbnail() async throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seedFrame(in: store)
        let session = LightTableSession(store: store, remover: SpyRemover(result: .removed(blank(64))),
                                        defaults: defaults)
        try session.load()
        // `load()` leaves every frame dehydrated (wave-lazy-render): thumbnail only, no full render.
        let frame = try XCTUnwrap(session.frames.first { $0.id == id })
        XCTAssertNil(frame.render, "precondition: the seeded frame is dehydrated")

        session.stripPendingRemoval = .face(photoID: id, faceID: strangerFaceID)
        await session.confirmStripRemoval()
        XCTAssertEqual(session.editUndoDepth(for: id), 1)
        let peeked = try XCTUnwrap(session.editHistory.peekUndo(for: id))
        XCTAssertNil(peeked.checkpoint,
                     "a dehydrated frame must checkpoint nil (re-derive from the original), NEVER its thumbnail")

        // And the take-back still works — through the slower, always-correct re-derive path.
        XCTAssertTrue(session.undoEdit(on: id))
        XCTAssertEqual(session.removableStrangers(for: id).count, 1, "the stranger came back")
        XCTAssertFalse(session.isRemoved(id))
    }
}
