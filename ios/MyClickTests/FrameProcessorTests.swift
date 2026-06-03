import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// Fake pipeline: embeds each face crop as a ONE-HOT unit vector keyed by the crop's pixel
/// width. One-hot vectors are already L2-normalised, so they survive Embedding's internal
/// normalisation (unlike encoding an id in a single magnitude, which normalisation erases).
/// The "enrolled" person is the face whose width == knownWidth.
private struct WidthKeyedPipeline: RecognitionPipeline {
    let faces: [FaceBox]
    let knownWidth: Int
    var matchedPerson: EnrolledPerson? = nil   // returned on a match so the name can be asserted
    func detectFaces(in image: CGImage) -> [FaceBox] { faces }
    func embed(face: CGImage) throws -> Embedding {
        var v = [Float](repeating: 0, count: 512)
        v[face.width % 512] = 1
        return Embedding(values: v)
    }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        let matched = e.values[knownWidth % 512] == 1
        return MatchResult(person: matched ? matchedPerson : nil,
                           similarity: matched ? 1 : 0, isMatch: matched)
    }
}

private struct ThrowingEmbedPipeline: RecognitionPipeline {
    let faces: [FaceBox]
    struct E: Error {}
    func detectFaces(in image: CGImage) -> [FaceBox] { faces }
    func embed(face: CGImage) throws -> Embedding { throw E() }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        MatchResult(person: nil, similarity: 0, isMatch: false)
    }
}

/// Test double recording which boxes it was asked to blur.
struct SpyObscurer: ImageObscuring {
    let onBlur: ([CGRect]) -> Void
    func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? {
        onBlur(boxes); return image
    }
}

final class FrameProcessorTests: XCTestCase {
    private func solid(_ w: Int, _ h: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    func test_blursStrangersKeepsMatched() {
        let img = solid(200, 200)
        // One face crop of width 40 (stranger), one of width 60 (the enrolled person).
        let faces = [FaceBox(rect: CGRect(x: 0, y: 0, width: 40, height: 40)),
                     FaceBox(rect: CGRect(x: 100, y: 100, width: 60, height: 60))]
        let pipeline = WidthKeyedPipeline(faces: faces, knownWidth: 60)
        var blurred: [CGRect] = []
        let proc = FrameProcessor(pipeline: pipeline, obscurer: SpyObscurer { blurred = $0 })
        _ = proc.process(img, roster: [])
        XCTAssertEqual(blurred, [CGRect(x: 0, y: 0, width: 40, height: 40)]) // only the stranger
    }

    func test_surfacesRecognisedFacesWithName_notStrangers() {
        let img = solid(200, 200)
        // Stranger crop (width 40) + enrolled person crop (width 60).
        let faces = [FaceBox(rect: CGRect(x: 0, y: 0, width: 40, height: 40)),
                     FaceBox(rect: CGRect(x: 100, y: 100, width: 60, height: 60))]
        let person = EnrolledPerson(name: "Ada", templates: [])
        let pipeline = WidthKeyedPipeline(faces: faces, knownWidth: 60, matchedPerson: person)
        let proc = FrameProcessor(pipeline: pipeline, obscurer: SpyObscurer { _ in })
        let result = proc.process(img, roster: [])
        // Only the matched face is surfaced — with its box and the matched person's name. The
        // stranger is NOT in the recognised list (its embedding is discarded after the decision).
        XCTAssertEqual(result?.recognised,
                       [RecognisedFace(rect: CGRect(x: 100, y: 100, width: 60, height: 60), name: "Ada")])
    }

    func test_noRecognisedFacesWhenAllStrangers() {
        let img = solid(200, 200)
        let faces = [FaceBox(rect: CGRect(x: 0, y: 0, width: 40, height: 40))]
        let pipeline = WidthKeyedPipeline(faces: faces, knownWidth: 60) // nothing matches width 40
        let proc = FrameProcessor(pipeline: pipeline, obscurer: SpyObscurer { _ in })
        let result = proc.process(img, roster: [])
        XCTAssertEqual(result?.recognised, [])
    }

    func test_failClosed_blursFaceWhenEmbedThrows() {
        let img = solid(200, 200)
        let faces = [FaceBox(rect: CGRect(x: 10, y: 10, width: 30, height: 30))]
        var blurred: [CGRect] = []
        let proc = FrameProcessor(pipeline: ThrowingEmbedPipeline(faces: faces),
                                  obscurer: SpyObscurer { blurred = $0 })
        let result = proc.process(img, roster: [])
        XCTAssertEqual(blurred, [CGRect(x: 10, y: 10, width: 30, height: 30)])
        // Undecidable face is obscured, not surfaced as recognised.
        XCTAssertEqual(result?.recognised, [])
    }
}
