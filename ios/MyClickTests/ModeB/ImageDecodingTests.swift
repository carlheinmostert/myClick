import XCTest
import UniformTypeIdentifiers
import ImageIO
@testable import MyClick

final class ImageDecodingTests: XCTestCase {
    private func jpegData(_ s: Int = 8) -> Data {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        let img = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
        return out as Data
    }

    func test_decode_validJPEG_returnsImage() {
        XCTAssertNotNil(ImageDecoding.decode(jpegData()))
    }
    func test_decode_garbage_returnsNil() {
        XCTAssertNil(ImageDecoding.decode(Data([0x00, 0x01, 0x02, 0x03])))
    }
}
