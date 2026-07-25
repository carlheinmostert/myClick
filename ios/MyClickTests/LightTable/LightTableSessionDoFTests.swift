import XCTest
import CoreGraphics
@testable import MyClick

@MainActor
final class LightTableSessionDoFTests: XCTestCase {
    private var defaults: UserDefaults!
    private var storeDir: URL!
    private let key = InMemoryStoreKeyProvider()

    private final class RecordingObscurer: ImageObscuring {
        var seenStyles: [ObscureStyle] = []
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            seenStyles.append(style)
            return image
        }
    }

    private final class RecordingDoFRenderer: DepthOfFieldRendering {
        var seenStyles: [ObscureStyle] = []
        var result: CGImage?
        func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                    quality: StyleFill.Quality, depthMap: CaptureDepthMap?,
                    faceOnlyStrangerRects: [CGRect]) -> DoFRenderOutcome? {
            seenStyles.append(style)
            return result.map { DoFRenderOutcome(image: $0, tier: .segmentation) }
        }
    }

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "LightTableSessionDoFTests")
        defaults.removePersistentDomain(forName: "LightTableSessionDoFTests")
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lt-dof-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "LightTableSessionDoFTests")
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

    private func makeSession(obscurer: RecordingObscurer, dof: RecordingDoFRenderer)
        throws -> (LightTableSession, EncryptedPocketStore, UUID) {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let img = blank(64)
        let kept = FaceRecord(rect: keptRect, isMatch: true, isHidden: false,
                              source: "detected", shape: "rect", name: "Mia")
        let stranger = FaceRecord(rect: CGRect(x: 30, y: 10, width: 14, height: 14),
                                  isMatch: false, isHidden: true, source: "detected", shape: "rect")
        let id = try store.putUndecided(original: img, render: img, faces: [kept, stranger])
        let session = LightTableSession(store: store, obscurer: obscurer, dofRenderer: dof,
                                        defaults: defaults)
        try session.load()
        return (session, store, id)
    }

    func test_setDepthOfField_on_rendersViaDoFRenderer_andPersists() throws {
        let obscurer = RecordingObscurer()
        let dof = RecordingDoFRenderer()
        let (session, store, id) = try makeSession(obscurer: obscurer, dof: dof)
        dof.result = blank(64)
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        XCTAssertTrue(session.isDepthOfField(id))
        XCTAssertEqual(dof.seenStyles, [.painterly(.watercolor)])   // rendered in the effective style
        XCTAssertTrue(obscurer.seenStyles.isEmpty)           // the plain path was NOT used
        // Persisted: a FRESH session over the same store sees the flag (survives relaunch).
        let session2 = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                         dofRenderer: RecordingDoFRenderer(), defaults: defaults)
        try session2.load()
        XCTAssertTrue(session2.isDepthOfField(id))
    }

    func test_setDepthOfField_unavailable_failsClosed() throws {
        let dof = RecordingDoFRenderer()
        let (session, store, id) = try makeSession(obscurer: RecordingObscurer(), dof: dof)
        dof.result = nil   // segmentation refused — the renderer returns nil
        XCTAssertFalse(session.setDepthOfField(true, for: id))
        XCTAssertFalse(session.isDepthOfField(id))
        XCTAssertEqual(session.lastError, "Depth of field isn't available for this photo.")
        let session2 = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                         dofRenderer: RecordingDoFRenderer(), defaults: defaults)
        try session2.load()
        XCTAssertFalse(session2.isDepthOfField(id))          // nothing was persisted
    }

    func test_styleOverride_onADoFPhoto_reRendersThroughTheDoFRenderer() throws {
        let obscurer = RecordingObscurer()
        let dof = RecordingDoFRenderer()
        let (session, _, id) = try makeSession(obscurer: obscurer, dof: dof)
        dof.result = blank(64)
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        XCTAssertTrue(session.setStyleOverride(.painterly(.dots), for: id))
        XCTAssertEqual(dof.seenStyles, [.painterly(.watercolor), .painterly(.dots)])
        XCTAssertTrue(obscurer.seenStyles.isEmpty)           // the restyle kept the lens look
        XCTAssertTrue(session.isDepthOfField(id))
        XCTAssertEqual(session.effectiveStyle(for: id), .painterly(.dots))
    }

    func test_setDepthOfField_off_returnsToThePlainRender() throws {
        let obscurer = RecordingObscurer()
        let dof = RecordingDoFRenderer()
        let (session, store, id) = try makeSession(obscurer: obscurer, dof: dof)
        dof.result = blank(64)
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        XCTAssertTrue(session.setDepthOfField(false, for: id))
        XCTAssertEqual(obscurer.seenStyles.count, 1)         // the OFF re-render used the plain path
        XCTAssertFalse(session.isDepthOfField(id))
        let session2 = LightTableSession(store: store, obscurer: RecordingObscurer(),
                                         dofRenderer: RecordingDoFRenderer(), defaults: defaults)
        try session2.load()
        XCTAssertFalse(session2.isDepthOfField(id))
    }

    func test_faceEdit_onADoFPhoto_preservesTheLensLook() throws {
        let obscurer = RecordingObscurer()
        let dof = RecordingDoFRenderer()
        let (session, _, id) = try makeSession(obscurer: obscurer, dof: dof)
        dof.result = blank(64)
        XCTAssertTrue(session.setDepthOfField(true, for: id))
        // Blur the kept face on the strip (AH34a) — the re-render must go through the DoF renderer.
        XCTAssertTrue(session.setDetectedFaceHidden(true, faceRect: keptRect, on: id))
        XCTAssertEqual(dof.seenStyles.count, 2)
        XCTAssertTrue(obscurer.seenStyles.isEmpty)
    }

    func test_togglingToTheSameState_isANoop() throws {
        let obscurer = RecordingObscurer()
        let dof = RecordingDoFRenderer()
        let (session, _, id) = try makeSession(obscurer: obscurer, dof: dof)
        XCTAssertTrue(session.setDepthOfField(false, for: id))   // already off — trivially true
        XCTAssertTrue(dof.seenStyles.isEmpty)
        XCTAssertTrue(obscurer.seenStyles.isEmpty)
    }
}
