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
        let token = stamp.encode()

        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil) else { throw WriteError() }

        // Carry the source's own properties forward, then OVERLAY the EXIF UserComment. We merge into the
        // existing EXIF sub-dictionary so orientation and any camera fields survive untouched.
        var props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        var exif = (props[kCGImagePropertyExifDictionary] as? [CFString: Any]) ?? [:]
        exif[kCGImagePropertyExifUserComment] = token
        props[kCGImagePropertyExifDictionary] = exif

        // Build the XMP metadata: register the myClick namespace + prefix, then set the property.
        let mutableMeta = CGImageMetadataCreateMutable()
        guard CGImageMetadataRegisterNamespaceForPrefix(
            mutableMeta, ProvenanceNamespace.xmpURI as CFString,
            ProvenanceNamespace.xmpPrefix as CFString, nil) else { throw WriteError() }
        let path = "\(ProvenanceNamespace.xmpPrefix):\(ProvenanceNamespace.xmpProperty)" as CFString
        guard CGImageMetadataSetValueWithPath(mutableMeta, nil, path, token as CFString) else { throw WriteError() }

        // One destination, both containers: `mutableMeta` sets the XMP, `props` sets the EXIF UserComment
        // + carries orientation. A single image re-emit + finalize embeds everything in the JPEG bytes.
        guard let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw WriteError() }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out, UTType.jpeg.identifier as CFString, 1, nil) else { throw WriteError() }
        CGImageDestinationAddImageAndMetadata(dest, image, mutableMeta, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw WriteError() }
        return out as Data
    }
}
