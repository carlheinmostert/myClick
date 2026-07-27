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
        /// Pass 2 could not obtain a destination pixel buffer for a frame. Its own case rather than a
        /// `writerFailed`, because the writer is fine and the pool is not — and because the two `guard`s that
        /// raise it used to `return`, DROPPING the frame with no log and no throw. A render that silently
        /// skipped frames still sealed and still developed; it just came out shorter than what was shot.
        case pixelBufferUnavailable(String)
        var description: String {
            switch self {
            case .noVideoTrack:        return "no video track in the sealed movie"
            case .readerFailed(let s): return "AVAssetReader failed: \(s)"
            case .writerFailed(let s): return "AVAssetWriter failed: \(s)"
            case .noFramesProduced:    return "the movie produced no frames"
            case .pixelBufferUnavailable(let s): return "no render pixel buffer: \(s)"
            }
        }
    }

    /// The X63 per-render measurement, carried as ONE object so it can be written out from a `defer` — which is
    /// the whole point of it existing as a type. It used to be a handful of `var _diag…` locals appended AFTER
    /// `finishWriting` succeeded, so a render that FAILED left no line at all: the one case anybody actually
    /// needed the file for was the one case it did not describe. `error` carries the thrown description, so the
    /// next device run documents its own failure into a file that can be pulled off the phone.
    final class RenderDiag {
        let t0 = CFAbsoluteTimeGetCurrent()
        var estimatedFrames = 0
        var hasPass1 = false
        var loadWall = 0.0
        var p1Wall = 0.0, p1Recognize = 0.0, p1Frames = 0
        var p2Wall = 0.0, p2Obscure = 0.0, p2Write = 0.0, p2Frames = 0
        var audioSamples = 0
        var finishWall = 0.0
        /// Non-nil when the render threw. Written to the diag line so a failure is self-evidencing.
        var error: String?

        // --- A12 audio-interleave forensics (instrumentation only; no behaviour hangs off any of these) ---
        //
        // WHY THESE EXIST. Build 2229 stalled a mic-on render with Pass 2 having placed 109 of 131 video frames
        // but only NINE audio samples into a ~4.4 s clip that should carry on the order of 200 AAC samples. The
        // ready-wait pump is called with `.positiveInfinity`, so no PTS ceiling can be holding it back, which
        // leaves exactly one shape: the AUDIO input was ALSO refusing (the `isReadyForMoreMediaData` guard in
        // `pumpAudio` returning), so both inputs were non-ready at the same instant. One candidate explanation is
        // a timestamp-origin mismatch — the writer session opens at `.zero` while samples carry their SOURCE
        // presentation timestamps, so an audio track that does not share the video track's origin (an edit list,
        // or a capture-side rebase that only reached video) would leave the writer holding audio it cannot place.
        // Two earlier rounds of reasoning about this writer were confidently wrong, so these fields MEASURE it
        // instead of arguing it. Each is written at most once per render, or bumped by an integer add — no string
        // building and no logging on the per-frame or per-sample paths.

        /// Source VIDEO track time range + timescale, read once at load. Half of the origin test.
        var videoTimeRange: CMTimeRange?
        var videoTimeScale: CMTimeScale?
        /// Source AUDIO track time range + timescale. Both stay nil when the sealed original has no audio track,
        /// which the diag line renders as `none` — a mute clip and a failed read must not look alike.
        var audioTimeRange: CMTimeRange?
        var audioTimeScale: CMTimeScale?
        /// The audio writer input's RESOLVED output settings (`passthrough` when nil) and whether `canAdd`
        /// accepted it. Recorded once, where the input is created, so the line states what was actually asked of
        /// the writer rather than what the source reads like it asks.
        var audioConfig: String?
        var audioCanAdd: Bool?
        /// PTS of the FIRST and LAST audio sample actually APPENDED. Against `videoTimeRange` / `audioTimeRange`
        /// these say whether the samples that DID land sat where the writer expected them.
        var firstAudioPTS: CMTime?
        var lastAudioPTS: CMTime?
        /// PTS of the sample the one-sample lookahead is HOLDING but has not placed. Overwritten as the lookahead
        /// advances, cleared on a successful append, and re-read authoritatively at the stall throw — so on a
        /// failure it names the sample that never landed, and reads `none` when nothing was held.
        var pendingAudioPTS: CMTime?
        /// How many times `pumpAudio` returned EARLY specifically because `audioWriterIn.isReadyForMoreMediaData`
        /// was false. THIS IS THE CRUX NUMBER. Large ⇒ the audio input is genuinely refusing while the video
        /// input waits on it, and both inputs really are non-ready together. Zero ⇒ the pump is leaving for some
        /// other reason entirely and the timestamp-origin hypothesis is dead — look at the PTS ceiling and the
        /// reader instead.
        var audioNotReadyReturns = 0
        /// The state of the world at the instant the Pass-2 video ready-wait gave up. All captured at the throw,
        /// which is why a composite here costs nothing per frame. Nil ⇒ no stall (the render ended some other way).
        var stallFrameIndex: Int?
        var stallVideoPTS: CMTime?
        var stallAudioReady: Bool?
        var stallAudioFinished: Bool?
        var stallWriterStatus: Int?
        var stallAudioSamples: Int?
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
        // MEASURE ON BOTH PATHS. The diagnostic line is written from a `defer`, so a render that THROWS leaves a
        // line describing the failure instead of leaving nothing — the file exists to explain the bad renders,
        // and until this it only ever recorded the good ones.
        let diag = RenderDiag()
        defer { appendVideoRenderDiag(diag) }
        do {
            return try renderMovieMeasured(at: inURL, to: outURL,
                                           engine: engine, obscurer: obscurer, roster: roster,
                                           style: style, timelineOverride: timelineOverride,
                                           shutterStill: shutterStill, onProgress: onProgress, diag: diag)
        } catch {
            diag.error = String(describing: error)
            throw error
        }
    }

    /// The render itself. Split out from `renderMovie` only so the diagnostic `defer` above can wrap it and see
    /// the thrown error; everything about the two passes lives here.
    private static func renderMovieMeasured(at inURL: URL, to outURL: URL,
                                            engine: RecognitionEngine, obscurer: ImageObscuring,
                                            roster: [EnrolledPerson],
                                            style: ObscureStyle,
                                            timelineOverride: VideoTrackTimeline?,
                                            shutterStill: CGImage?,
                                            onProgress: ((Double, Int, Int) -> Void)?,
                                            diag: RenderDiag) throws -> (CGImage, [FaceRecord], VideoTrackTimeline) {
        let asset = AVURLAsset(url: inURL)
        let track = try loadFirstVideoTrack(asset)
        let (naturalSize, transform) = try loadTrackGeometry(track)

        // The origin test, half one (A12 instrumentation). Pass 2 opens the writer session at `.zero` while every
        // sample it is fed carries its SOURCE track's own presentation timestamp, so the two tracks' time ranges
        // are the thing that decides whether that is coherent. Read here, at load, because a render that throws
        // mid-Pass-2 must still leave both ranges in the diag line. NON-THROWING on purpose: a measurement is
        // never allowed to become a new way for a render to fail (an unreadable range prints `none`).
        if let (range, scale) = loadTrackTiming(track) {
            diag.videoTimeRange = range
            diag.videoTimeScale = scale
        }

        // X46 — REAL render progress. Estimate the clip's frame count (duration × nominal fps) so the two
        // streaming passes can report an honest fraction complete. When Pass 1 runs the render is two full
        // sweeps of the clip, so each pass carries HALF the bar; a `timelineOverride` skips Pass 1 so Pass 2
        // owns the whole bar. FAIL LOUD if the count can't be estimated (a degenerate clip): log it and emit
        // nothing rather than fabricate a fraction (X46: do not silently fake it).
        let estimatedFrames = (try? loadEstimatedFrameCount(asset: asset, track: track)) ?? 0
        let hasPass1 = (timelineOverride == nil)
        diag.estimatedFrames = estimatedFrames
        diag.hasPass1 = hasPass1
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
        diag.loadWall = CFAbsoluteTimeGetCurrent() - diag.t0   // X63: async-load boundary
        let timeline: VideoTrackTimeline
        if let timelineOverride {
            timeline = timelineOverride
        } else {
            var analyser = VideoTrackAnalyser(engine: engine)
            let _p1s = CFAbsoluteTimeGetCurrent()
            try streamFrames(asset: asset, track: track) { frame, _ in
                let _r0 = CFAbsoluteTimeGetCurrent()
                analyser.ingest(frame: frame.image, roster: roster)
                diag.p1Recognize += CFAbsoluteTimeGetCurrent() - _r0
                diag.p1Frames += 1
                emitProgress(pass: 1, frameIndex: frame.frameIndex)
            }
            diag.p1Wall = CFAbsoluteTimeGetCurrent() - _p1s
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
        var audioWriterIn: AVAssetWriterInput?
        if let audioTrack {
            // The origin test, half two (A12 instrumentation). Captured HERE rather than beside the video read
            // because this is the first point the audio track is resolved at all, and moving that resolution
            // earlier would be an ordering change — this round measures, it does not rearrange.
            if let (range, scale) = loadTrackTiming(audioTrack) {
                diag.audioTimeRange = range
                diag.audioTimeScale = scale
            }
            let inp = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
            inp.expectsMediaDataInRealTime = false
            // Record what was actually asked of the writer: the RESOLVED settings (nil ⇒ passthrough, no re-encode)
            // and whether the writer accepted the input. The source reads as "passthrough" but the diag line
            // should state it from the object, so a future settings change cannot silently outdate the reading.
            diag.audioConfig = inp.outputSettings
                .map { String(describing: $0).replacingOccurrences(of: " ", with: "") }   // keep the line token-safe
                ?? "passthrough"
            // FAIL LOUD, like the video input two lines up. A refusal used to lose the original's sound with no log
            // and no throw, so a mic-on clip would come back from the render silently mute — and §8.18 promises the
            // render inherits the original's audio UNCHANGED. If it cannot, that is an error, not a downgrade.
            // The result is stashed before the guard so the diag line carries it on BOTH paths.
            let audioCanAdd = writer.canAdd(inp)
            diag.audioCanAdd = audioCanAdd
            guard audioCanAdd else { throw VideoRenderError.writerFailed("cannot add audio input") }
            writer.add(inp)
            audioWriterIn = inp
        }

        guard writer.startWriting() else {
            throw VideoRenderError.writerFailed(writer.error.map { String(describing: $0) } ?? "startWriting returned false")
        }
        writer.startSession(atSourceTime: .zero)

        // THE AUDIO READER IS OPENED HERE — BEFORE the Pass-2 video loop, not after it (A12).
        //
        // THE SCAR: Pass 2 used to add the audio input, write EVERY video frame, `markAsFinished()` the video
        // input, and only THEN open a reader and drain the audio. `AVAssetWriter` muxes by presentation time and
        // will not let one input run far ahead of a sibling that has been neither fed nor finished, so partway
        // through a mic-on clip the video input's `isReadyForMoreMediaData` went false and STAYED false: the only
        // thing that could have released it was audio the loop would not reach until the loop ended. The X63
        // bounded spin then threw ten seconds later, every time, and no mic-on clip ever left `.rendering`.
        // Before workline AN4 no clip carried sound, the second input was never created, and this could not fire.
        //
        // THE FIX IS INTERLEAVING, in ONE pass: the video loop drains audio up to the current video PTS before
        // each frame AND inside the ready-wait, so each input's progress feeds the other's. Neither side ever
        // SPINS on the other — the audio pump returns the moment the audio input is not ready and lets video
        // advance, and the video spin makes progress on audio while it waits. That is what makes the deadlock
        // structurally impossible rather than merely unlikely.
        //
        // TWO READERS, deliberately — one video, one audio, each with a SINGLE output. One reader with two
        // outputs (what `LivePhotoPairing` does) can stall inside `copyNextSampleBuffer()` itself when a sibling
        // output goes undrained, and that call sits OUTSIDE any bounded spin. Two single-output readers make
        // reader-side cross-starvation impossible by construction, and leave the shared `streamFrames` helper —
        // which Pass 1 uses and which must never touch audio — untouched. The second reader was never the bug.
        var audioOut: AVAssetReaderTrackOutput?
        var audioReader: AVAssetReader?
        if let audioTrack, audioWriterIn != nil {
            let reader = try AVAssetReader(asset: asset)
            let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)   // passthrough, no re-encode
            out.alwaysCopiesSampleData = false
            guard reader.canAdd(out) else { throw VideoRenderError.readerFailed("cannot add audio output") }
            reader.add(out)
            guard reader.startReading() else {
                throw VideoRenderError.readerFailed(reader.error.map { String(describing: $0) } ?? "audio startReading failed")
            }
            audioOut = out
            audioReader = reader
        }
        // A mid-stream throw used to leave this reader alive and reading. Cancel it on EVERY exit.
        defer { audioReader?.cancelReading() }

        // ONE-SAMPLE LOOKAHEAD. `copyNextSampleBuffer()` cannot peek — reading a sample consumes it — and the
        // pump has to compare a sample's PTS against the video's before deciding to write it. So the sample the
        // pump is holding but has not placed yet lives here between iterations.
        var pendingAudio: CMSampleBuffer?
        /// The ONE flag that guarantees `markAsFinished()` is called at most once on the audio input. There are
        /// now TWO places that can finish it — the pump, when the reader runs dry mid-clip (the normal case, since
        /// audio and video end together and audio usually exhausts a hair first), and the post-loop flush, when
        /// the video ended first — and calling `markAsFinished()` twice on one input is a crash, not an error.
        /// Control flow is not allowed to be the guarantee here; this bool is.
        var audioFinished = false

        /// Finish the audio input exactly once.
        func finishAudioInput() {
            guard !audioFinished, let audioWriterIn else { return }
            audioWriterIn.markAsFinished()
            audioFinished = true
        }

        /// Drain audio up to `limit`, then return.
        ///
        /// RETURNS RATHER THAN SPINS when the audio input is not ready — that is the load-bearing half. Video
        /// advances, and the next frame (or the next turn of the ready-wait) tries again. If this waited for
        /// audio while the video loop waits for video, the two waits would be the deadlock again wearing a
        /// different hat.
        ///
        /// THE LIMIT IS `.positiveInfinity` FROM THE READY-WAIT, and that is deliberate rather than lazy. Feeding
        /// audio only as far as the CURRENT video PTS is not enough to release a video input that has already gone
        /// non-ready: the writer wants the lagging input to reach PAST the point video is stuck at, so a pump
        /// ceilinged at that exact point appends nothing and both sides sit still — the original deadlock, one
        /// frame narrower. Unlimited is safe because it is self-limiting: the audio input goes non-ready once it is
        /// a window ahead of video, and the pump returns there. The invariant that matters is "always feed whichever
        /// input will take data", and no PTS ceiling can be part of it.
        func pumpAudio(upTo limit: CMTime) throws {
            guard !audioFinished, let audioOut, let audioWriterIn else { return }
            while true {
                if pendingAudio == nil {
                    pendingAudio = audioOut.copyNextSampleBuffer()
                    guard pendingAudio != nil else {
                        // AUDIO EXHAUSTED — the normal ending. Finish the input immediately so the writer stops
                        // holding video back for a sibling that has nothing left to say, and the video loop runs
                        // free from here on (the pump becomes a no-op via `audioFinished`).
                        finishAudioInput()
                        return
                    }
                }
                guard let sample = pendingAudio else { return }
                // Read the PTS ONCE and reuse it for the ceiling compare and the telemetry — the compare needed it
                // anyway, so recording the held sample's timestamp costs nothing extra on the per-sample path.
                let samplePTS = CMSampleBufferGetPresentationTimeStamp(sample)
                diag.pendingAudioPTS = samplePTS
                guard CMTimeCompare(samplePTS, limit) <= 0 else { return }
                // THE CRUX COUNTER. Every early return from here means the audio input refused data at a moment
                // the pump had a sample in hand and inside the ceiling — i.e. a moment when audio could not
                // release a waiting video input either.
                guard audioWriterIn.isReadyForMoreMediaData else { diag.audioNotReadyReturns += 1; return }
                guard audioWriterIn.append(sample) else {
                    throw VideoRenderError.writerFailed(
                        "audio writer rejected a sample: \(writer.error.map { String(describing: $0) } ?? "unknown")")
                }
                if diag.audioSamples == 0 { diag.firstAudioPTS = samplePTS }
                diag.lastAudioPTS = samplePTS
                diag.audioSamples += 1
                diag.pendingAudioPTS = nil   // placed — the lookahead is empty again
                pendingAudio = nil
            }
        }

        // `style` is now supplied by the caller (default: the live dial) so the token persisted alongside the
        // render matches the fill actually rendered here (UI2S-3).
        var wroteAny = false
        let _p2s = CFAbsoluteTimeGetCurrent()
        try streamFrames(asset: asset, track: track) { frame, pts in
            // Interleave point 1 (A12): place every audio sample due at or before this frame BEFORE asking the
            // writer for the frame, so the writer never sees video get ahead of an unfed sibling input.
            try pumpAudio(upTo: pts)

            let _o0 = CFAbsoluteTimeGetCurrent()
            let blur = timeline.blurBoxes(onFrame: frame.frameIndex)
            let obscured = obscurer.obscure(frame.image, blurring: blur, style: style, quality: .develop)
                ?? frame.image
            diag.p2Obscure += CFAbsoluteTimeGetCurrent() - _o0   // TEMP diagnostic (X63)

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
                    // CAPTURE THE STALL, DO NOT JUST NAME IT (A12 instrumentation). "not ready for 10s" says the
                    // video input refused; it does not say whether the SIBLING was refusing at the same instant,
                    // which is the whole question. Read the audio side here, at the throw, while it is still true:
                    // if `audioReady=false` the two inputs were deadlocked against each other; if it is true the
                    // pump had a sample it could have placed and something else stopped it. Everything is read
                    // from state already in hand, so this costs nothing until the render is already failing.
                    // `p2Wall` is stamped after the loop, which a throw never reaches — which is why the build-2229
                    // line read `P2[wall=0]` next to a 62 s total and said nothing about how long Pass 2 actually
                    // ran. Stamp it here so the failure path reports the same measurement the success path does.
                    diag.p2Wall = CFAbsoluteTimeGetCurrent() - _p2s
                    diag.stallFrameIndex = frame.frameIndex
                    diag.stallVideoPTS = pts
                    diag.stallAudioReady = audioWriterIn?.isReadyForMoreMediaData
                    diag.stallAudioFinished = audioFinished
                    diag.stallWriterStatus = writer.status.rawValue
                    diag.stallAudioSamples = diag.audioSamples
                    // Authoritative re-read of the lookahead: `none` here genuinely means nothing was held.
                    diag.pendingAudioPTS = pendingAudio.map { CMSampleBufferGetPresentationTimeStamp($0) }
                    throw VideoRenderError.writerFailed(
                        "video writer stalled: not ready for more media for \(Int(Self.writerReadyStallTimeout))s "
                        + "(status=\(writer.status.rawValue))\(underlying)"
                        + " frame=\(frame.frameIndex) vpts=\(diagSeconds(pts))"
                        + " audioReady=\(diagBool(diag.stallAudioReady)) audioFinished=\(audioFinished)"
                        + " audioAppended=\(diag.audioSamples) audioPendingPTS=\(diagSeconds(diag.pendingAudioPTS))"
                        + " audioNotReady=\(diag.audioNotReadyReturns)")
                }
                // Interleave point 2 (A12), and the load-bearing one. When the video input goes non-ready on a
                // two-track writer, feeding the AUDIO input is the only thing that releases it. A spin that does
                // not drain here can only ever time out — which is precisely what every mic-on clip did. NO PTS
                // ceiling here (see `pumpAudio`): video is stuck AT `pts`, so a pump that stops at `pts` appends
                // nothing and the wait cannot end.
                try pumpAudio(upTo: .positiveInfinity)
                Thread.sleep(forTimeInterval: 0.002)
            }
            // FAIL LOUD, both of these. They used to `return`, which DROPPED the frame: no log, no throw, a
            // shorter render than what was shot, and a "successful" develop of it. A pool the adaptor cannot
            // vend, or a buffer it will not create, is a failed render — not a frame we quietly skip.
            guard let pool = adaptor.pixelBufferPool else {
                throw VideoRenderError.pixelBufferUnavailable(
                    "the pixel-buffer adaptor has no pool at frame \(frame.frameIndex) (writer status=\(writer.status.rawValue))")
            }
            var outPB: CVPixelBuffer?
            let poolStatus = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPB)
            guard poolStatus == kCVReturnSuccess, let outBuffer = outPB else {
                throw VideoRenderError.pixelBufferUnavailable(
                    "CVPixelBufferPoolCreatePixelBuffer returned \(poolStatus) at frame \(frame.frameIndex)")
            }
            sharedObscurerContext.render(CIImage(cgImage: obscured), to: outBuffer)
            // CHECK THE APPEND. Its result was DISCARDED and `wroteAny` was set regardless, so a render in which
            // EVERY append was rejected still passed the `noFramesProduced` guard below, sealed an EMPTY movie as
            // the obscured render, and developed it to Photos reporting success. The audio leg has always thrown
            // on exactly this condition; the video leg only claimed to.
            guard adaptor.append(outBuffer, withPresentationTime: pts) else {
                throw VideoRenderError.writerFailed(
                    "video writer rejected frame \(frame.frameIndex): \(writer.error.map { String(describing: $0) } ?? "unknown")")
            }
            wroteAny = true
            sharedObscurerContext.clearCaches()
            diag.p2Write += CFAbsoluteTimeGetCurrent() - _w0   // TEMP diagnostic (X63): CI render + writer append + clearCaches
            diag.p2Frames += 1
            emitProgress(pass: 2, frameIndex: frame.frameIndex)
        }
        diag.p2Wall = CFAbsoluteTimeGetCurrent() - _p2s
        writerInput.markAsFinished()

        // VIDEO EXHAUSTED FIRST — flush whatever audio is left, reusing the reader and the lookahead already in
        // hand. With the video input finished the writer has no sibling to hold the audio back for, so the bounded
        // spin here is a safety net rather than the interleaving mechanism; it stays because a genuinely wedged
        // writer must still fail loud rather than hang. In the ordinary case the pump already ran the reader dry
        // mid-clip and finished the input, and `audioFinished` makes this whole block a no-op.
        if !audioFinished, let audioOut, let audioWriterIn {
            while true {
                if pendingAudio == nil { pendingAudio = audioOut.copyNextSampleBuffer() }
                guard let sample = pendingAudio else { break }
                // Same held-sample telemetry as the pump, so a failure in the flush leg reads identically to a
                // failure in the interleave leg (A12 instrumentation).
                let samplePTS = CMSampleBufferGetPresentationTimeStamp(sample)
                diag.pendingAudioPTS = samplePTS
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
                // Discarding this result let a rejected sample silently TRUNCATE the render's sound — the clip
                // came back with its audio stopping part-way and nothing said so.
                guard audioWriterIn.append(sample) else {
                    throw VideoRenderError.writerFailed(
                        "audio writer rejected a sample: \(writer.error.map { String(describing: $0) } ?? "unknown")")
                }
                if diag.audioSamples == 0 { diag.firstAudioPTS = samplePTS }
                diag.lastAudioPTS = samplePTS
                diag.audioSamples += 1
                diag.pendingAudioPTS = nil
                pendingAudio = nil
            }
        }
        // BOTH inputs finished before `finishWriting` — guaranteed by the flag, never by which branch happened to
        // run. `markAsFinished()` twice on one input is a crash, and there are now two places that can finish it.
        finishAudioInput()
        if let audioReader, audioReader.status == .failed {
            throw VideoRenderError.readerFailed(
                audioReader.error.map { String(describing: $0) } ?? "audio reader failed mid-stream")
        }

        let _fs = CFAbsoluteTimeGetCurrent()
        try finishWriting(writer)
        diag.finishWall = CFAbsoluteTimeGetCurrent() - _fs
        guard wroteAny else { throw VideoRenderError.noFramesProduced }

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

    /// Read a track's `timeRange` + `naturalTimeScale` for the A12 diagnostic line. Same synchronous
    /// semaphore bridge as the geometry / duration loads above.
    ///
    /// NON-THROWING, AND THAT IS THE POINT. Every other loader here is `throws` because the render genuinely
    /// cannot proceed without what it returns; this one exists only to describe the render, so an unreadable
    /// property must degrade to `none` in the diag line rather than invent a new way for a working render to
    /// fail. Returns nil only when a property load errors.
    private static func loadTrackTiming(_ track: AVAssetTrack) -> (CMTimeRange, CMTimeScale)? {
        let sem = DispatchSemaphore(value: 0)
        var outcome: (CMTimeRange, CMTimeScale)?
        Task {
            if let range = try? await track.load(.timeRange),
               let scale = try? await track.load(.naturalTimeScale) {
                outcome = (range, scale)
            }
            sem.signal()
        }
        sem.wait()
        return outcome
    }

    /// Format a `CMTime` for the diagnostic line: seconds to 3 decimals, or `none`.
    ///
    /// `isNumeric` is the guard that matters — it rejects invalid, indefinite, and both infinities in one test,
    /// so an unset or nonsensical time prints a word instead of `nan`, `inf`, or a garbage magnitude that a
    /// human would then try to reason about. A diagnostic that can print plausible nonsense is worse than one
    /// that prints nothing.
    static func diagSeconds(_ time: CMTime?) -> String {
        guard let time, time.isNumeric else { return "none" }
        let seconds = CMTimeGetSeconds(time)
        guard seconds.isFinite else { return "none" }
        return String(format: "%.3f", seconds)
    }

    /// Format an optional Bool for the diagnostic line. `none` distinguishes "there was no audio input to ask"
    /// from "the audio input said false" — the two mean completely different things about a stall.
    static func diagBool(_ value: Bool?) -> String { value.map { "\($0)" } ?? "none" }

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

    // TEMP diagnostic (X63) — REMOVE after measuring. Appends one line per video render ATTEMPT to
    // <ApplicationSupport>/videorender-diag.txt so per-pass timings can be pulled off-device (no root):
    //   xcrun devicectl device copy from --device <id> --domain-type appDataContainer \
    //     --domain-identifier camera.myclick.ios.dev \
    //     --source "Library/Application Support/videorender-diag.txt" --destination <local>
    //
    // ATTEMPT, not success. This used to be called after `finishWriting` returned, so a render that FAILED wrote
    // no line — and `os_log` is effectively invisible on a device, so a failure left no evidence of any kind. It
    // now runs from a `defer` in `renderMovie` and carries `diag.error`, so the next device run documents its own
    // failure into a file that can be copied off the phone. Ungated (no `#if DEBUG`) for exactly that reason.
    //
    // The line also carries the A12 audio-interleave sections — `VTR` / `ATR` (both source tracks' time ranges,
    // the timestamp-origin comparison), `AUD` (how the audio input was configured and what actually went through
    // it, including the crux `notReady` count), and `STALL` (both inputs' state at the instant a Pass-2 ready-wait
    // gave up). See `RenderDiag` for why each one is there.
    private static func appendVideoRenderDiag(_ diag: RenderDiag) {
        func ms(_ s: Double) -> String { String(format: "%.0f", s * 1000) }
        func per(_ s: Double, _ n: Int) -> String { n > 0 ? String(format: "%.1f", s * 1000 / Double(n)) : "-" }
        // A track's range, or the single word `none` when there was no such track (or its properties would not
        // read). Printed for BOTH tracks so the two origins can be compared at a glance.
        func range(_ r: CMTimeRange?, _ scale: CMTimeScale?) -> String {
            guard let r else { return "none" }
            return "start=\(diagSeconds(r.start)) dur=\(diagSeconds(r.duration)) scale=\(scale.map { "\($0)" } ?? "-")"
        }
        let totalWall = CFAbsoluteTimeGetCurrent() - diag.t0
        let outcome = diag.error.map { " OUTCOME=FAILED error=\($0)" } ?? " OUTCOME=ok"
        // VTR / ATR — the two source tracks' time ranges: the origin comparison.
        // AUD — what the audio input was configured as, and what actually went through it.
        // STALL — the state of both inputs at the instant the Pass-2 ready-wait gave up (`none` = no stall).
        // Always emitted, in a fixed order, present-or-`none`: a line whose fields come and go cannot be diffed
        // between two device runs, and diffing runs is the entire use of this file.
        let audioSection = "AUD[cfg=\(diag.audioConfig ?? "none") canAdd=\(diagBool(diag.audioCanAdd)) "
            + "firstPTS=\(diagSeconds(diag.firstAudioPTS)) lastPTS=\(diagSeconds(diag.lastAudioPTS)) "
            + "pendingPTS=\(diagSeconds(diag.pendingAudioPTS)) notReady=\(diag.audioNotReadyReturns)]"
        let stallSection: String
        if let stallFrame = diag.stallFrameIndex {
            stallSection = "STALL[frame=\(stallFrame) vpts=\(diagSeconds(diag.stallVideoPTS)) "
                + "audioReady=\(diagBool(diag.stallAudioReady)) audioFinished=\(diagBool(diag.stallAudioFinished)) "
                + "status=\(diag.stallWriterStatus.map { "\($0)" } ?? "-") "
                + "appended=\(diag.stallAudioSamples.map { "\($0)" } ?? "-")]"
        } else {
            stallSection = "STALL[none]"
        }
        let line = "estFrames=\(diag.estimatedFrames) hasPass1=\(diag.hasPass1) total=\(ms(totalWall))ms load=\(ms(diag.loadWall))ms "
            + "P1[wall=\(ms(diag.p1Wall)) recog=\(ms(diag.p1Recognize)) frames=\(diag.p1Frames) recogPerFrame=\(per(diag.p1Recognize, diag.p1Frames))ms] "
            + "P2[wall=\(ms(diag.p2Wall)) obscure=\(ms(diag.p2Obscure)) write=\(ms(diag.p2Write)) frames=\(diag.p2Frames) obscurePerFrame=\(per(diag.p2Obscure, diag.p2Frames))ms] "
            + "audioSamples=\(diag.audioSamples) finish=\(ms(diag.finishWall))ms "
            + "VTR[\(range(diag.videoTimeRange, diag.videoTimeScale))] ATR[\(range(diag.audioTimeRange, diag.audioTimeScale))] "
            + "\(audioSection) \(stallSection)\(outcome)\n"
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
