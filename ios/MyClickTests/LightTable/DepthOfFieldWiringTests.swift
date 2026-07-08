import XCTest
import CoreGraphics
@testable import MyClick

final class DepthOfFieldWiringTests: XCTestCase {

    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// The catalogue entry: icon-only aperture toggle, blue when active (spec section 4 — an
    /// option toggle alongside Styles), one glyph for both states (camera.aperture has no .fill
    /// variant; the accent fill carries the state).
    func test_toggleSpec_isAnAccentedOptionToggle() {
        let spec = ToggleSpec.depthOfField
        XCTAssertEqual(spec.id, "depthOfField")
        XCTAssertEqual(spec.name, "Depth of field")
        XCTAssertTrue(spec.accentWhenOn)
        XCTAssertEqual(spec.glyph(on: true), "camera.aperture")
        XCTAssertEqual(spec.glyph(on: false), "camera.aperture")
        XCTAssertEqual(spec.meaning(on: true), "Background melted — your people stay sharp")
        XCTAssertEqual(spec.meaning(on: false), "Depth of field off")
    }

    /// The lens cache key fingerprints the DoF state: flipping the option for the same
    /// (photo, destination, style, faces, consent, source) MUST mint a different key, so a
    /// pre-DoF cached render can never be presented for the DoF selection (or vice versa).
    @MainActor
    func test_lensKey_distinguishesDoF() {
        let img = blank(8)
        let pid = UUID(), did = UUID()
        let a = DestinationLensEngine.Key(photoID: pid, destinationID: did,
                                          style: .mosaic(.square), faces: [], distribute: [:],
                                          reviewed: img, dofApplied: false)
        let b = DestinationLensEngine.Key(photoID: pid, destinationID: did,
                                          style: .mosaic(.square), faces: [], distribute: [:],
                                          reviewed: img, dofApplied: true)
        XCTAssertNotEqual(a, b)
    }

    /// The destination resolve builds on the REVIEWED render (the DoF'd pixels when the option is
    /// on) and re-blurs on top — pin that the resolver hands the reviewed image itself to the
    /// obscurer as the base, which is what makes lens + seal inherit DoF automatically.
    func test_destinationResolve_buildsOnTheReviewedBase() throws {
        final class RecordingObscurer: ImageObscuring {
            var received: [CGImage] = []
            func obscure(_ image: CGImage, blurring boxes: [CGRect],
                         style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
                received.append(image)
                return image
            }
        }
        let reviewed = blank(16)
        let recorder = RecordingObscurer()
        // A recognised face with NO consent entry -> fail-closed re-blur -> the obscurer runs.
        let face = FaceRecord(rect: CGRect(x: 2, y: 2, width: 6, height: 6),
                              isMatch: true, isHidden: false, source: "detected", shape: "rect",
                              name: "Mia", personID: UUID())
        let result = DestinationRender(obscurer: recorder).resolve(
            reviewed: reviewed, faces: [face], distributeByPerson: [:],
            style: .mosaic(.square), quality: .develop)
        XCTAssertNotNil(result)
        XCTAssertTrue(recorder.received.first === reviewed)
    }
}
