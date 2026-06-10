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

    func test_captureSets_basePlusVariant_reportsEverySetWithItsCount() {
        // Feedback item 2: a base set plus an eyewear-variant pass must surface BOTH sets with their real
        // counts (base 3 + reading glasses 2 = 5), not just the base — the bug Carl saw was a person showing
        // only the base count after a glasses pass. Base always leads; variants follow in first-seen order.
        let person = EnrolledPerson(name: "Test", captures: [
            capture(variant: nil), capture(variant: nil), capture(variant: nil),       // base: 3
            capture(variant: "reading glasses"), capture(variant: "reading glasses")   // reading glasses: 2
        ])
        let sets = person.captureSets
        XCTAssertEqual(sets.map(\.variant), [nil, "reading glasses"], "base leads, then variants in first-seen order")
        XCTAssertEqual(sets.map(\.count), [3, 2], "each set carries its own real count")
        XCTAssertTrue(sets.first?.isBase == true, "the first set is the base (no variant name)")
        XCTAssertEqual(person.captures.count, 5, "the total reflects every set, not just the base")
    }

    func test_captureSets_baseOnly_singleSet() {
        let person = EnrolledPerson(name: "Test", captures: [capture(variant: nil), capture(variant: nil)])
        XCTAssertEqual(person.captureSets.map(\.count), [2], "a base-only person is one set carrying its full count")
        XCTAssertEqual(person.captureSets.count, 1, "no phantom variant sets")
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

    // MARK: - Correction provenance (isCorrection; PROTOCOL §4.7 / slice d1)

    func test_qualityCapture_defaultIsCorrectionIsFalse() {
        let c = QualityCapture(pose: "straight",
                               embedding: Embedding(values: [Float](repeating: 0, count: 512)),
                               score: 0.5, yaw: 0, pitch: 0)
        XCTAssertFalse(c.isCorrection, "a capture defaults to a sweep capture (not a correction)")
    }

    func test_qualityCapture_missingIsCorrectionKeyDecodesAsFalse() throws {
        // A pre-#164 on-disk capture has NO `isCorrection` key. It must decode as `false` — every capture a
        // sweep capture on the non-stricter bar — with NO migration, exactly like `variant` / `occludesEyes`.
        let preCorrectionJSON = try JSONEncoder().encode(capture(variant: nil))  // base encoder omits the key
        let json = String(data: preCorrectionJSON, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("isCorrection"), "a sweep capture omits the isCorrection key on disk")

        let decoded = try JSONDecoder().decode(QualityCapture.self, from: preCorrectionJSON)
        XCTAssertFalse(decoded.isCorrection, "an absent isCorrection key decodes to false (no migration)")
    }

    func test_qualityCapture_isCorrectionRoundTripsWhenTrue() throws {
        let cap = QualityCapture(pose: "left",
                                 embedding: Embedding(values: [Float](repeating: 0, count: 512)),
                                 score: 0.7, yaw: 0, pitch: 0, isCorrection: true)
        let encoded = try JSONEncoder().encode(cap)
        let json = String(data: encoded, encoding: .utf8) ?? ""
        XCTAssertTrue(json.contains("isCorrection"), "a true isCorrection bit IS written to disk")

        let decoded = try JSONDecoder().decode(QualityCapture.self, from: encoded)
        XCTAssertTrue(decoded.isCorrection, "the correction bit round-trips through Codable")
    }

    func test_qualityCapture_sweepCaptureEncodesByteIdenticallyToPreCorrectionRoster() throws {
        // A non-correction (sweep) capture must encode EXACTLY as it did before #164 — no spurious
        // "isCorrection" key — so existing rosters stay byte-identical (the same guarantee as occludesEyes).
        let sweep = QualityCapture(pose: "straight",
                                   embedding: Embedding(values: [Float](repeating: 0, count: 512)),
                                   score: 0.5, yaw: 0, pitch: 0)  // isCorrection defaults to false
        let data = try JSONEncoder().encode(sweep)
        let json = String(data: data, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("isCorrection"), "a sweep capture omits the isCorrection key on disk")
    }

    // MARK: - Correction budget (EnrolledPerson.budgeted; PROTOCOL §4.7 / spec §16)

    private func scored(pose: String, variant: String? = nil, score: Double) -> QualityCapture {
        QualityCapture(pose: pose, embedding: Embedding(values: [Float](repeating: 0, count: 512)),
                       score: score, yaw: 0, pitch: 0, variant: variant)
    }

    func test_budgeted_prunesToBestScorePerCell() {
        // Three captures of the same (pose, variant) cell — only the highest-score one survives.
        let captures = [
            scored(pose: "straight", score: 0.4),
            scored(pose: "straight", score: 0.9),  // best of the cell
            scored(pose: "straight", score: 0.6),
        ]
        let result = EnrolledPerson.budgeted(captures)
        XCTAssertEqual(result.count, 1, "one capture survives per (pose, variant) cell")
        XCTAssertEqual(result.first?.score, 0.9, "the highest-score capture of the cell is kept")
    }

    func test_budgeted_distinctCellsAllSurvive() {
        // Different poses, and same pose under different variants, are DISTINCT cells — all kept.
        let captures = [
            scored(pose: "straight", score: 0.5),
            scored(pose: "left", score: 0.5),
            scored(pose: "straight", variant: "sunglasses", score: 0.5),  // same pose, different cell
        ]
        let result = EnrolledPerson.budgeted(captures)
        XCTAssertEqual(result.count, 3, "each distinct (pose, variant) cell is its own slot")
    }

    func test_budgeted_capEvictsTheWeakest() {
        // Five distinct cells, cap of 3: the two lowest-score captures are evicted.
        let captures = [
            scored(pose: "a", score: 0.2),  // evicted (weakest)
            scored(pose: "b", score: 0.9),
            scored(pose: "c", score: 0.3),  // evicted (2nd weakest)
            scored(pose: "d", score: 0.8),
            scored(pose: "e", score: 0.7),
        ]
        let result = EnrolledPerson.budgeted(captures, maxCaptures: 3)
        XCTAssertEqual(result.count, 3, "the set is capped at maxCaptures")
        XCTAssertEqual(Set(result.map(\.score)), [0.9, 0.8, 0.7], "the three highest-score captures survive")
    }

    func test_budgeted_underCapIsUnchangedAndStable() {
        // Already within the cap and one-per-cell: returned unchanged, in original order (stable).
        let captures = [scored(pose: "a", score: 0.5), scored(pose: "b", score: 0.6)]
        let result = EnrolledPerson.budgeted(captures, maxCaptures: 30)
        XCTAssertEqual(result.map(\.pose), ["a", "b"], "an under-cap set keeps its order, unchanged")
    }

    func test_budgeted_pruneTieKeepsFirstOccurrence() {
        // Equal-score captures of the same cell: the FIRST is kept (no needless churn for a later equal).
        let first = scored(pose: "straight", score: 0.5)
        let second = scored(pose: "straight", score: 0.5)
        let result = EnrolledPerson.budgeted([first, second])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.embedding, first.embedding, "a tie keeps the earlier capture")
    }

    func test_budgeted_correctionCanEvictWeakerSweepOfSameCell() {
        // A correction and a sweep capture share a cell; the higher score wins regardless of provenance.
        let weakSweep = scored(pose: "straight", score: 0.4)
        let strongCorrection = QualityCapture(
            pose: "straight", embedding: Embedding(values: [Float](repeating: 1, count: 512)),
            score: 0.8, yaw: 0, pitch: 0, isCorrection: true)
        let result = EnrolledPerson.budgeted([weakSweep, strongCorrection])
        XCTAssertEqual(result.count, 1, "sweep and correction of the same cell prune together")
        XCTAssertTrue(result.first?.isCorrection == true, "the higher-score capture wins, here the correction")
    }
}
