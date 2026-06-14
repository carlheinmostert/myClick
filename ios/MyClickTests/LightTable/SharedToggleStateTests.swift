import XCTest
import CoreGraphics
@testable import MyClick

/// The Light Table's SHARED pill-toggle state lives on the SESSION (one source of truth both the strip and the
/// loupe read), with the agreed defaults, and the markers toggle is fail-closed (it never mutates face state).
@MainActor
final class SharedToggleStateTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("toggle-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func img(_ s: Int = 8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s)); return ctx.makeImage()!
    }
    private func store() throws -> EncryptedPocketStore { try EncryptedPocketStore(directory: dir, keyProvider: key) }

    func test_defaults_markersOn_manualObscureOff() throws {
        let session = LightTableSession(store: try store())
        XCTAssertTrue(session.showMarkers)            // footprint visible by default (privacy-safe, informative)
        XCTAssertFalse(session.manualObscureMode)     // browsing by default — never starts in placement mode
    }

    func test_toggleState_isSharedAcrossSurfaces_oneSourceOfTruth() throws {
        // Both the strip view and the loupe view hold the SAME `session`, so a flip on one is seen by the
        // other. We model both "reads" as reads of the one session property.
        let session = LightTableSession(store: try store())
        session.manualObscureMode = true
        let stripRead = session.manualObscureMode
        let loupeRead = session.manualObscureMode
        XCTAssertTrue(stripRead && loupeRead)
        session.manualObscureMode = false
        XCTAssertFalse(session.manualObscureMode)
    }

    func test_togglingMarkers_doesNotMutateFaceState_failClosed() throws {
        // Hiding markers must NEVER change a face's hidden/obscured state — it only gates a stroke in the view.
        let s = try store()
        _ = try s.putUndecided(original: img(), render: img(),
                               faces: [FaceRecord(rect: CGRect(x: 0, y: 0, width: 4, height: 4),
                                                  isMatch: false, isHidden: true, source: "detected", shape: "rect")])
        let session = LightTableSession(store: s)
        try session.load()
        let facesBefore = session.visibleFrames.flatMap { $0.faces.map(\.isHidden) }

        session.showMarkers = false
        session.showMarkers = true
        let facesAfter = session.visibleFrames.flatMap { $0.faces.map(\.isHidden) }
        XCTAssertEqual(facesBefore, facesAfter)   // face obscure state untouched by the markers toggle
        XCTAssertEqual(facesBefore, [true])
    }

    func test_surfaceDeactivate_resetsManualObscureToOff_keepsMarkers() throws {
        let session = LightTableSession(store: try store())
        session.setSurfaceActive(true)
        session.manualObscureMode = true
        session.showMarkers = false
        session.setSurfaceActive(false)
        XCTAssertFalse(session.manualObscureMode)   // reset to OFF on close — never reopen in placement mode
        XCTAssertFalse(session.showMarkers)         // markers preference is sticky (harmless, privacy-safe)
    }
}
