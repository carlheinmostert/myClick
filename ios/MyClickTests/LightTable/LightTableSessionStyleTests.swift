import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

@MainActor
final class LightTableSessionStyleTests: XCTestCase {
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

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "LightTableSessionStyleTests")
        defaults.removePersistentDomain(forName: "LightTableSessionStyleTests")
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lt-style-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "LightTableSessionStyleTests")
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

    private func makeSession(obscurer: RecordingObscurer) throws -> (LightTableSession, EncryptedPocketStore, UUID) {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let img = blank(64)
        let face = FaceRecord(rect: CGRect(x: 10, y: 10, width: 20, height: 20),
                              isMatch: false, isHidden: true, source: "detected", shape: "rect")
        let id = try store.putUndecided(original: img, render: img, faces: [face])
        let session = LightTableSession(store: store, obscurer: obscurer, defaults: defaults)
        try session.load()
        return (session, store, id)
    }

    /// No override + no persisted token -> the stored app default.
    func test_effectiveStyle_defaultsToAppDefault() throws {
        let (session, _, id) = try makeSession(obscurer: RecordingObscurer())
        XCTAssertEqual(session.effectiveStyle(for: id), AppSettings.storedObscureStyle(defaults: defaults))
        XCTAssertEqual(session.effectiveStyle(for: id), .painterly(.watercolor))
    }

    /// Setting an override re-renders in that style, persists the token, and effectiveStyle reflects it.
    func test_setStyleOverride_reRenders_persists_andSticks() throws {
        let recorder = RecordingObscurer()
        let (session, store, id) = try makeSession(obscurer: recorder)
        XCTAssertTrue(session.setStyleOverride(.painterly(.dots), for: id))
        XCTAssertEqual(recorder.seenStyles.last, .painterly(.dots))
        XCTAssertEqual(session.effectiveStyle(for: id), .painterly(.dots))
        // The already-mounted frame is the provenance pill's source: it must update before any reload.
        let liveFrame = try XCTUnwrap(session.visibleFrames.first { $0.id == id })
        XCTAssertEqual(liveFrame.styleToken, ObscureStyle.painterly(.dots).token)
        XCTAssertEqual(ProvenanceOverlaySummary(frame: liveFrame, clickName: { _ in nil }).style, "Paint dots")
        // Persisted: a FRESH session over the same store sees the token (survives relaunch).
        let session2 = LightTableSession(store: store, obscurer: RecordingObscurer(), defaults: defaults)
        try session2.load()
        XCTAssertEqual(session2.effectiveStyle(for: id), .painterly(.dots))
    }

    /// Clearing the override (nil) re-renders in the app default.
    func test_clearOverride_returnsToAppDefault() throws {
        let recorder = RecordingObscurer()
        let (session, _, id) = try makeSession(obscurer: recorder)
        _ = session.setStyleOverride(.sticker(.star), for: id)
        XCTAssertTrue(session.setStyleOverride(nil, for: id))
        XCTAssertEqual(recorder.seenStyles.last, .painterly(.watercolor))
        XCTAssertEqual(session.effectiveStyle(for: id), .painterly(.watercolor))
    }

    /// The session's face-fix re-obscures render in the photo's EFFECTIVE style, not the app default.
    func test_faceFixReObscure_usesEffectiveStyle() throws {
        let recorder = RecordingObscurer()
        let (session, _, id) = try makeSession(obscurer: recorder)
        _ = session.setStyleOverride(.mosaic(.crystal), for: id)
        let face = session.visibleFrames.first!.faces.first!
        _ = session.setDetectedFaceHidden(false, faceRect: face.rect, on: id)
        XCTAssertEqual(recorder.seenStyles.last, .mosaic(.crystal))
    }

    /// An unknown frame id is a clean no-op.
    func test_unknownFrame_isNoop() throws {
        let (session, _, _) = try makeSession(obscurer: RecordingObscurer())
        XCTAssertFalse(session.setStyleOverride(.mosaic(.hex), for: UUID()))
    }
}
