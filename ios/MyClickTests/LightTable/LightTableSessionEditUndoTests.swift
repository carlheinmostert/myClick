import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

/// ADR-0035 Phase 2 — session-level edit undo (append / undo / relaunch / fail-closed).
@MainActor
final class LightTableSessionEditUndoTests: XCTestCase {
    private var defaults: UserDefaults!
    private var storeDir: URL!
    private let key = InMemoryStoreKeyProvider()

    private final class RecordingObscurer: ImageObscuring {
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
    }

    private final class RecordingDoFRenderer: DepthOfFieldRendering {
        var result: CGImage?
        func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                    quality: StyleFill.Quality, depthMap: CaptureDepthMap?,
                    faceOnlyStrangerRects: [CGRect]) -> DoFRenderOutcome? {
            guard let result else { return nil }
            return DoFRenderOutcome(image: result, tier: .segmentation)
        }
    }

    private final class SpyRemover: PersonRemoving {
        var result: RemovalOutcome
        init(result: RemovalOutcome) { self.result = result }
        func remove(targetFaceRect: CGRect, keptFaceRects: [CGRect], from image: CGImage) -> RemovalOutcome {
            result
        }
        func remove(targetMask: CIImage, keptUnionMask: CIImage?, from image: CGImage) -> RemovalOutcome {
            result
        }
    }

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "LightTableSessionEditUndoTests")
        defaults.removePersistentDomain(forName: "LightTableSessionEditUndoTests")
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lt-edit-undo-\(UUID().uuidString)")
    }
    override func tearDown() {
        defaults.removePersistentDomain(forName: "LightTableSessionEditUndoTests")
        try? FileManager.default.removeItem(at: storeDir)
        super.tearDown()
    }

    private func blank(_ side: Int, r: CGFloat = 0.3, g: CGFloat = 0.3, b: CGFloat = 0.3) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private let keptRect = CGRect(x: 5, y: 5, width: 16, height: 16)
    private let strangerRect = CGRect(x: 30, y: 10, width: 14, height: 14)

    /// The stranger's STABLE face id — seeded explicitly so it can be named across two reads (`FaceBridge.face`
    /// mints a fresh UUID for any record whose id is nil).
    private let strangerFaceID = UUID()

    private func seed(in store: EncryptedPocketStore) throws -> UUID {
        let img = blank(64)
        let kept = FaceRecord(rect: keptRect, isMatch: true, isHidden: false,
                              source: "detected", shape: "rect", name: "Mia")
        let stranger = FaceRecord(id: strangerFaceID, rect: strangerRect, isMatch: false, isHidden: true,
                                  source: "detected", shape: "rect")
        return try store.putUndecided(original: img, render: img, faces: [kept, stranger])
    }

    func test_setDepthOfField_on_appendsDoFOp_andBumpsEditUndoDepth() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seed(in: store)
        let dof = RecordingDoFRenderer(); dof.result = blank(64)
        let session = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                        dofRenderer: dof, defaults: defaults)
        try session.load()
        XCTAssertEqual(session.editUndoDepth(for: id), 0)
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        XCTAssertEqual(session.editUndoDepth(for: id), 1)
        XCTAssertTrue(session.isEditUndoAvailable(for: id))
        // Same-state toggle is a no-op — must not bump depth again.
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        XCTAssertEqual(session.editUndoDepth(for: id), 1)
    }

    func test_undoEdit_afterDoF_reversesFlag_andDecrementsDepth_withoutDoublePush() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seed(in: store)
        let dof = RecordingDoFRenderer(); dof.result = blank(64)
        let session = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                        dofRenderer: dof, defaults: defaults)
        try session.load()
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        XCTAssertTrue(session.isDepthOfField(id))
        XCTAssertTrue(session.undoEdit(on: id))
        XCTAssertFalse(session.isDepthOfField(id))
        XCTAssertEqual(session.editUndoDepth(for: id), 0)
        XCTAssertFalse(session.isEditUndoAvailable(for: id))
    }

    func test_stripRemoval_appendsRemovalOp_andUndoRestoresTheStranger() async throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seed(in: store)
        // Distinct post-removal pixels so we can tell a restore from a no-op.
        let erased = blank(64, r: 0.9, g: 0.1, b: 0.1)
        let session = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                        remover: SpyRemover(result: .removed(erased)),
                                        defaults: defaults)
        try session.load()
        XCTAssertEqual(session.removableStrangers(for: id).count, 1)
        session.stripPendingRemoval = .face(photoID: id, faceID: strangerFaceID)
        await session.confirmStripRemoval()
        XCTAssertEqual(session.editUndoDepth(for: id), 1)
        XCTAssertTrue(session.removableStrangers(for: id).isEmpty)
        XCTAssertTrue(session.undoEdit(on: id))
        XCTAssertEqual(session.editUndoDepth(for: id), 0)
        XCTAssertEqual(session.removableStrangers(for: id).count, 1,
                       "stranger must return after undo (checkpoint / re-derive)")
    }

    func test_load_restoresEditUndoDepth_fromSidecar() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seed(in: store)
        let dof = RecordingDoFRenderer(); dof.result = blank(64)
        let session = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                        dofRenderer: dof, defaults: defaults)
        try session.load()
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        XCTAssertTrue(session.setStyleOverride(.mosaic(.square), for: id))
        XCTAssertEqual(session.editUndoDepth(for: id), 2)

        let session2 = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                         dofRenderer: dof, defaults: defaults)
        try session2.load()
        XCTAssertEqual(session2.editUndoDepth(for: id), 2)
        XCTAssertTrue(session2.isEditUndoAvailable(for: id))
        XCTAssertTrue(session2.isDepthOfField(id))
    }

    func test_confirmShred_clearsEditHistory_forShreddedPhoto() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let id = try seed(in: store)
        let dof = RecordingDoFRenderer(); dof.result = blank(64)
        let session = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                        dofRenderer: dof, defaults: defaults)
        try session.load()
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        XCTAssertEqual(session.editUndoDepth(for: id), 1)
        session.requestShred(id)
        try session.confirmShred(id)
        XCTAssertEqual(session.editUndoDepth(for: id), 0)
        XCTAssertFalse(session.frames.contains { $0.id == id })
    }
}
