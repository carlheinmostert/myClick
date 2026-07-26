import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Re-pairs an obscured still + obscured movie into a genuine Apple Live Photo
/// (PROTOCOL §8.18 / #669): shared content identifier on the JPEG MakerApple note and the
/// QuickTime `com.apple.quicktime.content.identifier`, plus a still-image-time metadata track
/// so Photos treats the pair as one live asset.
///
/// PRIVACY: both halves must already be OBSCURED renders. This type never touches the sealed
/// pocket original — it only stamps pairing metadata onto safe bytes before develop.
enum LivePhotoPairing {
    /// Apple Maker Note key for the Live Photo asset identifier (`kFigAppleMakerNote_AssetIdentifier`).
    static let makerAppleAssetIdentifierKey = "17"
    /// QuickTime metadata key that must match the still's MakerApple asset id.
    static let contentIdentifierKey = "com.apple.quicktime.content.identifier"
    /// Timed-metadata key marking where the key still sits on the movie timeline.
    static let stillImageTimeKey = "com.apple.quicktime.still-image-time"

    enum PairingError: Error, CustomStringConvertible {
        case stillEncodeFailed
        case movieRemuxFailed(String)
        case missingVideoTrack
        var description: String {
            switch self {
            case .stillEncodeFailed: return "could not encode the Live Photo still with pairing metadata"
            case .movieRemuxFailed(let s): return "could not remux the Live Photo movie: \(s)"
            case .missingVideoTrack: return "Live Photo movie has no video track"
            }
        }
    }

