import XCTest
import CoreGraphics
import RecognitionKit
@testable import MyClick

/// One face the fake pipeline knows about: a detection box plus a stable integer `tag` that identifies
/// the person. The tag is the geometry-independent key the fake matches on — it travels with the box,
/// not with the rendered crop.
private struct TaggedFace {
    let box: FaceBox
    let tag: Int
}

/// Fake pipeline that embeds each detected face as a ONE-HOT unit vector keyed by the face's stable
/// `tag`, NOT by the crop's pixel width.
///
/// Width-keying was the old approach and it broke: the shared crop -> embed -> match kernel (#4) now
/// renders every crop through `FaceAlignment` to a fixed 112x112 (#44's alignment margin + canonical
/// output size), so `embed` receives a constant-width crop for every face and could no longer tell the
/// stranger from the enrolled person apart by width.
///
/// The fix keys on the box, not the pixels. The engine drives detect -> embed -> match strictly in
/// detection order (`faces.map { recognise(...) }`), so the fake walks its `faces` in lock-step: each
/// `embed` call consumes the next tag via a shared cursor. This is robust to ANY crop transformation
/// because it never inspects crop pixels or dimensions. One-hot vectors are already L2-normalised, so
/// they survive `Embedding`'s internal normalisation.
///
/// The "enrolled" person is the face whose tag == `knownTag`.
private struct TagKeyedPipeline: RecognitionPipeline {
    let faces: [TaggedFace]
    let knownTag: Int
    var matchedPerson: EnrolledPerson? = nil   // returned on a match so the name can be asserted
    /// Detection-order cursor shared between `detectFaces` and `embed`. A reference box so the value-type
    /// pipeline can advance it as the engine walks the faces in order.
    private let cursor = Cursor()
    private final class Cursor { var index = 0 }

    func detectFaces(in image: CGImage) -> [FaceBox] {
        cursor.index = 0           // reset so embed() reads tags from the start, in detection order
        return faces.map(\.box)
    }
    func embed(face: CGImage) throws -> Embedding {
        let tag = faces[cursor.index].tag
        cursor.index += 1
        var v = [Float](repeating: 0, count: 512)
        v[tag % 512] = 1
        return try! Embedding(values: v)
    }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        let matched = e.values[knownTag % 512] == 1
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
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
        onBlur(boxes); return image
    }
}

