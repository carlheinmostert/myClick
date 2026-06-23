import Foundation
import ImageIO

/// The inverse of `ProvenanceWriter`. Tries XMP first (the richer, modern-pipeline-preserved container),
/// then EXIF `UserComment`. Returns nil when no myClick stamp is present — an unstamped or foreign photo
/// is "no stamp found", never an error (the report says so honestly).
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
}
