import XCTest
@testable import RecognitionKit

/// Verifies the set-cohesion accessors (Signal A, #282). Cohesion is the mean pairwise cosine across a
/// person's captures, computed with the SAME `Embedding.cosineSimilarity` the matcher uses, so the bench,
/// the app, and these tests agree. Built from one-hot (orthogonal -> cosine 0) and identical (cosine 1)
/// embeddings so the expected values are exact.
final class SetQualityTests: XCTestCase {

    /// A capture whose embedding is the `axis`-th one-hot basis vector (unit norm already). Orthogonal axes
    /// have cosine 0; the same axis has cosine 1.
    private func capture(axis: Int, variant: String? = nil) -> QualityCapture {
        var v = [Float](repeating: 0, count: Embedding.dimension)
        v[axis] = 1
        // try! is honest: v is a statically-correct 512-d array (#297).
        return QualityCapture(pose: "p\(axis)", embedding: try! Embedding(values: v), score: 0.8,
                              yaw: 0, pitch: 0, variant: variant)
    }

    func test_cohesion_singleton_isNil_noPairPossible() {
        XCTAssertNil(SetQuality.cohesion([capture(axis: 0)]),
                     "a single capture has no pair to measure -> n/a, not a fabricated value")
    }

    func test_cohesion_empty_isNil() {
        XCTAssertNil(SetQuality.cohesion([]))
    }

    func test_cohesion_orthogonalPair_isZero() {
        // Two orthogonal embeddings: the single pair's cosine is 0, so the mean is 0.
        let c = try? XCTUnwrap(SetQuality.cohesion([capture(axis: 0), capture(axis: 1)]))
        XCTAssertEqual(c ?? .nan, 0, accuracy: 1e-6)
    }

    func test_cohesion_identicalCaptures_isOne() {
        // Three captures on the SAME axis: every pair cosine is 1, mean 1 (the over-cohesive / one-blink case).
        let c = try? XCTUnwrap(SetQuality.cohesion([capture(axis: 0), capture(axis: 0), capture(axis: 0)]))
        XCTAssertEqual(c ?? .nan, 1, accuracy: 1e-6)
    }

    func test_cohesion_isOneMinusSpread() {
        // Cohesion and spread are complements over the same pairs: cohesion == 1 - spread.
        let set = [capture(axis: 0), capture(axis: 1), capture(axis: 0)]
        let cohesion = try? XCTUnwrap(SetQuality.cohesion(set))
        XCTAssertEqual((cohesion ?? .nan) + SetQuality.spread(set), 1, accuracy: 1e-6)
    }

    func test_meanPairwiseSimilarity_matchesCohesion() {
        let set = [capture(axis: 0), capture(axis: 1), capture(axis: 2)]
        XCTAssertEqual(SetQuality.cohesion(set), SetQuality.meanPairwiseSimilarity(set))
    }

    func test_meanPairwiseSimilarity_belowTwoCaptures_isNil() {
        XCTAssertNil(SetQuality.meanPairwiseSimilarity([capture(axis: 0)]))
        XCTAssertNil(SetQuality.meanPairwiseSimilarity([]))
    }

    func test_cohesion_threeOrthogonal_isZero() {
        // All three pairs orthogonal -> mean 0.
        let c = try? XCTUnwrap(SetQuality.cohesion([capture(axis: 0), capture(axis: 1), capture(axis: 2)]))
        XCTAssertEqual(c ?? .nan, 0, accuracy: 1e-6)
    }
}
