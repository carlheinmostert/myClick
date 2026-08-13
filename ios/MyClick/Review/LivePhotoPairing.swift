import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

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

        // ONE READER PER TRACK (A12). This used to be a single reader carrying BOTH outputs, drained one after the
        // other — and that shape has a failure mode the bounded writer spin cannot reach: when one output of a
        // shared reader goes undrained, the reader can stall inside `copyNextSampleBuffer()` ITSELF, which sits
        // outside every timeout this file has. Two single-output readers make reader-side cross-starvation
        // impossible by construction. The samples are still copied verbatim — no re-encode, no analysis.
        let reader = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else {
            throw PairingError.movieRemuxFailed("cannot add video reader output")
        }
        reader.add(videoOut)

        var audioReader: AVAssetReader?
        var audioOut: AVAssetReaderTrackOutput?
        if audioTracks.first != nil {
            // ITS OWN `AVURLAsset`, and its own track object read from it. Two readers exist to make reader-side
            // cross-starvation impossible; hanging both off ONE asset instance hands them back a shared object to
            // contend on and undoes half of what the split was for. A track belongs to the asset that vended it,
            // so the track is re-read here rather than borrowed from the video lane's asset.
            let audioAsset = AVURLAsset(url: sourceMovie)
            guard let isolatedAudioTrack = (try? syncLoadTracks(audioAsset, mediaType: .audio))?.first else {
                throw PairingError.movieRemuxFailed("audio track vanished from a second read of the same file")
            }
            let r = try AVAssetReader(asset: audioAsset)
            let out = AVAssetReaderTrackOutput(track: isolatedAudioTrack, outputSettings: nil)
            // COPIES, deliberately. `alwaysCopiesSampleData = false` hands back memory the reader may reclaim on
            // the next read, and the one-sample LOOKAHEAD below holds a buffer across arbitrary wall-clock time
            // while the writer grinds through video. Audio buffers are tiny; correctness is not.
            out.alwaysCopiesSampleData = true
            // FAIL LOUD. This used to drop the sound silently on a refusal: the Live Photo paired up fine and its
            // audio was simply gone, with nothing logged and nothing thrown. That was invisible while no clip had
            // sound; once a mic-on Live Photo exists it is a loss of what the photographer recorded.
            guard r.canAdd(out) else {
                throw PairingError.movieRemuxFailed("cannot add audio reader output")
            }
            r.add(out)
            audioReader = r
            audioOut = out
        }
        // A mid-stream throw used to leave the reader alive and reading. Cancel both on EVERY exit.
        defer {
            reader.cancelReading()
            audioReader?.cancelReading()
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
        if let audioReader {
            guard audioReader.startReading() else {
                throw PairingError.movieRemuxFailed(
                    audioReader.error.map(String.init(describing:)) ?? "audio startReading failed")
            }
        }
        writer.startSession(atSourceTime: .zero)

        // Still-image-time sample at the key-photo presentation time (payload -1 / 0xFF).
        let stillItem = AVTimedMetadataGroup(
            items: [stillImageTimeItem()],
            timeRange: CMTimeRange(start: keyPhotoTime, duration: CMTime(value: 1, timescale: 600)))
        _ = metaAdaptor.append(stillItem)
        metaIn.markAsFinished()

        try copyInterleaved(videoFrom: videoOut, to: videoIn,
                            audioFrom: audioOut, to: audioIn,
                            audioReader: audioReader, writer: writer)

        try finishWriting(writer)
        if reader.status == .failed {
            throw PairingError.movieRemuxFailed(reader.error.map(String.init(describing:)) ?? "reader failed")
        }
        if let audioReader, audioReader.status == .failed {
            throw PairingError.movieRemuxFailed(
                audioReader.error.map(String.init(describing:)) ?? "audio reader failed")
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

    /// Copy the video track and (when present) the audio track into the writer, INTERLEAVED BY PRESENTATION TIME
    /// in one pass, waiting for the writer between samples — with a BOUND on that wait.
    ///
    /// THE INTERLEAVING IS WHY THIS IS ONE FUNCTION (A12). It used to be two sequential drains: every video sample,
    /// `markAsFinished()`, then every audio sample. `AVAssetWriter` muxes by presentation time and will not let one
    /// input run far ahead of a sibling that has been neither fed nor finished, so on a two-track movie the video
    /// input's `isReadyForMoreMediaData` went false and stayed false — released only by audio the code would not
    /// reach until the video drain ended. Feeding audio up to the current video PTS before each frame, AND inside
    /// the ready-wait, makes each input's progress the thing that releases the other. Neither side ever SPINS on
    /// the other: the audio pump returns the instant the audio input is not ready and lets video advance.
    ///
    /// THE BOUND IS THE OTHER LOAD-BEARING PART. An unbounded `while !isReadyForMoreMediaData` spin has no escape
    /// from a wedged or failed `AVAssetWriter`: a failed writer leaves that flag false forever and throws nothing
    /// by itself, so the loop simply never ends. And this runs on the DEVELOP-to-Photos path (`LightTableSession`,
    /// `EncryptedPocketStore`, and `StreamViewModel` all reach here), where a wedge hangs a develop with no message
    /// and no way out. Same guard as `VideoRenderWorker`'s X63 escape, sharing its one timeout constant rather than
    /// inventing a second number for the same phenomenon.
    private static func copyInterleaved(videoFrom videoOut: AVAssetReaderTrackOutput,
                                        to videoIn: AVAssetWriterInput,
                                        audioFrom audioOut: AVAssetReaderTrackOutput?,
                                        to audioIn: AVAssetWriterInput?,
                                        audioReader: AVAssetReader?,
                                        writer: AVAssetWriter) throws {
        /// The one-sample lookahead: `copyNextSampleBuffer()` cannot peek, and the pump must compare a sample's
        /// PTS against the video's before placing it.
        var pendingAudio: CMSampleBuffer?
        /// THE guarantee that `markAsFinished()` is called at most once on the audio input — twice is a crash, and
        /// two places can finish it (the pump when the audio runs dry, the flush when the video ended first).
        var audioFinished = false

        func finishAudioInput() {
            guard !audioFinished, let audioIn else { return }
            audioIn.markAsFinished()
            audioFinished = true
        }

        // `label` names WHICH input wedged. Without it a stall message is the same sentence for two very different
        // faults — a video input the audio pump failed to release, and an audio input the writer will not take
        // after the video is finished — and on a device that message is all anyone gets.
        /// How many audio samples have been PLACED. Only the belt-and-braces grace below reads it, and only to
        /// answer "has this wait produced anything at all" — which needs a fact, not an impression.
        var audioPlaced = 0

        func awaitReady(_ input: AVAssetWriterInput, label: String, drainingAudio drainAudio: Bool) throws {
            let waitStart = CFAbsoluteTimeGetCurrent()
            let placedAtWaitStart = audioPlaced
            var forcedFinishAttempted = false
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed {
                    throw PairingError.movieRemuxFailed(
                        writer.error.map(String.init(describing:)) ?? "\(label) writer failed while awaiting readiness")
                }
                if CFAbsoluteTimeGetCurrent() - waitStart > VideoRenderWorker.writerReadyStallTimeout {
                    throw PairingError.movieRemuxFailed(
                        "\(label) writer stalled: not ready for more media for \(Int(VideoRenderWorker.writerReadyStallTimeout))s (status=\(writer.status.rawValue))")
                }
                // The load-bearing drain: when the video input goes non-ready on a two-track writer, feeding the
                // audio input is the only thing that releases it. A spin that does not drain can only time out.
                // The ceiling is `nil` — NOT `.positiveInfinity`. See `pumpAudio`.
                if drainAudio { try pumpAudio(upTo: nil) }

                // BELT AND BRACES. The `isNumeric` guard in the pump closes the one hole we found; this closes the
                // SHAPE of it. If a whole second of waiting has placed no audio, the sibling has nothing this
                // writer will take, and leaving it open can only end in the bounded spin killing a develop that
                // was one `markAsFinished()` away from completing. The invariant — a sibling input with nothing
                // more to say always gets finished — becomes structural rather than resting on one narrow path,
                // which is exactly what failed in `VideoRenderWorker`. It is a real degradation (the Live Photo's
                // sound may be cut short) and so it is never silent.
                if drainAudio, !forcedFinishAttempted, !audioFinished,
                   audioPlaced == placedAtWaitStart,
                   CFAbsoluteTimeGetCurrent() - waitStart > VideoRenderWorker.audioSiblingFinishGrace {
                    forcedFinishAttempted = true
                    os_log("live photo pairing: the %{public}s input has refused data for %{public}.1fs while the audio pump placed nothing — finishing the audio input to release the writer. The paired movie's sound may be cut short; a failed remux would have lost the develop entirely.",
                           log: .default, type: .error, label, VideoRenderWorker.audioSiblingFinishGrace)
                    finishAudioInput()
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
        }

        /// Place every audio sample due at or before `limit`. RETURNS rather than spins when the audio input is
        /// not ready, so video can advance and try again. `nil` means NO CEILING.
        ///
        /// THE READY-WAIT PASSES `nil`, NOT `.positiveInfinity`, and the difference is a shipped defect rather
        /// than a style preference. Feeding audio only as far as the CURRENT video PTS cannot release a video
        /// input already stuck AT that PTS — the writer wants the lagging input to reach past it, so a ceilinged
        /// pump appends nothing and both sides sit still. Uncapped is self-limiting, because the audio input goes
        /// non-ready once it is a window ahead of video. But saying "uncapped" with the `.positiveInfinity`
        /// sentinel and a `CMTimeCompare` is a TRAP: measured, CoreMedia puts an INVALID `CMTime` GREATER than
        /// positive infinity, so the sentinel is a no-op ceiling for every numeric time and a HARD BLOCKING one
        /// for exactly the class of value a read past the end of an audio track returns. In `VideoRenderWorker`
        /// that parked one sample in the lookahead and wedged the pump about five thousand times, and this
        /// function had the identical line. `nil` skips the compare rather than making it vacuous.
        ///
        /// The decision itself lives in `VideoRenderWorker.audioPumpDecision` — ONE predicate for all three sites
        /// that share this interleave design, because all three grew the identical defect from the identical line
        /// and three copies of a line is how that happens twice.
        func pumpAudio(upTo limit: CMTime?) throws {
            guard !audioFinished, let audioOut, let audioIn else { return }
            if let audioReader, audioReader.status == .failed {
                throw PairingError.movieRemuxFailed(
                    audioReader.error.map(String.init(describing:)) ?? "audio reader failed mid-stream")
            }
            while true {
                if pendingAudio == nil {
                    // End of audio is a READER-STATUS fact, not only a nil-return fact. The nil return is the
                    // ordinary signal but it is ONE signal, and the device case that wedged the render worker was
                    // a read past the end coming back NON-nil.
                    if let audioReader, audioReader.status == .completed { finishAudioInput(); return }
                    pendingAudio = audioOut.copyNextSampleBuffer()
                    guard pendingAudio != nil else { finishAudioInput(); return }
                }
                guard let sample = pendingAudio else { return }
                let samplePTS = CMSampleBufferGetPresentationTimeStamp(sample)
                switch VideoRenderWorker.audioPumpDecision(samplePTS: samplePTS, limit: limit) {
                case .place:
                    break
                case .holdForCeiling:
                    return
                case .unplaceable:
                    // A non-numeric PTS cannot be reasoned about, so it must never enter the lookahead — parking
                    // it means parking it forever. Treated as end-of-audio and NOT thrown: on device this arrived
                    // as the first read past the end of a fully-drained track, so everything the photographer
                    // recorded was already placed, and throwing would fail every mic-on Live Photo develop over
                    // one artefact buffer. Loud, because a silent version of this is how it hid for three builds.
                    os_log("live photo pairing: the audio reader returned a sample with a NON-NUMERIC presentation timestamp (flags=%{public}u) — treating it as end-of-audio rather than parking a sample that can never be placed",
                           log: .default, type: .error, samplePTS.flags.rawValue)
                    pendingAudio = nil
                    finishAudioInput()
                    return
                }
                guard audioIn.isReadyForMoreMediaData else { return }
                guard audioIn.append(sample) else {
                    throw PairingError.movieRemuxFailed("audio writer input rejected a sample")
                }
                audioPlaced += 1
                pendingAudio = nil
            }
        }

        while let sample = videoOut.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            try pumpAudio(upTo: pts)
            try awaitReady(videoIn, label: "video", drainingAudio: true)
            if !videoIn.append(sample) {
                throw PairingError.movieRemuxFailed("video writer input rejected a sample")
            }
        }
        videoIn.markAsFinished()

        // Video exhausted first: flush whatever audio is left. With the video input finished the writer has no
        // sibling to hold audio back for, so the bounded spin here is a safety net, not the interleave mechanism.
        if !audioFinished, let audioOut, let audioIn {
            while true {
                if pendingAudio == nil { pendingAudio = audioOut.copyNextSampleBuffer() }
                guard let sample = pendingAudio else { break }
                try awaitReady(audioIn, label: "audio", drainingAudio: false)
                guard audioIn.append(sample) else {
                    throw PairingError.movieRemuxFailed("audio writer input rejected a sample")
                }
                pendingAudio = nil
            }
        }
        // BOTH inputs finished before `finishWriting` — by the flag, never by which branch happened to run.
        finishAudioInput()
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
