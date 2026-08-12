import XCTest
@testable import RecognitionKit

final class MatcherTests: XCTestCase {
    // Test helpers build statically-correct 512-d arrays, so `try!` on the throwing
    // init (#297) can never trip here; a mis-sized test array *should* crash loudly.
    private func emb(_ seed: Float) -> Embedding {
        try! Embedding(values: (0..<512).map { sin(Float($0) * 0.01 + seed) })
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
        return try! Embedding(values: v)
    }

    /// A template whose cosine similarity to `probeE0()` is exactly `c` (for 0 <= c <= 1).
    private func templateWithCosine(_ c: Float) -> Embedding {
        var v = [Float](repeating: 0, count: 512)
        v[0] = c
        v[1] = (1 - c * c).squareRoot()
        return try! Embedding(values: v)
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

    // MARK: - Sunglasses trust tier (occludesEyes; spec §13 / slice c)
    //
    // An eyes-occluded capture (sunglasses) is held to the STRICTER `occludedThreshold`, not the base
    // `threshold`. The base bar here is 0.47 and the occluded bar 0.55 (the production defaults), pinned
    // via `templateWithCosine` so a cosine sits exactly between them.

    /// A capture whose cosine to `probeE0()` is exactly `c`, tagged occluding or not.
    private func capCosine(_ c: Float, occludesEyes: Bool) -> QualityCapture {
        QualityCapture(pose: "straight", embedding: templateWithCosine(c),
                       score: -1, yaw: 0, pitch: 0,
                       variant: occludesEyes ? "sunglasses" : nil, occludesEyes: occludesEyes)
    }

    func test_occludedCaptureBetweenBars_doesNotMatch_butNonOccludingPersonDoes() {
        // The spec §13 worked example. Person A: a sunglasses capture at cos 0.52 — ABOVE the base 0.47 but
        // BELOW the occluded 0.55, so it does NOT clear its own (stricter) bar. Person B: a bare capture at
        // cos 0.48 — clears the base 0.47. Result: B is the match; A's only near-hit is an unqualified
        // sunglasses one. The tier changed WHO matches, not just whether the top raw scorer matches.
        let a = EnrolledPerson(name: "A", captures: [capCosine(0.52, occludesEyes: true)])
        let b = EnrolledPerson(name: "B", captures: [capCosine(0.48, occludesEyes: false)])
        let m = Matcher(threshold: Matcher.defaultThreshold,
                        occludedThreshold: Matcher.defaultOccludedThreshold)
        // Order A first so a naive "highest raw score wins" would wrongly pick A.
        let r = m.match(probeE0(), against: [a, b])

        XCTAssertTrue(r.isMatch, "B's bare 0.48 clears the base bar, so there IS a match")
        XCTAssertEqual(r.person?.name, "B", "the qualifying person (B) is the match, not the higher raw A")
        XCTAssertEqual(r.similarity, 0.48, accuracy: 1e-5, "similarity is the matched (B's) rawBest")
        // bestPerson/bestScore are UNCONDITIONAL telemetry: still A at 0.52 (the highest raw score overall).
        XCTAssertEqual(r.bestPerson?.name, "A", "telemetry: A is still the top RAW scorer")
        XCTAssertEqual(r.bestScore, 0.52, accuracy: 1e-5, "telemetry: A's raw 0.52 (ignores the bar)")
    }

    func test_occludedCaptureCanStillMatch_whenItClearsTheStricterBar() {
        // A sunglasses capture at cos 0.60 clears the occluded 0.55 bar — recall is preserved, the tier
        // only adds a margin, it does not forbid an occluding match outright.
        let a = EnrolledPerson(name: "A", captures: [capCosine(0.60, occludesEyes: true)])
        let r = Matcher(threshold: Matcher.defaultThreshold,
                        occludedThreshold: Matcher.defaultOccludedThreshold)
            .match(probeE0(), against: [a])
        XCTAssertTrue(r.isMatch, "0.60 clears the stricter 0.55 occluded bar")
        XCTAssertEqual(r.person?.name, "A")
        XCTAssertEqual(r.similarity, 0.60, accuracy: 1e-5)
    }

    func test_occludedSoleCandidateBetweenBars_isStranger() {
        // The only candidate is a sunglasses capture at 0.50 (between 0.47 and 0.55). On the base bar it
        // would have matched; the stricter occluded bar makes it a stranger — fail closed.
        let a = EnrolledPerson(name: "A", captures: [capCosine(0.50, occludesEyes: true)])
        let r = Matcher(threshold: Matcher.defaultThreshold,
                        occludedThreshold: Matcher.defaultOccludedThreshold)
            .match(probeE0(), against: [a])
        XCTAssertFalse(r.isMatch, "0.50 is below the stricter 0.55 occluded bar -> stranger")
        XCTAssertNil(r.person, "a sub-bar occluded score must not leak the candidate person")
        // Telemetry still carries the best raw candidate so the bench can sweep thresholds.
        XCTAssertEqual(r.bestPerson?.name, "A")
        XCTAssertEqual(r.bestScore, 0.50, accuracy: 1e-5)
        XCTAssertEqual(r.similarity, 0.50, accuracy: 1e-5, "no-match similarity is the overall best raw")
    }

    // MARK: - bareBests (the corroboration evidence channel; PROTOCOL 8.15 rule 1)

    func test_bareBests_carriesOnlyTheBareChannel_perPerson() {
        // A has a bare capture at 0.28 AND a sunglasses capture at 0.50; B has only a sunglasses capture
        // at 0.50; C has only a bare capture at 0.36. The no-match similarity reports the roster-wide raw
        // best (0.50 — the channel the video floor must never read); bareBests must expose exactly the
        // BARE cosines, per person, with no entry for the bare-less B.
        let a = EnrolledPerson(name: "A", captures: [capCosine(0.28, occludesEyes: false),
                                                     capCosine(0.50, occludesEyes: true)])
        let b = EnrolledPerson(name: "B", captures: [capCosine(0.50, occludesEyes: true)])
        let c = EnrolledPerson(name: "C", captures: [capCosine(0.36, occludesEyes: false)])
        let r = Matcher(threshold: Matcher.defaultThreshold,
                        occludedThreshold: Matcher.defaultOccludedThreshold)
            .match(probeE0(), against: [a, b, c])

        XCTAssertFalse(r.isMatch, "nothing clears its own bar in this fixture")
        XCTAssertEqual(r.similarity, 0.50, accuracy: 1e-5,
                       "the no-match similarity is still the roster-wide raw best — telemetry, unchanged")
        XCTAssertEqual(r.bareBests.count, 2, "no entry for B: a bare-less person has no bare best")
        XCTAssertEqual(r.bareBests[a.id] ?? -1, 0.28, accuracy: 1e-5,
                       "A's entry is the BARE cosine — the 0.50 sunglasses cosine must not leak into it")
        XCTAssertEqual(r.bareBests[c.id] ?? -1, 0.36, accuracy: 1e-5)
        XCTAssertNil(r.bareBests[b.id])
    }

    func test_bareBests_emptyRoster_isEmpty() {
        XCTAssertTrue(Matcher(threshold: 0.5).match(emb(0.0), against: []).bareBests.isEmpty)
    }

    func test_nonOccludingCapturesBehaveExactlyAsBefore_atBaseBar() {
        // Regression guard: a non-occluding capture at exactly the base threshold still matches (inclusive
        // boundary), unchanged by the tier. 0.47 base, default occluded bar.
        let a = EnrolledPerson(name: "A", captures: [capCosine(0.47, occludesEyes: false)])
        let r = Matcher(threshold: Matcher.defaultThreshold).match(probeE0(), against: [a])
        XCTAssertTrue(r.isMatch, "non-occluding 0.47 matches at the base bar, exactly as before the tier")
        XCTAssertEqual(r.person?.name, "A")
    }

    func test_defaultOccludedThreshold_isStricterThanBase() {
        // The tier may only ever make recognition MORE conservative for occluding captures.
        XCTAssertGreaterThan(Matcher.defaultOccludedThreshold, Matcher.defaultThreshold,
                             "the occluded bar must be strictly stricter than the base bar")
    }

    // MARK: - Qualifying-rank (review finding 6): rank and report by the best QUALIFYING score
    //
    // A capture that FAILED its own stricter bar must neither pick the winner nor inflate the reported
    // similarity. Persons are ranked by their best QUALIFYING cosine (max among captures that cleared
    // their own bar), and `similarity` reports that qualifying score for the winner. The raw
    // bar-ignoring max stays telemetry-only (`bestPerson`/`bestScore`).

    func test_subBarOccludedCapture_doesNotSteerWinner_norInflateSimilarity() {
        // The finding's worked example. Person A: sunglasses at 0.54 — below its own 0.55 occluded bar
        // (NOT qualifying) — plus a bare 0.48 that qualifies at the base 0.47. Person B: a bare 0.50,
        // qualifying. Ranking by raw best would crown A at 0.54; ranking by QUALIFYING best must crown
        // B at 0.50 (A's qualifying best is only 0.48).
        let a = EnrolledPerson(name: "A", captures: [capCosine(0.54, occludesEyes: true),
                                                     capCosine(0.48, occludesEyes: false)])
        let b = EnrolledPerson(name: "B", captures: [capCosine(0.50, occludesEyes: false)])
        // Order A first so a raw-best ranking would wrongly pick A.
        let r = defaultTiers().match(probeE0(), against: [a, b])

        XCTAssertTrue(r.isMatch)
        XCTAssertEqual(r.person?.name, "B",
                       "the winner is ranked by QUALIFYING best (B 0.50 > A 0.48), not raw best (A 0.54)")
        XCTAssertEqual(r.similarity, 0.50, accuracy: 1e-5,
                       "similarity reports the winner's qualifying score, never a sub-bar cosine")
        // Telemetry is unchanged: A's raw 0.54 is still the unconditional best.
        XCTAssertEqual(r.bestPerson?.name, "A", "telemetry: A is still the top RAW scorer")
        XCTAssertEqual(r.bestScore, 0.54, accuracy: 1e-5, "telemetry: the bar-ignoring raw max")
    }

    func test_similarityIsBestQualifying_notRawBest_forTheMatchedPerson() {
        // Sole candidate A: a sub-bar sunglasses 0.54 (below the 0.55 occluded bar) plus a qualifying
        // bare 0.48. A matches — via the bare capture — and the reported similarity must be the
        // QUALIFYING 0.48, not the failed capture's 0.54.
        let a = EnrolledPerson(name: "A", captures: [capCosine(0.54, occludesEyes: true),
                                                     capCosine(0.48, occludesEyes: false)])
        let r = defaultTiers().match(probeE0(), against: [a])
        XCTAssertTrue(r.isMatch)
        XCTAssertEqual(r.person?.name, "A")
        XCTAssertEqual(r.similarity, 0.48, accuracy: 1e-5,
                       "similarity == best QUALIFYING score; the sub-bar 0.54 must not inflate it")
        XCTAssertEqual(r.bestScore, 0.54, accuracy: 1e-5,
                       "rawBest remains pure telemetry on bestScore")
    }

    func test_decide_replaysMatchExactly_overClassBests() {
        // The bench threshold sweep replays the decision via `classBests` + `decide`. Pin that the
        // replay agrees with `match` on winner identity, both when the tier changes the winner and
        // when nobody qualifies.
        let a = EnrolledPerson(name: "A", captures: [capCosine(0.54, occludesEyes: true),
                                                     capCosine(0.48, occludesEyes: false)])
        let b = EnrolledPerson(name: "B", captures: [capCosine(0.50, occludesEyes: false)])
        let roster = [a, b]
        let m = defaultTiers()
        let probe = probeE0()

        let viaMatch = m.match(probe, against: roster)
        let bests = roster.map { Matcher.classBests(of: probe, for: $0) }
        let viaDecide = m.decide(bests)
        XCTAssertEqual(viaDecide?.index, 1, "decide picks B, same as match")
        XCTAssertEqual(roster[viaDecide!.index].name, viaMatch.person?.name)
        XCTAssertEqual(viaDecide!.qualifyingBest, viaMatch.similarity, accuracy: 1e-9,
                       "the replayed qualifying score IS the reported similarity")

        // Raise the base bar past everyone: both folds must agree on "no match".
        let strict = Matcher(threshold: 0.60)
        XCTAssertFalse(strict.match(probe, against: roster).isMatch)
        XCTAssertNil(strict.decide(roster.map { Matcher.classBests(of: probe, for: $0) }))
    }

    func test_classBests_bucketsByFlagCombination() {
        // Each capture lands in exactly one of the four (occludesEyes, isCorrection) buckets, max per
        // bucket, and rawBest is the overall bar-ignoring max.
        let person = EnrolledPerson(name: "A", captures: [
            capCorrection(0.20, isCorrection: false),                       // bare
            capCorrection(0.30, isCorrection: false),                       // bare (max wins)
            capCorrection(0.45, isCorrection: false, occludesEyes: true),   // occluded
            capCorrection(0.50, isCorrection: true),                        // corrected
            capCorrection(0.60, isCorrection: true, occludesEyes: true),    // occluded+corrected
        ])
        let bests = Matcher.classBests(of: probeE0(), for: person)
        XCTAssertEqual(bests.bare ?? -1, 0.30, accuracy: 1e-5)
        XCTAssertEqual(bests.occluded ?? -1, 0.45, accuracy: 1e-5)
        XCTAssertEqual(bests.corrected ?? -1, 0.50, accuracy: 1e-5)
        XCTAssertEqual(bests.occludedCorrected ?? -1, 0.60, accuracy: 1e-5)
        XCTAssertEqual(bests.rawBest ?? -1, 0.60, accuracy: 1e-5)

        // A class with no captures stays nil (distinct from a -1 cosine).
        let bareOnly = Matcher.classBests(of: probeE0(), for: EnrolledPerson(name: "B", captures: [cap(0.5)]))
        XCTAssertNil(bareOnly.occluded)
        XCTAssertNil(bareOnly.corrected)
        XCTAssertNil(bareOnly.occludedCorrected)
    }

    // MARK: - Correction trust tier (isCorrection; PROTOCOL §4.7 / slice d1)
    //
    // A CORRECTED capture is held to the STRICTER `correctedThreshold` (0.57), not the base 0.47. A
    // correction targets a harder angle where false-accepts concentrate (§4.4), so it must clear more
    // before it can keep a face visible. Cosines are pinned exactly via `templateWithCosine`.

    /// A capture whose cosine to `probeE0()` is exactly `c`, tagged as a correction (or sweep) and
    /// optionally eyes-occluding.
    private func capCorrection(_ c: Float, isCorrection: Bool, occludesEyes: Bool = false) -> QualityCapture {
        QualityCapture(pose: "straight", embedding: templateWithCosine(c),
                       score: -1, yaw: 0, pitch: 0,
                       variant: occludesEyes ? "sunglasses" : nil,
                       occludesEyes: occludesEyes, isCorrection: isCorrection)
    }

    private func defaultTiers() -> Matcher {
        Matcher(threshold: Matcher.defaultThreshold,
                occludedThreshold: Matcher.defaultOccludedThreshold,
                correctedThreshold: Matcher.defaultCorrectedThreshold)
    }

    func test_correctedCaptureBetweenBaseAndCorrected_doesNotMatch() {
        // cos 0.52: ABOVE the base 0.47 but BELOW the corrected 0.57, so the corrected capture does NOT
        // clear its own stricter bar -> stranger (fail closed).
        let a = EnrolledPerson(name: "A", captures: [capCorrection(0.52, isCorrection: true)])
        let r = defaultTiers().match(probeE0(), against: [a])
        XCTAssertFalse(r.isMatch, "a corrected 0.52 is below the stricter 0.57 corrected bar -> stranger")
        XCTAssertNil(r.person, "a sub-bar corrected score must not leak the candidate person")
        XCTAssertEqual(r.bestScore, 0.52, accuracy: 1e-5, "telemetry: the raw 0.52 (ignores the bar)")
    }

    func test_correctedCaptureAtCorrectedBar_matches_inclusiveBoundary() {
        // cos 0.57 clears the corrected bar exactly (`>=` is inclusive). Recall is preserved; the tier only
        // adds a margin, it does not forbid a corrected match outright.
        let a = EnrolledPerson(name: "A", captures: [capCorrection(0.57, isCorrection: true)])
        let r = defaultTiers().match(probeE0(), against: [a])
        XCTAssertTrue(r.isMatch, "a corrected 0.57 clears the stricter 0.57 corrected bar (inclusive)")
        XCTAssertEqual(r.person?.name, "A")
        XCTAssertEqual(r.similarity, 0.57, accuracy: 1e-5)
    }

    func test_sweepCaptureAt045_stillMatches_correctionTierDoesNotAffectSweep() {
        // Regression guard: the SAME 0.48 cosine as a SWEEP capture still matches at the base 0.47 bar —
        // the corrected tier raises the bar only for corrected captures, never for sweep ones.
        let a = EnrolledPerson(name: "A", captures: [capCorrection(0.48, isCorrection: false)])
        let r = defaultTiers().match(probeE0(), against: [a])
        XCTAssertTrue(r.isMatch, "a sweep 0.48 matches at the base bar, unchanged by the correction tier")
        XCTAssertEqual(r.person?.name, "A")
    }

    func test_correctedSunglassesCapture_usesTheStrictestBar_max() {
        // A capture that is BOTH a correction AND eyes-occluding is held to max(0.55, 0.57) = 0.57, the
        // corrected bar (now the strictest applicable after AF87 lifted corrected above occluded). At 0.56
        // — above the occluded 0.55 but below the corrected 0.57 — it must NOT match.
        let belowStrictest = EnrolledPerson(
            name: "A", captures: [capCorrection(0.56, isCorrection: true, occludesEyes: true)])
        let r1 = defaultTiers().match(probeE0(), against: [belowStrictest])
        XCTAssertFalse(r1.isMatch, "corrected+occluding at 0.56 is below the strictest (0.57) bar -> stranger")

        // At 0.58 it clears the strictest 0.57 bar and matches.
        let aboveStrictest = EnrolledPerson(
            name: "B", captures: [capCorrection(0.58, isCorrection: true, occludesEyes: true)])
        let r2 = defaultTiers().match(probeE0(), against: [aboveStrictest])
        XCTAssertTrue(r2.isMatch, "corrected+occluding at 0.58 clears the strictest (0.57) bar -> match")
    }

    func test_effectiveBar_composesAsStrictestApplicable() {
        // Pin the exact composition the spec mandates: a tier may only ever RAISE the bar, via `max`.
        let m = defaultTiers()
        let base = QualityCapture(pose: "x", embedding: templateWithCosine(0.5), score: -1, yaw: 0, pitch: 0)
        let corrected = capCorrection(0.5, isCorrection: true)
        let occluding = capCorrection(0.5, isCorrection: false, occludesEyes: true)
        let both = capCorrection(0.5, isCorrection: true, occludesEyes: true)
        XCTAssertEqual(m.effectiveBar(for: base), Matcher.defaultThreshold, accuracy: 1e-9,
                       "a plain capture stays at the base bar")
        XCTAssertEqual(m.effectiveBar(for: corrected), Matcher.defaultCorrectedThreshold, accuracy: 1e-9,
                       "a corrected capture sits at the corrected bar")
        XCTAssertEqual(m.effectiveBar(for: occluding), Matcher.defaultOccludedThreshold, accuracy: 1e-9,
                       "an occluding capture sits at the occluded bar")
        XCTAssertEqual(m.effectiveBar(for: both),
                       max(Matcher.defaultOccludedThreshold, Matcher.defaultCorrectedThreshold), accuracy: 1e-9,
                       "a corrected occluding capture sits at the strictest of the two bars")
    }

    func test_defaultCorrectedThreshold_isStricterThanBaseAndOccluded() {
        // AF87 lifted the base operating point to 0.47 (the genuine-match floor) and, to restore the
        // intended ~0.10 margin above base for the harder-angle corrected tier, lifted corrected to 0.57 —
        // now ABOVE the occluded bar (0.55). The two tiers are ORTHOGONAL and compose by `max`, so there is
        // no functional ordering requirement between them; this only pins that corrected stays stricter than
        // base and now sits above occluded (a deliberate change from the pre-AF87 "between base and occluded"
        // placement). The invariant that binds is: every tier >= base.
        XCTAssertGreaterThan(Matcher.defaultCorrectedThreshold, Matcher.defaultThreshold,
                             "the corrected bar must be strictly stricter than the base bar")
        XCTAssertGreaterThan(Matcher.defaultCorrectedThreshold, Matcher.defaultOccludedThreshold,
                             "AF87: the corrected bar (0.57) now sits above the occluded bar (0.55)")
        XCTAssertGreaterThanOrEqual(Matcher.defaultOccludedThreshold, Matcher.defaultThreshold,
                                    "every tier must stay >= the base operating point")
    }

    // MARK: - Threshold range validation (Refs #564)
    //
    // `init` traps (precondition) on a NaN / infinite / out-of-range cosine bar so a misconfiguration
    // fails loud instead of silently skewing every decision. A precondition aborts the whole test
    // process, so the invalid case is intentionally NOT exercised here (there is no trap-capture harness
    // in this suite); these tests lock the accepted side. Crucially, they pin that a base ABOVE the tier
    // defaults is a VALID configuration — the invariant is range validity, NOT tier ordering, precisely
    // so the bench sweep (base up to 0.70 with default 0.55 / 0.57 tiers) is never trapped.

    func test_validTierOrdering_constructsAndTiersTakeEffect() {
        let m = Matcher(threshold: 0.40, occludedThreshold: 0.55, correctedThreshold: 0.50)
        XCTAssertEqual(m.effectiveBar(occludesEyes: false, isCorrection: false), 0.40, accuracy: 1e-9)
        XCTAssertEqual(m.effectiveBar(occludesEyes: true, isCorrection: false), 0.55, accuracy: 1e-9)
        XCTAssertEqual(m.effectiveBar(occludesEyes: false, isCorrection: true), 0.50, accuracy: 1e-9)
    }

    func test_baseAboveTierDefaults_isValid_forTheBenchSweep() {
        // The bench sweep runs the production matcher at base values up to 0.70 with the tier defaults
        // (0.55 / 0.57) riding below. This must construct without trapping, and `max` keeps the base bar.
        let m = Matcher(threshold: 0.70)
        XCTAssertEqual(m.effectiveBar(occludesEyes: true, isCorrection: true), 0.70, accuracy: 1e-9,
                       "a base above the tier defaults keeps the base bar (max), and must not trap")
    }
}
