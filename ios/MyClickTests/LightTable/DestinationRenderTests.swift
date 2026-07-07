import XCTest
import CoreGraphics
@testable import MyClick

@MainActor
final class DestinationRenderTests: XCTestCase {

    /// Records the (boxes, style, quality) it was asked to obscure with, and returns the input
    /// unchanged — so tests assert on WHAT was requested without depending on CoreImage output.
    private final class RecordingObscurer: ImageObscuring {
        var seenBoxes: [[CGRect]] = []
        var seenStyles: [ObscureStyle] = []
        var seenQualities: [StyleFill.Quality] = []
        var returnNil = false
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            seenBoxes.append(boxes)
            seenStyles.append(style)
            seenQualities.append(quality)
            return returnNil ? nil : image
        }
    }

    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private func face(_ personID: PersonID?, hidden: Bool = false, match: Bool = true,
                      x: CGFloat = 0) -> FaceRecord {
        FaceRecord(rect: CGRect(x: x, y: 0, width: 10, height: 10), isMatch: match, isHidden: hidden,
                   source: "detected", shape: "rect", name: nil, personID: personID)
    }

    /// The reblur rect derivation is the SAME fail-closed rule the seal path uses: a recognised,
    /// not-hidden subject whose distribute flag is not an explicit `true` is re-blurred.
    func test_reblurRects_failClosed_onlyExplicitTrueStaysClear() {
        let cleared = UUID(), off = UUID(), unknown = UUID()
        let faces = [
            face(cleared, x: 0),                 // explicit true -> clear
            face(off, x: 20),                    // explicit false -> reblur
            face(unknown, x: 40),                // absent from map -> reblur (fail-closed)
            face(nil, x: 60),                    // stranger/manual (no person id) -> skip (already obscured)
            face(cleared, hidden: true, x: 80),  // already hidden -> skip (already blurred)
        ]
        let distribute: [PersonID: Bool] = [cleared: true, off: false]
        let (rects, ids) = DestinationRender.reblurRects(faces: faces, distributeByPerson: distribute)
        XCTAssertEqual(ids, [off, unknown])
        XCTAssertEqual(Set(rects.map(\.origin.x)), [20, 40])
    }

    /// resolve() adds the reblur boxes in the REQUESTED style at develop quality, and reports who it blurred.
    func test_resolve_reblursInRequestedStyleAndQuality() throws {
        let off = UUID()
        let obscurer = RecordingObscurer()
        let render = DestinationRender(obscurer: obscurer)
        let result = try XCTUnwrap(render.resolve(
            reviewed: blank(120),
            faces: [face(off, x: 20)],
            distributeByPerson: [:],                      // off is unknown -> reblur
            style: .painterly(.watercolor), quality: .develop))
        XCTAssertEqual(result.reblurredPersonIDs, [off])
        XCTAssertEqual(obscurer.seenStyles, [.painterly(.watercolor)])
        XCTAssertEqual(obscurer.seenQualities, [.develop])
        XCTAssertEqual(obscurer.seenBoxes.first?.map(\.origin.x), [20])
    }

    /// Everyone sharing-on -> NO extra obscure call; the reviewed image is returned as-is.
    func test_resolve_allClear_returnsReviewedUntouched_noObscureCall() throws {
        let cleared = UUID()
        let obscurer = RecordingObscurer()
        let render = DestinationRender(obscurer: obscurer)
        let reviewed = blank(64)
        let result = try XCTUnwrap(render.resolve(
            reviewed: reviewed, faces: [face(cleared)],
            distributeByPerson: [cleared: true], style: .mosaic(.square), quality: .develop))
        XCTAssertTrue(result.reblurredPersonIDs.isEmpty)
        XCTAssertTrue(obscurer.seenBoxes.isEmpty, "no sharing-off subjects -> no re-obscure")
        XCTAssertEqual(result.image.width, reviewed.width)
    }

    /// FAIL-CLOSED: a nil obscure result yields a nil resolve (the caller must not show a clear copy).
    func test_resolve_obscureFailure_returnsNil() {
        let off = UUID()
        let obscurer = RecordingObscurer(); obscurer.returnNil = true
        let render = DestinationRender(obscurer: obscurer)
        XCTAssertNil(render.resolve(reviewed: blank(64), faces: [face(off)],
                                    distributeByPerson: [:], style: .mosaic(.square), quality: .develop))
    }
}
