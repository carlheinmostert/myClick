import XCTest
@testable import RecognitionKit

final class MatcherTests: XCTestCase {
    private func emb(_ seed: Float) -> Embedding {
        Embedding(values: (0..<512).map { sin(Float($0) * 0.01 + seed) })
    }

    func test_matchesNearestPersonAboveThreshold() {
        let probe = emb(0.0)
        let near = EnrolledPerson(name: "A", templates: [emb(0.0001)])
        let far = EnrolledPerson(name: "B", templates: [emb(5.0)])
        let r = Matcher(threshold: 0.5).match(probe, against: [far, near])
        XCTAssertTrue(r.isMatch)
        XCTAssertEqual(r.person?.name, "A")
        XCTAssertGreaterThanOrEqual(r.similarity, 0.5)
    }

    func test_belowThreshold_returnsStranger() {
        let probe = emb(0.0)
        let only = EnrolledPerson(name: "A", templates: [emb(5.0)])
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
        let a = EnrolledPerson(name: "A", templates: [emb(9.0), emb(0.0001)])
        let r = Matcher(threshold: 0.9).match(probe, against: [a])
        XCTAssertTrue(r.isMatch)
    }
}
