import AVFoundation
import CoreMedia
import Foundation

/// Trims a published Stream clip to the distribution cap's duration (spec: "Publish the first 10 seconds").
///
/// Sample-COPY passthrough — it never re-encodes, so codec / resolution / bitrate are preserved exactly. The
/// trimmed clip therefore stays ≤1080p and, because capture bitrate is pinned so a 10 s slice is under the
/// 16 MiB wire cap, under the byte cap too. It copies the contiguous prefix `[0, cap)` so every retained
/// P-frame's reference frames are inside the kept range. Fail-LOUD — a malformed / unreadable movie throws;
/// there is no silent "publish the whole thing" fallback.
///
/// Runs synchronously to match the off-main seal path that calls it. Audio is absent from a MUTED capture (that is
/// the mute default, not an accident) and present on a mic-on one since workline AN4; when present it is copied
/// against the SAME window so A and V stay aligned.
enum StreamVideoTrimmer {

    enum TrimError: Error, CustomStringConvertible {
        case noVideoTrack
        case setupFailed
        case exportFailed(String)

        var description: String {
            switch self {
            case .noVideoTrack: return "Stream video trim: no readable video track"
            case .setupFailed: return "Stream video trim: reader/writer setup failed"
            case let .exportFailed(reason): return "Stream video trim: export failed (\(reason))"
            }
        }
    }

    /// Trim `movie` to at most `cap.maxDurationSeconds` and return the new MOV bytes. The result duration is
    /// strictly ≤ cap (the sample at or past the boundary is dropped), so it passes `measureAndValidate`.
    static func trimToDistributionCap(movie: Data, cap: StreamDistributionCap = .current) throws -> Data {
        let dir = FileManager.default.temporaryDirectory
        let inURL = dir.appendingPathComponent("stream-trim-in-\(UUID().uuidString).mov")
        let outURL = dir.appendingPathComponent("stream-trim-out-\(UUID().uuidString).mov")
        try FileProtection.writeProtected(movie, to: inURL)
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }

        let asset = AVURLAsset(url: inURL)
        guard let videoTrack = syncFirstTrack(asset, .video) else { throw TrimError.noVideoTrack }
        let audioTrack = syncFirstTrack(asset, .audio)

        guard let reader = try? AVAssetReader(asset: asset),
              let writer = try? AVAssetWriter(outputURL: outURL, fileType: .mov) else {
            throw TrimError.setupFailed
        }

