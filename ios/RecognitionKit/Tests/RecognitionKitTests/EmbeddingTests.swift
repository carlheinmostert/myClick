import XCTest
import Foundation
@testable import RecognitionKit

final class EmbeddingTests: XCTestCase {
    func test_blobRoundTrip_preservesValues() throws {
        let raw = (0..<512).map { Float($0 % 7) - 3 }
        let e = try Embedding(values: raw)
        let restored = try Embedding(blob: e.blob)
        XCTAssertEqual(restored.values.count, 512)
        // After defensive L2 re-normalisation, the unit-norm vectors match.
        for i in 0..<512 {
            XCTAssertEqual(restored.values[i], e.values[i], accuracy: 1e-5)
        }
    }

    func test_isUnitNorm_afterInit() throws {
        let e = try Embedding(values: (0..<512).map { _ in Float.random(in: -1...1) })
        let norm = sqrt(e.values.reduce(0) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1.0, accuracy: 1e-4)
    }

    func test_cosineSimilarity_ofIdenticalVectors_isOne() throws {
        let e = try Embedding(values: (0..<512).map { _ in Float.random(in: -1...1) })
        XCTAssertEqual(e.cosineSimilarity(to: e), 1.0, accuracy: 1e-4)
    }

    func test_blob_is2048Bytes() throws {
        let e = try Embedding(values: (0..<512).map { _ in 1 })
        XCTAssertEqual(e.blob.count, 2048)
    }

    // MARK: - Throwing init on malformed input (Refs #297)

    /// A wrong-length `[Float]` is rejected with a typed error rather than trapping, so untrusted
    /// input fails closed instead of crashing the app.
    func test_init_values_wrongLength_throwsDimensionError() {
        XCTAssertThrowsError(try Embedding(values: [Float](repeating: 0, count: 511))) { error in
            guard let dimError = error as? EmbeddingDimensionError else {
                return XCTFail("expected EmbeddingDimensionError, got \(error)")
            }
            XCTAssertEqual(dimError.actual, 511)
            XCTAssertEqual(dimError.expected, Embedding.dimension)
        }
    }

    /// A wrong-length `Data` blob is rejected with a typed error rather than trapping.
    func test_init_blob_wrongLength_throwsDimensionError() {
        XCTAssertThrowsError(try Embedding(blob: Data(repeating: 0, count: 100))) { error in
            guard let dimError = error as? EmbeddingDimensionError else {
                return XCTFail("expected EmbeddingDimensionError, got \(error)")
            }
            XCTAssertEqual(dimError.actual, 100)
            XCTAssertEqual(dimError.expected, Embedding.byteLength)
        }
    }

    /// A correctly-sized input still constructs successfully — behaviour preserved for valid input.
    func test_init_values_correctLength_succeeds() throws {
        let e = try Embedding(values: [Float](repeating: 1, count: 512))
        XCTAssertEqual(e.values.count, 512)
    }

    // MARK: - Privacy-core maths (Refs #76)

    /// A constructed embedding is exactly unit-norm: the sum of squares equals 1 to 1e-6.
    /// This is the invariant the cosine-similarity short-cut (dot == cosine) depends on, so a
    /// regression in `l2normalised` must fail here before it silently skews every match score.
    func test_l2normalised_yieldsUnitVector_sumOfSquaresIsOne() throws {
        // Non-trivial, non-uniform raw values so the normalisation actually has work to do.
        let raw = (0..<512).map { Float($0 % 13) - 6 }
        let e = try Embedding(values: raw)
        // Accumulate in Double: summing 512 Float squares in Float loses ~1e-6 of precision to
        // rounding, which would mask (or falsely flag) a real normalisation regression. The vector
        // itself is unit-norm; the Double accumulator measures that faithfully to 1e-6.
        let sumOfSquares = e.values.reduce(0.0) { $0 + Double($1) * Double($1) }
        XCTAssertEqual(sumOfSquares, 1.0, accuracy: 1e-6)
    }

    /// Two orthogonal vectors have zero cosine similarity. Built from disjoint basis slots so the
    /// dot product is exactly zero regardless of normalisation.
    func test_cosineSimilarity_ofOrthogonalVectors_isZero() throws {
        var aRaw = [Float](repeating: 0, count: 512); aRaw[0] = 1
        var bRaw = [Float](repeating: 0, count: 512); bRaw[1] = 1
        let a = try Embedding(values: aRaw)
        let b = try Embedding(values: bRaw)
        XCTAssertEqual(a.cosineSimilarity(to: b), 0.0, accuracy: 1e-6)
    }

    /// Hand-computed known value: a = [3, 4, 0, ...], b = [1, 0, 0, ...].
    /// After L2-normalisation a -> [0.6, 0.8, 0, ...] (3-4-5 triangle) and b -> [1, 0, ...],
    /// so cosine == dot == 0.6 exactly. Pins the absolute scale of the score, not just ordering.
    func test_cosineSimilarity_handComputedKnownValue() throws {
        var aRaw = [Float](repeating: 0, count: 512); aRaw[0] = 3; aRaw[1] = 4
        var bRaw = [Float](repeating: 0, count: 512); bRaw[0] = 1
        let a = try Embedding(values: aRaw)
        let b = try Embedding(values: bRaw)
        XCTAssertEqual(a.cosineSimilarity(to: b), 0.6, accuracy: 1e-6)
        // Symmetric: order must not change the score.
        XCTAssertEqual(b.cosineSimilarity(to: a), 0.6, accuracy: 1e-6)
    }

    // MARK: - Single cosine implementation (Refs #614)

    /// The raw-blob `MobileFaceNetEmbedder.cosineSimilarity` and the `Embedding.cosineSimilarity`
    /// path must return byte-identical scores for the same two vectors — both now funnel through the
    /// single `Embedding.unitDotProduct` implementation, so a precision change to one can never leave
    /// the other behind (the bench/phone drift the consolidation prevents). #614.
    func test_rawBlobAndEmbeddingCosine_agreeExactly() throws {
        var aRaw = [Float](repeating: 0, count: 512); aRaw[0] = 3; aRaw[1] = 4
        var bRaw = [Float](repeating: 0, count: 512); bRaw[0] = 1; bRaw[7] = 2
        let a = try Embedding(values: aRaw)
        let b = try Embedding(values: bRaw)

        let viaEmbedding = a.cosineSimilarity(to: b)
        let viaBlob = MobileFaceNetEmbedder.cosineSimilarity(a.blob, b.blob)
        XCTAssertEqual(viaEmbedding, viaBlob, accuracy: 0,
                       "the two cosine paths must be the SAME implementation, not merely close")
    }
}
