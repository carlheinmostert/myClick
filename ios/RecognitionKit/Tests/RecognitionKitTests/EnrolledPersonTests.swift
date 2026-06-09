import XCTest
@testable import RecognitionKit

/// Tests for `EnrolledPerson` aggregate accessors. `averageCaptureScore` is the People-list quality
/// readout: the mean of the person's *scored* captures, excluding the `-1` unknown/legacy sentinel.
final class EnrolledPersonTests: XCTestCase {

    /// A capture with a given score; embedding/pose/angles are irrelevant to the score aggregate.
    private func capture(score: Double) -> QualityCapture {
        QualityCapture(pose: "straight", embedding: Embedding(values: [Float](repeating: 0, count: 512)),
                       score: score, yaw: 0, pitch: 0)
    }

    private func person(scores: [Double]) -> EnrolledPerson {
        EnrolledPerson(name: "Test", captures: scores.map { capture(score: $0) })
    }

    func test_averageCaptureScore_meanOfScoredCaptures() {
        XCTAssertEqual(person(scores: [0.4, 0.6, 0.8]).averageCaptureScore ?? -1, 0.6, accuracy: 1e-9)
    }

    func test_averageCaptureScore_excludesNegativeOneSentinel() {
        // -1 means "no measurement", not zero: it must not drag the mean down. Mean here is of {0.6, 0.8}.
        let mean = person(scores: [0.6, -1, 0.8]).averageCaptureScore
        XCTAssertEqual(mean ?? -1, 0.7, accuracy: 1e-9)
    }

    func test_averageCaptureScore_nilWhenAllSentinel() {
        XCTAssertNil(person(scores: [-1, -1, -1]).averageCaptureScore,
                     "all-sentinel captures yield no aggregate (the UI renders this as --)")
    }

    func test_averageCaptureScore_nilWhenNoCaptures() {
        XCTAssertNil(person(scores: []).averageCaptureScore, "no captures yields no aggregate")
    }

    func test_averageCaptureScore_includesZeroScoredCapture() {
        // 0.0 is a real (very poor) measurement, not the -1 sentinel, so it IS folded into the mean.
        XCTAssertEqual(person(scores: [0.0, 0.8]).averageCaptureScore ?? -1, 0.4, accuracy: 1e-9)
    }

    // MARK: - Eyewear variants (glasses-aware enrolment, Refs #92)

    private func capture(variant: String?) -> QualityCapture {
        QualityCapture(pose: "straight", embedding: Embedding(values: [Float](repeating: 0, count: 512)),
                       score: 0.5, yaw: 0, pitch: 0, variant: variant)
    }

    func test_qualityCapture_defaultVariantIsNilBase() {
        let c = QualityCapture(pose: "straight",
                               embedding: Embedding(values: [Float](repeating: 0, count: 512)),
                               score: 0.5, yaw: 0, pitch: 0)
        XCTAssertNil(c.variant, "a capture defaults to the no-glasses base set")
        XCTAssertTrue(c.isBase, "a nil variant reads as the base set")
    }

    /// A pre-#92 capture JSON: a normal capture encoded, then the `variant` key stripped — i.e. exactly what
    /// an older roster on disk looks like (the base encoder omits the key anyway, but we strip defensively to
    /// model the truly-legacy shape regardless of encoder behaviour). Uses a real 512-d embedding so
    /// `Embedding`'s length precondition holds.
    private func legacyCaptureJSON(variantValue: String?) throws -> Data {
        var capture = self.capture(variant: variantValue)
        if variantValue == nil {
            // Re-encode a base capture (no variant key by design) — this is the genuine pre-#92 shape.
            return try JSONEncoder().encode(capture)
        }
        // Force an explicit "variant" value into the JSON for the empty-string normalisation case.
        capture = QualityCapture(pose: "left",
                                 embedding: Embedding(values: [Float](repeating: 0, count: 512)),
                                 score: 0.7, yaw: 0, pitch: 0, variant: variantValue)
        return try JSONEncoder().encode(capture)
    }

    func test_qualityCapture_preP92RosterDecodesAsBase() throws {
        // A pre-#92 on-disk capture has NO `variant` key. It must decode as a base capture (nil), no migration.
        let legacyJSON = try legacyCaptureJSON(variantValue: nil)
        let decoded = try JSONDecoder().decode(QualityCapture.self, from: legacyJSON)
        XCTAssertNil(decoded.variant, "a capture with no variant key decodes as the base set")
        XCTAssertTrue(decoded.isBase)
    }

