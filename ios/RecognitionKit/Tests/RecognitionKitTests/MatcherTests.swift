import XCTest
@testable import RecognitionKit

final class MatcherTests: XCTestCase {
    private func emb(_ seed: Float) -> Embedding {
        Embedding(values: (0..<512).map { sin(Float($0) * 0.01 + seed) })
    }

    private func cap(_ seed: Float) -> QualityCapture {
        QualityCapture(pose: "straight", embedding: emb(seed), score: -1, yaw: 0, pitch: 0)
    }

    func test_matchesNearestPersonAboveThreshold() {
        let probe = emb(0.0)
        let near = EnrolledPerson(name: "A", captures: [cap(0.0001)])
        let far = EnrolledPerson(name: "B", captures: [cap(5.0)])
        let r = Matcher(threshold: 0.5).match(probe, against: [far, near])
        XCTAssertTrue(r.isMatch)
        XCTAssertEqual(r.person?.name, "A")
        XCTAssertGreaterThanOrEqual(r.similarity, 0.5)
    }

    func test_belowThreshold_returnsStranger() {
        let probe = emb(0.0)
        let only = EnrolledPerson(name: "A", captures: [cap(5.0)])
        let r = Matcher(threshold: 0.99).match(probe, against: [only])
        XCTAssertFalse(r.isMatch)
        XCTAssertNil(r.person)
    }

    func test_emptyRoster_returnsStranger() {
        let r = Matcher(threshold: 0.5).match(emb(0.0), against: [])
        XCTAssertFalse(r.isMatch)
        XCTAssertNil(r.person)
    }

    func test_usesMaxOverTemplates() {
        // A's best template is a near-perfect match even though another is far.
        let probe = emb(0.0)
        let a = EnrolledPerson(name: "A", captures: [cap(9.0), cap(0.0001)])
        let r = Matcher(threshold: 0.9).match(probe, against: [a])
        XCTAssertTrue(r.isMatch)
    }

    // MARK: - 0.30 threshold boundary (Refs #76)
    //
    // The spec match threshold is 0.30. The Matcher uses `score >= threshold`, so 0.30 is INCLUSIVE.
    // To exercise the boundary exactly we build embeddings with a known, exact cosine similarity.
    //
    // The probe is the first basis vector e0 = [1, 0, 0, ...]. A unit template [c, sqrt(1-c^2), 0, ...]
    // then has cosine == dot == c exactly (both already unit-norm, disjoint third+ slots are zero).
    // This pins the score to `c` independent of the normaliser, so we can sit a hair above/below 0.30.

    private static let matchThreshold = 0.30

    private func probeE0() -> Embedding {
        var v = [Float](repeating: 0, count: 512); v[0] = 1
        return Embedding(values: v)
    }

    /// A template whose cosine similarity to `probeE0()` is exactly `c` (for 0 <= c <= 1).
    private func templateWithCosine(_ c: Float) -> Embedding {
        var v = [Float](repeating: 0, count: 512)
        v[0] = c
        v[1] = (1 - c * c).squareRoot()
        return Embedding(values: v)
    }

    private func person(_ name: String, cosine c: Float) -> EnrolledPerson {
        EnrolledPerson(name: name,
                       captures: [QualityCapture(pose: "straight", embedding: templateWithCosine(c),
                                                 score: -1, yaw: 0, pitch: 0)])
    }

    func test_similarityJustAboveThreshold_isMatch() {
        let r = Matcher(threshold: Self.matchThreshold)
            .match(probeE0(), against: [person("A", cosine: 0.31)])
        XCTAssertTrue(r.isMatch, "0.31 sits above the 0.30 threshold and must recognise")
        XCTAssertEqual(r.person?.name, "A")
        XCTAssertEqual(r.similarity, 0.31, accuracy: 1e-5)
    }

    func test_similarityJustBelowThreshold_isStranger() {
        let r = Matcher(threshold: Self.matchThreshold)
            .match(probeE0(), against: [person("A", cosine: 0.29)])
        XCTAssertFalse(r.isMatch, "0.29 sits below the 0.30 threshold and must fail closed (stranger)")
        XCTAssertNil(r.person, "a sub-threshold score must not leak the candidate person")
        XCTAssertEqual(r.similarity, 0.29, accuracy: 1e-5)
    }

    func test_similarityExactlyAtThreshold_isMatch_inclusiveBoundary() {
        // `score >= threshold` makes 0.30 itself a match. Lock that in so a `>` regression is caught.
        let r = Matcher(threshold: Self.matchThreshold)
            .match(probeE0(), against: [person("A", cosine: 0.30)])
        XCTAssertTrue(r.isMatch, "the threshold is inclusive: exactly 0.30 recognises")
        XCTAssertEqual(r.similarity, 0.30, accuracy: 1e-5)
    }

    func test_multipleTemplatesForOnePerson_picksHighestScoringTemplate() {
        // One person, two templates: one well below 0.30, one well above. The MAX-over-templates
        // rule must lift the person above the boundary on the strength of the best template.
        let belowTemplate = QualityCapture(pose: "left", embedding: templateWithCosine(0.10),
                                           score: -1, yaw: 0, pitch: 0)
        let aboveTemplate = QualityCapture(pose: "straight", embedding: templateWithCosine(0.55),
                                           score: -1, yaw: 0, pitch: 0)
        let a = EnrolledPerson(name: "A", captures: [belowTemplate, aboveTemplate])
        let r = Matcher(threshold: Self.matchThreshold).match(probeE0(), against: [a])
        XCTAssertTrue(r.isMatch)
        XCTAssertEqual(r.person?.name, "A")
        XCTAssertEqual(r.similarity, 0.55, accuracy: 1e-5, "must report the BEST template's score")
    }
}
