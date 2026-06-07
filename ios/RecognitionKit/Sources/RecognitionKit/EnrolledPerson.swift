import Foundation

/// A person enrolled locally, with their multi-angle, quality-labelled captures.
public struct EnrolledPerson: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var captures: [QualityCapture]

    public init(id: UUID = UUID(), name: String, captures: [QualityCapture]) {
        self.id = id
        self.name = name
        self.captures = captures
    }

    /// Recognition accessor: the bare embedding vectors, in capture order. Consumers that only
    /// need the math (the matcher, the bench, the clipboard export) read this instead of unpacking
    /// each `QualityCapture`.
    public var embeddings: [Embedding] { captures.map(\.embedding) }
}
