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
        var description: String {
            switch self {
            case .noVideoTrack:        return "no video track in the sealed movie"
            case .readerFailed(let s): return "AVAssetReader failed: \(s)"
            case .writerFailed(let s): return "AVAssetWriter failed: \(s)"
            case .noFramesProduced:    return "the movie produced no frames"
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
    /// Dual-reader / single-writer passthrough: compressed samples are copied as-is (nil outputSettings)
    /// and never analysed or rewritten. Fail-loud — a mic-on original must not silently lose its sound.
    private static func muxAudio(from original: AVURLAsset, ontoVideoAt videoURL: URL,
                                 outputURL: URL) throws {
        let videoAsset = AVURLAsset(url: videoURL)
        let videoTrack = try loadFirstVideoTrack(videoAsset)
        guard let audioTrack = try loadFirstAudioTrack(original) else {
            throw VideoRenderError.writerFailed("original lost its audio track before mux")
        }
        let transform = try loadTrackGeometry(videoTrack).1

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        // nil settings = compressed passthrough for both tracks.
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil)
        videoIn.expectsMediaDataInRealTime = false
        videoIn.transform = transform
        let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
        audioIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoIn), writer.canAdd(audioIn) else {
            throw VideoRenderError.writerFailed("cannot add passthrough inputs for audio mux")
        }
        writer.add(videoIn)
        writer.add(audioIn)

        let videoReader = try AVAssetReader(asset: videoAsset)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        videoOut.alwaysCopiesSampleData = false
        guard videoReader.canAdd(videoOut) else {
            throw VideoRenderError.readerFailed("cannot add video track output for mux")
        }
        videoReader.add(videoOut)

        let audioReader = try AVAssetReader(asset: original)
        let audioOut = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
        audioOut.alwaysCopiesSampleData = false
        guard audioReader.canAdd(audioOut) else {
            throw VideoRenderError.readerFailed("cannot add audio track output for mux")
        }
        audioReader.add(audioOut)

        guard writer.startWriting() else {
            throw VideoRenderError.writerFailed(
                writer.error.map { String(describing: $0) } ?? "mux startWriting returned false")
        }
        guard videoReader.startReading() else {
            throw VideoRenderError.readerFailed(
                videoReader.error.map { String(describing: $0) } ?? "mux video startReading failed")
        }
        guard audioReader.startReading() else {
            throw VideoRenderError.readerFailed(
                audioReader.error.map { String(describing: $0) } ?? "mux audio startReading failed")
        }
        writer.startSession(atSourceTime: .zero)

        // Interleave by presentation time so the writer never starves one input.
        var nextVideo = videoOut.copyNextSampleBuffer()
        var nextAudio = audioOut.copyNextSampleBuffer()
        while nextVideo != nil || nextAudio != nil {
            let preferVideo: Bool = {
                guard let v = nextVideo, let a = nextAudio else { return nextVideo != nil }
                return CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(v),
                                     CMSampleBufferGetPresentationTimeStamp(a)) <= 0
            }()
            if preferVideo, let sample = nextVideo {
                while !videoIn.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
                videoIn.append(sample)
                nextVideo = videoOut.copyNextSampleBuffer()
            } else if let sample = nextAudio {
                while !audioIn.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
                audioIn.append(sample)
                nextAudio = audioOut.copyNextSampleBuffer()
            }
        }
        if videoReader.status == .failed {
            throw VideoRenderError.readerFailed(
                videoReader.error.map { String(describing: $0) } ?? "mux video reader failed")
        }
        if audioReader.status == .failed {
            throw VideoRenderError.readerFailed(
                audioReader.error.map { String(describing: $0) } ?? "mux audio reader failed")
        }
        videoIn.markAsFinished()
        audioIn.markAsFinished()
        try finishWriting(writer)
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
