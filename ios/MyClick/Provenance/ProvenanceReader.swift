import AVFoundation
import Foundation
import ImageIO

/// The inverse of `ProvenanceWriter` (stills) and `ProvenanceVideoWriter` (video). For stills it tries XMP
/// first (the richer, modern-pipeline-preserved container), then EXIF `UserComment`. For video it reads the
/// two QuickTime `mdta` items. Returns nil when no myClick stamp is present — an unstamped or foreign file is
/// "no stamp found", never an error (the report says so honestly).
enum ProvenanceReader {

    static func read(from imageData: Data) -> ProvenanceStamp? {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil) else { return nil }

        // 1) XMP first.
        if let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil) {
            let path = "\(ProvenanceNamespace.xmpPrefix):\(ProvenanceNamespace.xmpProperty)" as CFString
            if let tag = CGImageMetadataCopyTagWithPath(meta, nil, path),
               let value = CGImageMetadataTagCopyValue(tag) as? String,
               let stamp = ProvenanceStamp(token: value) {
                return stamp
            }
        }

        // 2) EXIF UserComment fallback.
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let comment = exif[kCGImagePropertyExifUserComment] as? String,
           let stamp = ProvenanceStamp(token: comment) {
            return stamp
        }

        return nil
    }

    /// Read a developed MOVIE's provenance stamp back from its QuickTime metadata (the inverse of
    /// `ProvenanceVideoWriter`). Tries the raw-token `mdta` item first (always round-trips), then the XMP-packet
    /// `mdta` item. Returns nil for an unstamped or foreign movie — never an error. Async because AVFoundation
    /// metadata loads are async; no sync bridge needed at the call sites (report / tests are already async).
    static func read(fromVideoAt url: URL) async -> ProvenanceStamp? {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.loadMetadata(for: .quickTimeMetadata) else { return nil }

        // 1) Raw token under our reverse-DNS mdta key.
        if let id = AVMetadataItem.identifier(forKey: ProvenanceNamespace.quickTimeKey,
                                              keySpace: .quickTimeMetadata),
           let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first,
           let token = try? await item.load(.stringValue),
           let stamp = ProvenanceStamp(token: token) {
            return stamp
        }

        // 2) XMP packet under the com.adobe.xmp mdta key.
        if let id = AVMetadataItem.identifier(forKey: ProvenanceNamespace.videoXMPKey,
                                              keySpace: .quickTimeMetadata),
           let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first,
           let packet = try? await item.load(.stringValue),
           let token = ProvenanceNamespace.tokenFromXMPPacket(packet),
           let stamp = ProvenanceStamp(token: token) {
            return stamp
        }

        return nil
    }
}
