import Foundation

/// Human-in-the-loop biometric identity verification — "is the enrolled fingerprint labelled
/// *Sally* actually Sally?" (design spec `docs/design/biometric-identity-validation-spec.md`;
/// ADR-0045; issue #814).
///
/// The move that makes this safe is that we compare **fingerprints**, never reveal the enrolled
/// **face**. An admin supplies a FRESH sample of the child; the device embeds that sample and
/// compares it to the person's already-enrolled embeddings. Out comes verified / not-confirmed
/// plus a confidence. The enrolled picture is never shown to anyone, and the sample is ephemeral
/// — the caller zeroes it the instant this decision is returned.
///
/// **This type is the DECISION, not the plumbing.** It is deliberately pure: embeddings in, a
/// verdict out. No camera, no crypto, no network, no I/O — so the rule that decides whether a
/// school gets to vouch for a child is unit-testable at the exact threshold boundary, with no
/// device in the loop. The capture / roster-decrypt / zeroing / record-write orchestration lives
/// in the app (`BiometricVerificationService`); this decides.
///
/// **It reuses the production matcher; it does not re-implement matching.** `Matcher` already owns
/// the tier-aware, qualifying-best rule that every recognition decision in the product runs
/// through, and duplicating that logic here would be exactly the drift the codebase keeps
/// legislating against (issues #566 / #614). So verification is "the same matcher, held to a
/// stricter bar" — one rule, two bars.
public struct BiometricVerifier {

    // MARK: - The bar

    /// The cosine-similarity bar a fresh sample must clear before we will vouch that the enrolled
    /// fingerprint really is this person.
    ///
    /// **BENCH-GATED — this is a PLACEHOLDER, not a calibrated number.** The design spec parks the
    /// exact value in "the open five percent" as a bench-gated tuning question, and it is the one
    /// number in this file that must not be guessed into production. 0.55 is a TUNABLE FIRST GUESS
    /// chosen to be deliberately STRICTER than the 0.47 recognition bar (`Matcher.defaultThreshold`)
    /// and to sit well clear of the ~0.32 stranger band the bench measured (#104) — it matches the
    /// bar `DuplicateChildDetector` already uses for the sibling "is this the same person?"
    /// question, which is the closest calibrated precedent we have.
    ///
    /// Why stricter than recognition at all: the two decisions carry different costs. A recognition
    /// false-accept keeps one face visible in one photo. A verification false-accept is a school
    /// VOUCHING for a wrong identity — a durable, delegable green tick that other Clicks then lean
    /// on (the spec's "compounding confidence"). Recognition's bar is tuned for recall; this one
    /// must be tuned for precision, because the honest posture is "a match is not a proof" and the
    /// only failure we are willing to ship is a false NEGATIVE (an unverified real child), never a
    /// false green.
    ///
    // BENCH-GATED: verification threshold — calibrate on the labelled bench set before this ships.
    // Required evidence: a genuine fresh sample of an enrolled child CLEARS this bar, and a sample
    // of a DIFFERENT child (especially a sibling — the hardest near-miss, ADR-0015) stays UNDER it.
    // Precision is the target, not recall: prefer a bar that not-confirms a real child over one that
    // ever greens a wrong one. Until that run lands, this value is a placeholder (spec §9, #814).
    public static let defaultVerificationThreshold: Double = 0.55

    /// How far above/below the bar a score must sit before the coarse `ConfidenceBucket` stops
    /// calling it borderline. A PRESENTATION band for the verification record — it never touches
    /// the verified / not-confirmed decision, which reads the bar and nothing else. Kept coarse on
    /// purpose: the record persists a bucket, never the raw cosine (ADR-0045).
    public static let confidenceBandMargin: Double = 0.10

    // MARK: - The verdict

    /// What the verification concluded. Two states only, and the naming is the copy: a decision is
    /// either something we will vouch for, or it is "not confirmed" — never "failed", never
    /// "no match", and never a maybe. Fail-closed: everything that is not a clear clear is
    /// `notConfirmed` (spec §5, "a borderline result fails closed to 'not confirmed,' never a
    /// false green").
    public enum Outcome: String, Equatable, Sendable, Codable {
        /// The fresh sample cleared the (strict) verification bar against the enrolled fingerprint.
        /// Surfaced to the user as "matched to high confidence" — a strong confidence, not a proof.
        case verified
        /// The sample did not clear the bar. This is the fail-closed state and it covers BOTH "this
        /// is visibly a different person" and "we could not be sure enough" — deliberately one
        /// state, because the product must never imply certainty it does not have.
        case notConfirmed = "not_confirmed"
    }

