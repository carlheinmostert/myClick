import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Bakes a `ProvenanceStamp` into JPEG bytes BEFORE they reach `PHAssetCreationRequest` (which writes
/// only the Photos DB, lost on export). The token goes into BOTH containers redundantly: EXIF
/// `UserComment` (best-surviving universal in-file string) and a custom XMP property (the layer modern
/// pipelines preserve). The source image's own properties — orientation above all — are carried through,
/// so stamping never rotates or strips the photo. Pure ImageIO; the round-trip with `ProvenanceReader`
/// is the guarantee.
enum ProvenanceWriter {
    struct WriteError: Error {}

    static func embed(_ stamp: ProvenanceStamp, into jpeg: Data) throws -> Data {
        // `encode()` throws on a serialization failure (#550) rather than yielding an empty token; the
        // failure propagates out of `embed` (which already throws), so a stamp is never written absent-yet-
        // silent. In practice the fields are all JSON primitives, so this never fires.
        let token = try stamp.encode() as CFString

        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil) else { throw WriteError() }

        // Build ONE metadata object holding both containers, then rewrite the JPEG's metadata IN PLACE with
        // `CGImageDestinationCopyImageSource`: it copies the already-compressed image bytes through UNCHANGED
        // (no pixel decode + re-encode, so no generational quality loss — the spec's "avoid a re-encode")
        // and only merges in the metadata. `kCGImageDestinationMergeMetadata` keeps the source's own
        // metadata (orientation, camera fields) intact.
        let meta = CGImageMetadataCreateMutable()
        // EXIF UserComment via the image-property bridge, so it serialises into the EXIF segment and reads
        // back through CGImageSourceCopyPropertiesAtIndex[Exif][UserComment].
        guard CGImageMetadataSetValueMatchingImageProperty(
            meta, kCGImagePropertyExifDictionary, kCGImagePropertyExifUserComment, token) else { throw WriteError() }
        // Custom XMP namespace property (the modern-pipeline-preserved fallback; no-migration home for a
        // future signature).
        guard CGImageMetadataRegisterNamespaceForPrefix(
            meta, ProvenanceNamespace.xmpURI as CFString,
            ProvenanceNamespace.xmpPrefix as CFString, nil) else { throw WriteError() }
        let path = "\(ProvenanceNamespace.xmpPrefix):\(ProvenanceNamespace.xmpProperty)" as CFString
        guard CGImageMetadataSetValueWithPath(meta, nil, path, token) else { throw WriteError() }

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out, UTType.jpeg.identifier as CFString, 1, nil) else { throw WriteError() }
        let options: [CFString: Any] = [
            kCGImageDestinationMetadata: meta,
            kCGImageDestinationMergeMetadata: true,
        ]
        var error: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(dest, src, options as CFDictionary, &error) else {
            throw WriteError()
        }
        return out as Data
    }
}
