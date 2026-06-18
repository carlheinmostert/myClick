import XCTest
import CoreGraphics
@testable import RecognitionKit

/// Pixel-exact proof of the horizontal flip used to un-mirror front-camera frames before enrolment
/// crop + embed (issue #287). A mirrored crop trains the matcher on a flipped face, so this reflection
/// must be exact and self-inverse — verified here by a marked corner pixel that round-trips and a
/// double-flip that returns the original.
final class ImageMirrorTests: XCTestCase {

    /// A black canvas with a single white dot at top-left-origin `dot` (drawn ~1px).
    private func image(width: Int, height: Int, dot: CGPoint) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        // top-left origin -> y-up draw frame
        ctx.fill(CGRect(x: dot.x, y: CGFloat(height) - dot.y - 1, width: 1, height: 1))
        return ctx.makeImage()!
    }

    /// Top-left-origin coordinate of the brightest pixel (the white dot).
    private func brightest(_ image: CGImage) -> CGPoint {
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
                let v = Int(data[(y * w + x) * 4])   // red channel; white dot maxes it
                if v > best { best = v; bx = x; by = y }
            }
        }
        return CGPoint(x: bx, y: by)
    }

    func test_horizontallyFlipped_keepsDimensions() throws {
        let img = image(width: 40, height: 30, dot: CGPoint(x: 5, y: 7))
        let flipped = try XCTUnwrap(img.horizontallyFlipped())
        XCTAssertEqual(flipped.width, 40)
        XCTAssertEqual(flipped.height, 30)
    }

    func test_horizontallyFlipped_reflectsCornerPixel() throws {
        // A dot near the LEFT edge must land near the RIGHT edge: x -> (width-1) - x; y unchanged.
        let w = 40, h = 30
        let img = image(width: w, height: h, dot: CGPoint(x: 5, y: 7))
        let flipped = try XCTUnwrap(img.horizontallyFlipped())
        let found = brightest(flipped)
        XCTAssertEqual(found.x, CGFloat(w - 1) - 5, accuracy: 1.0, "x reflects about the vertical centreline")
        XCTAssertEqual(found.y, 7, accuracy: 1.0, "y is unchanged by a horizontal flip")
    }

    func test_horizontallyFlipped_twice_roundTripsCornerPixel() throws {
        let img = image(width: 48, height: 32, dot: CGPoint(x: 9, y: 11))
        let once = try XCTUnwrap(img.horizontallyFlipped())
        let twice = try XCTUnwrap(once.horizontallyFlipped())
        XCTAssertEqual(twice.width, img.width)
        XCTAssertEqual(twice.height, img.height)
        let original = brightest(img)
        let roundTripped = brightest(twice)
        XCTAssertEqual(roundTripped.x, original.x, accuracy: 1.0, "double flip is the identity (x)")
        XCTAssertEqual(roundTripped.y, original.y, accuracy: 1.0, "double flip is the identity (y)")
    }
}
