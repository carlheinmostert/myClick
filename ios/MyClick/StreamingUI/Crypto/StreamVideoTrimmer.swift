import AVFoundation
import CoreMedia
import Foundation
import os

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
        if audioTrack != nil {
            // ITS OWN `AVURLAsset`, and its own track object read from it. Two readers exist to make reader-side
            // cross-starvation impossible; hanging both off ONE asset instance hands them back a shared object to
            // contend on and undoes half of what the split was for. A track belongs to the asset that vended it.
            let audioAsset = AVURLAsset(url: inURL)
            guard let isolatedAudioTrack = syncFirstTrack(audioAsset, .audio) else { throw TrimError.setupFailed }
            let out = AVAssetReaderTrackOutput(track: isolatedAudioTrack, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil,
                                           sourceFormatHint: syncFormatDescription(isolatedAudioTrack))
            input.expectsMediaDataInRealTime = false
            // FAIL LOUD. This used to drop the audio silently on a refusal — the trimmed clip published with no
            // sound and nothing said. Invisible while the recorder only wrote video-only movies; a real loss now
            // that a mic-on clip reaches here with a track worth keeping.
            guard let r = try? AVAssetReader(asset: audioAsset) else { throw TrimError.setupFailed }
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
        /// How many audio samples have been PLACED. Read only by the belt-and-braces grace in the video loop, to
        /// answer "has this wait produced anything at all" with a fact rather than an impression.
        var audioPlaced = 0

        func finishAudioInput() {
            guard !audioFinished, let audioIn else { return }
            audioIn.markAsFinished()
            audioFinished = true
        }

        /// Place every audio sample due at or before `limit` that is still inside the trim window. RETURNS rather
        /// than spins when the audio input is not ready. `nil` means NO CEILING.
        ///
        /// THE READY-WAIT PASSES `nil`, NOT `.positiveInfinity`. Feeding audio only as far as the CURRENT video PTS
        /// cannot release a video input already stuck AT that PTS — the writer wants the lagging input to reach
        /// past it, so a ceilinged pump appends nothing and both sides sit still. Uncapped is self-limiting (the
        /// audio input goes non-ready once it is a window ahead) and the TRIM WINDOW is still a hard stop
        /// regardless of `limit`, so no sample past the cap can slip through this way.
        ///
        /// BUT SAYING "UNCAPPED" WITH `.positiveInfinity` IS A TRAP, and it is the one that wedged
        /// `VideoRenderWorker` on device for three builds: measured, CoreMedia puts an INVALID `CMTime` GREATER
        /// than positive infinity, so the sentinel is a no-op ceiling for every numeric time and a HARD BLOCKING
        /// one for exactly the class of value a read past the end of an audio track returns — which parks that
        /// sample in the lookahead forever. This function was ONE line away from the same wedge and was saved only
        /// by an accident of ordering: `CMTimeSubtract(invalid, base)` also compares greater than the cap, so the
        /// window check above happened to evict the sample before the ceiling could park it. That is luck, not
        /// design, and it would not have survived either check being reordered — and `.negativeInfinity` slipped
        /// past BOTH. The ceiling is now `CMTime?` so "no ceiling" has no `CMTime` spelling to get wrong, and the
        /// non-numeric case is handled on purpose. Do not put a `CMTime` back here.
        ///
        /// The ceiling decision lives in `VideoRenderWorker.audioPumpDecision` — ONE predicate for all three sites
        /// that share this interleave design, because all three grew the identical defect from the identical line.
        func pumpAudio(upTo limit: CMTime?) throws {
            guard !audioFinished, let audioOut, let audioIn, let base else { return }
            if let audioReader, audioReader.status == .failed {
                throw TrimError.exportFailed(
                    "audio reader failed mid-stream: \(audioReader.error?.localizedDescription ?? "unknown")")
            }
            while true {
                if pendingAudio == nil {
                    // End of audio is a READER-STATUS fact, not only a nil-return fact — the device case that
                    // wedged the render worker was a read past the end coming back NON-nil.
                    if let audioReader, audioReader.status == .completed { finishAudioInput(); return }
                    pendingAudio = audioOut.copyNextSampleBuffer()
                    guard pendingAudio != nil else { finishAudioInput(); return }
                }
                guard let sample = pendingAudio else { return }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                // UNPLACEABLE FIRST, because a non-numeric PTS cannot be judged against the trim window either —
                // `CMTimeSubtract` of one is just as meaningless as `CMTimeCompare` of one. Treated as
                // end-of-audio and not thrown: on device this arrived as the first read past the end of a
                // fully-drained track, so everything recorded was already placed, and throwing would fail every
                // mic-on publish over one artefact buffer. Loud, because silence is how it hid.
                guard pts.isNumeric else {
                    os_log("stream trim: the audio reader returned a sample with a NON-NUMERIC presentation timestamp (flags=%{public}u) — treating it as end-of-audio rather than parking a sample that can never be placed",
                           log: .default, type: .error, pts.flags.rawValue)
                    pendingAudio = nil
                    finishAudioInput()
                    return
                }
                // Past the window: the audio leg is DONE, not merely paused — same boundary rule as video. Kept
                // AHEAD of the ceiling so the trim boundary still wins over a hold, exactly as before.
                if CMTimeCompare(CMTimeSubtract(pts, base), capDuration) >= 0 {
                    pendingAudio = nil
                    finishAudioInput()
                    return
                }
                // The ceiling, through the one shared predicate. Its `.unplaceable` case cannot fire here — the
                // guard above already handled it — and it is still the same predicate, which is the whole point.
                if VideoRenderWorker.audioPumpDecision(samplePTS: pts, limit: limit) == .holdForCeiling { return }
                guard audioIn.isReadyForMoreMediaData else { return }
                guard audioIn.append(sample) else {
                    throw TrimError.exportFailed(
                        "audio writer rejected a sample: \(writer.error?.localizedDescription ?? "unknown")")
                }
                audioPlaced += 1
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
            // BELT AND BRACES via `onStarvedGrace`: if a whole second of waiting has placed no audio, the sibling
            // has nothing this writer will take, and leaving it open can only end in the bounded spin killing a
            // publish that was one `markAsFinished()` away from completing. The invariant — a sibling input with
            // nothing more to say always gets finished — becomes structural rather than resting on one narrow
            // path, which is exactly what failed in `VideoRenderWorker`.
            let placedAtWaitStart = audioPlaced
            try awaitReady(videoIn, writer: writer, label: "video",
                           whileWaiting: { try pumpAudio(upTo: nil) },
                           onStarvedGrace: {
                               guard !audioFinished, audioPlaced == placedAtWaitStart else { return }
                               os_log("stream trim: the video input has refused data for %{public}.1fs while the audio pump placed nothing — finishing the audio input to release the writer. The published clip's sound may be cut short; a failed trim would have blocked the publish entirely.",
                                      log: .default, type: .error, VideoRenderWorker.audioSiblingFinishGrace)
                               finishAudioInput()
                           })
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
    ///
    /// `onStarvedGrace` fires ONCE, after `VideoRenderWorker.audioSiblingFinishGrace` of unbroken waiting, and is
    /// where the caller finishes a sibling input that has produced nothing. It exists because the ten-second bound
    /// is a way to FAIL, not a way to recover: a render worker on device sat in this exact shape for ten seconds
    /// and then threw away a whole clip that was one `markAsFinished()` from completing.
    private static func awaitReady(_ input: AVAssetWriterInput, writer: AVAssetWriter,
                                   label: String,
                                   whileWaiting: (() throws -> Void)? = nil,
                                   onStarvedGrace: (() -> Void)? = nil) throws {
        let waitStart = CFAbsoluteTimeGetCurrent()
        var graceFired = false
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
            if !graceFired, let onStarvedGrace,
               CFAbsoluteTimeGetCurrent() - waitStart > VideoRenderWorker.audioSiblingFinishGrace {
                graceFired = true
                onStarvedGrace()
            }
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
