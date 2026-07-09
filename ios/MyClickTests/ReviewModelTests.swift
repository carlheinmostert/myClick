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

    // AH33 — BLURRING a recognised face CLEARS its identity: the loupe's Blur action runs through
    // `ReviewFace.setHidden(true)`, which must drop the match + name so the face becomes a hidden UNNAMED face.
    func test_setHidden_blurringMatchedFace_clearsNameAndMatch() {
        var f = ReviewFace(rect: CGRect(x: 0, y: 0, width: 10, height: 10),
                           isMatch: true, isHidden: false, name: "Mia")
        f.setHidden(true)                  // BLUR
        XCTAssertTrue(f.isHidden)
        XCTAssertFalse(f.isMatch)          // identity cleared
        XCTAssertEqual(f.name, "")         // name cleared
    }

    // AH33 — blur-then-unblur does NOT restore the old name: the unblur direction never touches identity, so the
    // face comes back VISIBLE and UNNAMED (the user re-identifies via the menu if they want it back).
    func test_setHidden_blurThenUnblur_doesNotRestoreName() {
        var f = ReviewFace(rect: CGRect(x: 0, y: 0, width: 10, height: 10),
                           isMatch: true, isHidden: false, name: "Mia")
        f.setHidden(true)                  // BLUR -> identity gone
        f.setHidden(false)                 // UNBLUR
        XCTAssertFalse(f.isHidden)         // visible again
        XCTAssertFalse(f.isMatch)          // ...but NOT re-matched
        XCTAssertEqual(f.name, "")         // ...and NOT renamed
    }

    // AH33 — UNBLURRING (revealing) never clears identity on its own: a recognised face revealed (e.g. the user
    // keeps a known person sharp) keeps its name + match.
    func test_setHidden_unblurringMatchedFace_keepsIdentity() {
        var f = ReviewFace(rect: CGRect(x: 0, y: 0, width: 10, height: 10),
                           isMatch: true, isHidden: true, name: "Sam")
        f.setHidden(false)                 // UNBLUR a recognised (but obscured) face
        XCTAssertFalse(f.isHidden)
        XCTAssertTrue(f.isMatch)           // identity preserved
        XCTAssertEqual(f.name, "Sam")
    }

    // Show-anyway = A (#669): revealing an UNNAMED stranger is an editorial reveal — clear for develop,
    // but Stream must re-obscure (no person id).
    func test_setHidden_unblurringStranger_setsEditorialReveal() {
        var f = ReviewFace(rect: CGRect(x: 0, y: 0, width: 10, height: 10),
                           isMatch: false, isHidden: true)
        f.setHidden(false)
        XCTAssertFalse(f.isHidden)
        XCTAssertTrue(f.editorialReveal)
        XCTAssertNil(f.personID)
    }

    // Re-blurring clears the editorial reveal (AH33 parity for Show-anyway).
    func test_setHidden_reblurringEditorialReveal_clearsFlag() {
        var f = ReviewFace(rect: CGRect(x: 0, y: 0, width: 10, height: 10),
                           isMatch: false, isHidden: true)
        f.setHidden(false)
        XCTAssertTrue(f.editorialReveal)
        f.setHidden(true)
        XCTAssertFalse(f.editorialReveal)
        XCTAssertTrue(f.isHidden)
    }

    static func solid() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }
}
