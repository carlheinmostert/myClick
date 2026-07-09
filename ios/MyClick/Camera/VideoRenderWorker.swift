import AVFoundation
import CoreImage
import CoreGraphics
import Foundation
import RecognitionKit
import os

/// The background render worker for video / Live Photo (PROTOCOL §8.14–8.15, issue #665).
///
/// Turns a `.rendering` video pocket item — whose UNOBSCURED original movie is sealed in the pocket — into an
/// OBSCURED render movie via **two bounded streaming passes** (never a whole-clip decode in RAM):
///
/// 1. **Pass 1 — analyse, track, decide.** Detect faces, associate person-tracks, match against the current
///    roster, produce one keep-or-obscure verdict per track with provisional-obscure + backtrack correction.
///    Writes only a compact `VideoTrackTimeline`.
/// 2. **Pass 2 — render.** Re-stream frames, blur every box the timeline says to obscure, write the obscured
///    movie + upright poster, seal via `setVideoRender` (`.rendering → .undecided`). If the sealed original
///    carries an audio track, remux it into the obscured render **unchanged** (PROTOCOL §8.18 — faces
///    obscured, audio not).
///
/// Fail-closed: empty roster / never-resolved track / association ambiguity → obscure. A track is kept clear
/// only when confidently recognised. Develop still only ever saves the RENDER movie — never the original.
///
/// GOVERNANCE: SINGLE-FLIGHT + SUSPEND-WHILE-RECORDING. Full thermal / charging / memory governance (D13) is
/// a marked TODO in `kick()`.
///
/// `@unchecked Sendable`: mutable scheduling state is guarded by `lock`; the store is `Sendable`; the
/// shared `CIContext` is thread-safe and REUSED.
final class VideoRenderWorker: @unchecked Sendable {
    /// The render outcome the worker hands back so the caller can flip the in-memory Light Table frame from the
    /// `.rendering` placeholder to the obscured poster. The store is already updated by the time this fires.
    struct Rendered: Sendable {
        let id: UUID
        let poster: CGImage
        let faces: [FaceRecord]
        let timeline: VideoTrackTimeline
    }

    enum VideoRenderError: Error, CustomStringConvertible {
        case noVideoTrack
        case readerFailed(String)
        case writerFailed(String)
        case noFramesProduced
        case muxTimedOut(String)
        var description: String {
            switch self {
            case .noVideoTrack:        return "no video track in the sealed movie"
            case .readerFailed(let s): return "AVAssetReader failed: \(s)"
            case .writerFailed(let s): return "AVAssetWriter failed: \(s)"
            case .noFramesProduced:    return "the movie produced no frames"
            case .muxTimedOut(let s):  return "audio mux stalled: \(s)"
            }
        }
    }

    private let store: EncryptedPocketStore
    private let engine: RecognitionEngine
    private let obscurer: ImageObscuring
    /// Fresh roster at render time (PROTOCOL §8.16). Empty ⇒ obscure-all (fail-closed). Invoked on the
    /// worker queue at the start of each `renderOne`. Default `{ [] }` keeps headless tests fail-closed.
    /// Late-bound via `setRosterProvider` when the owner needs to capture `self` (same pattern as
    /// `setOnRendered`). Guarded by `lock`.
    private var _rosterProvider: @Sendable () -> [EnrolledPerson]
    /// Fired on a background queue AFTER the store has the render. Late-bound via `setOnRendered`.
    private var _onRendered: (@Sendable (Rendered) -> Void)?
    /// Fired on a background queue when `renderOne` throws — so the owner can leave `.rendering`
    /// (shred / surface error) instead of spinning forever. Late-bound via `setOnRenderFailed`.
    private var _onRenderFailed: (@Sendable (UUID, Error) -> Void)?

    private let queue = DispatchQueue(label: "camera.myclick.videorender", qos: .utility)
    private let lock = NSLock()
    private var pending: [UUID] = []
    private var isRendering = false
    private var recordingInProgress = false

    private static let log = Logger(subsystem: "camera.myclick", category: "video-render")

