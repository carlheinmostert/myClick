import AVFoundation
import CoreGraphics
import Foundation

/// Privacy boundary for in-app Live Photo playback. Both values are already-obscured
/// review outputs; the sealed original movie is deliberately absent from this type.
struct LivePhotoPreviewSource: @unchecked Sendable {
    let obscuredStill: CGImage
    let obscuredMovie: Data
    let keyPhotoTimeSeconds: Double?
}

/// A short-lived, Apple-readable Live Photo pair built only from the obscured review render.
/// The directory inherits complete file protection, is excluded from backup, and is removed
/// as one unit when playback stops or the owning surface leaves centre.
struct LivePhotoPreviewMaterial: @unchecked Sendable {
    let directoryURL: URL
    let stillURL: URL
    let movieURL: URL

    var resourceURLs: [URL] { [stillURL, movieURL] }

    static func make(obscuredStill: CGImage, obscuredMovie: Data,
                     keyPhotoTimeSeconds: Double?) throws -> LivePhotoPreviewMaterial {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("myclick-live-preview-\(UUID().uuidString)", isDirectory: true)
        var completed = false
        defer {
            if !completed {
                try? fileManager.removeItem(at: directory)
            }
        }

        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        var protectedDirectory = directory
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try protectedDirectory.setResourceValues(resourceValues)

        let sourceMovie = directory.appendingPathComponent("obscured-source.mov")
        let pairedStill = directory.appendingPathComponent("obscured.heic")
        let pairedMovie = directory.appendingPathComponent("obscured.mov")
        try obscuredMovie.write(to: sourceMovie, options: [.atomic, .completeFileProtection])
        defer { try? fileManager.removeItem(at: sourceMovie) }

        let contentIdentifier = UUID().uuidString
        try LivePhotoPairing.writePairedStill(
            obscuredStill,
            contentIdentifier: contentIdentifier,
            to: pairedStill
        )
        try LivePhotoPairing.writePairedMovie(
            from: sourceMovie,
            contentIdentifier: contentIdentifier,
            keyPhotoTime: CMTime(
                seconds: max(0, keyPhotoTimeSeconds ?? 0),
                preferredTimescale: 600
            ),
            to: pairedMovie
        )

        for url in [pairedStill, pairedMovie] {
            try fileManager.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: url.path
            )
        }

        completed = true
        return LivePhotoPreviewMaterial(
            directoryURL: directory,
            stillURL: pairedStill,
            movieURL: pairedMovie
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directoryURL)
    }
}
