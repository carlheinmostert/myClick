import XCTest
import CoreGraphics
@testable import MyClick

/// DEPTH-OF-FIELD "auto-first-then-brush" at the session level (Obscure Styles spec section 4.1): a brush
/// correction re-renders keeping ONLY the brushed recognised people (unbrushed melt), the STRANGER GUARD
/// refuses a stroke over a stranger, and every path is fail-closed. Positive segmentation is device-truth;
/// the keep-set → renderer mapping is proven here with an injected face-recording renderer.
@MainActor
final class LightTableSessionDoFBrushTests: XCTestCase {
    private var defaults: UserDefaults!
    private var storeDir: URL!
    private let key = InMemoryStoreKeyProvider()

    /// Records the face set it was asked to render, so a test can assert which people were kept sharp
    /// (isHidden == false) vs melted/obscured (isHidden == true) vs dropped (absent entirely).
    private final class FaceRecordingDoF: DepthOfFieldRendering {
        var seenFaces: [[FaceRecord]] = []
        var seenFaceOnlyStranger: [[CGRect]] = []
        var result: CGImage?
        func render(original: CGImage, faces: [FaceRecord], style: ObscureStyle,
                    quality: StyleFill.Quality, depthMap: CaptureDepthMap?,
                    faceOnlyStrangerRects: [CGRect]) -> DoFRenderOutcome? {
            seenFaces.append(faces)
            seenFaceOnlyStranger.append(faceOnlyStrangerRects)
            return result.map { DoFRenderOutcome(image: $0, tier: .segmentation) }
        }
    }
    private final class PassObscurer: ImageObscuring {
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
    }

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "LightTableSessionDoFBrushTests")
        defaults.removePersistentDomain(forName: "LightTableSessionDoFBrushTests")
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lt-dof-brush-\(UUID().uuidString)")
    }
    override func tearDown() {
        defaults.removePersistentDomain(forName: "LightTableSessionDoFBrushTests")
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

    // Two recognised faces (A left, B right) + one stranger, in a 64px image.
    private let faceA = CGRect(x: 6, y: 6, width: 14, height: 14)
    private let faceB = CGRect(x: 44, y: 6, width: 14, height: 14)
    private let strangerRect = CGRect(x: 44, y: 44, width: 14, height: 14)

    private func makeSession(dof: FaceRecordingDoF) throws -> (LightTableSession, UUID) {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let a = FaceRecord(rect: faceA, isMatch: true, isHidden: false, source: "detected", shape: "rect", name: "A")
        let b = FaceRecord(rect: faceB, isMatch: true, isHidden: false, source: "detected", shape: "rect", name: "B")
        let s = FaceRecord(rect: strangerRect, isMatch: false, isHidden: true, source: "detected", shape: "rect")
        let img = blank(64)
        let id = try store.putUndecided(original: img, render: img, faces: [a, b, s])
        let session = LightTableSession(store: store, obscurer: PassObscurer(), dofRenderer: dof, defaults: defaults)
        try session.load()
        return (session, id)
    }

    /// A brush dab centred over `rect` in the 64px image.
    private func dab(over rect: CGRect, radius: CGFloat = 0.12) -> PersonBrushMask {
        PersonBrushMask(strokes: [.dab(atNormalized: CGPoint(x: rect.midX / 64, y: rect.midY / 64), radius: radius)])
    }

    private func kept(_ faces: [FaceRecord]) -> Set<CGRect> { Set(faces.filter { !$0.isHidden }.map(\.rect)) }
    private func hidden(_ faces: [FaceRecord]) -> Set<CGRect> { Set(faces.filter { $0.isHidden }.map(\.rect)) }

    func test_brushOneRecognised_keepsIt_dropsTheOther_keepsStrangerHidden() throws {
        let dof = FaceRecordingDoF(); dof.result = blank(64)
        let (session, id) = try makeSession(dof: dof)
        XCTAssertTrue(session.applyDoFBrush(dab(over: faceA), for: id))
        XCTAssertTrue(session.isDepthOfField(id))              // brushing turns DoF on
        let rendered = try XCTUnwrap(dof.seenFaces.last)
        XCTAssertEqual(kept(rendered), [faceA], "only the brushed recognised face stays sharp")
        XCTAssertFalse(kept(rendered).contains(faceB), "the unbrushed recognised face is dropped → melts")
        XCTAssertEqual(hidden(rendered), [strangerRect], "the stranger stays hidden (conditional-obscured)")
    }

    // THE STRANGER GUARD + two-way Refine at the session level (ADR-0039): a stroke crossing a stranger never
    // KEEPS it fully sharp; it narrows the stranger to FACE-ONLY (body traced sharp, face still obscured). The
    // stranger stays a HIDDEN face (head knocked out + obscured) AND its rect is threaded to the renderer's
    // body-trace set. The honest notice fires.
    func test_brushOverStranger_refinesToFaceOnly_bodyTraced_faceStaysObscured() throws {
        let dof = FaceRecordingDoF(); dof.result = blank(64)
        let (session, id) = try makeSession(dof: dof)
        // A stroke covering recognised A AND the stranger.
        var brush = PersonBrushMask()
        brush.beginStroke(radius: 0.12)
        brush.extend(to: CGPoint(x: faceA.midX / 64, y: faceA.midY / 64), radius: 0.12)
        brush.extend(to: CGPoint(x: strangerRect.midX / 64, y: strangerRect.midY / 64), radius: 0.12)
        XCTAssertTrue(session.applyDoFBrush(brush, for: id))
        XCTAssertNotNil(session.dofBrushRejectionNotice, "a stranger stroke must surface the honest notice")
        let rendered = try XCTUnwrap(dof.seenFaces.last)
        XCTAssertEqual(kept(rendered), [faceA])
        XCTAssertTrue(hidden(rendered).contains(strangerRect), "the stranger's FACE is NEVER kept sharp")
        // The stranger's BODY is threaded to the renderer's face-only body-trace set — body back, face obscured.
        XCTAssertEqual(dof.seenFaceOnlyStranger.last, [strangerRect],
                       "the refined stranger's rect is passed for body-tracing while the head stays obscured")
    }

    // FAIL-CLOSED: brushing only the stranger keeps nobody → the option refuses and persists nothing.
    func test_brushOnlyStranger_failsClosed_noChange() throws {
        let dof = FaceRecordingDoF(); dof.result = blank(64)
        let (session, id) = try makeSession(dof: dof)
        XCTAssertFalse(session.applyDoFBrush(dab(over: strangerRect), for: id))
        XCTAssertFalse(session.isDepthOfField(id), "keeping nobody must not turn DoF on")
        XCTAssertNil(session.dofBrush[id], "no brush is pinned when the correction is refused")
        XCTAssertNotNil(session.lastError)
    }

    // FAIL-CLOSED: the renderer refusing (nil) rolls back the pinned brush and persists nothing.
    func test_rendererRefusal_rollsBackBrush() throws {
        let dof = FaceRecordingDoF(); dof.result = nil   // segmentation unavailable
        let (session, id) = try makeSession(dof: dof)
        XCTAssertFalse(session.applyDoFBrush(dab(over: faceA), for: id))
        XCTAssertNil(session.dofBrush[id], "a failed render must not leave a brush pinned")
        XCTAssertFalse(session.isDepthOfField(id))
    }

    // The brush persists through a LATER edit: after a brush keeps only A, blurring nothing / restyling must
    // still render through the brush (A kept, B melted) — the brush is pinned, not a one-shot.
    func test_brushPinned_survivesRestyle() throws {
        let dof = FaceRecordingDoF(); dof.result = blank(64)
        let (session, id) = try makeSession(dof: dof)
        XCTAssertTrue(session.applyDoFBrush(dab(over: faceA), for: id))
        XCTAssertTrue(session.setStyleOverride(.painterly(.dots), for: id))
        let rendered = try XCTUnwrap(dof.seenFaces.last)
        XCTAssertEqual(kept(rendered), [faceA], "the pinned brush still governs the restyle re-render")
    }

    func test_dofBrushFingerprint_changesAfterApply() throws {
        let dof = FaceRecordingDoF(); dof.result = blank(64)
        let (session, id) = try makeSession(dof: dof)
        XCTAssertEqual(session.dofBrushFingerprint(for: id), 0, "no brush engaged → 0")
        XCTAssertTrue(session.applyDoFBrush(dab(over: faceA), for: id))
        XCTAssertNotEqual(session.dofBrushFingerprint(for: id), 0, "a pinned brush perturbs the render key")
    }

    func test_turningDoFOff_clearsBrush() throws {
        let dof = FaceRecordingDoF(); dof.result = blank(64)
        let (session, id) = try makeSession(dof: dof)
        XCTAssertTrue(session.applyDoFBrush(dab(over: faceA), for: id))
        XCTAssertNotNil(session.dofBrush[id])
        XCTAssertTrue(session.setDepthOfField(false, for: id))
        XCTAssertNil(session.dofBrush[id], "turning DoF off drops the brush correction")
    }
}
