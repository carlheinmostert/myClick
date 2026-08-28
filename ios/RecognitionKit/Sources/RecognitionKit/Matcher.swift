import CoreGraphics
import Foundation

/// Scores each person over their captures; a person QUALIFIES when at least one of its captures clears
/// that capture's OWN bar, and the person with the highest QUALIFYING score wins. Ranking and the
/// reported `similarity` use only QUALIFYING scores — a capture that failed its own (stricter) bar can
/// neither steer which person wins nor inflate the reported similarity. The raw bar-ignoring max is
/// kept as pure telemetry (`bestPerson`/`bestScore`), never as a decision input.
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
    /// >=~0.47. 0.47 is the measured genuine-match FLOOR — set here (AF87, Carl 2026-07-17) as the single
    /// recognition operating point so a genuine match is kept while everything in the stranger band is
    /// obscured (fail-closed). Single source of truth — app + bench + the still AND video capture paths
    /// all read this; there is no second home for the number.
    public static let defaultThreshold: Double = 0.47

    /// **VIDEO_CLEAR_CORROBORATION_FLOOR** (PROTOCOL §8.15, amended 2026-08-12) — the corroboration score
    /// an observation on a KEPT video track must itself carry to render clear. Evidence-local clearance:
    /// the per-track verdict decides WHO a track is, but it no longer suffices, on its own, to show a frame
    /// — a device-proven field failure (clip 2a7c955e, build 2405) showed one track holding two people
    /// across an occlusion handoff, so a whole-track keep verdict shipped ~272 frames of an unconsented
    /// face clear.
    ///
    /// A CALIBRATED CONSTANT, NOT A MAGIC NUMBER — AND CALIBRATED FOR ONE CHANNEL. It is the bench-measured
    /// BARE-CHANNEL STRANGER CEILING — the highest bare-capture similarity any stranger observation reached
    /// on the labelled recognition bench (0.32 as of bench run #104, the same run that calibrated
    /// `defaultThreshold` above; the field clip's own 127 stranger observations peaked at 0.28, under it).
    /// It moves only with a new bench calibration, under the same discipline as the recognition thresholds.
    /// Deliberately BELOW `defaultThreshold` (0.47): the floor is not a second match bar — it asks "could
    /// this observation plausibly be the person the track was promoted to?", and anything in the genuine
    /// band (>= 0.47) or the gap between the bands clears it, while anything inside the stranger band does
    /// not.
    ///
    /// WHAT MAY BE READ AGAINST IT (PROTOCOL §8.15 rule 1): only a score that is person-scoped AND
    /// bare-channel — the sealed per-observation corroboration score, the observation's best cosine among
    /// the PROMOTED person's bare captures (`MatchResult.bareBests`, scoped to one person). Never an
    /// occluded / corrected cosine: those classes hold their match bars (0.55 / 0.57) ABOVE this floor
    /// precisely because strangers false-accept against such templates at scores the bare channel never
    /// produces. And never a roster-wide maximum: a max over every roster person grows with roster size,
    /// so over an institutional roster a stranger's best score against SOMEONE routinely exceeds a ceiling
    /// measured over a bench-sized one — and resemblance to some other person corroborates nothing about
    /// the identity a track's verdict asserts.
    ///
    /// Lives here beside `defaultThreshold` because RecognitionKit is the single home for bench-calibrated
    /// operating points — the app's verdict-application layer (`VideoTrack.shouldObscure`) and the tests
    /// read this one number.
    public static let videoClearCorroborationFloor: Double = 0.32

    /// **THE IDENTIFICATION FLOOR** (G10) — the minimum detected face-box width, in PIXELS OF THE ANALYSED
    /// FRAME, below which the pipeline refuses to identify or to learn. Under this width the face stays
    /// DETECTED, tracked, and obscured (fail-closed is untouched — detection has its own, ratio-based dial in
    /// `TiledFaceDetector`); what it is never given is an identity: `RecognitionEngine.recognise` skips the
    /// embed+match entirely and returns the face flagged `belowSizeFloor`, and the teach path
    /// (`CorrectionService`) refuses to fold such a face into anyone's profile.
    ///
    /// WHY A FLOOR EXISTS AT ALL: at these widths the aligned 112x112 ArcFace crop is upsampled several-fold
    /// from a face the sensor barely resolved, so the embedding carries almost no identity signal — a genuine
    /// match cannot clear the bar, while stranger-band flukes still produce scores that LOOK like scores.
    /// Refusing to score is more honest than scoring noise, in both directions: nobody is kept clear on a
    /// fluke, and nobody's profile learns a smear.
    ///
    /// PIXEL-ABSOLUTE AT THE ANALYSED FRAME, deliberately (ruling R1): the embedder consumes pixels, not
    /// fractions of a frame — a 30px face is equally unscoreable inside a 1080p frame and a 4K one, so a
    /// ratio dial would move the refusal with the capture format rather than with the evidence.
    ///
    /// **PROVISIONAL, PENDING THE BENCH LADDER.** Device evidence to date (single-device, one scene family):
    /// zero genuine matches below 25px, stranger-band flukes reaching 39px, real matches from 40px up. That
    /// supports 40 as a first operating point but is not a bench calibration; the value moves only with a
    /// bench-ladder run, under the same discipline as the recognition thresholds above.
    // TODO(tune-on-bench): identification floor — run the size ladder on the labelled bench set and confirm
    // the genuine-match onset / stranger-fluke ceiling straddle this value (G10).
    public static let identificationFloorPx: CGFloat = 40

    /// The STRICTER bar an eyes-occluded capture (sunglasses / goggles) must clear to count as a match
    /// (spec §13, the sunglasses trust tier). Larger than `defaultThreshold` because an eyes-occluded
    /// capture is less discriminative — the eyes, the most information-rich region, are hidden — so it
    /// needs a wider margin to stay inside the false-accept ceiling: a sunglasses template must never
    /// match a stranger merely because the lower base bar would have let a near-miss through.
    /// 0.55 is a TUNABLE FIRST GUESS, not a calibrated number — it sits above the stranger band the bench
    /// measured (~0.32), but the exact value is a bench-calibrated dial. (With the base at 0.47 the occluded
    /// bar's margin over base is now ~0.08; it remains >= base, which is all the tier composition requires.)
    // TODO(tune-on-bench): occluded-variant threshold — confirm a sunglasses probe of a STRANGER stays
    // under this bar (and a genuine sunglasses match clears it) on the labelled bench set (spec §13/§22).
    public static let defaultOccludedThreshold: Double = 0.55

    /// The STRICTER bar a CORRECTED capture (PROTOCOL §4.7, deliberate-correction enrolment) must clear to
    /// count toward a match — the §4.7 "stricter match contribution", the same mechanism as the sunglasses
    /// tier. Larger than `defaultThreshold` because a correction is typically a harder angle (a strong
    /// profile, a turned-and-down candid), and harder angles are exactly where false-accepts concentrate
    /// (§4.4): so a corrected template must clear more before it can keep a face visible, keeping the
    /// corrected set inside the same hard false-accept ceiling (<=0.1%) as a sweep-only set.
    /// 0.57 restores the intended ~0.10 margin ABOVE the 0.47 base operating point (AF87, Carl 2026-07-17):
    /// with the base lifted to the genuine-match floor, a corrected capture — a harder angle where
    /// false-accepts concentrate — must clear appreciably more than the base before it can keep a face
    /// visible. It rides above the base and above the stranger band the bench measured (~0.32). The two
    /// tiers are ORTHOGONAL and compose by `max` (see `effectiveBar`), so corrected (0.57) sitting above
    /// occluded (0.55) is not an inversion — a corrected sunglasses capture simply clears max(0.55, 0.57).
    // TODO(tune-on-bench): corrected-contribution threshold — confirm a correction of a STRANGER stays under
    // this bar (and a genuine corrected match clears it) on the labelled bench set (spec §16, PROTOCOL §4.7).
    public static let defaultCorrectedThreshold: Double = 0.57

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
        // Fail loud on a nonsensical threshold (Refs #564). These are cosine-similarity bars, so a
        // finite value in [-1, 1] is the only meaningful range; a NaN, an infinity, or an out-of-range
        // number (e.g. a fraction mistyped as a percentage — 55 instead of 0.55) is a misconfiguration
        // that must trap under the no-silent-fallback law rather than quietly skewing every decision.
        //
        // NOTE ON ORDERING: we deliberately do NOT require `occludedThreshold >= threshold`. The doc
        // comments call the tiers "always intended to be >= threshold", and `effectiveBar` composes by
        // `max` so a tier can only ever RAISE the bar — but a base ABOVE a tier is a supported, intended
        // configuration, not an error: the canonical bench threshold sweep runs the production matcher
        // at base values up to 0.70 with the tier defaults (0.55 / 0.50) riding along BELOW it
        // (ThresholdSweep.run). A blanket `tier >= base` precondition would trap that legitimate sweep,
        // so the invariant we CAN enforce loudly is range validity, not tier ordering.
        for (name, value) in [("threshold", threshold),
                              ("occludedThreshold", occludedThreshold),
                              ("correctedThreshold", correctedThreshold)] {
            precondition(value.isFinite && value >= -1 && value <= 1,
                         "\(name) (\(value)) must be a finite cosine-similarity bar in [-1, 1]")
        }
        self.threshold = threshold
        self.occludedThreshold = occludedThreshold
        self.correctedThreshold = correctedThreshold
    }

    // MARK: - Sufficient statistics (per-person, per tier-class best cosines)

    /// One person's best cosine per TIER CLASS against one probe — the matcher's sufficient statistics.
    /// Every capture in a class shares the same effective bar (the bar depends only on the
    /// `occludesEyes` / `isCorrection` flags, never on which capture carries them), so only the class
    /// MAX can ever decide anything: these four numbers replay the matcher's decision EXACTLY at any
    /// base threshold. That replay is what makes the bench threshold sweep tier-aware — it records
    /// `ClassBests` once per face (threshold-independent) and re-runs `decide` at every swept
    /// threshold, no re-embedding and no second rule implementation.
    public struct ClassBests: Codable, Equatable, Sendable {
        /// Best cosine among captures with NEITHER flag (bare face / clear-reading-glasses sweep
        /// captures — the base bar). `nil` when the person has no capture in this class.
        public let bare: Double?
        /// Best cosine among eyes-occluded, non-corrected captures (the occluded bar). `nil` when none.
        public let occluded: Double?
        /// Best cosine among corrected, non-occluding captures (the corrected bar). `nil` when none.
        public let corrected: Double?
        /// Best cosine among captures BOTH corrected and eyes-occluding (the strictest bar,
        /// `max(occluded, corrected)`). `nil` when none.
        public let occludedCorrected: Double?

        public init(bare: Double? = nil, occluded: Double? = nil,
                    corrected: Double? = nil, occludedCorrected: Double? = nil) {
            self.bare = bare
            self.occluded = occluded
            self.corrected = corrected
            self.occludedCorrected = occludedCorrected
        }

        /// The raw max cosine over every capture, IGNORING bars. PURE TELEMETRY — feeds
        /// `MatchResult.bestPerson`/`.bestScore` only; no decision and no reported match similarity
        /// ever reads it. `nil` for a capture-less person.
        public var rawBest: Double? {
            [bare, occluded, corrected, occludedCorrected].compactMap { $0 }.max()
        }
    }

    /// Computes one person's `ClassBests` against a probe: every capture's cosine, bucketed by the
    /// capture's `(occludesEyes, isCorrection)` flags, max per bucket.
    public static func classBests(of embedding: Embedding, for person: EnrolledPerson) -> ClassBests {
        var bare: Double?, occluded: Double?, corrected: Double?, both: Double?
        for capture in person.captures {
            let cos = embedding.cosineSimilarity(to: capture.embedding)
            switch (capture.occludesEyes, capture.isCorrection) {
            case (false, false): bare = max(bare ?? cos, cos)
            case (true, false):  occluded = max(occluded ?? cos, cos)
            case (false, true):  corrected = max(corrected ?? cos, cos)
            case (true, true):   both = max(both ?? cos, cos)
            }
        }
        return ClassBests(bare: bare, occluded: occluded, corrected: corrected, occludedCorrected: both)
    }

    // MARK: - Matching

    public func match(_ embedding: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        // Per person, two numbers fall out of the sufficient statistics:
        //   rawBest        — the MAX cosine over its captures, IGNORING bars (pure telemetry).
        //   qualifyingBest — the MAX cosine among captures that cleared their OWN bar; nil when none did.
        // The matched `person` is the person with the highest qualifyingBest (the `decide` fold) and the
        // reported `similarity` is that qualifying score — a capture that failed its own stricter
        // occluded/corrected bar can neither pick the winner nor inflate the reported similarity.
        // `bestPerson`/`bestScore` track the highest rawBest overall (qualifying or not); they can name a
        // DIFFERENT person than the match when the top raw scorer is an unqualified eyes-occluded
        // near-miss (spec §13's worked example).
        let perPerson = roster.map { Self.classBests(of: embedding, for: $0) }

        // Telemetry fold: highest RAW best over the whole roster, bars ignored.
        var bestOverall: (index: Int, rawBest: Double)?
        for (i, bests) in perPerson.enumerated() {
            let raw = bests.rawBest ?? -1   // a capture-less person keeps the legacy -1 sentinel
            if bestOverall == nil || raw > bestOverall!.rawBest { bestOverall = (i, raw) }
        }

        guard let overall = bestOverall else {
            // Empty roster: nothing to score. Match the legacy empty-roster sentinels exactly.
            return MatchResult(person: nil, similarity: -1, isMatch: false, bestPerson: nil, bestScore: -1)
        }

        // Decision fold: the production rule, shared verbatim with the bench sweep via `decide`.
        let winner = decide(perPerson)

        // Per-person BARE-channel bests — the corroboration evidence channel (see `MatchResult.bareBests`).
        // Built from the same sufficient statistics the decision read, so the two cannot drift. Duplicate
        // roster ids (the same person split across entries) keep the max — the evidence-true reading.
        var bareBests: [UUID: Double] = [:]
        bareBests.reserveCapacity(roster.count)
        for (i, bests) in perPerson.enumerated() {
            guard let bare = bests.bare else { continue }
            bareBests[roster[i].id] = max(bareBests[roster[i].id] ?? bare, bare)
        }

        // `bestPerson`/`bestScore` are UNCONDITIONAL telemetry (semantics unchanged from the pre-tier
        // matcher). `person`/`isMatch` are the production decision. `similarity` is the winner's best
        // QUALIFYING score when we matched — never a sub-bar cosine — else the overall best rawBest
        // considered (telemetry for the no-match case; the video corroboration floor must never read
        // it — it reads `bareBests` scoped to one person, PROTOCOL 8.15 rule 1).
        let similarity = winner?.qualifyingBest ?? overall.rawBest
        return MatchResult(person: winner.map { roster[$0.index] },
                           similarity: similarity,
                           isMatch: winner != nil,
                           bestPerson: roster[overall.index],
                           bestScore: overall.rawBest,
                           bareBests: bareBests)
    }

    /// The decision fold: given each person's sufficient statistics (roster order), returns the index of
    /// the person with the highest QUALIFYING score and that score, or `nil` when nobody qualifies. Ties
    /// keep the earlier (first-in-roster) person, matching the strictly-greater replacement rule.
    ///
    /// This is THE production decision — `match(_:against:)` calls it — exposed over the statistics so
    /// calibration tooling (the bench threshold sweep) can replay the decision at any candidate base
    /// threshold without re-embedding and without a second, drift-prone rule implementation.
    public func decide(_ perPerson: [ClassBests]) -> (index: Int, qualifyingBest: Double)? {
        var winner: (index: Int, qualifyingBest: Double)?
        for (i, bests) in perPerson.enumerated() {
            guard let q = qualifyingBest(bests) else { continue }
            if winner == nil || q > winner!.qualifyingBest { winner = (i, q) }
        }
        return winner
    }

    /// One person's best QUALIFYING score: the max class best among classes whose best clears that
    /// class's own effective bar. `nil` when no capture cleared its bar (the person does not qualify).
    /// This is the score a person is RANKED by and the `similarity` a match REPORTS — a sub-bar cosine
    /// (e.g. a sunglasses near-miss under the occluded bar) never leaks into either.
    public func qualifyingBest(_ bests: ClassBests) -> Double? {
        var best: Double?
        func consider(_ score: Double?, occludesEyes: Bool, isCorrection: Bool) {
            guard let s = score,
                  s >= effectiveBar(occludesEyes: occludesEyes, isCorrection: isCorrection) else { return }
            if best == nil || s > best! { best = s }
        }
        consider(bests.bare, occludesEyes: false, isCorrection: false)
        consider(bests.occluded, occludesEyes: true, isCorrection: false)
        consider(bests.corrected, occludesEyes: false, isCorrection: true)
        consider(bests.occludedCorrected, occludesEyes: true, isCorrection: true)
        return best
    }

    /// The STRICTEST applicable bar a capture with these flags must clear to count toward a match. Each
    /// tier may only ever RAISE the bar above the base `threshold`, never lower it, so the bar is the
    /// `max` of:
    ///   - the base bar (always);
    ///   - the occluded bar, if `occludesEyes` (spec §13, the sunglasses trust tier);
    ///   - the corrected bar, if `isCorrection` (PROTOCOL §4.7, the stricter match contribution).
    /// A plain capture stays at the base bar; a sunglasses capture at the occluded bar; a corrected capture
    /// at the corrected bar; a corrected sunglasses capture at `max(occluded, corrected)`. Because every term
    /// is taken under `max` and the base term is always present, a tier can never lower a bar — bare / sweep
    /// matching is identical to the pre-tier matcher.
    public func effectiveBar(occludesEyes: Bool, isCorrection: Bool) -> Double {
        var bar = threshold
        if occludesEyes { bar = max(bar, occludedThreshold) }
        if isCorrection { bar = max(bar, correctedThreshold) }
        return bar
    }

    /// `effectiveBar(occludesEyes:isCorrection:)` for a concrete capture.
    func effectiveBar(for capture: QualityCapture) -> Double {
        effectiveBar(occludesEyes: capture.occludesEyes, isCorrection: capture.isCorrection)
    }
}
