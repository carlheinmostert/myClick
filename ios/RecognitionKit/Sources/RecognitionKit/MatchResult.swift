import Foundation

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

    /// Per-person best BARE-channel cosine (captures with neither the `occludesEyes` nor the
    /// `isCorrection` flag), keyed by `EnrolledPerson.id`. A person with no bare capture has no entry.
    ///
    /// THE CORROBORATION EVIDENCE CHANNEL for video clearance (PROTOCOL 8.15 rule 1), and unlike
    /// `bestPerson`/`bestScore` it is NOT mere telemetry: the video render's corroboration floor is the
    /// bench-measured BARE-channel stranger ceiling (bench #104), so the bare channel is the only one a
    /// sub-bar cosine may ever be read against. Occluded / corrected cosines are excluded because
    /// strangers false-accept against those templates at scores above the floor — which is exactly why
    /// their match bars sit above it. Consumers scope it further to ONE person (the identity a track was
    /// promoted to); handing any roster-wide maximum to the floor is the defect this field exists to
    /// close. The still path and the matcher's own decision ignore it entirely.
    public let bareBests: [UUID: Double]

    public init(person: EnrolledPerson?, similarity: Double, isMatch: Bool,
                bestPerson: EnrolledPerson? = nil, bestScore: Double = -1,
                bareBests: [UUID: Double] = [:]) {
        self.person = person
        self.similarity = similarity
        self.isMatch = isMatch
        self.bestPerson = bestPerson
        self.bestScore = bestScore
        self.bareBests = bareBests
    }
}
