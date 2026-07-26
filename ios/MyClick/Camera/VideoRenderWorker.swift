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
    private let obscurer: ImageObscuring
    /// Fresh roster at render time (PROTOCOL §8.16). Empty ⇒ obscure-all (fail-closed). Invoked on the
    /// worker queue at the start of each `renderOne`. Default `{ [] }` keeps headless tests fail-closed.
    /// Late-bound via `setRosterProvider` when the owner needs to capture `self` (same pattern as
    /// `setOnRendered`). Guarded by `lock`.
    private var _rosterProvider: @Sendable () -> [EnrolledPerson]
    /// The LIVE recognition operating point at render time (AF87 — the video safety seam). Read once at the
    /// start of each `renderOne`, exactly as the roster is, and used to build the render engine's matcher —
    /// so a capture render obscures/keeps at the SAME cut-off the still path uses (`effectiveMatchThreshold`
    /// via `ViewfinderModel.currentThreshold()`), never a stale compile-time constant. Before AF87 the video
    /// engine was built ONCE at `Matcher.defaultThreshold` and never re-sourced, so a dev override (or any
    /// future change to the operating point) never reached video and a stranger's child could be KEPT in a
    /// clip that the still path would have obscured. Default `{ Matcher.defaultThreshold }` keeps headless
    /// tests and the stream re-mask path on the canonical constant. Late-bound via `setThresholdProvider`;
    /// guarded by `lock`. This late binding is what makes the regression test's stills==video property hold.
    private var _thresholdProvider: @Sendable () -> Double
    /// Fired on a background queue AFTER the store has the render. Late-bound via `setOnRendered`.
    private var _onRendered: (@Sendable (Rendered) -> Void)?
    /// Render failures must clear a visible correction transaction; otherwise the
    /// review surface would block indefinitely with no honest recovery state.
    private var _onRenderFailed: (@Sendable (UUID, String) -> Void)?
    /// REAL render progress (X46): fires on the worker queue with the fraction complete (0…0.99) AND the
    /// current / estimated-total frame counts as the two streaming passes consume frames, so the Light Table
    /// tile can show an IN-PLACE progress bar plus a "Processing N / M frames" label driven by ACTUAL work —
    /// never a faked timer. Reserves 1.0 for the `.rendering → .undecided` flip. The frame counts count
    /// monotonically once from 1 to the estimated clip length across BOTH passes (they never reset between the
    /// analyse and render sweeps); `total == 0` when the clip's frame count can't be estimated. Late-bound via
    /// `setOnProgress`. When the clip's frame count can't be estimated the worker FAILS LOUD (an error log) and
    /// emits nothing rather than fabricate a fraction (X46: do not silently fake it).
    private var _onProgress: (@Sendable (UUID, Double, Int, Int) -> Void)?

    private let queue = DispatchQueue(label: "camera.myclick.videorender", qos: .utility)
    private let lock = NSLock()
    private var pending: [UUID] = []
    private var isRendering = false
    private var recordingInProgress = false

    private static let log = Logger(subsystem: "camera.myclick", category: "video-render")

    /// Pinned H.264 average bitrate for the obscure RE-RENDER — the bytes actually PUBLISHED to a Click. Mirrors
    /// the capture pin (`CameraSession`'s `pinnedVideoBitrate`, 10 Mbps) so the re-encoded clip honours the SAME
    /// 16 MiB §11.2.1 wire budget the capture was sized for (10 Mbps × 10 s = 12.5 MB, ~28% headroom for VBR
    /// overshoot). Without an explicit pin AVFoundation re-encodes at its default 1080p bitrate, which a
    /// motion-heavy ~10 s clip can push OVER the wire cap → `streamVideoPublicationBlocked` at publish. Keep this
    /// in lock-step with the capture pin (a future bolt-on that lifts the cap moves both).
    static let pinnedRenderVideoBitrate = 10_000_000

    /// X63 fail-loud escape: the longest a Pass-2 writer spin waits for
    /// `AVAssetWriterInput.isReadyForMoreMediaData` to flip true for a SINGLE buffer before it treats
    /// the writer as wedged and throws `VideoRenderError.writerFailed`. A healthy
    /// `expectsMediaDataInRealTime = false` writer flips ready in milliseconds per frame even under
    /// thermal load, so this many seconds of a NON-ready writer means a stalled / failed
    /// `AVAssetWriter` — the X63 symptom where the render progress bar fills partway then sticks
    /// forever with nothing thrown. Bounding the spin turns that silent hang into a loud, retryable
    /// failure (the `kick()` catch runs `_onRenderFailed` and clears the tile). Deliberately generous
    /// (fail-closed): err toward waiting a little so a genuinely slow-but-healthy encode is never
    /// killed mid-render — the win is bounded-vs-infinite, not a tight bound.
    static let writerReadyStallTimeout: TimeInterval = 10

    /// The render worker's two owned temp-file namespaces in `temporaryDirectory`, written by `renderOne`:
    ///
    ///   - `videorender-in-<id>.mov` — the DECRYPTED UNOBSCURED ORIGINAL movie (strangers' faces in clear),
    ///     staged so AVFoundation can stream it. The most sensitive temp file the app writes.
    ///   - `videorender-out-<id>.mov` — the OBSCURED render movie Pass 2 produces, before it is sealed back
    ///     into the pocket.
    ///
    /// Both are registered in `LightTablePlaybackTemp.sweptPrefixes`, the app's ONE launch reaper, which is
    /// their crash / force-quit backstop (the in-process `defer` in `renderOne` stays the primary deletion).
    /// The literal values are deliberately the namespaces the worker has ALWAYS used, so the reaper also
    /// heals files stranded by installs that predate its coverage.
    static let tempInputFilenamePrefix = "videorender-in-"
    static let tempOutputFilenamePrefix = "videorender-out-"

    /// The Pass-2 render writer's H.264 video output settings: pinned codec + even dimensions + a bounded average
    /// bitrate so the published re-render fits the §11.2.1 wire cap. Extracted so the bitrate pin is unit-testable.
    static func renderVideoOutputSettings(width: Int, height: Int) -> [String: Any] {
        [AVVideoCodecKey: AVVideoCodecType.h264,
         AVVideoWidthKey: width,
         AVVideoHeightKey: height,
         AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: pinnedRenderVideoBitrate]]
    }

    init(store: EncryptedPocketStore,
         obscurer: ImageObscuring = SegmentationObscurer(),
         rosterProvider: @escaping @Sendable () -> [EnrolledPerson] = { [] },
         thresholdProvider: @escaping @Sendable () -> Double = { Matcher.defaultThreshold },
         onRendered: (@Sendable (Rendered) -> Void)? = nil) {
        self.store = store
        self.obscurer = obscurer
        self._rosterProvider = rosterProvider
        self._thresholdProvider = thresholdProvider
        self._onRendered = onRendered
    }

    func setOnRendered(_ handler: @escaping @Sendable (Rendered) -> Void) {
        lock.lock(); _onRendered = handler; lock.unlock()
    }

    func setOnRenderFailed(_ handler: @escaping @Sendable (UUID, String) -> Void) {
        lock.lock(); _onRenderFailed = handler; lock.unlock()
    }

    func setOnProgress(_ handler: @escaping @Sendable (UUID, Double, Int, Int) -> Void) {
        lock.lock(); _onProgress = handler; lock.unlock()
    }

    /// Late-bind the roster provider (owner's closure captures `self`, unavailable at its `init`).
    func setRosterProvider(_ provider: @escaping @Sendable () -> [EnrolledPerson]) {
        lock.lock(); _rosterProvider = provider; lock.unlock()
    }

    /// Late-bind the live-threshold provider (AF87). The owner (`ViewfinderModel`) binds this to the SAME
    /// `currentThreshold()` reader the still path re-sources on every camera open, so the video render engine
    /// matches at the live operating point rather than the compile-time constant. Same late-bind pattern as
    /// `setRosterProvider`; both are read together at the top of each `renderOne`.
    func setThresholdProvider(_ provider: @escaping @Sendable () -> Double) {
        lock.lock(); _thresholdProvider = provider; lock.unlock()
    }

    #if DEBUG || MYCLICK_DEVELOPER
    /// Test-only (R1): resolve the currently-bound threshold provider — the exact value the NEXT `renderOne`
    /// would build its engine at. Lets a test drive the REAL production binding (`ViewfinderModel.bindVideoThreshold`)
    /// and assert the worker tracks the live operating point, without instantiating the whole camera model.
    func resolvedThresholdForTesting() -> Double {
        lock.lock(); defer { lock.unlock() }
        return _thresholdProvider()
    }
    #endif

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
                // Re-render after Show-anyway / loupe correction (#669): the sidecar already holds the
                // corrected Pass-1 timeline (editorialReveal, etc.). Re-running Pass 1 would wipe those
                // editorial calls. First-time `.rendering` items have no usable override → Pass 1 as usual.
                let timelineOverride: VideoTrackTimeline?
                if let tracks = try? self.store.videoTracks(for: next),
                   (try? self.store.decryptRenderVideo(next)) != nil {
                    timelineOverride = tracks
                } else {
                    timelineOverride = nil
                }
                let rendered = try self.renderOne(id: next, timelineOverride: timelineOverride)
                self.lock.lock(); let handler = self._onRendered; self.lock.unlock()
                handler?(rendered)
            } catch {
                Self.log.error("video render failed for \(next.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
                self.lock.lock(); let failureHandler = self._onRenderFailed; self.lock.unlock()
                failureHandler?(next, String(describing: error))
            }
            self.lock.lock(); self.isRendering = false; self.lock.unlock()
            self.kick()
        }
    }

    // MARK: - The render (exposed for the simulator test — synchronous, no scheduling)

    /// Render ONE `.rendering` item: Pass 1 timeline → Pass 2 obscured movie + poster → seal.
    /// Optional `timelineOverride` skips Pass 1 (re-render after Show-anyway / correction — #669).
    @discardableResult
    func renderOne(id: UUID, timelineOverride: VideoTrackTimeline? = nil) throws -> Rendered {
        let movie = try store.decryptOriginalVideo(id)
        lock.lock()
        let roster = _rosterProvider()
        let threshold = _thresholdProvider()
        let progress = _onProgress
        lock.unlock()
        // Build the render engine at the LIVE operating point (AF87 video safety fix). Constructing the
        // pipeline is cheap — the MobileFaceNet model is a lazily-loaded singleton, so this only sets the
        // matcher's threshold value (no model reload) — the same reasoning the still path's `buildPipelines`
        // relies on. This is the seam that keeps video's cut-off equal to the still path's; both resolve
        // `effectiveMatchThreshold`, so a stranger the still path would obscure is never KEPT in a clip.
        let engine = RecognitionEngine(pipeline: DefaultRecognitionPipeline(threshold: threshold))
        // Bind the per-frame progress (fraction + current/total frame counts) to THIS id so the Light Table
        // tile's in-place bar and "Processing N / M frames" label track real work.
        let onFrameProgress: ((Double, Int, Int) -> Void)? = progress.map { handler in
            { fraction, current, total in handler(id, fraction, current, total) }
        }

        // The DECRYPTED UNOBSCURED ORIGINAL is staged on disk (protected + backup-excluded) so AVFoundation
        // can stream it; the obscured output lands beside it. The `defer` below is the primary deletion, but
        // a jetsam / force-quit mid-render outlives any in-process `defer` — the crash backstop is the launch
        // reaper: both prefixes are registered in `LightTablePlaybackTemp.sweptPrefixes` (see the prefix
        // constants above), so a stranded cleartext original never survives past the next launch.
        let tmpDir = FileManager.default.temporaryDirectory
        let inURL = tmpDir.appendingPathComponent("\(Self.tempInputFilenamePrefix)\(id).mov")
        let outURL = tmpDir.appendingPathComponent("\(Self.tempOutputFilenamePrefix)\(id).mov")
        try FileProtection.writeProtected(movie, to: inURL)
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }

        // Live Photo (#669): prefer the full-res obscured shutter still as the default key/poster when sealed.
        let shutterStill = (try? store.decryptLivePhotoShutterStill(id)) ?? nil

        // Resolve the obscure STYLE ONCE here (UI2S-3), exactly as the still path reads `captureStyle` a single
        // time: the same value drives the render's stranger-mask fill AND the `styleToken` sealed into the pocket
        // record, so the two can never disagree even across a mid-render Settings flip. Without persisting it the
        // record's `styleToken` stayed nil and provenance mislabelled the clip as "Blur (legacy)", and a later
        // re-obscure resolved the CURRENT dial rather than the style this render used.
        let style = AppSettings.storedObscureStyle()

        let (poster, faces, timeline) = try Self.renderMovie(
            at: inURL, to: outURL,
            engine: engine, obscurer: obscurer, roster: roster,
            style: style,
            timelineOverride: timelineOverride,
            shutterStill: shutterStill,
            onProgress: onFrameProgress)
        let renderData = try Data(contentsOf: outURL)
        try store.setVideoRender(id: id, renderMovie: renderData, posterRender: poster,
                                 faces: faces, videoTracks: timeline, styleToken: style.token)
        return Rendered(id: id, poster: poster, faces: faces, timeline: timeline)
    }

    // MARK: - Two streaming passes

    /// Pass 1 (analyse) then Pass 2 (render). Peak memory stays flat at one frame.
    /// Audio is copied through unchanged (PROTOCOL §8.18 — faces only, not voices).
    /// `shutterStill` (Live Photo): when present, obscured as the full-res default key/poster.
    /// Shared by the capture worker and Stream recipient re-mask (`VideoStreamSharedCopy`). A
    /// `timelineOverride` skips Pass 1 so publish can tighten consent without re-running recognition.
    /// `style` is the obscure STYLE the render's stranger masks are filled with — the exact look this render
    /// develops in. It defaults to the live dial (`AppSettings.storedObscureStyle()`) so the stream re-mask
    /// path and headless tests read the current preference, but `renderOne` resolves it ONCE and passes it in
    /// explicitly so the pixels it obscures with and the `styleToken` it persists to the pocket record can never
    /// disagree — the same "read once" guarantee the still path documents at `ViewfinderModel.persistCapture`.
    /// Before UI2S-3 this was read internally with no way for the caller to learn which style was used, so the
    /// video record's `styleToken` stayed nil and provenance mislabelled every clip as "Blur (legacy)".
    static func renderMovie(at inURL: URL, to outURL: URL,
                            engine: RecognitionEngine, obscurer: ImageObscuring,
                            roster: [EnrolledPerson],
                            style: ObscureStyle = AppSettings.storedObscureStyle(),
                            timelineOverride: VideoTrackTimeline? = nil,
                            shutterStill: CGImage? = nil,
                            onProgress: ((Double, Int, Int) -> Void)? = nil) throws -> (CGImage, [FaceRecord], VideoTrackTimeline) {
        // TEMP diagnostic (X63) — per-pass timing accumulators; remove with appendVideoRenderDiag after measuring.
        let _diagT0 = CFAbsoluteTimeGetCurrent()
        var _diagP1Recognize = 0.0, _diagP1Frames = 0, _diagP1Wall = 0.0
        var _diagP2Obscure = 0.0, _diagP2Write = 0.0, _diagP2Frames = 0, _diagP2Wall = 0.0
        var _diagFinishWall = 0.0
        let asset = AVURLAsset(url: inURL)
        let track = try loadFirstVideoTrack(asset)
        let (naturalSize, transform) = try loadTrackGeometry(track)

        // X46 — REAL render progress. Estimate the clip's frame count (duration × nominal fps) so the two
        // streaming passes can report an honest fraction complete. When Pass 1 runs the render is two full
        // sweeps of the clip, so each pass carries HALF the bar; a `timelineOverride` skips Pass 1 so Pass 2
        // owns the whole bar. FAIL LOUD if the count can't be estimated (a degenerate clip): log it and emit
        // nothing rather than fabricate a fraction (X46: do not silently fake it).
        let estimatedFrames = (try? loadEstimatedFrameCount(asset: asset, track: track)) ?? 0
        let hasPass1 = (timelineOverride == nil)
        if onProgress != nil, estimatedFrames <= 0 {
            log.error("video render progress unavailable: could not estimate the clip's frame count")
        }
        func emitProgress(pass: Int, frameIndex: Int) {
            guard let onProgress, estimatedFrames > 0 else { return }
            let within = min(1.0, Double(frameIndex + 1) / Double(estimatedFrames))
            let overall = hasPass1 ? (pass == 1 ? within * 0.5 : 0.5 + within * 0.5) : within
            // Frame counts for the tile's "Processing N / M frames" label. Total is the estimated clip length;
            // current maps the OVERALL (both-pass) progress onto it, so the number tracks the bar exactly and
            // counts monotonically once from 1 to M across analyse+render — it never resets between the passes.
            let currentFrame = min(estimatedFrames, max(0, Int((overall * Double(estimatedFrames)).rounded())))
            onProgress(min(0.99, max(0, overall)), currentFrame, estimatedFrames)   // reserve 1.0 for the .rendering → .undecided flip
        }

        // --- Pass 1: analyse, track, decide (or reuse a loupe-corrected timeline) ---
        let _diagAfterLoad = CFAbsoluteTimeGetCurrent()   // TEMP diagnostic (X63): async-load boundary
        let timeline: VideoTrackTimeline
        if let timelineOverride {
            timeline = timelineOverride
        } else {
            var analyser = VideoTrackAnalyser(engine: engine)
            let _p1s = CFAbsoluteTimeGetCurrent()
            try streamFrames(asset: asset, track: track) { frame, _ in
                let _r0 = CFAbsoluteTimeGetCurrent()
                analyser.ingest(frame: frame.image, roster: roster)
                _diagP1Recognize += CFAbsoluteTimeGetCurrent() - _r0
                _diagP1Frames += 1
                emitProgress(pass: 1, frameIndex: frame.frameIndex)
            }
            _diagP1Wall = CFAbsoluteTimeGetCurrent() - _p1s
            timeline = analyser.finalize()
        }

        // --- Pass 2: apply verdicts, write obscured movie (+ audio passthrough) ---
        let width = max(2, Int(naturalSize.width.rounded()) & ~1)
        let height = max(2, Int(naturalSize.height.rounded()) & ~1)

        if FileManager.default.fileExists(atPath: outURL.path) { try FileManager.default.removeItem(at: outURL) }
        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mov)
        let writerInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: Self.renderVideoOutputSettings(width: width, height: height))
        writerInput.expectsMediaDataInRealTime = false
        writerInput.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: width,
                                          kCVPixelBufferHeightKey as String: height])
        guard writer.canAdd(writerInput) else { throw VideoRenderError.writerFailed("cannot add video input") }
        writer.add(writerInput)

        // Audio pass-through (PROTOCOL §8.18): copy the source audio track unchanged when present.
        let audioTrack = try? loadFirstAudioTrack(asset)
        var audioReaderOut: AVAssetReaderTrackOutput?
        var audioWriterIn: AVAssetWriterInput?
        if let audioTrack {
            let inp = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
            inp.expectsMediaDataInRealTime = false
            // FAIL LOUD, like the video input two lines up. A refusal used to lose the original's sound with no log
            // and no throw, so a mic-on clip would come back from the render silently mute — and §8.18 promises the
            // render inherits the original's audio UNCHANGED. If it cannot, that is an error, not a downgrade.
            guard writer.canAdd(inp) else { throw VideoRenderError.writerFailed("cannot add audio input") }
            writer.add(inp)
            audioWriterIn = inp
        }

        guard writer.startWriting() else {
            throw VideoRenderError.writerFailed(writer.error.map { String(describing: $0) } ?? "startWriting returned false")
        }
        writer.startSession(atSourceTime: .zero)

        // `style` is now supplied by the caller (default: the live dial) so the token persisted alongside the
        // render matches the fill actually rendered here (UI2S-3).
        var wroteAny = false
        let _p2s = CFAbsoluteTimeGetCurrent()
        try streamFrames(asset: asset, track: track) { frame, pts in
            let _o0 = CFAbsoluteTimeGetCurrent()
            let blur = timeline.blurBoxes(onFrame: frame.frameIndex)
            let obscured = obscurer.obscure(frame.image, blurring: blur, style: style, quality: .develop)
                ?? frame.image
            _diagP2Obscure += CFAbsoluteTimeGetCurrent() - _o0   // TEMP diagnostic (X63)

            let _w0 = CFAbsoluteTimeGetCurrent()
            // X63 fail-loud escape — a stalled/failed AVAssetWriter leaves isReadyForMoreMediaData
            // false forever, sticking the progress bar with nothing thrown. Bound the wait: throw on
            // an explicit writer failure, or after writerReadyStallTimeout of a NON-ready writer, so
            // the kick() catch runs _onRenderFailed and clears the tile (loud Retry, not silent hang).
            let _readyWaitStart = CFAbsoluteTimeGetCurrent()
            while !writerInput.isReadyForMoreMediaData {
                if writer.status == .failed {
                    throw VideoRenderError.writerFailed(
                        writer.error.map { String(describing: $0) } ?? "video writer failed while awaiting readiness")
                }
                if CFAbsoluteTimeGetCurrent() - _readyWaitStart > Self.writerReadyStallTimeout {
                    let underlying = writer.error.map { " error=\(String(describing: $0))" } ?? ""
                    throw VideoRenderError.writerFailed(
                        "video writer stalled: not ready for more media for \(Int(Self.writerReadyStallTimeout))s (status=\(writer.status.rawValue))\(underlying)")
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
            guard let pool = adaptor.pixelBufferPool else { return }
            var outPB: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPB) == kCVReturnSuccess,
                  let outBuffer = outPB else { return }
            sharedObscurerContext.render(CIImage(cgImage: obscured), to: outBuffer)
            adaptor.append(outBuffer, withPresentationTime: pts)
            wroteAny = true
            sharedObscurerContext.clearCaches()
            _diagP2Write += CFAbsoluteTimeGetCurrent() - _w0   // TEMP diagnostic (X63): CI render + writer append + clearCaches
            _diagP2Frames += 1
            emitProgress(pass: 2, frameIndex: frame.frameIndex)
        }
        _diagP2Wall = CFAbsoluteTimeGetCurrent() - _p2s
        writerInput.markAsFinished()

        // Copy audio samples after video (separate reader — Pass 2 video already consumed its reader).
        if let audioTrack, let audioWriterIn {
            let audioReader = try AVAssetReader(asset: asset)
            let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            out.alwaysCopiesSampleData = false
            guard audioReader.canAdd(out) else { throw VideoRenderError.readerFailed("cannot add audio output") }
            audioReader.add(out)
            guard audioReader.startReading() else {
                throw VideoRenderError.readerFailed(audioReader.error.map { String(describing: $0) } ?? "audio startReading failed")
            }
            while let sample = out.copyNextSampleBuffer() {
                // X63 fail-loud escape (audio twin of the video spin above): same bounded wait so a
                // wedged writer during audio pass-through fails loud instead of spinning forever.
                let _audioReadyWaitStart = CFAbsoluteTimeGetCurrent()
                while !audioWriterIn.isReadyForMoreMediaData {
                    if writer.status == .failed {
                        throw VideoRenderError.writerFailed(
                            writer.error.map { String(describing: $0) } ?? "audio writer failed while awaiting readiness")
                    }
                    if CFAbsoluteTimeGetCurrent() - _audioReadyWaitStart > Self.writerReadyStallTimeout {
                        let underlying = writer.error.map { " error=\(String(describing: $0))" } ?? ""
                        throw VideoRenderError.writerFailed(
                            "audio writer stalled: not ready for more media for \(Int(Self.writerReadyStallTimeout))s (status=\(writer.status.rawValue))\(underlying)")
                    }
                    Thread.sleep(forTimeInterval: 0.002)
                }
                // The VIDEO path throws on this identical condition; discarding the result here let a rejected
                // sample silently TRUNCATE the render's sound — the clip came back with its audio stopping
                // part-way and nothing said so.
                guard audioWriterIn.append(sample) else {
                    throw VideoRenderError.writerFailed(
                        "audio writer rejected a sample: \(writer.error.map { String(describing: $0) } ?? "unknown")")
                }
            }
            audioWriterIn.markAsFinished()
            audioReaderOut = out
        }
        _ = audioReaderOut

        let _fs = CFAbsoluteTimeGetCurrent()
        try finishWriting(writer)
        _diagFinishWall = CFAbsoluteTimeGetCurrent() - _fs
        guard wroteAny else { throw VideoRenderError.noFramesProduced }

        // TEMP diagnostic (X63): one line per render to <AppSupport>/videorender-diag.txt (pull via devicectl copy).
        Self.appendVideoRenderDiag(
            estimatedFrames: estimatedFrames, hasPass1: hasPass1,
            loadWall: _diagAfterLoad - _diagT0,
            p1Wall: _diagP1Wall, p1Recognize: _diagP1Recognize, p1Frames: _diagP1Frames,
            p2Wall: _diagP2Wall, p2Obscure: _diagP2Obscure, p2Write: _diagP2Write, p2Frames: _diagP2Frames,
            finishWall: _diagFinishWall, totalWall: CFAbsoluteTimeGetCurrent() - _diagT0)

        // Live Photo default key: full-res obscured shutter still when sealed; else movie-res upright poster.
        //
        // TWO PIXEL SPACES, MEASURED — NEVER ASSUMED EQUAL (the same rule `LightTableInspectEditor.displayFaces`
        // states for the marker projection, and the poster path now shares its mapping). The timeline's boxes are
        // in the movie's NATIVE space; the shutter still is an ALREADY-UPRIGHT, full-res image in its own pixel
        // space. Two corrections, in order:
        //   1. native -> the movie's upright DISPLAY space (`blurBoxes(onFrame:nativeSize:transform:)`) — without
        //      it the boxes are 90 degrees out on every portrait clip, because Pass 2 leaves the rotation to
        //      `writerInput.transform` while the poster carries it in its pixels;
        //   2. movie display extent -> the poster's own extent, both MEASURED. For a plain video these coincide;
        //      for a Live Photo they genuinely diverge (full-res sensor still vs movie-res clip) — and since the
        //      still became the real `AVCapturePhotoOutput` frame rather than a preview-sized copy of the movie's
        //      own lane, that divergence is now the ORDINARY case, which is what this scale was written for.
        // No mirror component belongs here — and it is no longer "corrected upstream", it does not arise: the
        // still comes off the photo output stamped with `CameraSession.captureUprightOrientation()`, the same
        // un-mirrored function the movie's `recordingTransform` consumes, so both lanes share a handedness at
        // source (`ViewfinderModel.captureLivePhoto`).
        //
        // SHAPE, NOT ONLY SIZE — the fail-closed guard. A per-axis scale carries boxes correctly only while the
        // two extents describe the SAME framing. Different aspect ratios mean different fields of view (one is
        // cropped or padded relative to the other) and then NO scale is right — the blur would sit
        // plausibly-but-wrongly on the poster, which is the exact failure mode this whole path guards against.
        // Both lanes run off the `.photo` session preset and so should agree at 4:3, but "should" is not a
        // guarantee across devices and formats, so we MEASURE rather than trust.
        let poster: CGImage
        let faces: [FaceRecord]
        let movieExtent = VideoTrackTimeline.displaySize(nativeSize: naturalSize, transform: transform)
        let movieFaces = timeline.posterFaces(nativeSize: naturalSize, transform: transform)
        if let shutterStill, movieExtent.width > 0, movieExtent.height > 0,
           Self.posterFramingMatches(stillWidth: shutterStill.width, stillHeight: shutterStill.height,
                                     movieExtent: movieExtent) {
            let toPoster = CGAffineTransform(scaleX: CGFloat(shutterStill.width) / movieExtent.width,
                                             y: CGFloat(shutterStill.height) / movieExtent.height)
            let blur = timeline.blurBoxes(onFrame: 0, nativeSize: naturalSize, transform: transform)
                .map { $0.applying(toPoster) }
            if let obscured = obscurer.obscure(shutterStill, blurring: blur, style: style, quality: .develop) {
                poster = obscured
                // THE FACE SET MUST LIVE IN THE POSTER'S PIXEL SPACE — the same `toPoster` the blur path just
                // applied. Before this, blur was scaled onto the full-res shutter still but `faces` stayed in
                // movie extent: loupe markers at rest (and after Reset / Make Key Photo dropped the scrub
                // surface) projected movie-space boxes through full-res `displayedImageSize` and piled into
                // the top-left (AN-T4 Step 5 / OCD1 family). Timeline scrubbing masked it by re-scaling each
                // tick; the still path could not.
                faces = movieFaces.map { record in
                    var scaled = record
                    scaled.rect = record.rect.applying(toPoster)
                    return scaled
                }
            } else {
                poster = try uprightPoster(fromRenderMovieAt: outURL)
                faces = movieFaces
            }
        } else {
            // No still, degenerate movie geometry, or a still whose framing does not match the movie's. In every
            // case FAIL-CLOSED: take the poster from the already-obscured render movie rather than obscure the
            // still with boxes we cannot place. Poster and movieFaces then share movie extent — no scale.
            if let shutterStill, movieExtent.width > 0, movieExtent.height > 0 {
                os_log("live photo: the shutter still (%{public}dx%{public}d) does not share the movie's framing (%{public}.0fx%{public}.0f) — falling back to a movie-derived poster rather than placing blur by an unsound scale",
                       log: .default, type: .error,
                       shutterStill.width, shutterStill.height, movieExtent.width, movieExtent.height)
            }
            poster = try uprightPoster(fromRenderMovieAt: outURL)
            faces = movieFaces
        }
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

    /// Optional audio track for pass-through (PROTOCOL §8.18). Nil when the source has no audio.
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

    /// Do the full-res shutter still and the movie's upright display extent describe the SAME framing?
    ///
    /// The poster path maps the movie timeline's blur boxes onto the still with a pure per-axis scale. That is
    /// sound only when the two images show the same field of view at different resolutions — which is what the
    /// `.photo` session preset is expected to give (both lanes 4:3). If the aspect ratios disagree, one image is
    /// cropped or padded relative to the other, no scale can place the boxes, and the caller must fall back to
    /// the movie-derived poster instead of baking blur in the wrong place.
    ///
    /// The tolerance is deliberately tight but not zero: integer pixel dimensions round (e.g. 1440x1080 against
    /// 4032x3024 differ in the ratio by ~1e-16, but a 1920x1440 against a 4032x3023 would differ by ~3e-4), so a
    /// hard equality would fail-closed on ordinary rounding. 1% is far below any real framing difference (the
    /// 4:3-vs-16:9 case this exists to catch is 33% out) and far above rounding.
    static func posterFramingMatches(stillWidth: Int, stillHeight: Int, movieExtent: CGSize) -> Bool {
        guard stillWidth > 0, stillHeight > 0, movieExtent.width > 0, movieExtent.height > 0 else { return false }
        let stillAspect = CGFloat(stillWidth) / CGFloat(stillHeight)
        let movieAspect = movieExtent.width / movieExtent.height
        return abs(stillAspect - movieAspect) <= 0.01 * movieAspect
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

    /// Estimate the clip's total frame count (duration × nominal frame rate) for the X46 render-progress bar.
    /// An estimate is fine — the fraction is clamped per pass, and the bar reserves 1.0 for the completion flip,
    /// so a slightly-off count never overshoots or sticks. Returns 0 when neither is available (fail-loud caller).
    private static func loadEstimatedFrameCount(asset: AVURLAsset, track: AVAssetTrack) throws -> Int {
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<Int, Error>!
        Task {
            do {
                let duration = try await asset.load(.duration)
                let fps = try await track.load(.nominalFrameRate)
                let seconds = CMTimeGetSeconds(duration)
                let count = (seconds.isFinite && seconds > 0 && fps > 0) ? Int((seconds * Double(fps)).rounded()) : 0
                outcome = .success(max(0, count))
            } catch { outcome = .failure(error) }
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

    // TEMP diagnostic (X63) — REMOVE after measuring. Appends one line per video render to
    // <ApplicationSupport>/videorender-diag.txt so per-pass timings can be pulled off-device (no root):
    //   xcrun devicectl device copy from --device <id> --domain-type appDataContainer \
    //     --domain-identifier camera.myclick.ios.dev \
    //     --source "Library/Application Support/videorender-diag.txt" --destination <local>
    private static func appendVideoRenderDiag(estimatedFrames: Int, hasPass1: Bool,
                                              loadWall: Double,
                                              p1Wall: Double, p1Recognize: Double, p1Frames: Int,
                                              p2Wall: Double, p2Obscure: Double, p2Write: Double, p2Frames: Int,
                                              finishWall: Double, totalWall: Double) {
        func ms(_ s: Double) -> String { String(format: "%.0f", s * 1000) }
        func per(_ s: Double, _ n: Int) -> String { n > 0 ? String(format: "%.1f", s * 1000 / Double(n)) : "-" }
        let line = "estFrames=\(estimatedFrames) hasPass1=\(hasPass1) total=\(ms(totalWall))ms load=\(ms(loadWall))ms "
            + "P1[wall=\(ms(p1Wall)) recog=\(ms(p1Recognize)) frames=\(p1Frames) recogPerFrame=\(per(p1Recognize, p1Frames))ms] "
            + "P2[wall=\(ms(p2Wall)) obscure=\(ms(p2Obscure)) write=\(ms(p2Write)) frames=\(p2Frames) obscurePerFrame=\(per(p2Obscure, p2Frames))ms] "
            + "finish=\(ms(finishWall))ms\n"
        log.error("videorender-diag: \(line, privacy: .public)")
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("videorender-diag.txt")
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            if let data = line.data(using: .utf8) { try? handle.write(contentsOf: data) }
        } else {
            try? line.data(using: .utf8)?.write(to: url)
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
