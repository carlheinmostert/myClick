import Foundation

/// A person enrolled locally, with their multi-angle templates.
public struct EnrolledPerson: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var templates: [Embedding]

    public init(id: UUID = UUID(), name: String, templates: [Embedding]) {
        self.id = id
        self.name = name
        self.templates = templates
    }
}
