// MyClick/Review/PhotoLibrarySaver.swift
import Photos
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation

protocol PhotoSaving {
    /// Write the obscured image to Photos, baking the identity-free provenance `stamp` into the JPEG
    /// bytes first. A nil stamp writes the plain JPEG unchanged — fail-OPEN on the stamp (a degraded edge
    /// that could not assemble one still develops the photo), never fail-open on the photo's obscuring.
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws
}

/// Writes an obscured RENDER MOVIE to Apple Photos (video/Live-Photo spine, Stage A). The caller (the pocket
/// store) hands over a temp `.mov` file URL holding the decrypted OBSCURED render — never the sealed original.
/// When `stamp` is non-nil the saver bakes the identity-free provenance stamp (ADR-0014) into the movie's
/// QuickTime `mdta` + XMP metadata BEFORE Apple Photos sees it — the video analogue of the stills' EXIF+XMP
/// embed — and FAILS LOUD if that write fails (never silently develops an unstamped movie).
protocol VideoSaving {
    func save(videoAt url: URL, stamp: ProvenanceStamp?) async throws
}

/// Writes a genuine Live Photo — obscured still + obscured paired movie, already re-paired with a shared
/// content identifier (#669 / PROTOCOL §8.18). The pocket store hands temp file URLs for BOTH halves of the
/// OBSCURED render; never the sealed original. Provenance (ADR-0014): the store has ALREADY stamped both halves
/// during pairing (the still's EXIF+XMP, the movie's QuickTime `mdta` + XMP), in the same single AVFoundation
/// pass that writes the pairing metadata — so the saver only adds the pre-stamped files. `stamp` is passed for
/// symmetry / assertion; the saver does not re-embed it (a second remux would risk the fragile pairing metadata).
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
    /// Test seam for the VIDEO path: the saver reports the file URL of the (stamped) movie it is about to add,
    /// so a fake can read it back and assert the provenance stamp is baked into the QuickTime metadata without a
    /// real `PHAssetCreationRequest`. The production library ignores it (default no-op below).
    func recordVideoResource(_ url: URL)
}

extension PhotoLibraryWriting {
    func recordResource(_ data: Data) {}      // default no-op; only the recording fake overrides it
    func recordVideoResource(_ url: URL) {}   // default no-op; only the recording fake overrides it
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

/// Video develop (video/Live-Photo spine, Stage A): add the obscured render movie at `url` as a `.video`
/// asset. Add-only Photos access, same fail-closed permission posture as the photo path. Goes through the same
/// `performChanges` seam so it stays testable without a real `PHPhotoLibrary`.
extension PhotoLibrarySaver: VideoSaving {
    func save(videoAt url: URL, stamp: ProvenanceStamp?) async throws {
        let status = library.addAuthorizationStatus()
        guard status != .denied, status != .restricted else { throw SaveError() }

        // Bake the identity-free provenance stamp into the movie's QuickTime `mdta` + XMP metadata BEFORE Apple
        // Photos sees it (ADR-0014) — the video analogue of the stills' EXIF/XMP embed. Unlike the still path,
        // this FAILS LOUD: a stamp that cannot be written throws, so an unstamped video is never silently
        // developed. A nil stamp (a degraded edge that could not assemble one) adds the movie unchanged.
        let finalURL: URL
        let isTempStamped: Bool
        if let stamp {
            finalURL = try await ProvenanceVideoWriter.embed(stamp, intoVideoAt: url)
            isTempStamped = true
        } else {
            finalURL = url
            isTempStamped = false
        }
        defer { if isTempStamped { try? FileManager.default.removeItem(at: finalURL) } }

        library.recordVideoResource(finalURL)   // test seam (production: no-op)
        try await library.performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .video, fileURL: finalURL, options: nil)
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
        // Provenance (ADR-0014): the store already stamped BOTH halves during pairing (the still's EXIF+XMP, the
        // movie's QuickTime mdta + XMP) in the same pass that wrote the content id — re-embedding here would risk
        // a second remux over the fragile pairing metadata. So the saver adds the pre-stamped files as-is.
        _ = stamp
        try await library.performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, fileURL: stillURL, options: nil)
            req.addResource(with: .pairedVideo, fileURL: videoURL, options: nil)
        }
    }
}
