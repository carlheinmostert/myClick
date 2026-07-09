import AVFoundation
import Foundation

/// Bakes a `ProvenanceStamp` into an already-obscured QuickTime movie BEFORE it reaches
/// `PHAssetCreationRequest` (which writes only the Photos DB, lost on export). Same identity-free
/// token as stills (ADR-0014); containers differ because JPEG EXIF/XMP do not apply to movies.
///
/// Two redundant containers, one token in both:
/// 1. QuickTime Metadata (`mdta`) under `ProvenanceNamespace.quickTimeMetadataKey`
/// 2. QuickTime User Data `XMP_` atom carrying a minimal XMP packet with `myclick:provenance`
///
/// Metadata-only remux via `AVAssetExportSession` passthrough — no pixel re-encode. Pure AVFoundation;
/// the round-trip with `VideoProvenanceReader` is the guarantee.
enum VideoProvenanceWriter {
    struct WriteError: Error {}

    /// Write `stamp` into a new `.mov` beside `sourceURL` and return that URL. Caller owns cleanup of
    /// both the source temp and the returned stamped file. Throws on a hard remux failure; callers
    /// that want fail-open-on-stamp catch and fall back to the unstamped source.
    static func embed(_ stamp: ProvenanceStamp, intoMovieAt sourceURL: URL) async throws -> URL {
        let token = try stamp.encode()
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString)-stamped.mov")
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: sourceURL)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
        else { throw WriteError() }
        session.outputURL = outURL
        session.outputFileType = .mov
        // Preserve source metadata that does not collide with our keys; export session replaces the
        // whole metadata array, so we merge source items that are not our provenance keys.
        let sourceItems = (try? await asset.load(.metadata)) ?? []
        session.metadata = merge(source: sourceItems, stamped: try makeMetadataItems(token: token))

        try await export(session)
        guard FileManager.default.fileExists(atPath: outURL.path) else { throw WriteError() }
        return outURL
    }

    // MARK: - Metadata construction

    private static func makeMetadataItems(token: String) throws -> [AVMetadataItem] {
        guard let mdtaID = AVMetadataItem.identifier(
            forKey: ProvenanceNamespace.quickTimeMetadataKey,
            keySpace: .quickTimeMetadata)
        else { throw WriteError() }
        let mdta = AVMutableMetadataItem()
        mdta.identifier = mdtaID
        mdta.dataType = kCMMetadataBaseDataType_UTF8 as String
        mdta.value = token as NSString

        guard let xmpID = AVMetadataItem.identifier(
            forKey: ProvenanceNamespace.quickTimeXMPUserDataKey,
            keySpace: .quickTimeUserData)
        else { throw WriteError() }
        let xmp = AVMutableMetadataItem()
        xmp.identifier = xmpID
        xmp.dataType = kCMMetadataBaseDataType_RawData as String
        xmp.value = xmpPacket(token: token) as NSData

        return [mdta, xmp]
    }

    /// Minimal XMP packet carrying only the myClick provenance property — same namespace/prefix/property
    /// as stills, so a future signature can land as a sibling under the same prefix with no migration.
    private static func xmpPacket(token: String) -> Data {
        // Escape XML specials in the token (JSON can contain `&` / `<` / `"` in theory; keep the packet well-formed).
        let escaped = token
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        let xml = """
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:\(ProvenanceNamespace.xmpPrefix)="\(ProvenanceNamespace.xmpURI)"
            \(ProvenanceNamespace.xmpPrefix):\(ProvenanceNamespace.xmpProperty)="\(escaped)"/>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
        return Data(xml.utf8)
    }

    private static func merge(source: [AVMetadataItem], stamped: [AVMetadataItem]) -> [AVMetadataItem] {
        let stampedIDs = Set(stamped.compactMap(\.identifier))
        let kept = source.filter { item in
            guard let id = item.identifier else { return true }
            return !stampedIDs.contains(id)
        }
        return kept + stamped
    }

    private static func export(_ session: AVAssetExportSession) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            session.exportAsynchronously {
                switch session.status {
                case .completed:
                    cont.resume()
                case .failed, .cancelled:
                    cont.resume(throwing: session.error ?? WriteError())
                default:
                    cont.resume(throwing: WriteError())
                }
            }
        }
    }
}
