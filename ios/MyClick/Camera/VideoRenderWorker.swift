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
///    Writes only a compact `VideoTrackTimeline`. Analysis runs at a **downscaled** resolution via the live
///    recognition path (boxes scaled back to full-res) — fail-closed: detector failure still obscures.
/// 2. **Pass 2 — render.** Re-stream frames at **full resolution**, blur every box the timeline says to obscure,
///    write the obscured movie + upright poster, seal via `setVideoRender` (`.rendering → .undecided`). If the
///    sealed original carries an audio track, remux it into the obscured render **unchanged** (PROTOCOL §8.18 —
///    faces obscured, audio not).
///
/// Fail-closed: empty roster / never-resolved track / association ambiguity → obscure. A track is kept clear
/// only when confidently recognised. Develop still only ever saves the RENDER movie — never the original.
///
/// GOVERNANCE (D13 / PROTOCOL §8.14): single-flight; hard-suspend while capture is live; then thermal /
/// charging-idle / memory gates via `VideoRenderGovernance`. A blocked gate **defers** (item stays
/// `.rendering`) — never a silent skip or partial develop. Mid-clip defer restarts the two passes from
/// the beginning of that clip until frame-checkpoint resume lands (follow-up). O2 audio mux (PROTOCOL §8.18)
/// is preserved on the Pass-2 path.
///
/// `@unchecked Sendable`: mutable scheduling state is guarded by `lock`; the store is `Sendable`; the
/// shared `CIContext` is thread-safe and REUSED.
final class VideoRenderWorker: @unchecked Sendable {
    /// Longest side (px) Pass 1 analysis is downscaled to. Face detect + embed still run on Neural Engine;
    /// the win is fewer pixels into Vision / Core Image before matching. Pass 2 stays full-res.
    static let analysisMaxLongestSide: CGFloat = 960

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
        /// A synchronous AVFoundation wait (track load / finishWriting / poster) exceeded its bound.
        case stepTimedOut(String)
        /// Mid-clip governance defer (thermal / LPM / memory). Not a hard failure — the id is re-queued.
        case deferred(VideoRenderGovernance.BlockReason)
        var description: String {
            switch self {
            case .noVideoTrack:        return "no video track in the sealed movie"
            case .readerFailed(let s): return "AVAssetReader failed: \(s)"
            case .writerFailed(let s): return "AVAssetWriter failed: \(s)"
            case .noFramesProduced:    return "the movie produced no frames"
            case .muxTimedOut(let s):  return "audio mux stalled: \(s)"
            case .stepTimedOut(let s): return "render step timed out: \(s)"
            case .deferred(let r):     return "render deferred: \(r)"
            }
        }
    }

    /// How often to re-`kick` while a D13 gate is blocking. Memory pressure can clear without a
    /// NotificationCenter event (`os_proc_available_memory` recovers silently) — without this poll
    /// a deferred roster re-render stays `.rendering` forever with only a log line.
    static let deferResumePollInterval: TimeInterval = 2.0
    /// Bound for track/duration/poster/finishWriting waits — never spin forever in `.rendering`.
    static let avFoundationStepTimeout: TimeInterval = 60
    /// Bound for audio mux export (composition path). Same as the prior hard-coded 120s.
    static let muxExportTimeout: TimeInterval = 120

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
    /// Fired on a background queue when `renderOne` throws — so the owner can leave `.rendering`
    /// (shred / surface error) instead of spinning forever. Late-bound via `setOnRenderFailed`.
    private var _onRenderFailed: (@Sendable (UUID, Error) -> Void)?
    /// Fired periodically during Pass 1/2 so the Light Table strip placeholder can show percent / frame N of M.
    /// Overlay UI only — never baked into the saved movie. Late-bound via `setOnProgress`.
    private var _onProgress: (@Sendable (UUID, VideoRenderProgress) -> Void)?
    /// Test seam: when non-nil, `kick` / mid-clip checks use this snapshot instead of the live sensor.
    private var _governanceOverride: VideoRenderGovernance.Snapshot?

    private let queue = DispatchQueue(label: "camera.myclick.videorender", qos: .utility)
    private let lock = NSLock()
    private var pending: [UUID] = []
    private var isRendering = false
    private var recordingInProgress = false
    /// Retained so the sensor's NotificationCenter observers stay alive for the worker's lifetime.
    private var governanceChangeHookInstalled = false
    /// Periodic re-kick while deferred — cancels when the queue drains or a render starts.
    private var deferResumeTimer: DispatchSourceTimer?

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
    /// / battery state. Pass `nil` to resume live sensing. `kickImmediately: false` lets the defer-resume
    /// poll prove it can unstick a gate that cleared without a NotificationCenter event.
    func setGovernanceOverride(_ snapshot: VideoRenderGovernance.Snapshot?,
                               kickImmediately: Bool = true) {
        lock.lock(); _governanceOverride = snapshot; lock.unlock()
        if kickImmediately { kick() }
    }

    func setOnRendered(_ handler: @escaping @Sendable (Rendered) -> Void) {
        lock.lock(); _onRendered = handler; lock.unlock()
    }

    func setOnRenderFailed(_ handler: @escaping @Sendable (UUID, Error) -> Void) {
        lock.lock(); _onRenderFailed = handler; lock.unlock()
    }

    func setOnProgress(_ handler: @escaping @Sendable (UUID, VideoRenderProgress) -> Void) {
        lock.lock(); _onProgress = handler; lock.unlock()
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

    private var pendingCount: Int {
        lock.lock(); defer { lock.unlock() }
        return pending.count
    }

    /// Single-flight pump with D13 governance. A blocked gate leaves the id at the front of the queue
    /// and returns without starting work — fail loud via log + strip "Waiting…" copy, never a silent
    /// skip of obscuring. A poll timer re-kicks when memory recovers without a notification.
    private func kick() {
        lock.lock()
        guard !isRendering, !pending.isEmpty else {
            if pending.isEmpty { cancelDeferResumeTimerLocked() }
            lock.unlock()
            return
        }
        // Capture-live is also in the governance snapshot; keep the fast path for the recording flag.
        if recordingInProgress {
            let waitingIDs = pending
            lock.unlock()
            publishWaiting(waitingIDs, reason: .captureLive)
            scheduleDeferResumePoll()
            return
        }
        lock.unlock()

        let snap = currentGovernanceSnapshot()
        if let reason = VideoRenderGovernance.blockReason(snap) {
            Self.log.info("video render deferred (\(reason.description, privacy: .public)); \(self.pendingCount, privacy: .public) clip(s) waiting")
            lock.lock(); let waitingIDs = pending; lock.unlock()
            publishWaiting(waitingIDs, reason: reason)
            scheduleDeferResumePoll()
            return
        }

        lock.lock()
        cancelDeferResumeTimerLocked()
        guard !isRendering, !recordingInProgress, !pending.isEmpty else { lock.unlock(); return }
        let next = pending.removeFirst()
        isRendering = true
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            do {
                // Re-render after Show-anyway / loupe correction (#669): the sidecar already holds the
                // corrected Pass-1 timeline (editorialReveal, etc.). Re-running Pass 1 would wipe those
                // editorial calls. First-time `.rendering` items have no usable override → Pass 1 as usual.
                //
                // Roster auto re-render (#668): `markVideoNeedsRerender` clears `videoTracks` but keeps the
                // prior render blob as a recoverable fallback — so "render decrypts" alone must NOT skip
                // Pass 1 (that would reuse a stale consent timeline). Require non-empty tracks.
                let timelineOverride: VideoTrackTimeline?
                if let tracks = try? self.store.videoTracks(for: next),
                   !tracks.tracks.isEmpty,
                   (try? self.store.decryptRenderVideo(next)) != nil {
                    timelineOverride = tracks
                } else {
                    timelineOverride = nil
                }
                let rendered = try self.renderOneGoverned(id: next, timelineOverride: timelineOverride)
                self.lock.lock(); let handler = self._onRendered; self.lock.unlock()
                handler?(rendered)
            } catch let VideoRenderError.deferred(reason) {
                Self.log.info("video render mid-clip defer for \(next.uuidString, privacy: .public): \(reason.description, privacy: .public)")
                self.requeueFront(next)
                self.publishWaiting([next], reason: reason)
            } catch {
                Self.log.error("video render failed for \(next.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
                self.lock.lock(); let fail = self._onRenderFailed; self.lock.unlock()
                fail?(next, error)
            }
            self.lock.lock(); self.isRendering = false; self.lock.unlock()
            self.kick()
        }
    }

    /// Push honest "Waiting…" progress onto every deferred id so the strip never shows a silent spinner.
    private func publishWaiting(_ ids: [UUID], reason: VideoRenderGovernance.BlockReason) {
        guard !ids.isEmpty else { return }
        lock.lock(); let onProgress = _onProgress; lock.unlock()
        guard let onProgress else { return }
        let progress = VideoRenderProgress.waiting(reason)
        for id in ids { onProgress(id, progress) }
    }

    /// Re-kick on an interval while deferred. Memory headroom can recover without firing
    /// `didReceiveMemoryWarning` clear — NotificationCenter alone is not enough.
    private func scheduleDeferResumePoll() {
        lock.lock()
        if deferResumeTimer != nil { lock.unlock(); return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.deferResumePollInterval,
                       repeating: Self.deferResumePollInterval)
        timer.setEventHandler { [weak self] in self?.kick() }
        deferResumeTimer = timer
        lock.unlock()
        timer.resume()
    }

    private func cancelDeferResumeTimerLocked() {
        deferResumeTimer?.cancel()
        deferResumeTimer = nil
    }

    // MARK: - The render (exposed for the simulator test — synchronous, no scheduling)

    /// Render ONE `.rendering` item: Pass 1 timeline → Pass 2 obscured movie + poster → seal.
    /// Optional `timelineOverride` skips Pass 1 (re-render after Show-anyway / correction — #669).
    /// Synchronous path used by tests; does **not** consult governance (tests call this directly).
    /// The scheduled pump uses `renderOneGoverned` so mid-clip gates apply.
    @discardableResult
    func renderOne(id: UUID, timelineOverride: VideoTrackTimeline? = nil) throws -> Rendered {
        try renderOne(id: id, timelineOverride: timelineOverride, checkGovernance: false)
    }

    private func renderOneGoverned(id: UUID, timelineOverride: VideoTrackTimeline? = nil) throws -> Rendered {
        try renderOne(id: id, timelineOverride: timelineOverride, checkGovernance: true)
    }

    private func renderOne(id: UUID, timelineOverride: VideoTrackTimeline?, checkGovernance: Bool) throws -> Rendered {
        let movie = try store.decryptOriginalVideo(id)
        lock.lock(); let roster = _rosterProvider(); let onProgress = _onProgress; lock.unlock()
        // Live Photo (#669): full-res shutter still sealed alongside the movie, when present.
        let shutterStill = (try? store.decryptLivePhotoShutterStill(id)) ?? nil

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
            onProgress: { progress in onProgress?(id, progress) },
            timelineOverride: timelineOverride,
            shutterStill: shutterStill,
            governanceCheck: gate)
        let renderData = try Data(contentsOf: outURL)
        // Stamp against the item's frozen clickRefs (PROTOCOL §8.16) — context frozen at record time.
        let clickRefs = try? store.clickRefs(of: id)
        let stamp = RosterVersionStamp.make(roster: roster, clickRefs: clickRefs)
        var stampedTimeline = timeline
        stampedTimeline.rosterVersionStamp = stamp
        try store.setVideoRender(id: id, renderMovie: renderData, posterRender: poster,
                                 faces: faces, videoTracks: stampedTimeline,
                                 rosterVersionStamp: stamp)
        return Rendered(id: id, poster: poster, faces: faces, timeline: stampedTimeline)
    }

    // MARK: - Two streaming passes

    /// Pass 1 (analyse at analysis resolution) then Pass 2 (full-res render). Peak memory stays flat at one frame.
    /// Audio is copied through unchanged (PROTOCOL §8.18 — faces only, not voices).
    /// `shutterStill` (Live Photo): when present, obscured as the full-res default key/poster.
    /// Render an obscured movie using an optional precomputed timeline. Stream publishing uses this with a
    /// stricter recipient timeline over the already-obscured review movie; it never opens the clear original.
    static func renderMovie(at inURL: URL, to outURL: URL,
                            engine: RecognitionEngine, obscurer: ImageObscuring,
                            roster: [EnrolledPerson],
                            onProgress: ((VideoRenderProgress) -> Void)?,
                            timelineOverride: VideoTrackTimeline? = nil,
                            shutterStill: CGImage? = nil,
                            governanceCheck: (() throws -> Void)? = nil) throws
    -> (CGImage, [FaceRecord], VideoTrackTimeline) {
        let asset = AVURLAsset(url: inURL)
        let track = try loadFirstVideoTrack(asset)
        let (naturalSize, transform) = try loadTrackGeometry(track)
        let estimatedFrames = estimateFrameCount(asset: asset, track: track)

        // --- Pass 1: analyse, track, decide (or reuse a loupe-corrected timeline) ---
        let timeline: VideoTrackTimeline
        var pass1Count = 0
        if let timelineOverride {
            timeline = timelineOverride
            pass1Count = estimatedFrames
        } else {
            var analyser = VideoTrackAnalyser(
                recognizer: AnalysisRecognizer(engine: engine, fullSize: naturalSize))
            try streamFrames(asset: asset, track: track, maxLongestSide: analysisMaxLongestSide, governanceCheck: governanceCheck) { frame, _ in
                analyser.ingest(frame: frame.image, roster: roster, fullFrameSize: naturalSize)
                pass1Count += 1
                // Throttle UI updates (~every 4 frames) so MainActor isn't flooded on long clips.
                if pass1Count == 1 || pass1Count % 4 == 0 || pass1Count == estimatedFrames {
                    onProgress?(VideoRenderProgress(phase: .analysing,
                                                    completedFrames: pass1Count,
                                                    totalFrames: estimatedFrames > 0 ? estimatedFrames : nil))
                }
            }
            timeline = analyser.finalize()
        }
        let totalFrames = max(pass1Count, estimatedFrames)
        onProgress?(VideoRenderProgress(phase: .analysing, completedFrames: pass1Count, totalFrames: totalFrames))

        // --- Pass 2: apply verdicts, write obscured VIDEO at FULL resolution (audio muxed afterwards when present) ---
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
        var pass2Count = 0
        try streamFrames(asset: asset, track: track, maxLongestSide: nil, governanceCheck: governanceCheck) { frame, pts in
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
            pass2Count += 1
            if pass2Count == 1 || pass2Count % 4 == 0 || pass2Count == totalFrames {
                onProgress?(VideoRenderProgress(phase: .rendering,
                                                completedFrames: pass2Count,
                                                totalFrames: totalFrames > 0 ? totalFrames : nil))
            }
        }
        // One cache clear at end of Pass 2 (not per-frame) — avoids CIContext thrash; peak memory still
        // bounded by the single-frame autoreleasepool in `streamFrames`.
        sharedObscurerContext.clearCaches()

        writerInput.markAsFinished()


        try finishWriting(writer)
        guard wroteAny else { throw VideoRenderError.noFramesProduced }

        if hasAudio {
            defer { try? FileManager.default.removeItem(at: videoOnlyURL) }
            try muxAudio(from: asset, ontoVideoAt: videoOnlyURL, outputURL: outURL)
        }

        onProgress?(VideoRenderProgress(phase: .rendering, completedFrames: pass2Count, totalFrames: totalFrames))

        // Live Photo default key: full-res obscured shutter still when sealed; else movie-res upright poster.
        let poster: CGImage
        if let shutterStill {
            let blur = timeline.blurBoxes(onFrame: 0)
            if let obscured = obscurer.obscure(shutterStill, blurring: blur, style: style, quality: .develop) {
                poster = obscured
            } else {
                poster = try uprightPoster(fromRenderMovieAt: outURL)
            }
        } else {
            poster = try uprightPoster(fromRenderMovieAt: outURL)
        }

        let faces = timeline.posterFaces(nativeSize: naturalSize, transform: transform)
        return (poster, faces, timeline)
    }

    // MARK: - Frame streaming

    /// One decoded frame plus its Pass-1/2 frame index (0-based in decode order). When Pass 1 downscales,
    /// `image` is the analysis-sized frame and boxes from recognition are already in that space — the
    /// `AnalysisRecognizer` scales them back to full-res before the analyser stores them.
    private struct FrameRef {
        let image: CGImage
        let frameIndex: Int
    }

    /// Decode every video sample as 32BGRA. When `maxLongestSide` is set, downscale before handing the
    /// frame to `body` (Pass 1). Pass 2 passes nil and keeps full resolution. Re-opens a fresh reader
    /// each call so Pass 1 and Pass 2 are independent.
    /// `governanceCheck` runs before each frame so a mid-clip thermal/memory block can abort cleanly.
    private static func streamFrames(asset: AVURLAsset, track: AVAssetTrack,
                                     maxLongestSide: CGFloat?,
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
                var sourceCI = CIImage(cvPixelBuffer: pixelBuffer)
                if let maxSide = maxLongestSide {
                    let longest = max(sourceCI.extent.width, sourceCI.extent.height)
                    if longest > maxSide {
                        let scale = maxSide / longest
                        sourceCI = sourceCI.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    }
                }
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

    private static func estimateFrameCount(asset: AVURLAsset, track: AVAssetTrack) -> Int {
        let sem = DispatchSemaphore(value: 0)
        var frames = 0
        Task {
            defer { sem.signal() }
            do {
                let duration = try await asset.load(.duration)
                let rate = try await track.load(.nominalFrameRate)
                if rate > 0, duration.isNumeric, duration.seconds > 0 {
                    frames = max(1, Int((duration.seconds * Double(rate)).rounded()))
                }
            } catch { /* leave 0 — progress shows without a denominator */ }
        }
        // Bound — never hang the worker if the async load stalls.
        _ = sem.wait(timeout: .now() + avFoundationStepTimeout)
        return frames
    }

    private static func loadFirstVideoTrack(_ asset: AVURLAsset) throws -> AVAssetTrack {
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<AVAssetTrack?, Error>!
        Task {
            do { outcome = .success(try await asset.loadTracks(withMediaType: .video).first) }
            catch { outcome = .failure(error) }
            sem.signal()
        }
        if sem.wait(timeout: .now() + avFoundationStepTimeout) == .timedOut {
            throw VideoRenderError.stepTimedOut("load video track exceeded \(Int(avFoundationStepTimeout))s")
        }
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
        if sem.wait(timeout: .now() + avFoundationStepTimeout) == .timedOut {
            throw VideoRenderError.stepTimedOut("load audio track exceeded \(Int(avFoundationStepTimeout))s")
        }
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
        let waitResult = sem.wait(timeout: .now() + muxExportTimeout)
        if waitResult == .timedOut {
            exporter.cancelExport()
            throw VideoRenderError.muxTimedOut("export exceeded \(Int(muxExportTimeout))s (preset \(preset))")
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
        if sem.wait(timeout: .now() + avFoundationStepTimeout) == .timedOut {
            throw VideoRenderError.stepTimedOut("load duration exceeded \(Int(avFoundationStepTimeout))s")
        }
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
        if sem.wait(timeout: .now() + avFoundationStepTimeout) == .timedOut {
            throw VideoRenderError.stepTimedOut("poster generation exceeded \(Int(avFoundationStepTimeout))s")
        }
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
        if sem.wait(timeout: .now() + avFoundationStepTimeout) == .timedOut {
            throw VideoRenderError.stepTimedOut("load track geometry exceeded \(Int(avFoundationStepTimeout))s")
        }
        return try outcome.get()
    }

    private static func finishWriting(_ writer: AVAssetWriter) throws {
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        if sem.wait(timeout: .now() + avFoundationStepTimeout) == .timedOut {
            writer.cancelWriting()
            throw VideoRenderError.stepTimedOut("finishWriting exceeded \(Int(avFoundationStepTimeout))s")
        }
        if writer.status != .completed {
            throw VideoRenderError.writerFailed(writer.error.map { String(describing: $0) } ?? "writer did not complete")
        }
    }
}

/// Pass-1 recognizer: runs the FAST live path on the (possibly downscaled) analysis frame, then scales
/// face boxes back to the source movie's full resolution so Pass 2 blur boxes land correctly.
/// Fail-closed: `nil` from `recognizeLive` propagates (analyser synthesises whole-frame obscure).
private struct AnalysisRecognizer: VideoFrameRecognizing {
    let engine: RecognitionEngine
    /// Full-res natural size of the movie track — boxes are scaled from analysis pixels into this space.
    let fullSize: CGSize

    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]? {
        guard let faces = engine.recognizeLive(in: image, orientation: .up, against: roster) else {
            return nil
        }
        let aw = CGFloat(image.width), ah = CGFloat(image.height)
        guard fullSize.width > 0, fullSize.height > 0, aw > 0, ah > 0 else { return faces }
        let sx = fullSize.width / aw, sy = fullSize.height / ah
        if abs(sx - 1) < 0.001, abs(sy - 1) < 0.001 { return faces }
        return faces.map { face in
            RecognizedFace(
                rect: CGRect(x: face.rect.origin.x * sx, y: face.rect.origin.y * sy,
                             width: face.rect.width * sx, height: face.rect.height * sy),
                isMatch: face.isMatch,
                personName: face.personName,
                similarity: face.similarity,
                embedFailed: face.embedFailed,
                bestPersonName: face.bestPersonName,
                bestScore: face.bestScore,
                eyesAligned: face.eyesAligned,
                personID: face.personID)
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
