// MyClick/Review/PhotoLibrarySaver.swift
import Photos
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

protocol PhotoSaving {
    /// Write the obscured image to Photos, baking the identity-free provenance `stamp` into the JPEG
    /// bytes first. A nil stamp writes the plain JPEG unchanged — fail-OPEN on the stamp (a degraded edge
    /// that could not assemble one still develops the photo), never fail-open on the photo's obscuring.
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws
}

/// Writes an obscured RENDER MOVIE to Apple Photos (video/Live-Photo spine). The caller (the pocket store)
/// hands over a temp `.mov` file URL holding the decrypted OBSCURED render — never the sealed original.
/// When `stamp` is non-nil, the identity-free provenance token is baked into the movie's QuickTime metadata
/// (ADR-0014 video amendment) BEFORE Photos sees the file — same bake-before-Photos rule as stills.
protocol VideoSaving {
    func save(videoAt url: URL, stamp: ProvenanceStamp?) async throws
}

/// Writes a genuine Live Photo — obscured still + obscured paired movie, already re-paired with a shared
/// content identifier (#669 / PROTOCOL §8.18). The pocket store hands temp file URLs for BOTH halves of the
/// OBSCURED render; never the sealed original. `stamp` is reserved for ADR-0014 video/Live provenance.
protocol LivePhotoSaving {
    func saveLivePhoto(stillAt stillURL: URL, pairedVideoAt videoURL: URL,
                       stamp: ProvenanceStamp?) async throws
}

/// Narrow injection seam over the Photos framework so the saver's failure handling can be exercised
/// without the real `PHPhotoLibrary` (which needs an entitled, user-authorised device/simulator).
/// `PHPhotoLibrary` is the only production conformer; tests inject a fake that reports a fixed
/// authorization status and a fixed `performChanges` outcome. Behaviour-preserving: the real path
/// still goes through `PHPhotoLibrary.authorizationStatus(for:)` + `performChanges`.
protocol PhotoLibraryWriting {
    /// Add-only write authorization for the current process.
    func addAuthorizationStatus() -> PHAuthorizationStatus
    /// Apply the asset-creation changes; throws on any underlying failure.
    func performChanges(_ changes: @escaping () -> Void) async throws
    /// Test seam: the saver reports the exact JPEG bytes it is about to add as a resource, so a fake can
    /// assert what was written (e.g. that the provenance stamp is baked in) without a real
    /// `PHAssetCreationRequest`. The production library ignores it (default no-op below).
    func recordResource(_ data: Data)
}

extension PhotoLibraryWriting {
    func recordResource(_ data: Data) {}   // default no-op; only the recording fake overrides it
}

/// The production conformer: the real shared Photos library, scoped to add-only access.
struct SystemPhotoLibrary: PhotoLibraryWriting {
    func addAuthorizationStatus() -> PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .addOnly)
    }
    func performChanges(_ changes: @escaping () -> Void) async throws {
        try await PHPhotoLibrary.shared().performChanges(changes)
    }
}

/// Writes a CGImage to the Photos library as a JPEG. Used for the obscured output only.
/// Add-only Photos access: this creates assets but never reads or deletes them.
struct PhotoLibrarySaver: PhotoSaving {
    struct SaveError: Error {}

    /// The Photos library to write through. Defaults to the real system library; injected in tests.
    let library: PhotoLibraryWriting

    init(library: PhotoLibraryWriting = SystemPhotoLibrary()) {
        self.library = library
    }

    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws {
        // Fail-closed on permission: if add-only access has been denied or restricted, there is no
        // safe way to write the obscured photo, so throw rather than silently dropping it. (Status
        // `.notDetermined` falls through; `performChanges` then prompts / fails loud as before.)
        let status = library.addAuthorizationStatus()
        guard status != .denied, status != .restricted else { throw SaveError() }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil) else { throw SaveError() }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw SaveError() }

        // Bake the provenance stamp into the JPEG bytes BEFORE Apple Photos sees them. PHAssetCreationRequest
        // does NOT embed custom fields into the file, so this must happen here, on the bytes. A nil stamp (a
        // degraded edge that could not assemble one) writes the plain JPEG unchanged — fail-open on the
        // stamp, never on the photo. An embed FAILURE likewise falls back to the unstamped (already-obscured)
        // bytes: a provenance write must never block the obscured photo from reaching the user.
        let finalData: Data
        if let stamp {
            finalData = (try? ProvenanceWriter.embed(stamp, into: data as Data)) ?? (data as Data)
        } else {
            finalData = data as Data
        }
        library.recordResource(finalData)   // test seam (production: no-op)
        try await library.performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: finalData, options: nil)
        }
    }
}

/// Video develop: add the obscured render movie at `url` as a `.video` asset. Add-only Photos access, same
/// fail-closed permission posture as the photo path. Goes through the same `performChanges` seam so it stays
/// testable without a real `PHPhotoLibrary`. When `stamp` is present, remuxes a metadata-only stamped copy
/// first (ADR-0014 video amendment); an embed failure falls back to the unstamped obscured movie.
extension PhotoLibrarySaver: VideoSaving {
    func save(videoAt url: URL, stamp: ProvenanceStamp?) async throws {
        let status = library.addAuthorizationStatus()
        guard status != .denied, status != .restricted else { throw SaveError() }

        // Bake the provenance stamp into the movie bytes BEFORE Apple Photos sees them. Same hard rule as
        // stills: PHAssetCreationRequest does not embed custom fields. A nil stamp (degraded edge) writes the
        // plain movie unchanged — fail-open on the stamp, never on obscuring. An embed FAILURE likewise falls
        // back to the unstamped (already-obscured) movie.
        var stampedURL: URL?
        let fileURL: URL
        if let stamp {
            if let stamped = try? await VideoProvenanceWriter.embed(stamp, intoMovieAt: url) {
                stampedURL = stamped
                fileURL = stamped
            } else {
                fileURL = url
            }
        } else {
            fileURL = url
        }
        defer { if let stampedURL { try? FileManager.default.removeItem(at: stampedURL) } }

        // Test seam: record the exact movie bytes about to be added (production library: no-op).
        if let data = try? Data(contentsOf: fileURL) {
            library.recordResource(data)
        }

        try await library.performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .video, fileURL: fileURL, options: nil)
        }
    }
}

/// Live Photo develop (#669): add the obscured still as `.photo` and the obscured movie as `.pairedVideo`
/// so Apple Photos recognises one Live Photo asset. Both URLs must already carry the shared content id
/// (`LivePhotoPairing`). Same add-only / fail-closed permission posture as photo + video.
extension PhotoLibrarySaver: LivePhotoSaving {
    func saveLivePhoto(stillAt stillURL: URL, pairedVideoAt videoURL: URL,
                       stamp: ProvenanceStamp?) async throws {
        let status = library.addAuthorizationStatus()
        guard status != .denied, status != .restricted else { throw SaveError() }
        _ = stamp   // TODO: Live Photo provenance (ADR-0014 follow-up)
        try await library.performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, fileURL: stillURL, options: nil)
            req.addResource(with: .pairedVideo, fileURL: videoURL, options: nil)
        }
    }
}
