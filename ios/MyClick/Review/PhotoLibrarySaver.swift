// MyClick/Review/PhotoLibrarySaver.swift
import Photos
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

protocol PhotoSaving {
    func save(_ image: CGImage) async throws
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

    func save(_ image: CGImage) async throws {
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
        try await library.performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: data as Data, options: nil)
        }
    }
}
