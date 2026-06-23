import XCTest
import CoreImage
import CoreGraphics
@testable import RecognitionKit

final class EmbedderTests: XCTestCase {
    private func loadFixture(_ base: String) throws -> CGImage {
        let exts = ["jpg", "jpeg", "JPG", "JPEG", "heic", "HEIC", "png", "PNG"]
        var url: URL?
        for e in exts {
            if let u = Bundle.module.url(forResource: base, withExtension: e) { url = u; break }
        }
        guard let found = url else {
            throw XCTSkip("fixture \(base) not present; drop local face images to run this test")
        }
        let ci = try XCTUnwrap(CIImage(contentsOf: found, options: [.applyOrientationProperty: true]))
        let ctx = CIContext()
        return try XCTUnwrap(ctx.createCGImage(ci, from: ci.extent))
    }

    /// Detect the largest face in the fixture, crop to it, and embed — mirrors the real pipeline.
    private func embedFace(_ base: String) throws -> Embedding {
        let img = try loadFixture(base)
        let boxes = try FaceDetector().detectFaces(in: img)
        let largest = try XCTUnwrap(boxes.max(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }))
        let crop = try XCTUnwrap(img.cropping(to: largest.rect))
        return try FaceEmbedder().embed(face: crop)
    }

    func test_embed_producesUnitNorm512() throws {
        let e = try embedFace("personA_1")
        XCTAssertEqual(e.values.count, 512)
        let norm = sqrt(e.values.reduce(0) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1.0, accuracy: 1e-3)
    }

    func test_samePerson_scoresHigherThanDifferentPerson() throws {
        // Two photos of person A; person B is a different individual.
        let a1 = try embedFace("personA_1")
        let a2 = try embedFace("personA_2")
        let b1 = try embedFace("personB_1")
        let same = a1.cosineSimilarity(to: a2)
        let diff = a1.cosineSimilarity(to: b1)
        XCTAssertGreaterThan(same, diff)
        // Absolute sanity bounds, not just relative ordering: a near-random or broken
        // model can still satisfy same > diff (e.g. 0.51 > 0.50) while being useless. The
        // Matcher's match threshold sits in roughly the 0.3-0.7 band depending on config,
        // so a real embedder should clear ~0.6 comfortably for the same person and fall
        // below ~0.5 for different people. These bounds bracket that band so a degenerate
        // model fails loud rather than sliding through on ordering alone.
        XCTAssertGreaterThan(same, 0.6, "same-person similarity should sit well above the match threshold")
        XCTAssertLessThan(diff, 0.5, "different-person similarity should sit below the match threshold's safety margin")
    }

    func test_embed_isDeterministic() throws {
        let e1 = try embedFace("personA_1")
        let e2 = try embedFace("personA_1")
        XCTAssertEqual(e1.cosineSimilarity(to: e2), 1.0, accuracy: 1e-4)
    }

    // MARK: - Fail-closed on blob size mismatch (Refs #174)

    /// A mismatched-length blob pair must NOT return NaN (which compares false
    /// against any threshold and silently flips a keep/blur decision). It must
    /// return the lowest similarity so the pair is treated as a non-match.
    func test_cosineSimilarity_sizeMismatch_failsClosedNotNaN() {
        let valid = Data(count: MobileFaceNetEmbedder.embeddingByteLength)
        let shortBlob = Data(count: MobileFaceNetEmbedder.embeddingByteLength - 4)

        let s = MobileFaceNetEmbedder.cosineSimilarity(valid, shortBlob)
        XCTAssertFalse(s.isNaN, "size mismatch must not yield NaN")
        XCTAssertEqual(s, -1.0, "size mismatch must fail closed to the lowest similarity")

        // Both orderings, and an empty blob, must behave the same.
        XCTAssertEqual(MobileFaceNetEmbedder.cosineSimilarity(shortBlob, valid), -1.0)
        XCTAssertEqual(MobileFaceNetEmbedder.cosineSimilarity(valid, Data()), -1.0)
    }

    /// A mismatched similarity must fall below any plausible match threshold,
    /// so the keep/blur decision lands on "obscure".
    func test_cosineSimilarity_sizeMismatch_belowMatchThreshold() {
        let valid = Data(count: MobileFaceNetEmbedder.embeddingByteLength)
        let longBlob = Data(count: MobileFaceNetEmbedder.embeddingByteLength + 4)
        let s = MobileFaceNetEmbedder.cosineSimilarity(valid, longBlob)
        XCTAssertLessThan(s, Matcher.defaultThreshold, "mismatch must fail the match threshold")
    }
}
