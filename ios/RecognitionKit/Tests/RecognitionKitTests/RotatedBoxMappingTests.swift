import XCTest
import CoreGraphics
@testable import RecognitionKit

final class RotatedBoxMappingTests: XCTestCase {
    private func assertRect(_ a: CGRect, _ b: CGRect, accuracy: CGFloat = 1e-6, _ msg: String = "") {
        XCTAssertEqual(a.minX, b.minX, accuracy: accuracy, msg)
        XCTAssertEqual(a.minY, b.minY, accuracy: accuracy, msg)
        XCTAssertEqual(a.width, b.width, accuracy: accuracy, msg)
        XCTAssertEqual(a.height, b.height, accuracy: accuracy, msg)
    }

    func test_zeroDegrees_isIdentity() {
        let size = CGSize(width: 200, height: 100)
        let box = CGRect(x: 30, y: 40, width: 20, height: 25)
        let out = RotatedBoxMapping.unmap(box, degrees: 0, originalSize: size, rotatedSize: size)
        assertRect(out, box, "theta=0 must be identity")
    }

    func test_centreBox_staysCentred_atAnyAngle() {
        let size = CGSize(width: 200, height: 100)   // original centre (100, 50)
        for angle in [0.0, 30.0, -30.0, 90.0, -90.0, 180.0] {
            // At 90/-90 the canvas swaps dimensions; the rotation is always about each centre.
            let rotated = (abs(angle) == 90) ? CGSize(width: 100, height: 200) : size
            // A box at the ROTATED canvas's own centre must map back to the original's centre,
            // because the rotation pivots about each canvas centre.
            let box = CGRect(x: rotated.width / 2 - 10, y: rotated.height / 2 - 10, width: 20, height: 20)
            let out = RotatedBoxMapping.unmap(box, degrees: angle, originalSize: size, rotatedSize: rotated)
            XCTAssertEqual(out.midX, 100, accuracy: 1e-6, "centre x at \(angle)deg")
            XCTAssertEqual(out.midY, 50, accuracy: 1e-6, "centre y at \(angle)deg")
        }
    }

    func test_ninetyDegrees_mapsKnownCornerBox() {
        // Original 200x100. Rotated canvas (90deg CCW on-screen) is 100x200.
        // A point that ends up at the rotated canvas's top-left (small x, small y) corresponds,
        // under a 90deg CCW y-down rotation, to the original's bottom-left region.
        //
        // Derivation: unmap applies the inverse rotation (-90deg). For a vector v in the rotated
        // canvas (origin at rotated centre 50,100), -90deg y-down maps (vx,vy) -> (vy, -vx).
        // Take a box near the rotated TOP-LEFT corner: centre (10, 10) -> v = (-40, -90).
        // Inverse: (vy, -vx) = (-90, 40). Original centre (100, 50) -> (10, 90).
        let size = CGSize(width: 200, height: 100)
        let rotated = CGSize(width: 100, height: 200)
        let box = CGRect(x: 4, y: 4, width: 12, height: 12)   // centre (10, 10)
        let out = RotatedBoxMapping.unmap(box, degrees: 90, originalSize: size, rotatedSize: rotated)
        XCTAssertEqual(out.midX, 10, accuracy: 1e-6)
        XCTAssertEqual(out.midY, 90, accuracy: 1e-6)
        XCTAssertEqual(out.width, 12, accuracy: 1e-6)
        XCTAssertEqual(out.height, 12, accuracy: 1e-6)
    }

    func test_roundTrip_rotateThenUnmap_recoversOriginalCentre() {
        // Forward-rotate a box centre into the rotated canvas, then unmap; centre must return.
        let size = CGSize(width: 200, height: 100)
        let original = CGRect(x: 30, y: 25, width: 20, height: 20)   // centre (40, 35)
        for angle in [30.0, -30.0, 45.0, -60.0] {
            // Forward rotation of the centre about the original centre, into a same-origin canvas.
            // (For an in-plane rotation with an equal-size canvas the centre stays the canvas centre.)
            let oc = CGPoint(x: size.width / 2, y: size.height / 2)
            let v = CGPoint(x: original.midX - oc.x, y: original.midY - oc.y)
            let t = angle * .pi / 180.0
            let fx = Double(v.x) * cos(t) - Double(v.y) * sin(t)
            let fy = Double(v.x) * sin(t) + Double(v.y) * cos(t)
            let forwardCentre = CGPoint(x: CGFloat(fx) + oc.x, y: CGFloat(fy) + oc.y)
            let forwardBox = CGRect(x: forwardCentre.x - original.width / 2,
                                    y: forwardCentre.y - original.height / 2,
                                    width: original.width, height: original.height)
            let out = RotatedBoxMapping.unmap(forwardBox, degrees: angle,
                                              originalSize: size, rotatedSize: size)
            XCTAssertEqual(out.midX, original.midX, accuracy: 1e-6, "roundtrip x at \(angle)")
            XCTAssertEqual(out.midY, original.midY, accuracy: 1e-6, "roundtrip y at \(angle)")
        }
    }
}