    /// Write an HEIC still carrying the shared content id in `{MakerApple}[17]`.
    /// HEIC (not JPEG) so iOS 15.1+ preserves MakerApple on write (JPEG drops it).
    ///
    /// `provenance` (ADR-0014): when present, the Live Photo STILL half also carries the identity-free provenance
    /// stamp — the SAME token the paired movie and the regular stills carry — so BOTH halves of the developed Live
    /// Photo are stamped. It goes in via `CGImageDestinationAddImageAndMetadata` so the shared EXIF+XMP metadata
    /// (`ProvenanceWriter.imageMetadata`) and the MakerApple content id are written in ONE pass, never risking the
    /// pairing note with a second rewrite. Throws (fail loud) if the stamp metadata can't be built.
    static func writePairedStill(_ image: CGImage, contentIdentifier: String,
                                 provenance: ProvenanceStamp? = nil, to url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.heic.identifier as CFString, 1, nil)
        else { throw PairingError.stillEncodeFailed }
        let maker: [String: Any] = [makerAppleAssetIdentifierKey: contentIdentifier]
        let props: [CFString: Any] = [kCGImagePropertyMakerAppleDictionary: maker]
        if let provenance {
            // Stamp + MakerApple content id in ONE write: metadata carries the provenance token (EXIF UserComment
            // + custom XMP), options carry the pairing note. Fail loud if the metadata can't be built.
            let meta = try ProvenanceWriter.imageMetadata(for: provenance)
            CGImageDestinationAddImageAndMetadata(dest, image, meta, props as CFDictionary)
        } else {
            CGImageDestinationAddImage(dest, image, props as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else { throw PairingError.stillEncodeFailed }
    }

    /// Remux `sourceMovie` into `destination`, stamping the shared content id and a still-image-time
    /// metadata track at `keyPhotoTime` (the key-photo presentation time on the movie timeline).
    /// Video samples are copied; audio is passed through unchanged (PROTOCOL §8.18 — faces only).
    ///
    /// `extraMetadata` (ADR-0014): additional QuickTime metadata items written ALONGSIDE the content id in the
    /// same `AVAssetWriter.metadata` — the provenance stamp items (`ProvenanceVideoWriter.metadataItems`) ride in
    /// here so the Live Photo MOVIE half is stamped in the SAME single pass that writes the pairing metadata,
    /// never a second remux over the fragile content-id / still-image-time track.
    static func writePairedMovie(from sourceMovie: URL, contentIdentifier: String,
                                 keyPhotoTime: CMTime, to destination: URL,
                                 extraMetadata: [AVMetadataItem] = []) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        let asset = AVURLAsset(url: sourceMovie)
        let videoTracks = try syncLoadTracks(asset, mediaType: .video)
        guard let videoTrack = videoTracks.first else { throw PairingError.missingVideoTrack }
        let audioTracks = (try? syncLoadTracks(asset, mediaType: .audio)) ?? []

        let reader = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else {
            throw PairingError.movieRemuxFailed("cannot add video reader output")
        }
        reader.add(videoOut)

        var audioOut: AVAssetReaderTrackOutput?
        if let audioTrack = audioTracks.first {
            let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            out.alwaysCopiesSampleData = false
            // FAIL LOUD. This used to drop the sound silently on a refusal: the Live Photo paired up fine and its
            // audio was simply gone, with nothing logged and nothing thrown. That was invisible while no clip had
            // sound; once a mic-on Live Photo exists it is a loss of what the photographer recorded.
            guard reader.canAdd(out) else {
                throw PairingError.movieRemuxFailed("cannot add audio reader output")
            }
            reader.add(out)
            audioOut = out
        }

        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        writer.metadata = [contentIdentifierItem(contentIdentifier)] + extraMetadata

        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil)
        videoIn.expectsMediaDataInRealTime = false
        let transform = (try? syncLoadPreferredTransform(videoTrack)) ?? .identity
        videoIn.transform = transform
        guard writer.canAdd(videoIn) else {
            throw PairingError.movieRemuxFailed("cannot add video writer input")
        }
        writer.add(videoIn)

        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let inp = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
            inp.expectsMediaDataInRealTime = false
            // FAIL LOUD, for the same reason as the reader output above: the video input's refusal throws two
            // guards up, and losing the audio track deserves the same treatment now that a clip can have one.
            guard writer.canAdd(inp) else {
                throw PairingError.movieRemuxFailed("cannot add audio writer input")
            }
            writer.add(inp)
            audioIn = inp
        }

        // Timed metadata track: still-image-time at the key-photo PTS (Apple Live Photo pairing).
        let metaSpec: NSDictionary = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String:
                "mdta/\(stillImageTimeKey)",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String:
                kCMMetadataBaseDataType_SInt8 as String
        ]
        var formatDesc: CMFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [metaSpec] as CFArray,
            formatDescriptionOut: &formatDesc)
        guard let stillFormat = formatDesc else {
            throw PairingError.movieRemuxFailed("could not build still-image-time format description")
        }
        let metaIn = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: stillFormat)
        metaIn.expectsMediaDataInRealTime = false
        let metaAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metaIn)
        guard writer.canAdd(metaIn) else {
            throw PairingError.movieRemuxFailed("cannot add still-image-time metadata input")
        }
        writer.add(metaIn)

        guard writer.startWriting() else {
            throw PairingError.movieRemuxFailed(writer.error.map(String.init(describing:)) ?? "startWriting failed")
        }
        guard reader.startReading() else {
            throw PairingError.movieRemuxFailed(reader.error.map(String.init(describing:)) ?? "startReading failed")
        }
        writer.startSession(atSourceTime: .zero)

        // Still-image-time sample at the key-photo presentation time (payload -1 / 0xFF).
        let stillItem = AVTimedMetadataGroup(
            items: [stillImageTimeItem()],
            timeRange: CMTimeRange(start: keyPhotoTime, duration: CMTime(value: 1, timescale: 600)))
        _ = metaAdaptor.append(stillItem)
        metaIn.markAsFinished()

        try copySamples(from: videoOut, to: videoIn, writer: writer)
        if let audioOut, let audioIn {
            try copySamples(from: audioOut, to: audioIn, writer: writer)
        } else {
            audioIn?.markAsFinished()
        }

        try finishWriting(writer)
        if reader.status == .failed {
            throw PairingError.movieRemuxFailed(reader.error.map(String.init(describing:)) ?? "reader failed")
        }
    }

    // MARK: - Metadata items

    private static func contentIdentifierItem(_ id: String) -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()
        item.key = contentIdentifierKey as NSString
        item.keySpace = .quickTimeMetadata
        item.value = id as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    private static func stillImageTimeItem() -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()
        item.key = stillImageTimeKey as NSString
        item.keySpace = .quickTimeMetadata
        item.value = NSNumber(value: Int8(-1))
        item.dataType = kCMMetadataBaseDataType_SInt8 as String
        return item
    }

    // MARK: - AVFoundation sync helpers (worker / develop path is sync)

    /// Copy every sample from `output` into `input`, waiting for the writer between samples — with a BOUND on that
    /// wait.
    ///
    /// THE BOUND IS THE LOAD-BEARING PART. An unbounded `while !isReadyForMoreMediaData` spin has no escape from a
    /// wedged or failed `AVAssetWriter`: a failed writer leaves that flag false forever and throws nothing by
    /// itself, so the loop simply never ends. And this runs on the DEVELOP-to-Photos path (`LightTableSession`,
    /// `EncryptedPocketStore`, and `StreamViewModel` all reach here), where a wedge hangs a develop with no message
    /// and no way out. The spin was only ever dormant because no clip had a second track; workline AN4 makes every
    /// mic-on Live Photo a two-input writer, which is exactly the shape that wedged the stranded prototype on
    /// device. Same guard as `VideoRenderWorker`'s X63 escape, sharing its one timeout constant rather than
    /// inventing a second number for the same phenomenon.
    private static func copySamples(from output: AVAssetReaderTrackOutput,
                                    to input: AVAssetWriterInput,
                                    writer: AVAssetWriter) throws {
        while let sample = output.copyNextSampleBuffer() {
            let waitStart = CFAbsoluteTimeGetCurrent()
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed {
                    throw PairingError.movieRemuxFailed(
                        writer.error.map(String.init(describing:)) ?? "writer failed while awaiting readiness")
                }
                if CFAbsoluteTimeGetCurrent() - waitStart > VideoRenderWorker.writerReadyStallTimeout {
                    throw PairingError.movieRemuxFailed(
                        "writer stalled: not ready for more media for \(Int(VideoRenderWorker.writerReadyStallTimeout))s (status=\(writer.status.rawValue))")
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
            if !input.append(sample) {
                throw PairingError.movieRemuxFailed("writer input rejected a sample")
            }
        }
        input.markAsFinished()
    }

    private static func finishWriting(_ writer: AVAssetWriter) throws {
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        if writer.status != .completed {
            throw PairingError.movieRemuxFailed(
                writer.error.map(String.init(describing:)) ?? "writer did not complete")
        }
    }

    /// Sync bridge over async AVFoundation loads. Uses `Task.detached` (NOT an inherited-actor
    /// `Task`) so a MainActor caller that `sem.wait()`s cannot deadlock the load continuation
    /// (X38 Light Table bean-handle watchdog). Still blocks the *calling* thread — never call
    /// from the main actor on a UI open path; use a detached task around the whole pairing.
    private static func syncLoadTracks(_ asset: AVURLAsset, mediaType: AVMediaType) throws -> [AVAssetTrack] {
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var outcome: Result<[AVAssetTrack], Error>!
        Task.detached {
            do { outcome = .success(try await asset.loadTracks(withMediaType: mediaType)) }
            catch { outcome = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try outcome.get()
    }

    private static func syncLoadPreferredTransform(_ track: AVAssetTrack) throws -> CGAffineTransform {
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var outcome: Result<CGAffineTransform, Error>!
        Task.detached {
            do { outcome = .success(try await track.load(.preferredTransform)) }
            catch { outcome = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try outcome.get()
    }
}
