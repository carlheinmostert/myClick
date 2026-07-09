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
///    movie + upright poster, seal via `setVideoRender` (`.rendering → .undecided`).
///
/// Fail-closed: empty roster / never-resolved track / association ambiguity → obscure. A track is kept clear
/// only when confidently recognised. Develop still only ever saves the RENDER movie — never the original.
///
/// GOVERNANCE (D13 / PROTOCOL §8.14): single-flight; hard-suspend while capture is live; then thermal /
/// charging-idle / memory gates via `VideoRenderGovernance`. A blocked gate **defers** (item stays
/// `.rendering`) — never a silent skip or partial develop. Mid-clip defer restarts the two passes from
/// the beginning of that clip until frame-checkpoint resume lands (follow-up).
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
        /// Mid-clip governance defer (thermal / LPM / memory). Not a hard failure — the id is re-queued.
        case deferred(VideoRenderGovernance.BlockReason)
        var description: String {
            switch self {
            case .noVideoTrack:        return "no video track in the sealed movie"
            case .readerFailed(let s): return "AVAssetReader failed: \(s)"
            case .writerFailed(let s): return "AVAssetWriter failed: \(s)"
            case .noFramesProduced:    return "the movie produced no frames"
            case .deferred(let r):     return "render deferred: \(r)"
            }
        }
    }

    private let store: EncryptedPocketStore
    private let engine: RecognitionEngine
    private let obscurer: ImageObscuring
    /// Live ProcessInfo / battery / memory sensor. Tests may inject a fixed snapshot via `governanceOverride`.
    private let governanceSensor: VideoRenderGovernanceSensor
    /// Fresh roster at render time (PROTOCOL §8.16). Empty ⇒ obscure-all (fail-closed). Invoked on the
    /// worker queue at the start of each `renderOne`. Default `{ [] }` keeps headless tests fail-closed.
    /// Late-bound via `setRosterProvider` when the owner needs to capture `self` (same pattern as
    /// `setOnRendered`). Guarded by `lock`.
    private var _rosterProvider: @Sendable () -> [EnrolledPerson]
    /// Fired on a background queue AFTER the store has the render. Late-bound via `setOnRendered`.
    private var _onRendered: (@Sendable (Rendered) -> Void)?
    /// Test seam: when non-nil, `kick` / mid-clip checks use this snapshot instead of the live sensor.
    private var _governanceOverride: VideoRenderGovernance.Snapshot?

    private let queue = DispatchQueue(label: "camera.myclick.videorender", qos: .utility)
    private let lock = NSLock()
    private var pending: [UUID] = []
    private var isRendering = false
    private var recordingInProgress = false
    /// Retained so the sensor's NotificationCenter observers stay alive for the worker's lifetime.
    private var governanceChangeHookInstalled = false

    private static let log = Logger(subsystem: "camera.myclick", category: "video-render")

    init(store: EncryptedPocketStore,
         engine: RecognitionEngine = RecognitionEngine(
             pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
         obscurer: ImageObscuring = SegmentationObscurer(),
         rosterProvider: @escaping @Sendable () -> [EnrolledPerson] = { [] },
         onRendered: (@Sendable (Rendered) -> Void)? = nil,
         governanceSensor: VideoRenderGovernanceSensor = VideoRenderGovernanceSensor()) {
        self.store = store
        self.engine = engine
        self.obscurer = obscurer
        self.governanceSensor = governanceSensor
        self._rosterProvider = rosterProvider
        self._onRendered = onRendered
        installGovernanceChangeHookIfNeeded()
    }

    /// Test-only: pin the governance snapshot so scheduling tests don't depend on the host device's thermal
    /// / battery state. Pass `nil` to resume live sensing.
    func setGovernanceOverride(_ snapshot: VideoRenderGovernance.Snapshot?) {
        lock.lock(); _governanceOverride = snapshot; lock.unlock()
        kick()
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
        governanceSensor.setCaptureLive(recording)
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

    /// Re-queue an id at the FRONT (mid-clip defer / governance block). Does not call `kick` — the caller
    /// clears `isRendering` then kicks so the pump re-evaluates gates before starting again.
    private func requeueFront(_ id: UUID) {
        lock.lock()
        pending.removeAll { $0 == id }
        pending.insert(id, at: 0)
        lock.unlock()
    }

    private func currentGovernanceSnapshot() -> VideoRenderGovernance.Snapshot {
        lock.lock()
        let override = _governanceOverride
        let recording = recordingInProgress
        lock.unlock()
        // Override pins thermal / LPM / memory for tests, but capture-live always wins — even under
        // an override — so a mid-clip `setRecording(true)` hard-suspends (PROTOCOL §8.14 gate 1).
        var snap = override ?? governanceSensor.snapshot()
        if recording { snap.captureLive = true }
        return snap
    }

    private func installGovernanceChangeHookIfNeeded() {
        lock.lock()
        let already = governanceChangeHookInstalled
        if !already { governanceChangeHookInstalled = true }
        lock.unlock()
        guard !already else { return }
        governanceSensor.setOnChange { [weak self] in self?.kick() }
    }

    /// Single-flight pump with D13 governance. A blocked gate leaves the id at the front of the queue
    /// and returns without starting work — fail loud via log, never a silent skip of obscuring.
    private func kick() {
        lock.lock()
        guard !isRendering, !pending.isEmpty else { lock.unlock(); return }
        // Capture-live is also in the governance snapshot; keep the fast path for the recording flag.
        if recordingInProgress { lock.unlock(); return }
        lock.unlock()

        let snap = currentGovernanceSnapshot()
        if let reason = VideoRenderGovernance.blockReason(snap) {
            Self.log.info("video render deferred (\(reason.description, privacy: .public)); \(self.pendingCount, privacy: .public) clip(s) waiting")
            return
        }

        lock.lock()
        guard !isRendering, !recordingInProgress, !pending.isEmpty else { lock.unlock(); return }
        let next = pending.removeFirst()
        isRendering = true
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            do {
                let rendered = try self.renderOneGoverned(id: next)
                self.lock.lock(); let handler = self._onRendered; self.lock.unlock()
                handler?(rendered)
            } catch let VideoRenderError.deferred(reason) {
                Self.log.info("video render mid-clip defer for \(next.uuidString, privacy: .public): \(reason.description, privacy: .public)")
                self.requeueFront(next)
            } catch {
                Self.log.error("video render failed for \(next.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
            }
            self.lock.lock(); self.isRendering = false; self.lock.unlock()
            self.kick()
        }
    }

    private var pendingCount: Int {
        lock.lock(); defer { lock.unlock() }
        return pending.count
    }

    // MARK: - The render (exposed for the simulator test — synchronous, no scheduling)

    /// Render ONE `.rendering` item: Pass 1 timeline → Pass 2 obscured movie + poster → seal.
    /// Synchronous path used by tests; does **not** consult governance (tests call this directly).
    /// The scheduled pump uses `renderOneGoverned` so mid-clip gates apply.
    @discardableResult
    func renderOne(id: UUID) throws -> Rendered {
        try renderOne(id: id, checkGovernance: false)
    }

    private func renderOneGoverned(id: UUID) throws -> Rendered {
        try renderOne(id: id, checkGovernance: true)
    }

    private func renderOne(id: UUID, checkGovernance: Bool) throws -> Rendered {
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

        let gate: (() throws -> Void)? = checkGovernance ? { [weak self] in
            guard let self else { return }
            if let reason = VideoRenderGovernance.blockReason(self.currentGovernanceSnapshot()) {
                throw VideoRenderError.deferred(reason)
            }
        } : nil

        let (poster, faces, timeline) = try Self.renderMovie(
            at: inURL, to: outURL,
            engine: engine, obscurer: obscurer, roster: roster,
            governanceCheck: gate)
        let renderData = try Data(contentsOf: outURL)
        try store.setVideoRender(id: id, renderMovie: renderData, posterRender: poster,
                                 faces: faces, videoTracks: timeline)
        return Rendered(id: id, poster: poster, faces: faces, timeline: timeline)
    }

    // MARK: - Two streaming passes

    /// Pass 1 (analyse) then Pass 2 (render). Peak memory stays flat at one frame.
    /// `governanceCheck` (optional) runs at each frame boundary; throwing `.deferred` aborts both passes
    /// without sealing a render (caller re-queues the id).
    private static func renderMovie(at inURL: URL, to outURL: URL,
                                    engine: RecognitionEngine, obscurer: ImageObscuring,
                                    roster: [EnrolledPerson],
                                    governanceCheck: (() throws -> Void)? = nil) throws -> (CGImage, [FaceRecord], VideoTrackTimeline) {
        let asset = AVURLAsset(url: inURL)
        let track = try loadFirstVideoTrack(asset)
        let (naturalSize, transform) = try loadTrackGeometry(track)

        // --- Pass 1: analyse, track, decide ---
        var analyser = VideoTrackAnalyser(engine: engine)
        try streamFrames(asset: asset, track: track, governanceCheck: governanceCheck) { frame, _ in
            analyser.ingest(frame: frame.image, roster: roster)
        }
        let timeline = analyser.finalize()

        // --- Pass 2: apply verdicts, write obscured movie ---
        let width = max(2, Int(naturalSize.width.rounded()) & ~1)
        let height = max(2, Int(naturalSize.height.rounded()) & ~1)

        if FileManager.default.fileExists(atPath: outURL.path) { try FileManager.default.removeItem(at: outURL) }
        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mov)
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
        try streamFrames(asset: asset, track: track, governanceCheck: governanceCheck) { frame, pts in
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
    /// `governanceCheck` runs before each frame so a mid-clip thermal/memory block can abort cleanly.
    private static func streamFrames(asset: AVURLAsset, track: AVAssetTrack,
                                     governanceCheck: (() throws -> Void)? = nil,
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
                try governanceCheck?()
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
