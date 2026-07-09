import Foundation

/// The single source of truth for where the provenance token lives in the metadata containers, so
/// the writer and reader can never drift. The XMP namespace is the no-migration home for the future
/// optional signature (a sibling property under the same prefix). Shared by stills (EXIF + XMP) and
/// video (QuickTime Metadata + `XMP_` user-data atom) — ADR-0014 video amendment.
enum ProvenanceNamespace {
    /// The custom XMP namespace URI. MUST end in a separator so registered paths resolve.
    static let xmpURI = "https://myclickapp.com/ns/provenance/1.0/"
    /// The XMP prefix bound to the URI for the registered namespace.
    static let xmpPrefix = "myclick"
    /// The XMP property under that prefix that holds the token string.
    static let xmpProperty = "provenance"

    /// QuickTime Metadata (`mdta`) key for the video stamp — namespace URI + property, so the stills
    /// XMP namespace remains the single no-migration home for a future signature.
    static var quickTimeMetadataKey: String { xmpURI + xmpProperty }

    /// QuickTime User Data four-char key for the XMP packet fallback (`udta` / `XMP_`).
    static let quickTimeXMPUserDataKey = "XMP_"
}
