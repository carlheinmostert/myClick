import XCTest
import CoreGraphics
@testable import MyClick

final class SyntheticFaceTests: XCTestCase {
    /// The swatch sample face is generated, deterministic, and sized as asked — never a real person.
    func test_syntheticFace_deterministic() {
        let a = SyntheticFace.image(side: 96)
        let b = SyntheticFace.image(side: 96)
        XCTAssertEqual(a.width, 96)
        XCTAssertEqual(a.height, 96)
        func bytes(_ img: CGImage) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: 96 * 96 * 4)
            let ctx = CGContext(data: &px, width: 96, height: 96, bitsPerComponent: 8,
                                bytesPerRow: 96 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 96, height: 96))
            return px
        }
        XCTAssertEqual(bytes(a), bytes(b))
    }

    /// Two different styles applied to the sample face render two different swatches (the picker's
    /// whole point: the swatch shows the actual look).
    func test_styleSwatches_differPerStyle() throws {
        let mosaic = try XCTUnwrap(SyntheticFace.swatch(style: .mosaic(.square), side: 96))
        let watercolor = try XCTUnwrap(SyntheticFace.swatch(style: .painterly(.watercolor), side: 96))
        func bytes(_ img: CGImage) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
            let ctx = CGContext(data: &px, width: img.width, height: img.height, bitsPerComponent: 8,
                                bytesPerRow: img.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return px
        }
        XCTAssertNotEqual(bytes(mosaic), bytes(watercolor))
    }
}
