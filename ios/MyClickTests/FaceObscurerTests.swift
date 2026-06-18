import XCTest
import CoreGraphics
@testable import MyClick

final class FaceObscurerTests: XCTestCase {
    private func halves(_ side: Int) -> CGImage { TestImageHelpers.halves(side) }
    private func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] { TestImageHelpers.pixel(img, x, y) }

    func test_blursInsideBox_leavesFarOutsideUnchanged() {
        let img = halves(100)
        // Box straddling the red/green seam (seam at x=50); after blur the centre mixes colours.
        let out = FaceObscurer().obscure(img, blurring: [CGRect(x: 30, y: 30, width: 40, height: 40)])!
        let inside = pixel(out, 50, 50)        // near the seam, inside the box
        XCTAssertGreaterThan(inside[0], 20)     // some red bled in
        XCTAssertGreaterThan(inside[1], 20)     // some green bled in
        let outside = pixel(out, 5, 5)          // far corner, outside the box
        XCTAssertEqual(outside, pixel(img, 5, 5)) // byte-identical to the original
    }

    func test_noBoxes_returnsEquivalentImage() {
        let img = halves(40)
        let out = FaceObscurer().obscure(img, blurring: [])!
        XCTAssertEqual(out.width, 40)
        XCTAssertEqual(out.height, 40)
    }
}
