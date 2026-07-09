import AVFoundation
import Foundation

/// The inverse of `VideoProvenanceWriter`. Tries QuickTime Metadata first (the primary container),
/// then the QuickTime User Data `XMP_` packet. Returns nil when no myClick stamp is present — an
/// unstamped or foreign movie is "no stamp found", never an error (same posture as stills).
enum VideoProvenanceReader {

    static func read(fromMovieAt url: URL) async -> ProvenanceStamp? {
        let asset = AVURLAsset(url: url)
        let items: [AVMetadataItem]
        do {
            items = try await asset.load(.metadata)
        } catch {
            return nil
        }

        // 1) QuickTime Metadata (`mdta`) under the myClick provenance key.
        if let id = AVMetadataItem.identifier(
                forKey: ProvenanceNamespace.quickTimeMetadataKey,
                keySpace: .quickTimeMetadata),
           let item = items.first(where: { $0.identifier == id }),
           let token = await stringValue(of: item),
           let stamp = ProvenanceStamp(token: token) {
            return stamp
        }

        // 2) QuickTime User Data `XMP_` fallback — parse the minimal XMP packet for myclick:provenance.
        if let id = AVMetadataItem.identifier(
                forKey: ProvenanceNamespace.quickTimeXMPUserDataKey,
                keySpace: .quickTimeUserData),
           let item = items.first(where: { $0.identifier == id }),
           let data = await dataValue(of: item),
           let token = extractTokenFromXMP(data),
           let stamp = ProvenanceStamp(token: token) {
            return stamp
        }

        return nil
    }

    // MARK: - Value helpers

    private static func stringValue(of item: AVMetadataItem) async -> String? {
        // On current SDKs `load(.stringValue)` / `load(.dataValue)` return non-optional String/Data
        // and throw when the value is absent — catch that as "no value".
        if let s = try? await item.load(.stringValue), !s.isEmpty { return s }
        if let data = try? await item.load(.dataValue),
           let s = String(data: data, encoding: .utf8), !s.isEmpty {
            return s
        }
        return nil
    }

    private static func dataValue(of item: AVMetadataItem) async -> Data? {
        if let data = try? await item.load(.dataValue), !data.isEmpty { return data }
        if let s = try? await item.load(.stringValue), !s.isEmpty {
            return Data(s.utf8)
        }
        return nil
    }

    /// Pull the `myclick:provenance="…"` attribute (or element text) out of a minimal XMP packet.
    /// Deliberately tolerant of whitespace / attribute order; returns nil on any malformation.
    private static func extractTokenFromXMP(_ data: Data) -> String? {
        guard let xml = String(data: data, encoding: .utf8) else { return nil }
        let attrMarker = "\(ProvenanceNamespace.xmpPrefix):\(ProvenanceNamespace.xmpProperty)=\""
        if let range = xml.range(of: attrMarker) {
            let after = xml[range.upperBound...]
            if let end = after.firstIndex(of: "\"") {
                let raw = String(after[..<end])
                return unescapeXML(raw)
            }
        }
        return nil
    }

    private static func unescapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
