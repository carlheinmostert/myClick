import Foundation

/// The single source of truth for where the provenance token lives in the two metadata containers, so
/// the writer and reader can never drift. The XMP namespace is the no-migration home for the future
/// optional signature (a sibling property under the same prefix).
enum ProvenanceNamespace {
    /// The custom XMP namespace URI. MUST end in a separator so registered paths resolve.
    static let xmpURI = "https://myclick.camera/ns/provenance/1.0/"
    /// The XMP prefix bound to the URI for the registered namespace.
    static let xmpPrefix = "myclick"
    /// The XMP property under that prefix that holds the token string.
    static let xmpProperty = "provenance"

    // MARK: - Video containers (ADR-0014 video follow-up)

    /// Video can't carry EXIF `UserComment`, so a developed MOVIE carries the SAME token in two QuickTime
    /// metadata items — the video analogue of the stills' EXIF+XMP redundancy (`ProvenanceVideoWriter`):
    ///
    /// 1. `quickTimeKey` — a reverse-DNS key in the QuickTime `mdta` keyspace carrying the raw JSON token.
    ///    This is OUR key, the primary and always-round-trippable container.
    /// 2. `videoXMPKey` — the `mdta` key under which an XMP packet rides (`com.adobe.xmp` is the conventional
    ///    home for an XMP packet inside a QuickTime container). The packet wraps the same token under the
    ///    myClick namespace, so an XMP-aware pipeline still surfaces the provenance.
    ///
    /// The reverse-DNS `mdta` key that holds the raw token.
    static let quickTimeKey = "camera.myclick.provenance"
    /// The `mdta` key that holds the XMP packet (the modern XMP-for-video container).
    static let videoXMPKey = "com.adobe.xmp"

    /// Wrap a provenance `token` in a minimal XMP packet under the myClick namespace, element-text form so only
    /// `&`/`<`/`>` need escaping (the token is JSON — full of `"` — which is left literal in element text).
    /// Symmetric with `tokenFromXMPPacket`; the round-trip is the guarantee, exactly like the stills path.
    static func xmpPacket(token: String) -> String {
        let escaped = token
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:\(xmpPrefix)="\(xmpURI)">
        <\(xmpPrefix):\(xmpProperty)>\(escaped)</\(xmpPrefix):\(xmpProperty)>
        </rdf:Description>
        </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
    }

    /// Extract the provenance token from an XMP packet produced by `xmpPacket`. Returns nil when our property is
    /// absent (a foreign packet) — never an error. Targeted extraction of OUR element, no full XML parse needed.
    static func tokenFromXMPPacket(_ packet: String) -> String? {
        let open = "<\(xmpPrefix):\(xmpProperty)>"
        let close = "</\(xmpPrefix):\(xmpProperty)>"
        guard let start = packet.range(of: open), let end = packet.range(of: close),
              start.upperBound <= end.lowerBound else { return nil }
        return String(packet[start.upperBound..<end.lowerBound])
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