    init(store: EncryptedPocketStore,
         engine: RecognitionEngine = RecognitionEngine(
             pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
         obscurer: ImageObscuring = SegmentationObscurer(),
         rosterProvider: @escaping @Sendable () -> [EnrolledPerson] = { [] },
         onRendered: (@Sendable (Rendered) -> Void)? = nil) {
        self.store = store
        self.engine = engine
        self.obscurer = obscurer
        self._rosterProvider = rosterProvider
        self._onRendered = onRendered
    }

    func setOnRendered(_ handler: @escaping @Sendable (Rendered) -> Void) {
        lock.lock(); _onRendered = handler; lock.unlock()
    }

    func setOnRenderFailed(_ handler: @escaping @Sendable (UUID, Error) -> Void) {
        lock.lock(); _onRenderFailed = handler; lock.unlock()
    }

    /// Late-bind the roster provider (owner's closure captures `self`, unavailable at its `init`).
    func setRosterProvider(_ provider: @escaping @Sendable () -> [EnrolledPerson]) {
        lock.lock(); _rosterProvider = provider; lock.unlock()
    }

    // MARK: - Scheduling

    func setRecording(_ recording: Bool) {
        lock.lock(); recordingInProgress = recording; lock.unlock()
        if !recording { kick() }
    }

    func enqueue(_ id: UUID) {
        lock.lock()
        if !pending.contains(id) { pending.append(id) }
        lock.unlock()
        kick()
    }

    func enqueue(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        lock.lock()
        for id in ids where !pending.contains(id) { pending.append(id) }
        lock.unlock()
        kick()
    }

    /// Single-flight pump. TODO (#D13): also gate on thermal state, Low Power Mode, and available memory.
    private func kick() {
        lock.lock()
        guard !isRendering, !recordingInProgress, !pending.isEmpty else { lock.unlock(); return }
        let next = pending.removeFirst()
        isRendering = true
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            do {
                let rendered = try self.renderOne(id: next)
                self.lock.lock(); let handler = self._onRendered; self.lock.unlock()
                handler?(rendered)
            } catch {
                Self.log.error("video render failed for \(next.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
                self.lock.lock(); let fail = self._onRenderFailed; self.lock.unlock()
                fail?(next, error)
            }
            self.lock.lock(); self.isRendering = false; self.lock.unlock()
            self.kick()
        }
    }

    // MARK: - The render (exposed for the simulator test — synchronous, no scheduling)

    /// Render ONE `.rendering` item: Pass 1 timeline → Pass 2 obscured movie + poster → seal.
    @discardableResult
    func renderOne(id: UUID) throws -> Rendered {
        let movie = try store.decryptOriginalVideo(id)
        lock.lock(); let roster = _rosterProvider(); lock.unlock()

        let tmpDir = FileManager.default.temporaryDirectory
        let inURL = tmpDir.appendingPathComponent("videorender-in-\(id).mov")
        let outURL = tmpDir.appendingPathComponent("videorender-out-\(id).mov")
        try FileProtection.writeProtected(movie, to: inURL)
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }

        let (poster, faces, timeline) = try Self.renderMovie(
            at: inURL, to: outURL,
            engine: engine, obscurer: obscurer, roster: roster)
        let renderData = try Data(contentsOf: outURL)
        try store.setVideoRender(id: id, renderMovie: renderData, posterRender: poster,
                                 faces: faces, videoTracks: timeline)
        return Rendered(id: id, poster: poster, faces: faces, timeline: timeline)
    }

    // MARK: - Two streaming passes

