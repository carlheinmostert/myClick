import XCTest
import CoreGraphics
@testable import MyClick

/// DEPTH-OF-FIELD and person-REMOVE are the two per-photo edit MODES, and they are MUTUALLY EXCLUSIVE
/// (redesign 2026-07-08 — item 2): activating one deactivates the other, cleanly resetting the other mode's
/// armed brush + (for Remove) its guarded flow. Proven off-device with an injected render pipeline; the
/// on-photo brush FEEL + segmentation stay device-truth.
@MainActor
final class LightTableEditModeTests: XCTestCase {
    private var defaults: UserDefaults!
    private var storeDir: URL!
    private let key = InMemoryStoreKeyProvider()

    private final class PassDoF: DepthOfFieldRendering {
        var result: CGImage?
        func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                    quality: StyleFill.Quality, depthMap: CaptureDepthMap?,
                    faceOnlyStrangerRects: [CGRect]) -> DoFRenderOutcome? {
            result.map { DoFRenderOutcome(image: $0, tier: .segmentation) }
        }
    }
    private final class PassObscurer: ImageObscuring {
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
    }

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "LightTableEditModeTests")
        defaults.removePersistentDomain(forName: "LightTableEditModeTests")
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lt-editmode-\(UUID().uuidString)")
    }
    override func tearDown() {
        defaults.removePersistentDomain(forName: "LightTableEditModeTests")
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

    private func makeSession() throws -> (LightTableSession, UUID) {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let a = FaceRecord(rect: CGRect(x: 6, y: 6, width: 14, height: 14),
                           isMatch: true, isHidden: false, source: "detected", shape: "rect", name: "A")
        let img = blank(64)
        let id = try store.putUndecided(original: img, render: img, faces: [a])
        let dof = PassDoF(); dof.result = blank(64)
        let session = LightTableSession(store: store, obscurer: PassObscurer(), dofRenderer: dof, defaults: defaults)
        try session.load()
        return (session, id)
    }

    // Entering DEPTH OF FIELD while Remove is active must turn Remove OFF (mode + armed brush + flow).
    func test_enteringDoF_deactivatesRemove() throws {
        let (session, id) = try makeSession()
        session.toggleRemoveMode(currentPhotoID: id)
        session.removeBrushMode = true
        XCTAssertTrue(session.removeMode)

        XCTAssertTrue(session.toggleDepthOfFieldMode(for: id), "DoF applies (auto)")
        XCTAssertTrue(session.isDepthOfField(id), "DoF is now the active mode")
        XCTAssertFalse(session.removeMode, "entering DoF deactivates Remove")
        XCTAssertFalse(session.removeBrushMode, "the removal brush is disarmed on switch")
    }

    // Entering REMOVE while DoF is active must turn DoF OFF (option + refine brush).
    func test_enteringRemove_deactivatesDoF() throws {
        let (session, id) = try makeSession()
        XCTAssertTrue(session.toggleDepthOfFieldMode(for: id))
        session.dofBrushMode = true
        XCTAssertTrue(session.isDepthOfField(id))

        session.toggleRemoveMode(currentPhotoID: id)
        XCTAssertTrue(session.removeMode, "Remove is now the active mode")
        // X27 — applied Focus stays; open-L2 arms are mutually exclusive (DoF brush disarmed).
        XCTAssertTrue(session.isDepthOfField(id), "entering Remove keeps applied DoF (sequential effects)")
        XCTAssertFalse(session.dofBrushMode, "the DoF refine brush is disarmed on switch")
    }

    // Applied DoF can coexist with Remove UI armed (X27). Open brushes stay mutually exclusive.
    func test_appliedDoF_coexistsWithRemoveUI_brushExclusive() throws {
        let (session, id) = try makeSession()
        session.toggleRemoveMode(currentPhotoID: id)                 // Remove on
        XCTAssertFalse(session.isDepthOfField(id))
        _ = session.toggleDepthOfFieldMode(for: id)                  // Apply Focus (disarms Remove)
        XCTAssertTrue(session.isDepthOfField(id))
        XCTAssertFalse(session.removeMode)
        session.toggleRemoveMode(currentPhotoID: id)                 // arm Remove again
        XCTAssertTrue(session.isDepthOfField(id), "applied DoF remains while Remove UI is armed")
        XCTAssertTrue(session.removeMode)
        XCTAssertFalse(session.dofBrushMode)
    }

    // Arming Remove while DoF is applied must NOT bump the photo-level undo stack — only real edits push.
    func test_enteringRemove_withDoFApplied_doesNotBumpEditUndoDepth() throws {
        let (session, id) = try makeSession()
        XCTAssertTrue(session.toggleDepthOfFieldMode(for: id))
        XCTAssertEqual(session.editUndoDepth(for: id), 1, "applying DoF is a real edit")

        session.toggleRemoveMode(currentPhotoID: id)
        XCTAssertTrue(session.removeMode)
        XCTAssertTrue(session.isDepthOfField(id), "entering Remove keeps applied DoF")
        XCTAssertEqual(session.editUndoDepth(for: id), 1,
                       "arming Remove must not push a new undo op for a DoF teardown side-effect")
    }

    // Toggling a mode a second time turns it OFF (a plain toggle), and the brush never auto-arms on entry.
    func test_modesToggleOff_andBrushNeverAutoArms() throws {
        let (session, id) = try makeSession()
        session.toggleRemoveMode(currentPhotoID: id)
        XCTAssertTrue(session.removeMode)
        XCTAssertFalse(session.removeBrushMode, "entering Remove must NOT auto-arm the brush")
        session.toggleRemoveMode(currentPhotoID: id)
        XCTAssertFalse(session.removeMode, "toggling Remove again turns it off")

        XCTAssertTrue(session.toggleDepthOfFieldMode(for: id))
        XCTAssertTrue(session.isDepthOfField(id))
        XCTAssertFalse(session.dofBrushMode, "entering DoF must NOT auto-arm the refine brush")
        XCTAssertTrue(session.toggleDepthOfFieldMode(for: id))
        XCTAssertFalse(session.isDepthOfField(id), "toggling DoF again turns it off")
    }
}
