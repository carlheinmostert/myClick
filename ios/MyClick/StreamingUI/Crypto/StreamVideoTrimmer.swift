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
/// Runs synchronously to match the off-main seal path that calls it. The recorder writes video-only movies, so
/// audio is normally absent; when present it is copied against the SAME window so A/V stays aligned.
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

        var audioOut: AVAssetReaderTrackOutput?
        var audioIn: AVAssetWriterInput?
        if let audioTrack {
            let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil,
                                           sourceFormatHint: syncFormatDescription(audioTrack))
            input.expectsMediaDataInRealTime = false
            if reader.canAdd(out), writer.canAdd(input) {
                reader.add(out)
                writer.add(input)
                audioOut = out
                audioIn = input
            }
        }

        guard reader.startReading() else {
            throw TrimError.exportFailed(reader.error?.localizedDescription ?? "reader did not start")
        }
        guard writer.startWriting() else {
            throw TrimError.exportFailed(writer.error?.localizedDescription ?? "writer did not start")
        }

        let capDuration = CMTime(seconds: cap.maxDurationSeconds, preferredTimescale: 600)

        // Video prefix. The FIRST sample's PTS anchors the session and the trim window.
        var base: CMTime?
        while let sample = videoOut.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if base == nil {
                base = pts
                writer.startSession(atSourceTime: pts)
            }
            if CMTimeCompare(CMTimeSubtract(pts, base!), capDuration) >= 0 { break }
            while !videoIn.isReadyForMoreMediaData { usleep(2000) }
            if !videoIn.append(sample) { break }
        }
        videoIn.markAsFinished()

        guard let base else { throw TrimError.noVideoTrack }

        // Audio prefix against the same window (skipped for the usual video-only render movie).
        if let audioOut, let audioIn {
            while let sample = audioOut.copyNextSampleBuffer() {
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                if CMTimeCompare(CMTimeSubtract(pts, base), capDuration) >= 0 { break }
                while !audioIn.isReadyForMoreMediaData { usleep(2000) }
                if !audioIn.append(sample) { break }
            }
            audioIn.markAsFinished()
        }

        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        reader.cancelReading()
        guard writer.status == .completed else {
            throw TrimError.exportFailed(writer.error?.localizedDescription
                                         ?? "writer status \(writer.status.rawValue)")
        }
        return try Data(contentsOf: outURL)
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