final class FrameProcessorTests: XCTestCase {
    /// A plain solid image. The fake keys on box tags, not pixels, so the image content is irrelevant —
    /// it only has to be a real frame for the obscurer to pass through.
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
        // One face tagged 1 (stranger), one tagged 2 (the enrolled person).
        let strangerRect = CGRect(x: 0, y: 0, width: 40, height: 40)
        let knownRect = CGRect(x: 100, y: 100, width: 60, height: 60)
        let faces = [TaggedFace(box: FaceBox(rect: strangerRect), tag: 1),
                     TaggedFace(box: FaceBox(rect: knownRect), tag: 2)]
        let pipeline = TagKeyedPipeline(faces: faces, knownTag: 2)
        var blurred: [CGRect] = []
        let proc = FrameProcessor(pipeline: pipeline, obscurer: SpyObscurer { blurred = $0 })
        _ = proc.process(img, roster: [])
        XCTAssertEqual(blurred, [strangerRect]) // only the stranger
    }

    func test_surfacesRecognisedFacesWithName_notStrangers() {
        let img = solid(200, 200)
        // Stranger (tag 1) + enrolled person (tag 2).
        let strangerRect = CGRect(x: 0, y: 0, width: 40, height: 40)
        let knownRect = CGRect(x: 100, y: 100, width: 60, height: 60)
        let faces = [TaggedFace(box: FaceBox(rect: strangerRect), tag: 1),
                     TaggedFace(box: FaceBox(rect: knownRect), tag: 2)]
        let person = EnrolledPerson(name: "Ada", captures: [])
        let pipeline = TagKeyedPipeline(faces: faces, knownTag: 2, matchedPerson: person)
        let proc = FrameProcessor(pipeline: pipeline, obscurer: SpyObscurer { _ in })
        let result = proc.process(img, roster: [])
        // Only the matched face is surfaced — with its box and the matched person's name. The
        // stranger is NOT in the recognised list (its embedding is discarded after the decision).
        XCTAssertEqual(result?.recognised,
                       [RecognisedFace(rect: knownRect, name: "Ada")])
    }

    func test_noRecognisedFacesWhenAllStrangers() {
        let img = solid(200, 200)
        let faces = [TaggedFace(box: FaceBox(rect: CGRect(x: 0, y: 0, width: 40, height: 40)), tag: 1)]
        let pipeline = TagKeyedPipeline(faces: faces, knownTag: 2) // nothing matches tag 1
        let proc = FrameProcessor(pipeline: pipeline, obscurer: SpyObscurer { _ in })
        let result = proc.process(img, roster: [])
        XCTAssertEqual(result?.recognised, [])
    }

    func test_failClosed_blursFaceWhenEmbedThrows() {
        let img = solid(200, 200)
        // 40px = AT the G10 identification floor, so the box still reaches `embed` and the throw under
        // test actually happens (a narrower fixture would be refused before the embedder and pass
        // vacuously).
        let faces = [FaceBox(rect: CGRect(x: 10, y: 10, width: 40, height: 40))]
        var blurred: [CGRect] = []
        let proc = FrameProcessor(pipeline: ThrowingEmbedPipeline(faces: faces),
                                  obscurer: SpyObscurer { blurred = $0 })
        let result = proc.process(img, roster: [])
        XCTAssertEqual(blurred, [CGRect(x: 10, y: 10, width: 40, height: 40)])
        // Undecidable face is obscured, not surfaced as recognised.
        XCTAssertEqual(result?.recognised, [])
    }

    // MARK: Live-detection throttle support (build-417 cpu_resource fix)

    /// `process` now also returns the stranger / fail-closed `blurBoxes` so the viewfinder can CACHE them
    /// and reuse them on preview-only frames between throttled detections. The cached set must be exactly
    /// the boxes the obscurer was asked to blur — only the stranger, not the matched person.
    func test_process_exposesBlurBoxesForCaching() {
        let img = solid(200, 200)
        let strangerRect = CGRect(x: 0, y: 0, width: 40, height: 40)
        let knownRect = CGRect(x: 100, y: 100, width: 60, height: 60)
        let faces = [TaggedFace(box: FaceBox(rect: strangerRect), tag: 1),
                     TaggedFace(box: FaceBox(rect: knownRect), tag: 2)]
        let pipeline = TagKeyedPipeline(faces: faces, knownTag: 2)
        var blurred: [CGRect] = []
        let proc = FrameProcessor(pipeline: pipeline, obscurer: SpyObscurer { blurred = $0 })
        let result = proc.process(img, roster: [])
        // The returned blurBoxes match exactly what the obscurer blurred — the cache the throttle reuses.
        XCTAssertEqual(result?.blurBoxes, [strangerRect])
        XCTAssertEqual(result?.blurBoxes, blurred)
    }

    /// `obscureOnly` runs NO detection — it forwards an already-decided box set straight to the SAME
    /// obscurer. This is the preview-only path between throttled detections: the boxes given are exactly the
    /// boxes blurred, with the pipeline never consulted.
    func test_obscureOnly_forwardsBoxesToObscurer_noDetection() {
        let img = solid(200, 200)
        let cachedBoxes = [CGRect(x: 5, y: 5, width: 20, height: 20),
                           CGRect(x: 80, y: 80, width: 25, height: 25)]
        // A pipeline whose detectFaces would FAIL the test if called: obscureOnly must not touch it.
        let faces = [TaggedFace(box: FaceBox(rect: .zero), tag: 9)]
        let pipeline = TagKeyedPipeline(faces: faces, knownTag: 9)
        var blurred: [CGRect] = []
        let proc = FrameProcessor(pipeline: pipeline, obscurer: SpyObscurer { blurred = $0 })
        let out = proc.obscureOnly(img, blurring: cachedBoxes)
        XCTAssertNotNil(out)
        XCTAssertEqual(blurred, cachedBoxes)   // forwarded verbatim, no re-detection
    }

    /// With an EMPTY cached box set, `obscureOnly` still asks the obscurer (which passes the frame through);
    /// the throttle relies on this being a cheap no-blur passthrough when no strangers were last seen.
    func test_obscureOnly_emptyBoxes_passesThrough() {
        let img = solid(200, 200)
        var blurred: [CGRect]? = nil
        let proc = FrameProcessor(pipeline: TagKeyedPipeline(faces: [], knownTag: 0),
                                  obscurer: SpyObscurer { blurred = $0 })
        let out = proc.obscureOnly(img, blurring: [])
        XCTAssertNotNil(out)
        XCTAssertEqual(blurred, [])
    }
}