    /// A COARSE band for the score — the only shape of the confidence that is allowed to leave the
    /// device (ADR-0045). The raw cosine is a biometric-derived scalar and stays local; the server
    /// stores this bucket so the controller evidence view (#782) can tell a comfortable match from
    /// a marginal one without us persisting a fine-grained similarity per child.
    public enum ConfidenceBucket: String, Equatable, Sendable, Codable {
        /// Cleared the bar with a clear margin — the comfortable "matched to high confidence" case.
        case high
        /// Within a hair of the bar on either side. A `medium` + `verified` is a real but marginal
        /// clear; a `medium` + `notConfirmed` is the near-miss that fails closed.
        case medium
        /// Well below the bar — this sample is not that person.
        case low
    }

    /// One verification's full local result. `confidence` and `threshold` are for the on-device UI
    /// and for the bench; only `outcome` and `bucket` are ever recorded server-side.
    public struct VerificationDecision: Equatable, Sendable {
        /// Verified, or the fail-closed not-confirmed.
        public let outcome: Outcome
        /// The cosine similarity the decision was taken on. **On-device only** — never persisted,
        /// never sent. `-1` when the person carried no enrolled capture to compare against (the
        /// empty-roster sentinel `Matcher` returns), which fails closed like any other miss.
        public let confidence: Double
        /// The bar `confidence` was held to. Recorded on-device / bench output only, so a decision
        /// can always be replayed against the bar that produced it while the threshold is still
        /// being calibrated.
        public let threshold: Double
        /// The coarse band — the only confidence shape that crosses to the server.
        public let bucket: ConfidenceBucket

        /// Convenience for call sites that only care about the green tick.
        public var isVerified: Bool { outcome == .verified }

        public init(outcome: Outcome, confidence: Double, threshold: Double, bucket: ConfidenceBucket) {
            self.outcome = outcome
            self.confidence = confidence
            self.threshold = threshold
            self.bucket = bucket
        }
    }

    // MARK: - Construction

    /// The bar this verifier holds a sample to.
    public let threshold: Double

    /// The production matcher, constructed at the verification bar. Reused wholesale — the
    /// tier bars (`occludedThreshold` / `correctedThreshold`) ride along at their defaults and
    /// compose by `max`, so a tier can only ever RAISE the bar for a tagged enrolled capture,
    /// never lower it below the verification bar. That is exactly the fail-closed direction.
    private let matcher: Matcher

    public init(threshold: Double = BiometricVerifier.defaultVerificationThreshold) {
        self.threshold = threshold
        self.matcher = Matcher(threshold: threshold)
    }

    // MARK: - Verification

    /// Compare a FRESH sample embedding against one already-enrolled person and return the verdict.
    ///
    /// Pure. The caller owns the sample's lifetime and MUST zero it (and the frame it came from)
    /// once this returns — see `BiometricVerificationService`, ADR-0045, and the existing
    /// "no persistent biometric for unconsented faces" discipline this borrows.
    ///
    /// Fail-closed by construction: every path that is not "cleared the strict bar" returns
    /// `.notConfirmed`, including a person with no enrolled captures (`Matcher` scores that as the
    /// `-1` sentinel, which can never clear a bar in `[-1, 1]`).
    public func verify(sample: Embedding, against person: EnrolledPerson) -> VerificationDecision {
        // Route through the production decision rule rather than hand-rolling a cosine loop: the
        // matcher's qualifying-best fold is what recognition uses, so verification can never drift
        // from it, and a stricter-tier enrolled capture keeps its stricter bar here too.
        let result = matcher.match(sample, against: [person])
        let confidence = result.similarity
        return VerificationDecision(
            outcome: result.isMatch ? .verified : .notConfirmed,
            confidence: confidence,
            threshold: threshold,
            bucket: Self.bucket(for: confidence, threshold: threshold))
    }

    /// Coarsen a raw score into the band that may be recorded. Pure + static so the banding is
    /// testable and so no call site is tempted to persist the underlying cosine.
    public static func bucket(for confidence: Double,
                              threshold: Double,
                              margin: Double = BiometricVerifier.confidenceBandMargin) -> ConfidenceBucket {
        if confidence >= threshold + margin { return .high }
        if confidence >= threshold - margin { return .medium }
        return .low
    }
}