        // Passthrough (outputSettings: nil) — hand the writer the compressed samples untouched.
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil,
                                         sourceFormatHint: syncFormatDescription(videoTrack))
        videoIn.expectsMediaDataInRealTime = false
        videoIn.transform = (try? syncPreferredTransform(videoTrack)) ?? .identity
        guard reader.canAdd(videoOut), writer.canAdd(videoIn) else { throw TrimError.setupFailed }
        reader.add(videoOut)
        writer.add(videoIn)

        // ONE READER PER TRACK (A12), not one reader carrying both outputs. When one output of a shared reader goes
        // undrained the reader can stall inside `copyNextSampleBuffer()` itself, which sits outside every bounded
        // spin in this file. Two single-output readers make reader-side cross-starvation impossible by
        // construction. Both are passthrough (`outputSettings: nil`) — still no re-encode.
        var audioReader: AVAssetReader?
        var audioOut: AVAssetReaderTrackOutput?
        var audioIn: AVAssetWriterInput?
        if let audioTrack {
            let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil,
                                           sourceFormatHint: syncFormatDescription(audioTrack))
            input.expectsMediaDataInRealTime = false
            // FAIL LOUD. This used to drop the audio silently on a refusal — the trimmed clip published with no
            // sound and nothing said. Invisible while the recorder only wrote video-only movies; a real loss now
            // that a mic-on clip reaches here with a track worth keeping.
            guard let r = try? AVAssetReader(asset: asset) else { throw TrimError.setupFailed }
            guard r.canAdd(out), writer.canAdd(input) else { throw TrimError.setupFailed }
            r.add(out)
            writer.add(input)
            audioReader = r
            audioOut = out
            audioIn = input
        }
        // A mid-stream throw used to leave the reader alive and reading. Cancel both on EVERY exit.
        defer {
            reader.cancelReading()
            audioReader?.cancelReading()
        }

        guard reader.startReading() else {
            throw TrimError.exportFailed(reader.error?.localizedDescription ?? "reader did not start")
        }
        if let audioReader, !audioReader.startReading() {
            throw TrimError.exportFailed(audioReader.error?.localizedDescription ?? "audio reader did not start")
        }
        guard writer.startWriting() else {
            throw TrimError.exportFailed(writer.error?.localizedDescription ?? "writer did not start")
        }

        let capDuration = CMTime(seconds: cap.maxDurationSeconds, preferredTimescale: 600)

        // INTERLEAVED BY PRESENTATION TIME, IN ONE PASS (A12). This used to drain the whole video prefix, call
        // `markAsFinished()`, and only then drain audio. `AVAssetWriter` muxes by presentation time and will not
        // let one input run far ahead of a sibling that has been neither fed nor finished, so on a two-track clip
        // the video input's `isReadyForMoreMediaData` went false and stayed false — released only by audio the code
        // would not reach until the video drain ended, which is a publish that hangs until the bounded spin throws.
        // Now each input's progress releases the other, and neither ever spins on the other: the pump returns the
        // moment the audio input is not ready and lets video advance.
        //
        // BOTH TRACKS HONOUR THE SAME WINDOW, anchored on the FIRST VIDEO sample's PTS, so A and V stay aligned —
        // the trimmed clip's sound must end where its picture does.
        var pendingAudio: CMSampleBuffer?
        /// THE guarantee that `markAsFinished()` runs at most once on the audio input (twice is a crash): three
        /// things can end the audio leg now — the window closing, the reader running dry, and the post-loop flush.
        var audioFinished = false
        var base: CMTime?

        func finishAudioInput() {
            guard !audioFinished, let audioIn else { return }
            audioIn.markAsFinished()
            audioFinished = true
        }

        /// Place every audio sample due at or before `limit` that is still inside the trim window. RETURNS rather
        /// than spins when the audio input is not ready.
        ///
        /// The ready-wait passes `.positiveInfinity` on purpose: feeding audio only as far as the CURRENT video
        /// PTS cannot release a video input that is already stuck AT that PTS — the writer wants the lagging input
        /// to reach past it, so a ceilinged pump appends nothing and both sides sit still. Unlimited is
        /// self-limiting (the audio input goes non-ready once it is a window ahead) and the TRIM WINDOW is still a
        /// hard stop regardless of `limit`, so no sample past the cap can slip through this way.
        func pumpAudio(upTo limit: CMTime) throws {
            guard !audioFinished, let audioOut, let audioIn, let base else { return }
            while true {
                if pendingAudio == nil {
                    pendingAudio = audioOut.copyNextSampleBuffer()
                    guard pendingAudio != nil else { finishAudioInput(); return }
                }
                guard let sample = pendingAudio else { return }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                // Past the window: the audio leg is DONE, not merely paused — same boundary rule as video.
                if CMTimeCompare(CMTimeSubtract(pts, base), capDuration) >= 0 {
                    pendingAudio = nil
                    finishAudioInput()
                    return
                }
                guard CMTimeCompare(pts, limit) <= 0 else { return }
                guard audioIn.isReadyForMoreMediaData else { return }
                guard audioIn.append(sample) else {
                    throw TrimError.exportFailed(
                        "audio writer rejected a sample: \(writer.error?.localizedDescription ?? "unknown")")
                }
                pendingAudio = nil
            }
        }

        // Video prefix. The FIRST sample's PTS anchors the session and the trim window.
        while let sample = videoOut.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if base == nil {
                base = pts
                writer.startSession(atSourceTime: pts)
            }
            if CMTimeCompare(CMTimeSubtract(pts, base!), capDuration) >= 0 { break }
            try pumpAudio(upTo: pts)
            try awaitReady(videoIn, writer: writer, label: "video") { try pumpAudio(upTo: .positiveInfinity) }
            // A rejected sample used to `break`, which SILENTLY TRUNCATED the published clip to wherever the writer
            // gave up — a short video that looked like a deliberate trim. Fail loud instead.
            guard videoIn.append(sample) else {
                throw TrimError.exportFailed(
                    "video writer rejected a sample: \(writer.error?.localizedDescription ?? "unknown")")
            }
        }
        videoIn.markAsFinished()

        guard let base else { throw TrimError.noVideoTrack }

        // Video ended first (the ordinary case — the cap cuts the picture): flush the rest of the audio window.
        if !audioFinished, let audioOut, let audioIn {
            while true {
                if pendingAudio == nil { pendingAudio = audioOut.copyNextSampleBuffer() }
                guard let sample = pendingAudio else { break }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                if CMTimeCompare(CMTimeSubtract(pts, base), capDuration) >= 0 { break }
                try awaitReady(audioIn, writer: writer, label: "audio")
                guard audioIn.append(sample) else {
                    throw TrimError.exportFailed(
                        "audio writer rejected a sample: \(writer.error?.localizedDescription ?? "unknown")")
                }
                pendingAudio = nil
            }
        }
        // BOTH inputs finished before `finishWriting` — by the flag, never by which branch happened to run.
        finishAudioInput()

        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        guard writer.status == .completed else {
            throw TrimError.exportFailed(writer.error?.localizedDescription
                                         ?? "writer status \(writer.status.rawValue)")
        }
        return try Data(contentsOf: outURL)
    }

    /// Wait for `input` to accept more data, BOUNDED, and throw rather than spin if it never will.
    ///
    /// An unbounded `while !isReadyForMoreMediaData` spin has no escape from a wedged or failed `AVAssetWriter`: a
    /// failed writer leaves that flag false forever and throws nothing by itself, so the loop never ends and the
    /// publish hangs with no error to show. Both spins here were only dormant because the recorder wrote video-only
    /// movies and the audio leg never ran; workline AN4 makes a mic-on clip a two-input writer, which is exactly the
    /// shape that wedged the stranded prototype on device. Same guard as `VideoRenderWorker`'s X63 escape, sharing
    /// its one timeout constant rather than inventing a second number for the same phenomenon.
    ///
    /// `whileWaiting` is the OTHER half, and on the video leg it is load-bearing rather than an optimisation: when
    /// the video input goes non-ready on a two-track writer, feeding the AUDIO input is the only thing that
    /// releases it, so a spin that does not drain can only ever time out. The audio flush passes nil — by then the
    /// video input is finished and there is nothing left to interleave with.
    private static func awaitReady(_ input: AVAssetWriterInput, writer: AVAssetWriter,
                                   label: String,
                                   whileWaiting: (() throws -> Void)? = nil) throws {
        let waitStart = CFAbsoluteTimeGetCurrent()
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed {
                throw TrimError.exportFailed(
                    "\(label) writer failed while awaiting readiness: \(writer.error?.localizedDescription ?? "unknown")")
            }
            if CFAbsoluteTimeGetCurrent() - waitStart > VideoRenderWorker.writerReadyStallTimeout {
                throw TrimError.exportFailed(
                    "\(label) writer stalled: not ready for more media for \(Int(VideoRenderWorker.writerReadyStallTimeout))s (status=\(writer.status.rawValue))")
            }
            try whileWaiting?()
            usleep(2000)
        }
    }

    // MARK: - Sync AVFoundation loaders (off-main seal/publish path)

    private static func syncFirstTrack(_ asset: AVURLAsset, _ mediaType: AVMediaType) -> AVAssetTrack? {
        let sem = DispatchSemaphore(value: 0)
        var track: AVAssetTrack?
        Task.detached {
            track = try? await asset.loadTracks(withMediaType: mediaType).first
            sem.signal()
        }
        sem.wait()
        return track
    }

    private static func syncFormatDescription(_ track: AVAssetTrack) -> CMFormatDescription? {
        let sem = DispatchSemaphore(value: 0)
        var desc: CMFormatDescription?
        Task.detached {
            desc = (try? await track.load(.formatDescriptions))?.first
            sem.signal()
        }
        sem.wait()
        return desc
    }

    private static func syncPreferredTransform(_ track: AVAssetTrack) throws -> CGAffineTransform {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<CGAffineTransform, Error>!
        Task.detached {
            do { result = .success(try await track.load(.preferredTransform)) }
            catch { result = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try result.get()
    }
}
