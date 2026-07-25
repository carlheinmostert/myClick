import AVFoundation
import Foundation

/// The video analogue of `ProvenanceWriter` (ADR-0014 video follow-up). A developed MOVIE can't carry EXIF
/// `UserComment`, so the SAME identity-free JSON token the stills carry is written into two QuickTime metadata
/// items — the video mirror of the stills' EXIF+XMP redundancy:
///
///   1. QuickTime `mdta` key `camera.myclick.provenance` — the raw token (our own reverse-DNS key).
///   2. QuickTime `mdta` key `com.adobe.xmp` — an XMP packet wrapping the same token under the myClick namespace
///      (the modern XMP-for-video container).
///
/// Two ways in, one token: `metadataItems(for:)` builds the items so the Live Photo paired-movie writer can add
/// them in the SAME `AVAssetWriter` pass that writes the content identifier (never a second remux over the fragile
/// pairing metadata); `embed(_:intoVideoAt:)` runs a passthrough export for a plain video (no re-encode). The
/// round-trip with `ProvenanceReader.read(fromVideoAt:)` is the guarantee. FAIL LOUD throughout: a stamp that
/// can't be written throws rather than silently develop an unstamped movie.
enum ProvenanceVideoWriter {
    struct WriteError: Error, CustomStringConvertible {
        let reason: String
        var description: String { "provenance video write failed: \(reason)" }
    }

    /// Build the two QuickTime metadata items carrying `stamp`'s token. Shared by `embed` (plain video) and
    /// `LivePhotoPairing.writePairedMovie` (Live Photo movie). Throws if the token can't be serialised (#550).
    static func metadataItems(for stamp: ProvenanceStamp) throws -> [AVMetadataItem] {
        let token = try stamp.encode()
        return [
            quickTimeItem(key: ProvenanceNamespace.quickTimeKey, value: token),
            quickTimeItem(key: ProvenanceNamespace.videoXMPKey,
                          value: ProvenanceNamespace.xmpPacket(token: token)),
        ]
    }

    /// A UTF-8 QuickTime `mdta` item. Mirrors the proven `LivePhotoPairing.contentIdentifierItem` shape
    /// (keySpace + key + value + dataType) so it round-trips through `AVAsset.loadMetadata(for: .quickTimeMetadata)`.
    private static func quickTimeItem(key: String, value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = key as NSString
        item.value = value as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    /// Passthrough-export `sourceURL` into a NEW stamped `.mov`, MERGING the stamp items with the source's own
    /// metadata so nothing already present is dropped. `AVAssetExportPresetPassthrough` remuxes without a
    /// re-encode (no generational quality loss — the video mirror of the stills' "avoid a re-encode"). Returns the
    /// stamped file URL; the caller owns and deletes it. Throws on any failure (fail loud — never an unstamped movie).
    static func embed(_ stamp: ProvenanceStamp, intoVideoAt sourceURL: URL) async throws -> URL {
        let items = try metadataItems(for: stamp)
        let asset = AVURLAsset(url: sourceURL)
        let existing = (try? await asset.load(.metadata)) ?? []

        guard let export = AVAssetExportSession(asset: asset,
                                                presetName: AVAssetExportPresetPassthrough) else {
            throw WriteError(reason: "could not create a passthrough export session")
        }
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("provenance-\(UUID().uuidString).mov")
        if FileManager.default.fileExists(atPath: outURL.path) {
            try FileManager.default.removeItem(at: outURL)
        }
        export.outputURL = outURL
        export.outputFileType = .mov
        export.metadata = existing + items

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously { cont.resume() }
        }
        guard export.status == .completed else {
            throw WriteError(reason: export.error.map(String.init(describing:))
                             ?? "export finished with status \(export.status.rawValue)")
        }
        return outURL
    }
}
