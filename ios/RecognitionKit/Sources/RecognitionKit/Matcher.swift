/// Scores each person as the MAX cosine similarity over their templates;
/// best person above threshold wins, else stranger.
public struct Matcher {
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
            return MatchResult(person: nil, similarity: -1, isMatch: false)
        }
        let isMatch = b.score >= threshold
        return MatchResult(person: isMatch ? b.person : nil, similarity: b.score, isMatch: isMatch)
    }
}
