import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// The live path renders at LIVE quality in the processor's configured style — proven with a
/// recording fake obscurer (no Vision, no camera; `obscureOnly` never touches the pipeline).
final class FrameProcessorStyleTests: XCTestCase {
    private struct NoFacePipeline: RecognitionPipeline {
        func detectFaces(in image: CGImage) -> [FaceBox] { [] }
        func embed(face: CGImage) throws -> Embedding { try Embedding(values: [Float](repeating: 1, count: 512)) }
        func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
            MatchResult(person: nil, similarity: 0, isMatch: false)
        }
    }

    private final class RecordingObscurer: ImageObscuring {
        var seen: [(style: ObscureStyle, quality: StyleFill.Quality)] = []
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            seen.append((style, quality))
            return image
        }
    }

    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    /// `obscureOnly` (the throttled between-detections render) uses the processor's liveStyle at
    /// `.live` quality.
    func test_obscureOnly_usesLiveStyle_atLiveQuality() {
        let recorder = RecordingObscurer()
        let processor = FrameProcessor(pipeline: NoFacePipeline(),
                                       obscurer: recorder,
                                       liveStyle: .mosaic(.hex))
        _ = processor.obscureOnly(blank(32), blurring: [CGRect(x: 4, y: 4, width: 8, height: 8)])
        XCTAssertEqual(recorder.seen.count, 1)
        XCTAssertEqual(recorder.seen[0].style, .mosaic(.hex))
        XCTAssertEqual(recorder.seen[0].quality, .live)
    }

    /// Production live (nil override) is always square mosaic — Settings Strangers is ignored on
    /// the viewfinder path so watercolor/sticker/etc. never show as stand-ins.
    func test_productionLive_alwaysSquareMosaic_ignoresSettings() {
        let recorder = RecordingObscurer()
        let processor = FrameProcessor(pipeline: NoFacePipeline(), obscurer: recorder)
        XCTAssertEqual(processor.liveStyle, .mosaic(.square))
        _ = processor.obscureOnly(blank(32), blurring: [CGRect(x: 4, y: 4, width: 8, height: 8)])
        XCTAssertEqual(recorder.seen.count, 1)
        XCTAssertEqual(recorder.seen[0].style, .mosaic(.square))
        XCTAssertEqual(recorder.seen[0].quality, .live)
    }
}
