/// Scores each person as the MAX cosine similarity over their templates;
/// best person above threshold wins, else stranger.
public struct Matcher {
    /// The canonical match threshold — RecognitionKit is the single source of truth. The app's
    /// `RecognitionConfig.matchThreshold` and the test bench both derive from this so there is exactly
    /// one number to tune. Calibrated on the test bench (#104): strangers score <=~0.32, genuine matches
    /// >=~0.47; 0.40 sits in the clean gap (precision 1.00, recall 0.67 on the labelled set). Single
    /// source of truth — app + bench both read this.
    public static let defaultThreshold: Double = 0.40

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