    func test_qualityCapture_emptyVariantNormalisesToBase() throws {
        // A defensive case: an empty-string variant must read as base, never as an unnamed variant. Build the
        // JSON from a real capture, then substitute an empty-string variant value.
        let base = try JSONEncoder().encode(capture(variant: "x"))
        let withEmpty = String(data: base, encoding: .utf8)!
            .replacingOccurrences(of: "\"variant\":\"x\"", with: "\"variant\":\"\"")
            .data(using: .utf8)!
        let decoded = try JSONDecoder().decode(QualityCapture.self, from: withEmpty)
        XCTAssertNil(decoded.variant, "an empty variant string normalises to the base set")
    }

    func test_qualityCapture_baseCaptureEncodesWithoutVariantKey() throws {
        // Base captures must not write a "variant" key, so the on-disk shape stays identical to pre-#92.
        let data = try JSONEncoder().encode(capture(variant: nil))
        let json = String(data: data, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("variant"), "a base capture omits the variant key on disk")
    }

    func test_qualityCapture_variantRoundTrips() throws {
        let encoded = try JSONEncoder().encode(capture(variant: "reading glasses"))
        let decoded = try JSONDecoder().decode(QualityCapture.self, from: encoded)
        XCTAssertEqual(decoded.variant, "reading glasses", "a named variant round-trips through Codable")
        XCTAssertFalse(decoded.isBase)
    }

    func test_eyewearVariants_listsDistinctNamesInOrderExcludingBase() {
        let person = EnrolledPerson(name: "Test", captures: [
            capture(variant: nil),                 // base
            capture(variant: "reading glasses"),
            capture(variant: "reading glasses"),   // dup, collapsed
            capture(variant: nil),                 // base again, ignored
            capture(variant: "sunglasses")
        ])
        XCTAssertEqual(person.eyewearVariants, ["reading glasses", "sunglasses"],
                       "eyewearVariants are the distinct named variants in first-seen order, base excluded")
    }

    func test_eyewearVariants_emptyWhenOnlyBase() {
        let person = EnrolledPerson(name: "Test", captures: [capture(variant: nil), capture(variant: nil)])
        XCTAssertTrue(person.eyewearVariants.isEmpty, "a base-only person has no eyewear variants")
    }

    func test_embeddings_includeBaseAndVariantCaptures() {
        // The matcher reads `embeddings`; it must span the base set AND every eyewear variant so the variant
        // templates actually buy recall (the whole point of #92).
        let person = EnrolledPerson(name: "Test", captures: [
            capture(variant: nil), capture(variant: "reading glasses"), capture(variant: "sunglasses")
        ])
        XCTAssertEqual(person.embeddings.count, 3,
                       "embeddings span base + every variant capture (the recall the matcher sees)")
    }

    // MARK: - Sunglasses trust tier (occludesEyes; spec §13 / slice c)

    func test_qualityCapture_defaultOccludesEyesIsFalse() {
        let c = QualityCapture(pose: "straight",
                               embedding: Embedding(values: [Float](repeating: 0, count: 512)),
                               score: 0.5, yaw: 0, pitch: 0)
        XCTAssertFalse(c.occludesEyes, "a capture defaults to NOT eyes-occluded (the base / normal bar)")
    }

    func test_qualityCapture_missingOccludesEyesKeyDecodesAsFalse() throws {
        // A pre-tier on-disk capture has NO `occludesEyes` key (it predates slice c). It must decode as
        // `false` — every capture on the normal bar — with NO migration, exactly like `variant` does.
        let pretierJSON = try JSONEncoder().encode(capture(variant: nil))   // base encoder omits the key
        let json = String(data: pretierJSON, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("occludesEyes"), "a non-occluding capture omits the key on disk")

        let decoded = try JSONDecoder().decode(QualityCapture.self, from: pretierJSON)
        XCTAssertFalse(decoded.occludesEyes, "an absent occludesEyes key decodes to false (no migration)")
    }

    func test_qualityCapture_occludesEyesRoundTripsWhenTrue() throws {
        let cap = QualityCapture(pose: "straight",
                                 embedding: Embedding(values: [Float](repeating: 0, count: 512)),
                                 score: 0.5, yaw: 0, pitch: 0,
                                 variant: "sunglasses", occludesEyes: true)
        let encoded = try JSONEncoder().encode(cap)
        let json = String(data: encoded, encoding: .utf8) ?? ""
        XCTAssertTrue(json.contains("occludesEyes"), "a true occludesEyes bit IS written to disk")

        let decoded = try JSONDecoder().decode(QualityCapture.self, from: encoded)
        XCTAssertTrue(decoded.occludesEyes, "the eyes-occluded bit round-trips through Codable")
        XCTAssertEqual(decoded.variant, "sunglasses")
    }
}
