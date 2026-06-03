import XCTest
import CoreGraphics
@testable import MyClick

final class ReviewModelTests: XCTestCase {
    private func face(_ x: CGFloat, match: Bool, hidden: Bool) -> ReviewFace {
        ReviewFace(rect: CGRect(x: x, y: 0, width: 10, height: 10), isMatch: match, isHidden: hidden)
    }

    func test_counts_reflectMatchAndHiddenState() {
        let item = ReviewItem(id: UUID(), original: Self.solid(),
            faces: [face(0, match: true, hidden: false),     // yours, kept
                    face(20, match: false, hidden: true),    // stranger, hidden
                    face(40, match: false, hidden: false)])  // stranger, revealed by user
        XCTAssertEqual(item.hiddenCount, 1)
        XCTAssertEqual(item.keptYoursCount, 1)
        XCTAssertEqual(item.blurRects.count, 1)
        XCTAssertEqual(item.blurRects.first?.minX, 20)
    }

    static func solid() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }
}
