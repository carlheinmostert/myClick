import XCTest
import CoreImage
import CoreGraphics
@testable import RecognitionKit

final class ImageRotationTests: XCTestCase {
    /// Build a test image with a single bright marker pixel at `marker` (top-left origin).
    private func image(width: Int, height: Int, marker: CGPoint) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // CGContext is y-up; convert the top-left marker to y-up for drawing.
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: marker.x - 1, y: CGFloat(height) - marker.y - 1, width: 3, height: 3))
        return ctx.makeImage()!
    }

    func test_zeroDegrees_returnsSameSize() {
        let img = image(width: 40, height: 20, marker: CGPoint(x: 20, y: 10))
        let out = ImageRotation.rotate(img, degrees: 0)
        XCTAssertNotNil(out)
        XCTAssertEqual(out?.size, CGSize(width: 40, height: 20))
    }

    func test_canvasGrowsForObliqueAngle() {
        let img = image(width: 40, height: 20, marker: CGPoint(x: 20, y: 10))
        let out = ImageRotation.rotate(img, degrees: 30)
        // A 30deg rotation must enlarge the bounding canvas in both dimensions.
        XCTAssertGreaterThan(out!.size.width, 40)
        XCTAssertGreaterThan(out!.size.height, 20)
    }

    func test_centrePixel_staysAtCanvasCentre() {
        // The invariant RotatedBoxMapping.unmap relies on: a feature at the original centre lands
        // at the rotated canvas centre. Verify the bright centre marker is near the new centre.
        let w = 60, h = 40
        let img = image(width: w, height: h, marker: CGPoint(x: 30, y: 20))   // centre
        let out = ImageRotation.rotate(img, degrees: 30)!
        let brightest = brightestPixel(out.image)
        XCTAssertEqual(brightest.x, out.size.width / 2, accuracy: 2.0, "centre x preserved")
        XCTAssertEqual(brightest.y, out.size.height / 2, accuracy: 2.0, "centre y preserved")
    }

    // Find the top-left-origin coordinate of the brightest (whitest) pixel.
    private func brightestPixel(_ image: CGImage) -> CGPoint {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var best = -1, bx = 0, by = 0
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let lum = Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2])
                if lum > best { best = lum; bx = x; by = y }
            }
        }
        return CGPoint(x: bx, y: by)
    }
}
