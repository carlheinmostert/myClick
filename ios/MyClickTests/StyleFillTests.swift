import XCTest
import CoreImage
import CoreGraphics
@testable import MyClick

final class StyleFillTests: XCTestCase {
    /// A deterministic multi-tone fixture (vertical thirds red/green/blue) so any fill visibly mixes
    /// colours and two identical renders can be compared byte-for-byte.
    private func thirds(_ side: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side / 3, height: side))
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: side / 3, y: 0, width: side / 3, height: side))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 2 * side / 3, y: 0, width: side - 2 * side / 3, height: side))
        return ctx.makeImage()!
    }

    private func rendered(_ style: ObscureStyle, quality: StyleFill.Quality = .develop,
                          side: Int = 120, boxes: [CGRect]) -> CGImage? {
        let img = thirds(side)
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        guard let layer = StyleFill.fillLayer(style: style, quality: quality,
                                              base: CIImage(cgImage: img), extent: extent,
                                              boxes: boxes, config: .default) else { return nil }
        return sharedObscurerContext.createCGImage(layer, from: extent)
    }

    private func bytes(_ img: CGImage) -> [UInt8] {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return px
    }

    // MARK: the anonymity-gate floor (spec section 8 — fixed block COUNT per face)

    /// A huge face can NEVER get fine pixelation: the block size scales with the face so the face is
    /// always reduced to ~9 blocks across, whatever its pixel size (ML-reversible fine grids impossible).
    func test_mosaicBlockSize_scalesWithFace_neverFiner_thanNineAcross() {
        XCTAssertEqual(StyleFill.mosaicBlockSize(maxFaceWidth: 1800), 200, accuracy: 0.001)
        XCTAssertEqual(StyleFill.mosaicBlockSize(maxFaceWidth: 450), 50, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(StyleFill.mosaicBlockSize(maxFaceWidth: 3600), 3600.0 / 9.0)
    }

    /// The absolute floor: degenerate tiny boxes can never yield sub-8px blocks.
    func test_mosaicBlockSize_absoluteFloor() {
        XCTAssertEqual(StyleFill.mosaicBlockSize(maxFaceWidth: 10), 8, accuracy: 0.001)
        XCTAssertEqual(StyleFill.mosaicBlockSize(maxFaceWidth: 0), 8, accuracy: 0.001)
    }

    // MARK: rendering

    /// Every mosaic variant produces a layer that differs from the input and is deterministic.
    func test_mosaicVariants_changePixels_andAreDeterministic() {
        let box = CGRect(x: 30, y: 30, width: 60, height: 60)
        for variant in ObscureStyle.MosaicVariant.allCases {
            let a = rendered(.mosaic(variant), boxes: [box])
            let b = rendered(.mosaic(variant), boxes: [box])
            let original = thirds(120)
            let ab = try! XCTUnwrap(a), bb = try! XCTUnwrap(b)
            XCTAssertNotEqual(bytes(ab), bytes(original), "\(variant) fill must change the image")
            XCTAssertEqual(bytes(ab), bytes(bb), "\(variant) fill must be deterministic")
        }
    }

    /// No transparency holes: the fill layer is fully opaque everywhere (a hole would show the clear
    /// original through the mask blend).
    func test_mosaicFill_hasNoTransparency() throws {
        let img = try XCTUnwrap(rendered(.mosaic(.square), boxes: [CGRect(x: 30, y: 30, width: 60, height: 60)]))
        let px = bytes(img)
        for i in stride(from: 3, to: px.count, by: 4) {
            if px[i] != 255 { XCTFail("transparent pixel in fill layer at byte \(i)"); return }
        }
    }

    /// Live quality: crystal degrades to a square mosaic (Voronoi cost unproven at preview cadence) —
    /// its live render equals the square variant's live render, not its own develop render.
    func test_crystal_liveQuality_rendersAsSquareMosaic() throws {
        let box = CGRect(x: 30, y: 30, width: 60, height: 60)
        let crystalLive = try XCTUnwrap(rendered(.mosaic(.crystal), quality: .live, boxes: [box]))
        let squareLive = try XCTUnwrap(rendered(.mosaic(.square), quality: .live, boxes: [box]))
        XCTAssertEqual(bytes(crystalLive), bytes(squareLive))
    }

    /// Watercolor and dots (develop quality) change the image, are deterministic, and stay opaque.
    func test_painterlyVariants_develop_changePixels_deterministic_opaque() throws {
        let box = CGRect(x: 30, y: 30, width: 60, height: 60)
        let original = thirds(120)
        for variant in ObscureStyle.PainterlyVariant.allCases {
            let a = try XCTUnwrap(rendered(.painterly(variant), boxes: [box]),
                                  "\(variant) fill must render")
            let b = try XCTUnwrap(rendered(.painterly(variant), boxes: [box]))
            XCTAssertNotEqual(bytes(a), bytes(original), "\(variant) must change the image")
            XCTAssertEqual(bytes(a), bytes(b), "\(variant) must be deterministic")
            let px = bytes(a)
            for i in stride(from: 3, to: px.count, by: 4) where px[i] != 255 {
                XCTFail("\(variant): transparent pixel at byte \(i)"); break
            }
        }
    }

    /// The painterly radius floors (the gate rejecting a too-gentle brush).
    func test_painterlyRadii_floors() {
        XCTAssertEqual(StyleFill.watercolorRadius(maxFaceWidth: 210), 10.5, accuracy: 0.001)
        XCTAssertEqual(StyleFill.watercolorRadius(maxFaceWidth: 10), 8, accuracy: 0.001)
        XCTAssertEqual(StyleFill.dotsRadius(maxFaceWidth: 160), 10, accuracy: 0.001)
        XCTAssertEqual(StyleFill.dotsRadius(maxFaceWidth: 10), 6, accuracy: 0.001)
    }

    /// Live quality: painterly variants render as the watercolor-strength Gaussian stand-in — both
    /// variants' live renders are identical (the same stand-in), and differ from the input.
    func test_painterly_liveQuality_isGaussianStandIn() throws {
        let box = CGRect(x: 30, y: 30, width: 60, height: 60)
        let watercolorLive = try XCTUnwrap(rendered(.painterly(.watercolor), quality: .live, boxes: [box]))
        let dotsLive = try XCTUnwrap(rendered(.painterly(.dots), quality: .live, boxes: [box]))
        XCTAssertEqual(bytes(watercolorLive), bytes(dotsLive))
        XCTAssertNotEqual(bytes(watercolorLive), bytes(thirds(120)))
    }
}
