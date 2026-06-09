/// Scores each person as the MAX cosine similarity over their captures; a person QUALIFIES when at
/// least one of its captures clears that capture's OWN bar, and the best-qualifying person wins.
///
/// Most captures use the base `threshold`. Two tiers can RAISE the bar for an individual capture, never
/// lower it; the bar a capture must clear is the STRICTEST applicable one:
///
///   - An eyes-occluded capture (sunglasses, goggles — `occludesEyes` set; spec §13, the sunglasses trust
///     tier) is held to `occludedThreshold`: sunglasses cover the eyes, the single most discriminative
///     facial region, so a sunglasses template both matches its own person poorly AND is the template most
///     likely to false-accept a STRANGER.
///   - A corrected capture (`isCorrection` set; PROTOCOL §4.7, deliberate-correction enrolment) is held to
///     `correctedThreshold`: a correction targets a HARDER angle — exactly where false-accepts concentrate
///     (§4.4) — so it must clear more before it can keep a face visible.
///
/// The two tiers compose by `max`: a corrected sunglasses capture clears the strictest of the two bars.
/// Tiering keeps the recall these sets buy without buying the false-accept hole — a tier can only ever make
/// recognition MORE conservative (a larger margin) for a tagged capture; it never lowers the bar for
/// anything, so bare / sweep matching is unchanged.
public struct Matcher {
    /// The canonical match threshold — RecognitionKit is the single source of truth. The app's
    /// `RecognitionConfig.matchThreshold` and the test bench both derive from this so there is exactly
    /// one number to tune. Calibrated on the test bench (#104): strangers score <=~0.32, genuine matches
    /// >=~0.47; 0.40 sits in the clean gap (precision 1.00, recall 0.67 on the labelled set). Single
    /// source of truth — app + bench both read this.
    public static let defaultThreshold: Double = 0.40

    /// The STRICTER bar an eyes-occluded capture (sunglasses / goggles) must clear to count as a match
    /// (spec §13, the sunglasses trust tier). Larger than `defaultThreshold` because an eyes-occluded
    /// capture is less discriminative — the eyes, the most information-rich region, are hidden — so it
    /// needs a wider margin to stay inside the false-accept ceiling: a sunglasses template must never
    /// match a stranger merely because the lower base bar would have let a near-miss through.
    /// 0.55 is a TUNABLE FIRST GUESS, not a calibrated number — it sits above the base 0.40 and above the
    /// stranger band the bench measured (~0.32), but the exact value is a bench-calibrated dial.
    // TODO(tune-on-bench): occluded-variant threshold — confirm a sunglasses probe of a STRANGER stays
    // under this bar (and a genuine sunglasses match clears it) on the labelled bench set (spec §13/§22).
    public static let defaultOccludedThreshold: Double = 0.55

    /// The STRICTER bar a CORRECTED capture (PROTOCOL §4.7, deliberate-correction enrolment) must clear to
    /// count toward a match — the §4.7 "stricter match contribution", the same mechanism as the sunglasses
    /// tier. Larger than `defaultThreshold` because a correction is typically a harder angle (a strong
    /// profile, a turned-and-down candid), and harder angles are exactly where false-accepts concentrate
    /// (§4.4): so a corrected template must clear more before it can keep a face visible, keeping the
    /// corrected set inside the same hard false-accept ceiling (<=0.1%) as a sweep-only set.
    /// 0.50 is a TUNABLE FIRST GUESS — between the base 0.40 and the occluded 0.55, above the stranger band
    /// the bench measured (~0.32) — not a calibrated number; the exact margin is a bench-calibrated dial.
    // TODO(tune-on-bench): corrected-contribution threshold — confirm a correction of a STRANGER stays under
    // this bar (and a genuine corrected match clears it) on the labelled bench set (spec §16, PROTOCOL §4.7).
    public static let defaultCorrectedThreshold: Double = 0.50

