/// Scores each person as the MAX cosine similarity over their templates;
/// best person above threshold wins, else stranger.
public struct Matcher {
    /// The canonical match threshold — RecognitionKit is the single source of truth. The app's
    /// `RecognitionConfig.matchThreshold` and the test bench both derive from this so there is exactly
    /// one number to tune. Calibrated on real faces: same-person cosine ~0.38 (one template), stranger
    /// ~0.10; 0.30 sits between, above strangers and below same-person. The bench's threshold sweep
    /// (precision/recall vs ground truth) exists to re-tune this value.
    public static let defaultThreshold: Double = 0.30

    public let threshold: Double
    public init(threshold: Double) { self.threshold = threshold }

    public func match(_ embedding: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        var best: (person: EnrolledPerson, score: Double)?
        for person in roster {
            let score = person.embeddings
                .map { embedding.cosineSimilarity(to: $0) }
                .max() ?? -1
            if best == nil || score > best!.score { best = (person, score) }
        }
        guard let b = best else {
            return MatchResult(person: nil, similarity: -1, isMatch: false, bestPerson: nil, bestScore: -1)
        }
        let isMatch = b.score >= threshold
        // `person`/`isMatch` stay threshold-gated (production semantics unchanged); `bestPerson`/
        // `bestScore` carry the unconditional best candidate for calibration telemetry.
        return MatchResult(person: isMatch ? b.person : nil, similarity: b.score, isMatch: isMatch,
                           bestPerson: b.person, bestScore: b.score)
    }
}