    /// Pass 1 (analyse) then Pass 2 (render). Peak memory stays flat at one frame.
    private static func renderMovie(at inURL: URL, to outURL: URL,
                                    engine: RecognitionEngine, obscurer: ImageObscuring,
                                    roster: [EnrolledPerson]) throws -> (CGImage, [FaceRecord], VideoTrackTimeline) {
        let asset = AVURLAsset(url: inURL)
        let track = try loadFirstVideoTrack(asset)
        let (naturalSize, transform) = try loadTrackGeometry(track)

        // --- Pass 1: analyse, track, decide ---
        var analyser = VideoTrackAnalyser(engine: engine)
        try streamFrames(asset: asset, track: track) { frame, _ in
            analyser.ingest(frame: frame.image, roster: roster)
        }
        let timeline = analyser.finalize()

        // --- Pass 2: apply verdicts, write obscured VIDEO (audio muxed afterwards when present) ---
        let width = max(2, Int(naturalSize.width.rounded()) & ~1)
        let height = max(2, Int(naturalSize.height.rounded()) & ~1)
        let hasAudio = try loadFirstAudioTrack(asset) != nil

        // Write video-only first. When the sealed original carries audio, mux it on in a second
        // composition step (PROTOCOL §8.18) — safer than interleaving into the same AVAssetWriter
        // after a full video pass (that path crashed the sim host under XCTest).
        let videoOnlyURL: URL = hasAudio
            ? outURL.deletingLastPathComponent()
                .appendingPathComponent(outURL.deletingPathExtension().lastPathComponent + "-video.mov")
            : outURL
        if FileManager.default.fileExists(atPath: videoOnlyURL.path) {
            try FileManager.default.removeItem(at: videoOnlyURL)
        }
        if hasAudio, FileManager.default.fileExists(atPath: outURL.path) {
            try FileManager.default.removeItem(at: outURL)
        }

        let writer = try AVAssetWriter(outputURL: videoOnlyURL, fileType: .mov)
        let writerInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                             AVVideoWidthKey: width, AVVideoHeightKey: height])
        writerInput.expectsMediaDataInRealTime = false
        writerInput.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: width,
                                          kCVPixelBufferHeightKey as String: height])
        guard writer.canAdd(writerInput) else { throw VideoRenderError.writerFailed("cannot add video input") }
        writer.add(writerInput)

        guard writer.startWriting() else {
            throw VideoRenderError.writerFailed(writer.error.map { String(describing: $0) } ?? "startWriting returned false")
        }
        writer.startSession(atSourceTime: .zero)

        let style = AppSettings.storedObscureStyle()
        var wroteAny = false
        try streamFrames(asset: asset, track: track) { frame, pts in
            let blur = timeline.blurBoxes(onFrame: frame.frameIndex)
            let obscured = obscurer.obscure(frame.image, blurring: blur, style: style, quality: .develop)
                ?? frame.image

            while !writerInput.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
            guard let pool = adaptor.pixelBufferPool else { return }
            var outPB: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPB) == kCVReturnSuccess,
                  let outBuffer = outPB else { return }
            sharedObscurerContext.render(CIImage(cgImage: obscured), to: outBuffer)
            adaptor.append(outBuffer, withPresentationTime: pts)
            wroteAny = true
            sharedObscurerContext.clearCaches()
        }
        writerInput.markAsFinished()

        try finishWriting(writer)
        guard wroteAny else { throw VideoRenderError.noFramesProduced }

        if hasAudio {
            defer { try? FileManager.default.removeItem(at: videoOnlyURL) }
            try muxAudio(from: asset, ontoVideoAt: videoOnlyURL, outputURL: outURL)
        }

        let poster = try uprightPoster(fromRenderMovieAt: outURL)
        let faces = timeline.posterFaces(nativeSize: naturalSize, transform: transform)
        return (poster, faces, timeline)
    }

    // MARK: - Frame streaming

    /// One decoded frame plus its Pass-1/2 frame index (0-based in decode order).
    private struct FrameRef {
        let image: CGImage
        let frameIndex: Int
    }

    /// Decode every video sample as 32BGRA, convert via the shared CIContext, and invoke `body` once per
    /// frame inside an autoreleasepool. Re-opens a fresh reader each call so Pass 1 and Pass 2 are independent.
    private static func streamFrames(asset: AVURLAsset, track: AVAssetTrack,
                                     body: (FrameRef, CMTime) throws -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else { throw VideoRenderError.readerFailed("cannot add track output") }
        reader.add(readerOutput)
        guard reader.startReading() else {
            throw VideoRenderError.readerFailed(reader.error.map { String(describing: $0) } ?? "startReading returned false")
        }

        var frameIndex = 0
        while reader.status == .reading, let sample = readerOutput.copyNextSampleBuffer() {
            try autoreleasepoolThrowing {
                defer { CMSampleBufferInvalidate(sample) }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { return }
                let sourceCI = CIImage(cvPixelBuffer: pixelBuffer)
                guard let frameCG = sharedObscurerContext.createCGImage(sourceCI, from: sourceCI.extent) else { return }
                try body(FrameRef(image: frameCG, frameIndex: frameIndex), pts)
                frameIndex += 1
            }
        }
        if reader.status == .failed {
            throw VideoRenderError.readerFailed(reader.error.map { String(describing: $0) } ?? "reader failed mid-stream")
        }
    }

    // MARK: - Synchronous AVFoundation helpers

    private static func loadFirstVideoTrack(_ asset: AVURLAsset) throws -> AVAssetTrack {
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<AVAssetTrack?, Error>!
        Task {
            do { outcome = .success(try await asset.loadTracks(withMediaType: .video).first) }
            catch { outcome = .failure(error) }
            sem.signal()
        }
        sem.wait()
        guard let track = try outcome.get() else { throw VideoRenderError.noVideoTrack }
        return track
    }

    /// Optional audio track for passthrough remux. Nil when the sealed original was recorded muted.
    private static func loadFirstAudioTrack(_ asset: AVURLAsset) throws -> AVAssetTrack? {
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<AVAssetTrack?, Error>!
        Task {
            do { outcome = .success(try await asset.loadTracks(withMediaType: .audio).first) }
            catch { outcome = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try outcome.get()
    }

    /// Mux the obscured video-only movie with the sealed original's audio track (PROTOCOL §8.18).
    ///
    /// Uses `AVMutableComposition` + `AVAssetExportSession` (passthrough) instead of a dual-reader /
    /// dual-`AVAssetWriterInput` loop. The writer-input path can spin forever on
    /// `isReadyForMoreMediaData` when a mic-on AAC track is remuxed after a video-only Pass 2
    /// (device hang left the pocket item stuck in `.rendering`). Composition export is bounded and
    /// fail-loud. Audio samples are never decoded or rewritten — faces obscured, audio not.
    private static func muxAudio(from original: AVURLAsset, ontoVideoAt videoURL: URL,
                                 outputURL: URL) throws {
        let videoAsset = AVURLAsset(url: videoURL)
        let videoTrack = try loadFirstVideoTrack(videoAsset)
        guard let audioTrack = try loadFirstAudioTrack(original) else {
            throw VideoRenderError.writerFailed("original lost its audio track before mux")
        }

        let videoDuration = try loadDuration(videoAsset)
        let audioDuration = try loadDuration(original)
        // Cap the audio insert to the obscured video length so a longer mic tail cannot stall export.
        let muxDuration = CMTimeMinimum(
            videoDuration.isNumeric && videoDuration.seconds > 0 ? videoDuration : audioDuration,
            audioDuration.isNumeric && audioDuration.seconds > 0 ? audioDuration : videoDuration)
        guard muxDuration.isNumeric, muxDuration.seconds > 0 else {
            throw VideoRenderError.writerFailed("mux duration is not numeric")
        }

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(withMediaType: .video,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid),
              let compAudio = composition.addMutableTrack(withMediaType: .audio,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid)
        else {
            throw VideoRenderError.writerFailed("cannot build composition tracks for audio mux")
        }
        do {
            try compVideo.insertTimeRange(CMTimeRange(start: .zero, duration: muxDuration),
                                          of: videoTrack, at: .zero)
            try compAudio.insertTimeRange(CMTimeRange(start: .zero, duration: muxDuration),
                                          of: audioTrack, at: .zero)
        } catch {
            throw VideoRenderError.writerFailed("composition insert failed: \(error)")
        }
        compVideo.preferredTransform = try loadTrackGeometry(videoTrack).1

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        // Prefer passthrough (no re-encode). Fall back to a highest-quality QuickTime export if the
        // host refuses passthrough for this pair — still fail-loud if neither preset works.
        let preset = AVAssetExportSession.allExportPresets()
            .contains(AVAssetExportPresetPassthrough) ? AVAssetExportPresetPassthrough
            : AVAssetExportPresetHighestQuality
        guard let exporter = AVAssetExportSession(asset: composition, presetName: preset) else {
            throw VideoRenderError.writerFailed("AVAssetExportSession unavailable for audio mux")
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mov
        exporter.shouldOptimizeForNetworkUse = false

        let sem = DispatchSemaphore(value: 0)
        exporter.exportAsynchronously { sem.signal() }
        // Bound the wait — never leave the worker spinning in `.rendering` forever.
        let waitResult = sem.wait(timeout: .now() + 120)
        if waitResult == .timedOut {
            exporter.cancelExport()
            throw VideoRenderError.muxTimedOut("export exceeded 120s (preset \(preset))")
        }
        switch exporter.status {
        case .completed:
            guard FileManager.default.fileExists(atPath: outputURL.path) else {
                throw VideoRenderError.writerFailed("mux export completed but output file is missing")
            }
            return
        case .failed, .cancelled:
            throw VideoRenderError.writerFailed(
                exporter.error.map { String(describing: $0) }
                    ?? "mux export \(String(describing: exporter.status))")
        default:
            throw VideoRenderError.writerFailed(
                "mux export ended in unexpected status \(String(describing: exporter.status))")
        }
    }

    private static func loadDuration(_ asset: AVURLAsset) throws -> CMTime {
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<CMTime, Error>!
        Task {
            do { outcome = .success(try await asset.load(.duration)) }
            catch { outcome = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try outcome.get()
    }

    private static func uprightPoster(fromRenderMovieAt url: URL) throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<CGImage, Error>!
        generator.generateCGImageAsynchronously(for: .zero) { image, _, error in
            if let image { outcome = .success(image) }
            else { outcome = .failure(error ?? VideoRenderError.noFramesProduced) }
            sem.signal()
        }
        sem.wait()
        return try outcome.get()
    }

    private static func loadTrackGeometry(_ track: AVAssetTrack) throws -> (CGSize, CGAffineTransform) {
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<(CGSize, CGAffineTransform), Error>!
        Task {
            do {
                let size = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                outcome = .success((size, transform))
            } catch { outcome = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try outcome.get()
    }

    private static func finishWriting(_ writer: AVAssetWriter) throws {
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        if writer.status != .completed {
            throw VideoRenderError.writerFailed(writer.error.map { String(describing: $0) } ?? "writer did not complete")
        }
    }
}

private func autoreleasepoolThrowing(_ body: () throws -> Void) throws {
    var thrown: Error?
    autoreleasepool {
        do { try body() } catch { thrown = error }
    }
    if let thrown { throw thrown }
}