    /// The base bar for non-occluding captures (bare face, reading/clear glasses — eyes still visible).
    public let threshold: Double
    /// The stricter bar for eyes-occluded captures (sunglasses / goggles). Always intended to be >=
    /// `threshold`; it only ever tightens recognition for an occluding capture, never loosens it.
    public let occludedThreshold: Double
    /// The stricter bar for corrected captures (PROTOCOL §4.7). Always intended to be >= `threshold`; it
    /// only ever tightens recognition for a corrected capture, never loosens it.
    public let correctedThreshold: Double

    public init(threshold: Double,
                occludedThreshold: Double = Matcher.defaultOccludedThreshold,
                correctedThreshold: Double = Matcher.defaultCorrectedThreshold) {
        self.threshold = threshold
        self.occludedThreshold = occludedThreshold
        self.correctedThreshold = correctedThreshold
    }

    public func match(_ embedding: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        // For each person we need two numbers:
        //   rawBest    — the MAX cosine over its captures, IGNORING bars (pure telemetry).
        //   qualifies  — true iff ANY capture clears its OWN bar (occluded captures use the stricter bar).
        // `bestPerson`/`bestScore` track the highest rawBest overall (regardless of qualifying); the
        // matched `person` is the highest-rawBest person AMONG those that qualify. These can differ when
        // the top raw scorer is an unqualified eyes-occluded near-miss (spec §13's worked example).
        var bestOverall: (person: EnrolledPerson, rawBest: Double)?       // highest rawBest, any person
        var bestQualifying: (person: EnrolledPerson, rawBest: Double)?    // highest rawBest among qualifiers

        for person in roster {
            var rawBest = -1.0
            var qualifies = false
            for capture in person.captures {
                let cos = embedding.cosineSimilarity(to: capture.embedding)
                if cos > rawBest { rawBest = cos }
                if cos >= effectiveBar(for: capture) { qualifies = true }
            }

            if bestOverall == nil || rawBest > bestOverall!.rawBest {
                bestOverall = (person, rawBest)
            }
            if qualifies, bestQualifying == nil || rawBest > bestQualifying!.rawBest {
                bestQualifying = (person, rawBest)
            }
        }

        guard let overall = bestOverall else {
            // Empty roster: nothing to score. Match the legacy empty-roster sentinels exactly.
            return MatchResult(person: nil, similarity: -1, isMatch: false, bestPerson: nil, bestScore: -1)
        }

        // `bestPerson`/`bestScore` are UNCONDITIONAL telemetry: the highest rawBest over the whole roster,
        // qualifying or not (semantics unchanged from the pre-tier matcher). `person`/`isMatch` are the
        // production decision: a person only matches when at least one of its captures cleared its own bar.
        let isMatch = bestQualifying != nil
        // `similarity` keeps its field meaning: the matched person's rawBest when we matched, else the
        // overall best rawBest considered (telemetry for the no-match case).
        let similarity = bestQualifying?.rawBest ?? overall.rawBest
        return MatchResult(person: bestQualifying?.person, similarity: similarity, isMatch: isMatch,
                           bestPerson: overall.person, bestScore: overall.rawBest)
    }

    /// The STRICTEST applicable bar a capture must clear to count toward a match. Each tier may only ever
    /// RAISE the bar above the base `threshold`, never lower it, so the bar is the `max` of:
    ///   - the base bar (always);
    ///   - the occluded bar, if `occludesEyes` (spec §13, the sunglasses trust tier);
    ///   - the corrected bar, if `isCorrection` (PROTOCOL §4.7, the stricter match contribution).
    /// A plain capture stays at the base bar; a sunglasses capture at the occluded bar; a corrected capture
    /// at the corrected bar; a corrected sunglasses capture at `max(occluded, corrected)`. Because every term
    /// is taken under `max` and the base term is always present, a tier can never lower a bar — bare / sweep
    /// matching is identical to the pre-tier matcher.
    func effectiveBar(for capture: QualityCapture) -> Double {
        var bar = threshold
        if capture.occludesEyes { bar = max(bar, occludedThreshold) }
        if capture.isCorrection { bar = max(bar, correctedThreshold) }
        return bar
    }
}
