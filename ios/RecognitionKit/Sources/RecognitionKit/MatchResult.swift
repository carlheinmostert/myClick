/// The outcome of matching one embedding against the roster.
public struct MatchResult: Equatable, Sendable {
    public let person: EnrolledPerson?  // nil => no match => treat as stranger
    public let similarity: Double       // best cosine similarity considered
    public let isMatch: Bool

    /// The roster person with the HIGHEST cosine similarity to the probe — populated UNCONDITIONALLY,
    /// even when `isMatch` is false (i.e. even when the best score sat below threshold). This is pure
    /// telemetry: production reads `person`/`isMatch` (threshold-gated) and ignores these two fields.
    /// Calibration tooling (the test-bench threshold sweep) needs the best candidate's identity + score
    /// for EVERY face to compute precision/recall at arbitrary thresholds, which is impossible once a
    /// sub-threshold match has been collapsed to "stranger". `nil` only when the roster is empty.
    public let bestPerson: EnrolledPerson?
    /// The best cosine similarity over the whole roster, regardless of threshold. `-1` for an empty
    /// roster (matches `Matcher`'s empty-roster similarity). Equal to `similarity` in practice; kept
    /// as a distinct field so the "best candidate" pair (`bestPerson`, `bestScore`) reads as one unit.
    public let bestScore: Double

    public init(person: EnrolledPerson?, similarity: Double, isMatch: Bool,
                bestPerson: EnrolledPerson? = nil, bestScore: Double = -1) {
        self.person = person
        self.similarity = similarity
        self.isMatch = isMatch
        self.bestPerson = bestPerson
        self.bestScore = bestScore
    }
}
