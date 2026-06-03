/// The outcome of matching one embedding against the roster.
public struct MatchResult: Equatable, Sendable {
    public let person: EnrolledPerson?  // nil => no match => treat as stranger
    public let similarity: Double       // best cosine similarity considered
    public let isMatch: Bool
    public init(person: EnrolledPerson?, similarity: Double, isMatch: Bool) {
        self.person = person
        self.similarity = similarity
        self.isMatch = isMatch
    }
}
