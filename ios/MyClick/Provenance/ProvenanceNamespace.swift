import Foundation

/// The single source of truth for where the provenance token lives in the two metadata containers, so
/// the writer and reader can never drift. The XMP namespace is the no-migration home for the future
/// optional signature (a sibling property under the same prefix).
enum ProvenanceNamespace {
    /// The custom XMP namespace URI. MUST end in a separator so registered paths resolve.
    static let xmpURI = "https://myclickapp.com/ns/provenance/1.0/"
    /// The XMP prefix bound to the URI for the registered namespace.
    static let xmpPrefix = "myclick"
    /// The XMP property under that prefix that holds the token string.
    static let xmpProperty = "provenance"
}
