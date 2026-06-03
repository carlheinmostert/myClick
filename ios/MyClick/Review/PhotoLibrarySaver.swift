// MyClick/Review/PhotoLibrarySaver.swift
import Photos
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

protocol PhotoSaving {
    func save(_ image: CGImage) async throws
}

/// Writes a CGImage to the Photos library as a JPEG. Used for the obscured output only.
/// Add-only Photos access: this creates assets but never reads or deletes them.
struct PhotoLibrarySaver: PhotoSaving {
    struct SaveError: Error {}
    func save(_ image: CGImage) async throws {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil) else { throw SaveError() }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw SaveError() }
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: data as Data, options: nil)
        }
    }
}
