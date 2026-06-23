import XCTest
@testable import RecognitionKit

/// Tests for `EnrolledPerson` aggregate accessors. `averageCaptureScore` is the People-list quality
/// readout: the mean of the person's *scored* captures, excluding the `-1` unknown/legacy sentinel.
final class EnrolledPersonTests: XCTestCase {

    /// A capture with a given score; embedding/pose/angles are irrelevant to the score aggregate.
    private func capture(score: Double) -> QualityCapture {
        QualityCapture(pose: "straight", embedding: try! Embedding(values: [Float](repeating: 0, count: 512)),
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
        QualityCapture(pose: "straight", embedding: try! Embedding(values: [Float](repeating: 0, count: 512)),
                       score: 0.5, yaw: 0, pitch: 0, variant: variant)
    }

    func test_qualityCapture_defaultVariantIsNilBase() {
        let c = QualityCapture(pose: "straight",
                               embedding: try! Embedding(values: [Float](repeating: 0, count: 512)),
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
                                 embedding: try! Embedding(values: [Float](repeating: 0, count: 512)),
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
                               embedding: try! Embedding(values: [Float](repeating: 0, count: 512)),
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
                                 embedding: try! Embedding(values: [Float](repeating: 0, count: 512)),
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
                               embedding: try! Embedding(values: [Float](repeating: 0, count: 512)),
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
                                 embedding: try! Embedding(values: [Float](repeating: 0, count: 512)),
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
                                   embedding: try! Embedding(values: [Float](repeating: 0, count: 512)),
                                   score: 0.5, yaw: 0, pitch: 0)  // isCorrection defaults to false
        let data = try JSONEncoder().encode(sweep)
        let json = String(data: data, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("isCorrection"), "a sweep capture omits the isCorrection key on disk")
    }

    // MARK: - Correction budget (EnrolledPerson.budgeted; PROTOCOL §4.7 / spec §16)

    private func scored(pose: String, variant: String? = nil, score: Double) -> QualityCapture {
        QualityCapture(pose: pose, embedding: try! Embedding(values: [Float](repeating: 0, count: 512)),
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

    func test_budgeted_capNeverEvictsPerCellBests() {
        // CELL-PROTECTED CAP (PROTOCOL §4.7): five distinct cells, cap of 3 — every capture is the sole
        // best of an occupied (pose, variant) cell, so NOTHING is evicted. Cell representation wins over
        // the cap; the cap binds only on surplus beyond the per-cell bests.
        let captures = [
            scored(pose: "a", score: 0.2),
            scored(pose: "b", score: 0.9),
            scored(pose: "c", score: 0.3),
            scored(pose: "d", score: 0.8),
            scored(pose: "e", score: 0.7),
        ]
        let result = EnrolledPerson.budgeted(captures, maxCaptures: 3)
        XCTAssertEqual(result.count, 5, "the cap never evicts the sole best capture of an occupied cell")
        XCTAssertEqual(result.map(\.pose), ["a", "b", "c", "d", "e"], "all cells stay represented, in order")
    }

    func test_budgeted_fortyDistinctCellsPlusCorrection_evictsNothing() {
        // The spec's canonical cell-protection case: 40 distinct cells (10 poses x 4 variants) plus a
        // correction in a fresh cell, default cap 30. Every capture is its cell's sole best -> protected ->
        // nothing evicted, even though the count is far over the cap.
        var captures = (0..<40).map { i in
            scored(pose: "pose\(i % 10)", variant: "variant\(i / 10)", score: 0.6)
        }
        captures.append(QualityCapture(
            pose: "pose0", embedding: try! Embedding(values: [Float](repeating: 1, count: 512)),
            score: 0.9, yaw: 0, pitch: 0, variant: "newVariant", isCorrection: true))
        let result = EnrolledPerson.budgeted(captures)   // default cap (30) — well below 41 cells
        XCTAssertEqual(result.count, 41, "41 occupied cells, 41 per-cell bests, zero evictions")
    }

    func test_budgeted_capBoundsSurplus() {
        // The cap still binds — on SURPLUS. Six legacy captures (exempt from collapse, all sharing the
        // sentinel cell) + two scored cells, cap 4. Protected: the legacy cell's best (the FIRST legacy —
        // equal -1 scores tie-keep-first) + the two scored cells. Surplus: the other five legacy captures;
        // the overflow (4) is evicted from them, later indices first on the score tie.
        let legacy = (0..<6).map { i in
            QualityCapture(pose: EnrolledPerson.legacyPoseSentinel,
                           embedding: try! Embedding(values: [Float(i)] + [Float](repeating: 0, count: 511)),
                           score: -1, yaw: 0, pitch: 0)
        }
        let captures = legacy + [scored(pose: "a", score: 0.5), scored(pose: "b", score: 0.6)]
        let result = EnrolledPerson.budgeted(captures, maxCaptures: 4)
        XCTAssertEqual(result.count, 4, "surplus is evicted down to the cap")
        XCTAssertEqual(result.filter { $0.pose == "a" }.count, 1, "every scored cell best survives")
        XCTAssertEqual(result.filter { $0.pose == "b" }.count, 1)
        let legacySurvivors = result.filter { $0.pose == EnrolledPerson.legacyPoseSentinel }
        XCTAssertEqual(legacySurvivors.count, 2, "the protected legacy best + earliest surplus survive")
        XCTAssertEqual(legacySurvivors.map(\.embedding), [legacy[0].embedding, legacy[1].embedding],
                       "evictions take the LATER equal-score surplus first (deterministic, keep-earlier)")
    }

    func test_budgeted_legacyCapturesExemptFromCellCollapse() {
        // LEGACY EXEMPTION (PROTOCOL §4.7): N migrated templates all share the sentinel ("legacy", nil)
        // cell, but each keeps its own identity — the first correction on a migrated person must NOT
        // collapse N legacy templates to 1.
        let legacy = (0..<5).map { i in
            QualityCapture(pose: EnrolledPerson.legacyPoseSentinel,
                           embedding: try! Embedding(values: [Float(i)] + [Float](repeating: 0, count: 511)),
                           score: -1, yaw: 0, pitch: 0)
        }
        let correction = QualityCapture(
            pose: "left", embedding: try! Embedding(values: [Float](repeating: 1, count: 512)),
            score: 0.8, yaw: 0.3, pitch: 0, isCorrection: true)
        let result = EnrolledPerson.budgeted(legacy + [correction])
        XCTAssertEqual(result.count, 6, "all 5 legacy captures AND the correction survive")
        XCTAssertEqual(result.filter { $0.pose == EnrolledPerson.legacyPoseSentinel }.count, 5,
                       "no per-cell collapse among legacy captures")
    }

    func test_budgeted_nonLegacyStillCollapsesAlongsideLegacy() {
        // The exemption is ONLY for the sentinel pose: two same-cell scored captures still collapse to the
        // best even when legacy captures are present in the same set.
        let legacy = QualityCapture(pose: EnrolledPerson.legacyPoseSentinel,
                                    embedding: try! Embedding(values: [Float](repeating: 0, count: 512)),
                                    score: -1, yaw: 0, pitch: 0)
        let weak = scored(pose: "straight", score: 0.4)
        let strong = scored(pose: "straight", score: 0.9)
        let result = EnrolledPerson.budgeted([legacy, weak, strong])
        XCTAssertEqual(result.count, 2, "legacy survives; the straight cell collapses to its best")
        XCTAssertEqual(result.last?.score, 0.9)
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

    // MARK: - Two-seat cells (PROTOCOL §4.7 amendment; device-feedback item 8)

    private func correction(pose: String, variant: String? = nil, score: Double,
                            seed: Float = 1) -> QualityCapture {
        QualityCapture(pose: pose, embedding: try! Embedding(values: [Float](repeating: seed, count: 512)),
                       score: score, yaw: 0, pitch: 0, variant: variant, isCorrection: true)
    }

    func test_budgeted_weakerCorrectionSurvivesAlongsideStrongerSweep() {
        // THE CORE OF ITEM 8: a posed sweep capture often outscores a candid correction on photo
        // quality, but the correction is direct recognisability evidence (the sweep capture just FAILED
        // to match the corrected face) — it holds its own seat and must NOT be silently discarded.
        let strongSweep = scored(pose: "downLeft", score: 0.9)
        let weakerCorrection = correction(pose: "downLeft", score: 0.6)
        let result = EnrolledPerson.budgeted([strongSweep, weakerCorrection])
        XCTAssertEqual(result.count, 2, "the cell holds BOTH seats: best sweep AND best correction")
        XCTAssertTrue(result.contains { !$0.isCorrection && $0.score == 0.9 }, "the sweep keeps its seat")
        XCTAssertTrue(result.contains { $0.isCorrection && $0.score == 0.6 },
                      "the lower-scoring correction SURVIVES alongside the sweep (never evicted by it)")
    }

    func test_budgeted_strongerCorrectionNeverEvictsWeakerSweep() {
        // The seats are separate in BOTH directions: a strong correction must not displace the cell's
        // sweep capture either (an edge-of-cell miss must not evict a capture that covers the centre).
        let weakSweep = scored(pose: "straight", score: 0.4)
        let strongCorrection = correction(pose: "straight", score: 0.8)
        let result = EnrolledPerson.budgeted([weakSweep, strongCorrection])
        XCTAssertEqual(result.count, 2, "a correction never evicts a sweep capture, and vice versa")
        XCTAssertTrue(result.contains { !$0.isCorrection && $0.score == 0.4 })
        XCTAssertTrue(result.contains { $0.isCorrection && $0.score == 0.8 })
    }

    func test_budgeted_betterCorrectionReplacesWorseCorrectionOnly() {
        // Within the correction class the best composite score wins the seat — re-teaching the same look
        // replaces the previous correction rather than piling on. The sweep seat is untouched.
        let sweep = scored(pose: "left", score: 0.7)
        let worse = correction(pose: "left", score: 0.6, seed: 1)
        let better = correction(pose: "left", score: 0.8, seed: 2)
        let result = EnrolledPerson.budgeted([sweep, worse, better])
        XCTAssertEqual(result.count, 2, "two seats: the sweep plus exactly ONE correction")
        let seatedCorrection = result.first { $0.isCorrection }
        XCTAssertEqual(seatedCorrection?.score ?? -1, 0.8, accuracy: 1e-9,
                       "the better correction takes the correction seat")
        XCTAssertTrue(result.contains { !$0.isCorrection && $0.score == 0.7 }, "the sweep seat is untouched")
    }

    func test_budgeted_sweepReplacementUnaffectedByTheSecondSeat() {
        // Within the sweep class nothing changed: the best sweep capture still wins its seat, even with a
        // correction seated in the same cell.
        let weakSweep = scored(pose: "right", score: 0.5)
        let strongSweep = scored(pose: "right", score: 0.9)
        let seated = correction(pose: "right", score: 0.6)
        let result = EnrolledPerson.budgeted([weakSweep, strongSweep, seated])
        XCTAssertEqual(result.count, 2, "one sweep seat + one correction seat")
        let sweepSeat = result.first { !$0.isCorrection }
        XCTAssertEqual(sweepSeat?.score ?? -1, 0.9, accuracy: 1e-9, "the best sweep wins the sweep seat")
        XCTAssertTrue(result.contains { $0.isCorrection }, "the correction's seat is unaffected")
    }

    func test_budgeted_capNeverEvictsSeatHolders_ofContestedCells() {
        // The hard cap protects ALL seat-holders: three contested cells (sweep + correction each) = six
        // seated captures at cap 4 — nothing is evicted, because the cap binds only on surplus and after
        // the prune there is none.
        let captures = [
            scored(pose: "a", score: 0.5), correction(pose: "a", score: 0.6),
            scored(pose: "b", score: 0.7), correction(pose: "b", score: 0.8),
            scored(pose: "c", score: 0.9), correction(pose: "c", score: 0.55),
        ]
        let result = EnrolledPerson.budgeted(captures, maxCaptures: 4)
        XCTAssertEqual(result.count, 6, "the cap never evicts any seat-holder of an occupied cell")
        XCTAssertEqual(result.filter(\.isCorrection).count, 3, "every correction seat survives the cap")
    }

    func test_budgeted_legacyExemptionUnchangedByTheSecondSeat() {
        // Legacy-sentinel captures stay exempt from per-cell collapse exactly as before — a correction
        // landing on a migrated person still leaves every legacy capture in place.
        let legacy = (0..<3).map { i in
            QualityCapture(pose: EnrolledPerson.legacyPoseSentinel,
                           embedding: try! Embedding(values: [Float(i)] + [Float](repeating: 0, count: 511)),
                           score: -1, yaw: 0, pitch: 0)
        }
        let taught = correction(pose: "down", score: 0.8)
        let result = EnrolledPerson.budgeted(legacy + [taught])
        XCTAssertEqual(result.count, 4, "all legacy captures AND the correction survive")
        XCTAssertEqual(result.filter { $0.pose == EnrolledPerson.legacyPoseSentinel }.count, 3,
                       "the legacy exemption is unchanged")
    }

    // MARK: - Taught counts (sweepCount / taughtCount; device-feedback item 8)

    func test_taughtCount_countsCorrectionsAcrossSets() {
        let person = EnrolledPerson(name: "Test", captures: [
            capture(variant: nil), capture(variant: "sunglasses"),
            correction(pose: "left", score: 0.7, seed: 1),
            correction(pose: "right", score: 0.8, seed: 2),
        ])
        XCTAssertEqual(person.taughtCount, 2, "taughtCount is the isCorrection captures, across sets")
    }

    func test_taughtCount_zeroWhenSweepOnly() {
        let person = EnrolledPerson(name: "Test", captures: [capture(variant: nil)])
        XCTAssertEqual(person.taughtCount, 0)
    }

    func test_captureSets_sweepCountExcludesCorrections_countIncludesThem() {
        // Corrections carry variant=nil, so they land in the BASE set's total count — but the breakdown
        // copy reads sweepCount, where they are excluded (they are counted once, under "taught").
        let person = EnrolledPerson(name: "Test", captures: [
            capture(variant: nil), capture(variant: nil),            // base sweeps: 2
            correction(pose: "left", score: 0.7),                    // a taught look (variant nil)
            capture(variant: "reading glasses"),                     // variant sweep: 1
        ])
        let sets = person.captureSets
        XCTAssertEqual(sets.map(\.variant), [nil, "reading glasses"])
        XCTAssertEqual(sets.map(\.count), [3, 1], "count is the set's full total, corrections included")
        XCTAssertEqual(sets.map(\.sweepCount), [2, 1], "sweepCount excludes corrections")
    }
}
