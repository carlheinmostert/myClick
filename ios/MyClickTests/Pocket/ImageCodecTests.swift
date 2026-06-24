import XCTest
import CoreGraphics
@testable import MyClick

final class ImageCodecTests: XCTestCase {
    // A small solid-colour CGImage fixture (mirrors the hand-crafted images in EllipseObscurerTests).
    private func solid(_ side: Int, _ gray: UInt8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side, space: cs,
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    func test_pngRoundTrip_preservesDimensions() throws {
        let image = solid(16, 128)
        let data = try ImageCodec.encodePNG(image)
        let decoded = try ImageCodec.decode(data)
        XCTAssertEqual(decoded.width, 16)
        XCTAssertEqual(decoded.height, 16)
    }

    func test_jpegEncode_producesNonEmptyData() throws {
        let data = try ImageCodec.encodeJPEG(solid(16, 200), quality: 0.9)
        XCTAssertFalse(data.isEmpty)
    }

    func test_decode_garbage_throws() {
        XCTAssertThrowsError(try ImageCodec.decode(Data([0x00, 0x01, 0x02])))
    }
}
