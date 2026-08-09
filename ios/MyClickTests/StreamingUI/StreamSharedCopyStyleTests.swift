import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

final class StreamSharedCopyStyleTests: XCTestCase {

    /// Records the style/quality it was asked for; returns the input so the JPEG round-trips.
    private final class RecordingObscurer: ImageObscuring {
        var seenStyles: [ObscureStyle] = []
        var seenQualities: [StyleFill.Quality] = []
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            seenStyles.append(style); seenQualities.append(quality); return image
        }
    }

    private struct NoPersonMasker: PersonInstanceMasking {
        func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage? { nil }
    }

    private func blankJPEG(_ side: Int) throws -> Data {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try ImageCodec.encodeJPEG(ctx.makeImage()!)
    }

    private func face(_ personID: UUID?) -> FaceRecord {
        FaceRecord(rect: CGRect(x: 0, y: 0, width: 10, height: 10), isMatch: true, isHidden: false,
                   source: "detected", shape: "rect", name: nil, personID: personID)
    }

    /// A sharing-off subject is re-blurred in the REQUESTED STYLE at develop quality — never a foreign fill.
    func test_build_reblursInRequestedStyle() throws {
        let off = UUID()
        let obscurer = RecordingObscurer()
        let copy = StreamSharedCopy(obscurer: obscurer)
        let result = try copy.build(reviewedJPEG: blankJPEG(120), faces: [face(off)],
                                    distributeByPerson: [:], style: .mosaic(.hex))
        XCTAssertEqual(result.blurredPersonIDs, [off])
        XCTAssertEqual(obscurer.seenStyles, [.mosaic(.hex)])
        XCTAssertEqual(obscurer.seenQualities, [.develop])
    }

    /// Back-compat: the pre-Phase-2 call shape (no style) still compiles and defaults to the factory style.
    func test_build_defaultStyle_isFactoryDefault() throws {
        let off = UUID()
        let obscurer = RecordingObscurer()
        let copy = StreamSharedCopy(obscurer: obscurer)
        _ = try copy.build(reviewedJPEG: blankJPEG(64), faces: [face(off)], distributeByPerson: [:])
        XCTAssertEqual(obscurer.seenStyles, [.factoryDefault])
    }

    /// All-clear still short-circuits to the reviewed bytes untouched (no re-obscure).
    func test_build_allClear_returnsReviewedUntouched() throws {
        let cleared = UUID()
        let obscurer = RecordingObscurer()
        let reviewed = try blankJPEG(64)
        let copy = StreamSharedCopy(obscurer: obscurer)
        let result = try copy.build(reviewedJPEG: reviewed, faces: [face(cleared)],
                                    distributeByPerson: [cleared: true], style: .painterly(.dots))
        XCTAssertTrue(result.blurredPersonIDs.isEmpty)
        XCTAssertTrue(obscurer.seenStyles.isEmpty)
        XCTAssertEqual(result.jpeg, reviewed)
    }

    func test_build_dofCopy_usesWholePersonPathInPersistedStyle() throws {
        let off = UUID()
        let faceOnly = RecordingObscurer()
        let wholeBodyFacePass = RecordingObscurer()
        let wholeBody = WholePersonObscurer(
            masker: NoPersonMasker(),
            faceObscurer: wholeBodyFacePass
        )
        let copy = StreamSharedCopy(obscurer: faceOnly, wholePerson: wholeBody)

        _ = try copy.build(
            reviewedJPEG: blankJPEG(120),
            faces: [face(off)],
            distributeByPerson: [:],
            style: .mosaic(.crystal),
            dofApplied: true
        )

        XCTAssertTrue(faceOnly.seenStyles.isEmpty,
                      "DoF Stream copies must not fall back to face-only masking")
        XCTAssertEqual(wholeBodyFacePass.seenStyles, [.mosaic(.crystal)])
        XCTAssertEqual(wholeBodyFacePass.seenQualities, [.develop])
    }
}
