import AVFoundation
import CoreImage
import CoreGraphics
import Foundation
import RecognitionKit
import os

/// A FRAME-BOUNDARY PAUSE for a render that is ALREADY RUNNING (AN4 A21 phase 3a).
///
/// WHY IT EXISTS. `VideoRenderWorker.setRecording(true)` was never a pause. It set `recordingInProgress`, which
/// `kick()` consults when deciding whether to START the next render — so a render already turning over kept
/// running for the whole of the clip being recorded, competing for CPU, GPU and the Neural Engine with the
/// capture pipeline, with the recording flag having no say over it. Build 2235 recorded `renderInFlight=1`
/// against a clip that came out at 18.3 fps and lost 871 ms of microphone delivery in one stretch. The moment
/// this is most likely is exactly the moment it hurts most: the previous clip's render is enqueued on the way
/// out of a recording, so the NEXT recording starts on top of it.
///
/// WHY A PAUSE AND NOT A CANCEL. The render's two streaming passes are already structured around a per-frame
/// closure, and the reader and writer are both happy to sit idle between frames (`expectsMediaDataInRealTime`
/// is false on the render writer, and an `AVAssetReader` that is not read from simply waits). So the frame
/// boundary is a checkpoint that already exists, and blocking on it is the whole mechanism — no cancellation
/// token, no partial-output cleanup, no new failure mode. An abandon-and-requeue would have thrown away
/// minutes of completed Pass-1 analysis every time the photographer took a second clip.
///
/// WHERE IT IS SAFE TO WAIT, precisely: at the TOP of `streamFrames`' loop, before the next sample is copied.
/// That is ahead of Pass 2's ready-wait, so the 10 s `writerReadyStallTimeout` clock never runs across a
/// pause and a paused render cannot be mistaken for a wedged one.
///
/// THE LEAK BOUNDARY IS UNCHANGED, and this is the part to check before touching it. A paused render is still
/// inside `renderOne`, so its `defer` — which deletes BOTH the decrypted unobscured original
/// (`videorender-in-*`) and the obscured output — still runs on every exit, normal or thrown. What a pause
/// does change is how LONG that cleartext original sits on disk: for the length of the recording rather than
/// the length of the render. It is written `NSFileProtectionComplete` and backup-excluded either way, and the
/// launch reaper (`LightTablePlaybackTemp.sweptPrefixes`) remains the crash / force-quit backstop, so a longer
/// window is a longer window and not a new exposure.
///
/// THE WAIT IS UNBOUNDED, deliberately. A bound would mean resuming into the contention this exists to avoid,
/// which is a silent fallback. The resume signal is `setRecording(false)`, and `ViewfinderModel` emits it from
/// BOTH paths that can end a recording — `stopVideoRecording()` and the `didFinishRecordingTo` delegate — so
/// there is no transition of `isRecordingVideo` to false that leaves this closed. Pauses are logged with their
/// duration on the way out, so a device run says how long renders were actually held.
///
/// `@unchecked Sendable`: all state is guarded by the one `NSCondition`.
final class RenderPauseGate: @unchecked Sendable {
    private static let log = Logger(subsystem: "camera.myclick", category: "video-render")
    private let condition = NSCondition()
    private var paused = false
    private var cancelled = false

    /// Close (`true`) or open (`false`) the gate. Called from the main thread by `setRecording`. Broadcasting
    /// on the open is what releases a render parked in `waitWhilePaused()`; broadcasting on the close costs
    /// nothing and keeps the two directions symmetrical.
    func setPaused(_ p: Bool) {
        condition.lock()
        paused = p
        condition.broadcast()
        condition.unlock()
    }

    /// Ask a render to stop at its next frame boundary — a user-initiated Discard or Pause, never automatic.
    ///
    /// THIS MUST REACH A PARKED RENDER. A render sitting in `waitWhilePaused()` cannot observe a flag set
    /// anywhere else: it is blocked inside `condition.wait()` and will stay there until something broadcasts.
    /// So cancellation lives on the gate rather than beside it, and `waitWhilePaused` releases on either
    /// signal. Without this, discarding a clip whose render happened to be parked for a recording would appear
    /// to do nothing until the recording ended.
    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    /// Has a stop been asked for? Read at the frame boundary by the render loop, which then throws.
    var isCancelled: Bool {
        condition.lock(); defer { condition.unlock() }; return cancelled
    }

    /// Disarm, between renders. The gate outlives any single render, so a cancellation left armed would make the
    /// NEXT clip throw at its first frame — discard one clip and silently lose the one behind it. `kick()` calls
    /// this on every outcome, not only the cancelled one, so no path can leave it set.
    func resetCancellation() {
        condition.lock()
        cancelled = false
        condition.unlock()
    }

    /// Diagnostics / tests: is the gate closed right now? Never used to decide anything on the render path —
    /// `waitWhilePaused()` is the only correct way to observe it there, because anything else is a check with a
    /// race after it.
    var isPaused: Bool {
        condition.lock(); defer { condition.unlock() }; return paused
    }

    /// BLOCK the calling render thread while the gate is closed. Call ONLY at a frame boundary — see the type
    /// note for why that particular point and no other.
    ///
    /// The `while` around `wait()` is not decoration: `NSCondition` permits spurious wakeups, and a resume that
    /// re-closed before this thread was scheduled must park it again rather than let it through.
    ///
    /// The fast path — by far the common one, since this runs once per frame of every render — takes the lock,
    /// reads one `Bool`, and returns. No clock is read and nothing is logged unless a pause actually happens.
    func waitWhilePaused() {
        condition.lock()
        guard paused, !cancelled else { condition.unlock(); return }
        let start = CFAbsoluteTimeGetCurrent()
        Self.log.info("video render: pausing at a frame boundary — a clip is recording")
        // `!cancelled` in the wait predicate, not only in the guard above: a render already parked here when the
        // user discards must WAKE, so the loop head can throw. Leaving it to `paused` alone would hold a cancelled
        // render until the recording that parked it finished — the user asks for the worker back and nothing
        // happens until an unrelated event releases it.
        while paused && !cancelled { condition.wait() }
        let held = CFAbsoluteTimeGetCurrent() - start
        condition.unlock()
        Self.log.info("video render: resuming after \(held, format: .fixed(precision: 2))s paused for a recording")
    }
}

/// The background render worker for video / Live Photo (PROTOCOL §8.14–8.15, issue #665).
///
/// Turns a `.rendering` video pocket item — whose UNOBSCURED original movie is sealed in the pocket — into an
/// OBSCURED render movie via **two bounded streaming passes** (never a whole-clip decode in RAM):
///
/// 1. **Pass 1 — analyse, track, decide.** Detect faces, associate person-tracks, match against the current
///    roster, produce one keep-or-obscure verdict per track (a keep needs at least
///    `VideoTrackAnalyser.minPromotionMatches` qualifying matches of ONE roster person — the person-scoped
///    G11 rule; ties promote nobody). Writes only a compact
///    `VideoTrackTimeline`, sealed exactly as recorded (A88 — no rewrite).
/// 2. **Pass 2 — render.** Re-stream frames, blur every box the timeline says to obscure, write the obscured
///    movie + upright poster, seal via `setVideoRender` (`.rendering → .undecided`).
///
/// Fail-closed: empty roster / never-resolved track / association ambiguity → obscure. A kept track clears a
/// frame only on that observation's own evidence — the A87 corroboration floor in `VideoTrack.shouldObscure`,
/// applied HERE at render time so already-sealed timelines get it on any re-render. Develop still only ever saves the RENDER movie — never the original.
///
/// GOVERNANCE: SINGLE-FLIGHT + SUSPEND-WHILE-RECORDING. The suspension has TWO halves (A21): `kick()` will not
/// START a render while a clip is recording, and `pauseGate` PARKS one already running at its next frame
/// boundary. Only the first existed until A21, so a render that began before the shutter competed with the
/// capture pipeline for the whole clip. Full thermal / charging / memory governance (D13) is a marked TODO in
/// `kick()`.
///
/// BACKGROUND EXECUTION (A72). Every in-flight render holds a `RenderBackgroundTasking` assertion, taken in
/// `kick()` and released from a `defer` there. It is a grace window, not a licence to render forever: when iOS
/// takes the time back, `stopForExpiredBackgroundTime()` stops the render at its next frame boundary and the
/// catch routes it to `_onRenderPausedForBackground` — the clip is SET ASIDE in the paused state with its Pass-1
/// analysis checkpointed, and the owner resumes it on the next foreground. Not a failure tile: backgrounding a
/// phone is normal, and before A72 it simply froze the render, which then finished on the way back in.
///
/// `@unchecked Sendable`: mutable scheduling state is guarded by `lock`; the store is `Sendable`; the
/// shared `CIContext` is thread-safe and REUSED.
/// WHICH OF THE TWO SWEEPS A PROGRESS TICK CAME FROM (A47, Carl 2026-08-07).
///
/// A render is two full passes over the clip and they look completely different on screen. During Pass 1 the live
/// preview shows the frames RAW — no verdict exists yet, so nobody is blurred (A50). During Pass 2 it shows the
/// obscured result. Both were captioned "Processing N / M frames", so a photographer watching Pass 1 could not
/// tell "the app has not decided yet" from "the obscurer is failing" — the one distinction that matters on this
/// surface.
///
/// IT IS REPORTED, NOT DERIVED, AND THAT IS THE WHOLE POINT OF THE TYPE. The obvious shortcut is to read the pass
/// off the progress fraction (Pass 1 owns 0…0.5), and it is wrong exactly where it would hurt: a RESUME after a
/// pause and a RE-RENDER after a correction both skip Pass 1 and hand Pass 2 the whole bar, so a resumed clip at
/// 20% would announce "Finding faces" while it was writing obscured frames. `emitProgress` already knows which
/// sweep it is in; carrying that one fact is cheaper than a guess that is right most of the time.
enum VideoRenderPhase: Equatable, Sendable {
    /// Pass 1 — detect, track, decide. The live preview is UNOBSCURED here.
    case findingFaces
    /// Pass 2 — write the obscured movie. The live preview is the finished treatment.
    case obscuring
}

final class VideoRenderWorker: @unchecked Sendable {
    /// How often render progress may be PUBLISHED, in seconds. Four times a second.
    ///
    /// Not a cosmetic throttle. Each publish reaches `LightTableSession`'s `@Published` progress and is relayed
    /// onto `ViewfinderModel`, so an un-coalesced per-frame emit republishes the entire shell once per frame per
    /// pass — about 7,500 times for a two-minute clip, which is why the Light Table stopped answering the user
    /// while a long clip rendered. A human reading "Processing N / M" cannot tell 4 Hz from 60 Hz.
    ///
    /// A pass BOUNDARY bypasses this (see `emitProgress`'s `force`): a boundary is a state change, not a sample.
    static let progressPublishInterval: CFTimeInterval = 0.25

    /// A69/A13 — HOW MANY TIMES THE SAME FAILURE MAKES A CLIP TERMINAL.
    ///
    /// Two. Once is bad luck — a writer stall, a device under load, a moment that will not repeat — and a clip
    /// deserves the Retry the A13 tile offers. Twice the SAME way is a statement about the clip rather than
    /// about the moment, and a third attempt is not an offer, it is a loop: the same two passes over the same
    /// bytes through the same code, arriving in the same place, having burnt a full recognition sweep to get
    /// there. Past this the tile stops offering Retry and says the clip cannot be finished; the swipe-up cut is
    /// still the way out, and the sealed original is untouched either way.
    ///
    /// A DIFFERENT reason resets the count (`EncryptedPocketStore.recordRenderFailure`), because a different
    /// failure is a different question and has earned its own attempt.
    static let terminalFailureRepeats = 2

    /// Whether a progress tick may be published now. Pure, so the rate limit is unit-testable without a live
    /// render — the emit itself lives inside `renderMovie` and needs a real asset, which is exactly how an
    /// un-exercised rate limit would rot unnoticed.
    ///
    /// `force` wins unconditionally: it marks a pass boundary, which is a state change rather than a sample.
    static func shouldPublishProgress(now: CFTimeInterval, lastPublish: CFTimeInterval, force: Bool) -> Bool {
        force || now - lastPublish >= progressPublishInterval
    }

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
        /// A69 — Pass 2 asked the obscurer for a masked frame and got `nil` back. The mask could not be built,
        /// so the ONLY thing this render could write for that frame is the CLEAR frame — every face it was
        /// meant to hide, in the open.
        ///
        /// ITS OWN CASE, FOR THE SAME REASON `pixelBufferUnavailable` HAS ONE. That docstring is already the
        /// whole argument: the two `guard`s that raise it used to `return`, dropping the frame silently, and a
        /// render that silently skipped frames still sealed and still developed. This is the same shape with a
        /// worse payload — the old `?? frame.image` did not drop the frame, it published it unobscured, and
        /// `VideoStreamSharedCopy` builds the Stream RECIPIENT copy through this same function, so the nil could
        /// put a sharing-off child in the clear onto somebody else's device.
        ///
        /// THE STILL TWIN ALREADY THROWS ON EXACTLY THIS NIL (`StreamSharedCopy.StreamSharedCopyError
        /// .obscureFailed` — "fail loud rather than publish an un-blurred copy"). Video now matches it.
        ///
        /// Carries the frame index and how many boxes that frame was asked to hide, because those two say
        /// whether this was one bad frame or a whole render collapsing, and a bare "obscure failed" says
        /// neither. Nothing is sealed: `renderOne` only reaches `setVideoRender` on success, and its `defer`
        /// removes both temps on every exit including a throw. The user gets the A13 failure tile ("Couldn't
        /// finish this video / Nothing was saved to Photos. Your clip is still here.") with a Retry.
        case obscureFailed(frameIndex: Int, boxCount: Int)
        /// A VIDEO pocket item carries no `captureGeometry` stamp (A24). Since capture stopped baking the upright
        /// + aspect crop + quality scale into the recorded pixels, that stamp is the ONLY statement of how the
        /// clip should be framed — there is no second source to fall back on, and guessing would silently
        /// re-frame somebody's footage. `EncryptedPocketStore.reconcile` stamps every pre-existing video record
        /// `.legacyPreBaked`, so after the first launch this is unreachable in normal operation: it is an
        /// assertion, and it fires BEFORE any cleartext original is staged to disk.
        case captureGeometryMissing(UUID)
        /// A RE-RENDER was asked of a clip that is already developed (`hasProducedVideoRender`) but whose sealed
        /// Pass-1 timeline cannot be produced — nil on a legacy pre-#665 record, or an unreadable sidecar.
        ///
        /// REFUSED RATHER THAN RE-ANALYSED, and that is the whole point of the case. A developed clip's verdicts
        /// are SEALED facts: a #669 correction re-render carries editorial Show-anyway reveals, and an A-T91
        /// "Render again" promises the photographer it re-applies the current rules to the record UNCHANGED.
        /// The old `try?` fallback silently re-ran Pass 1 here and then overwrote the sealed timeline via
        /// `onPass1Complete` → `setVideoTracks` — wiping editorial calls and re-deriving verdicts behind a
        /// control whose contract is "mutates nothing". No silent fallbacks: the throw rides the ordinary
        /// failure path (`recordRenderFailure` → the session's failure surface), and the clip keeps the render
        /// it already has.
        case sealedTimelineMissing(UUID)
        /// A72 — the OS took our background execution time back while this clip was rendering, so the render
        /// stopped at its next frame boundary rather than being suspended mid-frame.
        ///
        /// NOT THROWN FROM THE RENDER LOOP, AND THAT IS DELIBERATE. `streamFrames` has exactly ONE stop
        /// checkpoint and it raises exactly one error (`cancelled`); a second checkpoint would be a second place
        /// for a half-written frame to hide. The expiry instead marks WHY the stop was asked for
        /// (`backgroundExpiredID`) and `kick()`'s catch turns that stop into this value — so the reason the log
        /// line names background time rather than a Discard the photographer never pressed.
        ///
        /// IT IS NOT A FAILURE, AND THE FIRST CUT OF A72 GOT THAT WRONG. It routed here to `_onRenderFailed`,
        /// which raises the A13 "Couldn't finish this video" tile with a Retry. But BACKGROUNDING A PHONE IS
        /// NORMAL — a pocket, a phone call, a glance at a message — and before A72 that case simply froze the
        /// render (iOS suspends the process) and carried on when the photographer came back. Turning a working
        /// behaviour into a message the user has to clear, for doing the most ordinary thing there is, is a
        /// regression dressed as a fix.
        ///
        /// SO IT ROUTES TO `_onRenderPausedForBackground`, which puts the clip in the SAME set-aside state a
        /// deliberate Pause uses — ring frozen, "Paused, picks up when you come back", a play control — and the
        /// app resumes it automatically on the next foreground. Nothing is sealed and the original is intact,
        /// and within the same app run the resume skips Pass 1, because the analysis was checkpointed to the
        /// sidecar before the stop (`resumableFromPass1`). That is what the photographer had before A72, with
        /// the silent mid-frame suspension replaced by a state they can actually see.
        case backgroundTimeExpired(UUID)
        /// The user asked for this render to stop — a Discard or a Pause, never automatic. Its own case so the
        /// catch in `kick()` can tell an ASKED-FOR stop from a failure: a failure raises the A13 failure tile
        /// with a Retry, and doing that to somebody who just pressed Discard would be nonsense. Carries the id
        /// so the catch knows which clip to shred or re-enqueue.
        ///
        /// The two temps (`videorender-in-` and `videorender-out-`) are removed by `renderMovie`'s `defer` on
        /// EVERY exit including a throw, so this path needs no cleanup of its own — the decrypted original is
        /// gone by the time the error surfaces.
        case cancelled(UUID)
        var description: String {
            switch self {
            case .noVideoTrack:        return "no video track in the sealed movie"
            case .readerFailed(let s): return "AVAssetReader failed: \(s)"
            case .writerFailed(let s): return "AVAssetWriter failed: \(s)"
            case .noFramesProduced:    return "the movie produced no frames"
            case .pixelBufferUnavailable(let s): return "no render pixel buffer: \(s)"
            case .obscureFailed(let frameIndex, let boxCount):
                return "the obscurer could not mask frame \(frameIndex) (\(boxCount) box(es)) — refusing to write "
                    + "it in the clear"
            case .captureGeometryMissing(let id):
                return "video item \(id) carries no capture geometry — refusing to render rather than guess its framing"
            case .sealedTimelineMissing(let id):
                return "video item \(id) is already developed but its sealed timeline is missing or unreadable — "
                    + "refusing to re-render rather than re-run recognition over sealed verdicts"
            case .backgroundTimeExpired(let id):
                return "video item \(id) render stopped — iOS took its background execution time back before the "
                    + "clip finished"
            case .cancelled(let id):
                return "video item \(id) render stopped at the user's request"
            }
        }

        /// A69/A13 — a STABLE name for the KIND of failure, for asking "is this the same failure as last time?".
        ///
        /// `description` cannot answer that and neither can `String(describing:)`. Both carry payload that
        /// differs between two identical attempts — a per-item UUID, a frame index, and worst of all the
        /// `String(describing:)` of a bridged `NSError`, which prints POINTER ADDRESSES for its userInfo
        /// (`NSUnderlyingError=0x1110a0ff0`). The first cut of the terminal-failure rule compared those strings
        /// and therefore never counted a repeat at all: the same broken clip produced a different reason every
        /// time and stayed retryable forever, which is the loop the rule exists to close. The test caught it.
        ///
        /// The case name and nothing else. Two failures of the same kind on the same clip is what "the same way"
        /// means; whether it died on frame 0 or frame 900 does not make it a different question.
        var signature: String {
            switch self {
            case .noVideoTrack:              return "VideoRenderError.noVideoTrack"
            case .readerFailed:              return "VideoRenderError.readerFailed"
            case .writerFailed:              return "VideoRenderError.writerFailed"
            case .noFramesProduced:          return "VideoRenderError.noFramesProduced"
            case .pixelBufferUnavailable:    return "VideoRenderError.pixelBufferUnavailable"
            case .obscureFailed:             return "VideoRenderError.obscureFailed"
            case .captureGeometryMissing:    return "VideoRenderError.captureGeometryMissing"
            case .sealedTimelineMissing:     return "VideoRenderError.sealedTimelineMissing"
            case .backgroundTimeExpired:     return "VideoRenderError.backgroundTimeExpired"
            case .cancelled:                 return "VideoRenderError.cancelled"
            }
        }
    }

    /// A69/A13 — the stable comparison key for ANY render failure. See `VideoRenderError.signature` for why the
    /// reason string cannot be it.
    ///
    /// An error that is not one of ours is almost always a bridged `NSError` from AVFoundation, and its domain
    /// and code ARE its identity — `AVFoundationErrorDomain#-11829` is the same fault twice, however differently
    /// its userInfo prints.
    static func failureSignature(of error: Error) -> String {
        if let ours = error as? VideoRenderError { return ours.signature }
        let ns = error as NSError
        return "\(ns.domain)#\(ns.code)"
    }

    /// The X63 per-render measurement, carried as ONE object so it can be written out from a `defer` — which is
    /// the whole point of it existing as a type. It used to be a handful of `var _diag…` locals appended AFTER
    /// `finishWriting` succeeded, so a render that FAILED left no line at all: the one case anybody actually
    /// needed the file for was the one case it did not describe. `error` carries the thrown description, so the
    /// next device run documents its own failure into a file that can be pulled off the phone.
    final class RenderDiag {
        let t0 = CFAbsoluteTimeGetCurrent()
        /// A70 — WHEN THIS RENDER STARTED, in wall clock. The line's leading field.
        ///
        /// Every other number here is RELATIVE, so a diag file could not be dated at all: this session's
        /// forensics had to date its lines from the file's mtime plus which fields happened to be present,
        /// and that cost an hour. Captured next to `t0` (not at write time) so the stamp names the render's
        /// start and pairs with `total=` to give its end, and so `diagLine` stays PURE — same diag in, same
        /// string out, which is what lets a test assert on it.
        let startedAt = Date()
        var estimatedFrames = 0
        var hasPass1 = false
        var loadWall = 0.0
        /// A70 — THE SOURCE FRAME'S PIXEL DIMENSIONS, recorded once from the first frame either pass sees.
        ///
        /// The single biggest gap in this file until now: every cost it measures is per-pixel, and video
        /// ships at 1080p or 4K — a 4x swing that made any two runs incomparable. Two clips differing 3x in
        /// obscure cost with nothing recorded to explain it is exactly the shape a missing resolution makes.
        var frameWidth = 0, frameHeight = 0
        var p1Wall = 0.0, p1Recognize = 0.0, p1Frames = 0
        /// A70 — how many Pass-1 frames took the fail-closed branch (`VideoTrackAnalyser.ingest`'s nil): the
        /// detector could not decide and the WHOLE FRAME went onto a synthetic obscure track. Read against
        /// `p1Frames`. A whole-frame box is the widest box the obscurer can be handed and the feather radius
        /// scales with box width, so this is a direct lead on a clip whose Pass 2 is inexplicably expensive.
        var p1FailClosedFrames = 0
        /// A70 — the recognition split inside `p1Recognize`, filled from `RecognitionStageTimings` after
        /// Pass 1. Decides how much of Pass 1 a detection-cadence change could actually recover: detection
        /// time is recoverable, embed+match is not. `detectTiled` + `detectRotations` DO NOT sum to
        /// `detectFanOut` — the passes run concurrently. See `RecognitionStageTimings`.
        var p1DetectFanOut = 0.0, p1DetectTiled = 0.0, p1DetectRotations = 0.0
        var p1Merge = 0.0, p1EmbedMatch = 0.0
        /// A67 sizing: how often the detector dropped a track mid-span on THIS clip, and how many
        /// (track, frame) pairs the fail-closed hold puts a box on as a result. Instrumentation only —
        /// the hold itself lives in `VideoTrack.obscuringBox` and does not read these.
        ///
        /// `p1LongestGap` IS CAPPED BY `VideoTrackAnalyser.trackExpiryFrames` by construction — a gap longer
        /// than the horizon is no longer one track — so it can no longer report a gap the horizon refused to
        /// bridge. `p1ExpiredTracks` below is the number to read for that.
        var p1MissedTrackFrames = 0, p1LongestGap = 0, p1HeldTrackFrames = 0
        /// A67: how many tracks the expiry horizon closed on this clip. The tuning signal for
        /// `VideoTrackAnalyser.trackExpiryFrames`, and it exists because `p1LongestGap` stopped being able to
        /// say. High against `P1[frames=]` means people are being dropped and re-acquired rather than
        /// followed, which is the reading that would argue for a longer horizon.
        var p1ExpiredTracks = 0
        /// A82 — HOW BADLY THE TRACKER SPLIT PEOPLE INTO FRAGMENTS ON THIS CLIP, and the reason A67's numbers
        /// beside them are not enough. PROTOCOL §8.15 gives ONE verdict per TRACK, so a person cut into
        /// fragments collects independent verdicts and can be blurred in one fragment and clear in the next.
        /// A67 measures holes INSIDE a track's span; fragmentation is the track ENDING instead of gapping, and
        /// A67 reads ZERO on the worst-fragmenting clip in the device baseline.
        ///
        /// `p1HandoffCount` is how many tracks are followed by a later-starting track and `p1ZeroGapHandoffs`
        /// how many of those successors began the very NEXT frame — the signature of a split person. The
        /// medians are OPTIONAL: nil (printed `-`) means there was no such distribution at all, which is not
        /// the same fact as a distribution of zeroes and must not print as one.
        /// All of them are copied from one `VideoTrackTimeline.MissedFrameStats`; see `missedFrameStats()`
        /// for the handoff rule and why it is purely temporal.
        var p1TrackCount = 0
        var p1Obs1Tracks = 0, p1Obs2to5Tracks = 0, p1Obs6to30Tracks = 0, p1Obs31PlusTracks = 0
        var p1HandoffCount = 0, p1ZeroGapHandoffs = 0
        var p1MedianHandoffGap: Double?
        var p1MedianObservations: Double?
        /// A87 — HOW HARD THE CORROBORATION FLOOR BIT ON THIS RENDER. `demoted` is observations on kept
        /// tracks the floor demoted to blur (frames the whole-track verdict used to ship clear); `bridged`
        /// is evidence-less observations the fail-closed bridge held clear (the 1–2 frame dips absorbed).
        /// Copied from one `VideoTrackTimeline.clearanceStats()` at the Pass-2 boundary — AFTER the
        /// timeline is resolved on BOTH paths, so a re-render of an already-sealed timeline (where the
        /// floor bites without Pass 1 ever running) still reports them. Instrumentation only.
        var a87FloorDemoted = 0, a87BridgeHeld = 0
        /// G12 — WHAT THE CONTINUITY BACKFILL DID ON THIS RENDER, copied from the same
        /// `clearanceStats()` call that fills A87 (same Pass-2 boundary, both paths). `g12Backfilled` is
        /// evidence-less observations on kept tracks the backfill cleared; the invariant `demoted +
        /// bridged + backfilled == evidence-less non-ambiguous observations on kept, non-editorial
        /// tracks` holds on every line — each such observation lands in exactly one of the three.
        /// The rest are the hold counters: segments cut / segments with too few anchors, and per-barrier
        /// holds (ambiguous observations on qualifying tracks; jump / gap / rival pair cuts; observations
        /// the edge cap refused inside qualifying segments). Instrumentation only.
        var g12Backfilled = 0, g12Segments = 0, g12Anchorless = 0
        var g12HeldAmb = 0, g12HeldJump = 0, g12HeldGap = 0, g12HeldRival = 0, g12HeldEdge = 0
        var p2Wall = 0.0, p2Obscure = 0.0, p2Write = 0.0, p2Frames = 0
        /// A69: how many Pass-2 frames the obscurer FAILED on — returned nil. This sized the fail-open that
        /// used to write those frames into the render in the CLEAR; the render now THROWS on the first nil
        /// (`VideoRenderError.obscureFailed`), so the value is 0 or 1 and nothing is ever published unobscured
        /// because of it.
        ///
        /// STILL WORTH A FIELD AT 0-OR-1. Read against `error`, it is the one thing that tells a render that
        /// died at the obscurer apart from one that died at the writer, and read across a device wave's worth
        /// of lines it says how often the obscurer actually fails — which is the number that would justify a
        /// future cover-the-frame-instead-of-throwing variant. See the guard in `renderMovieMeasured`.
        var p2ObscureFailures = 0
        /// A70 — HOW MANY BOXES PASS 2 WAS ASKED TO HIDE, and how wide the widest one was.
        ///
        /// The prime suspect for two clips differing 3x in obscure cost. `SegmentationObscurer.render`
        /// EARLY-RETURNS on an empty box set, so a frame with no boxes is nearly free — `emptyBoxFrames` is
        /// therefore the count of frames that skipped the obscurer almost entirely, and `p2Frames` alone
        /// cannot tell a 400-frame render that obscured nothing from one that obscured everything. The
        /// feather radius scales with the LARGEST box, driving two full-resolution morphology + Gaussian
        /// chains, so `maxBoxWidth` is the number that says whether the expensive clip was expensive because
        /// of one enormous box (a whole-frame fail-closed cover, say) rather than many small ones.
        ///
        /// `boxes` is the running total across frames — read it against `p2Frames` for a per-frame mean.
        var p2Boxes = 0, p2EmptyBoxFrames = 0
        var p2MaxBoxWidth: CGFloat = 0
        /// A70 — the obscure split inside `p2Obscure`, filled from `ObscureStageTimings` after Pass 2. 56% of
        /// the whole render budget and entirely opaque before this. CoreImage is LAZY, so `maskGraph` is
        /// graph CONSTRUCTION only and is expected near zero while `rasterise` carries what it looks like it
        /// should cost — that is a finding, not a bug. See `ObscureStageTimings`.
        var p2Segmentation = 0.0, p2MaskGraph = 0.0, p2Rasterise = 0.0
        var audioSamples = 0
        var finishWall = 0.0
        /// Non-nil when the render threw. Written to the diag line so a failure is self-evidencing.
        var error: String?

        // --- A12 audio-interleave forensics (instrumentation only; no behaviour hangs off any of these) ---
        //
        // WHY THESE EXIST. Build 2229 stalled a mic-on render with Pass 2 having placed 109 of 131 video frames
        // but only NINE audio samples into a ~4.4 s clip. The reasoning at the time was: the ready-wait pump is
        // called with `.positiveInfinity`, so no PTS ceiling can be holding it back, which leaves exactly one
        // shape — the AUDIO input must ALSO have been refusing. THAT REASONING WAS WRONG, and these fields are
        // what proved it wrong. `.positiveInfinity` IS a blocking ceiling, for exactly one class of value (see
        // `audioPumpDecision`), and the failing sample was in exactly that class. The nine samples were not a
        // starved pump at all: 4.011 + 0.357 = 4.368 is the audio track's duration to the millisecond, so the
        // audio was COMPLETE and the tenth read was one past the end.
        //
        // The fields stay, and one was added (`ceilingReturns`) for the reason the mistake was possible: the
        // ceiling arm of that branch had no counter, so the one path that was actually failing was the one path
        // no number could describe. Three rounds of reasoning about this writer were confidently wrong, which is
        // why it is measured rather than argued. Each field is written at most once per render, or bumped by an
        // integer add — no string building and no logging on the per-frame or per-sample paths.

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
        /// was false. Large ⇒ the audio input is genuinely refusing while the video input waits on it, and both
        /// inputs really are non-ready together. Zero against a stall ⇒ the pump left for some OTHER reason and
        /// never reached this guard at all — which is what build 2230 read, because the ceiling guard sat before
        /// the readiness guard and this counter could not fire on the real failure path. Read it against
        /// `ceilingReturns`; neither number means anything alone.
        var audioNotReadyReturns = 0
        /// The TWIN of `audioNotReadyReturns`, and the number whose absence cost three device builds. Counts every
        /// early return from the pump caused by the PTS CEILING rather than by the input refusing. In build 2230 this
        /// would have read ~5000 against `notReady=0` and named the culprit in a single run; with only one of the two
        /// counters instrumented, the real failure path was the one path neither number could describe. Never
        /// instrument one arm of a two-arm branch.
        var ceilingReturns = 0
        /// How many samples the pump refused to reason about because their PTS was NON-NUMERIC (invalid, indefinite,
        /// or either infinity). Non-zero means the audio track handed us something unplaceable and the pump ended the
        /// audio leg on it rather than parking it forever — the build-2230 wedge, now loud instead of silent.
        var audioUnplaceable = 0
        /// How many times the Pass-2 ready-wait force-finished the audio input after its grace period because the
        /// pump had placed nothing. Non-zero means a render's sound was cut short to save the render — a real
        /// degradation, which is exactly why it is counted and logged rather than absorbed.
        var audioForcedFinishes = 0
        /// The audio READER's terminal status + error, captured on every exit path (including a throw) before the
        /// reader is cancelled. End-of-audio is a reader fact; a line that cannot state the reader's status cannot
        /// tell "the track ended" apart from "the reader died and we never asked".
        var audioReaderStatus: Int?
        var audioReaderError: String?
        /// The state of the world at the instant the Pass-2 video ready-wait gave up. All captured at the throw,
        /// which is why a composite here costs nothing per frame. Nil ⇒ no stall (the render ended some other way).
        var stallFrameIndex: Int?
        var stallVideoPTS: CMTime?
        var stallAudioReady: Bool?
        var stallAudioFinished: Bool?
        var stallWriterStatus: Int?
        var stallAudioSamples: Int?
        /// THE PROBE (A12, the remaining unknown). At the stall — and only at the stall — the audio input is
        /// finished and the video input is polled for up to `stallFinishProbeWindow`. True ⇒ finishing the sibling
        /// released the video input, so "an unfinished second input holds the writer" is PROVEN. False ⇒ that theory
        /// is dead and the wedge is somewhere else entirely. Nil ⇒ the probe did not run (no audio input, or it was
        /// already finished, so there was nothing to prove). It is still NOT established why the video input goes
        /// permanently non-ready: the obvious model does not fit, because at the stall video sat at 3.670 BEHIND
        /// audio at 4.011, and "the writer holds whichever input is ahead" predicts video should have been free.
        var stallReleasedByFinish: Bool?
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
    ///
    /// The `Bool` is TERMINAL — this clip has now failed the same way `terminalFailureRepeats` times, so another
    /// attempt is not an offer, it is a loop. See `terminalFailureRepeats`.
    private var _onRenderFailed: (@Sendable (UUID, String, Bool) -> Void)?
    /// Fired when a render stopped because the USER asked — Discard or Pause. Separate from `_onRenderFailed`
    /// on purpose: a failure raises the A13 tile with a Retry, and offering "try again" to somebody who just
    /// pressed Discard is nonsense. The owner decides what happens next (shred, or re-queue for a Pause).
    private var _onRenderCancelled: (@Sendable (UUID) -> Void)?
    /// A72 (repaired) — fired when a render stopped because iOS TOOK ITS BACKGROUND TIME BACK. Nobody asked and
    /// nothing failed, so it is neither of the two above: the owner sets the clip aside in the same paused state
    /// a deliberate Pause uses and resumes it on the next foreground. Late-bound via
    /// `setOnRenderPausedForBackground`.
    private var _onRenderPausedForBackground: (@Sendable (UUID) -> Void)?
    /// Fired with the newest OBSCURED frame while a clip renders, about four times a second. Obscured, never the
    /// scene frame — see the publish site for why that distinction is the whole safety argument.
    private var _onLatestRenderedFrame: (@Sendable (UUID, CGImage) -> Void)?
    /// REAL render progress (X46): fires on the worker queue with the fraction complete (0…0.99) AND the
    /// current / estimated-total frame counts as the two streaming passes consume frames, so the Light Table
    /// tile can show an IN-PLACE progress bar plus a "Processing N / M frames" label driven by ACTUAL work —
    /// never a faked timer. Reserves 1.0 for the `.rendering → .undecided` flip. The frame counts count
    /// monotonically once from 1 to the estimated clip length across BOTH passes (they never reset between the
    /// analyse and render sweeps); `total == 0` when the clip's frame count can't be estimated. Late-bound via
    /// `setOnProgress`. When the clip's frame count can't be estimated the worker FAILS LOUD (an error log) and
    /// emits nothing rather than fabricate a fraction (X46: do not silently fake it).
    private var _onProgress: (@Sendable (UUID, VideoRenderPhase, Double, Int, Int) -> Void)?
    /// A46 — fires whenever the id TURNING OVER changes: the clip that just started, or nil when the worker went
    /// idle. Late-bound like the rest.
    ///
    /// WHY THE UI CANNOT INFER THIS. A queued clip and a just-started one are both `.rendering` with no progress
    /// tick yet, so the Light Table drew both as an empty ring with no caption — a clip waiting its turn behind a
    /// half-hour render was indistinguishable from a broken one stuck at 0%. `renderingID` is the only honest
    /// answer and it already exists; this publishes it rather than making the view guess from progress that has
    /// not arrived.
    private var _onRenderingIDChanged: (@Sendable (UUID?) -> Void)?

    private let queue = DispatchQueue(label: "camera.myclick.videorender", qos: .utility)
    private let lock = NSLock()
    private var pending: [UUID] = []
    private var isRendering = false
    /// The id currently turning over, so `cancel(_:)` can tell "stop the one running" from "drop a queued one".
    private var renderingID: UUID?
    /// Set by `cancel(_:)` when the in-flight render is the one being stopped. The render loop reads it at its
    /// frame boundary and throws. Cleared once that render has unwound, so the NEXT clip does not inherit it.
    private var cancelRequestedID: UUID?
    /// A72 — set when the stop above was asked for by the BACKGROUND-TIME EXPIRY rather than by the user, so
    /// `kick()`'s catch can tell the two apart. Same lifetime as `cancelRequestedID` and cleared beside it.
    ///
    /// WHY A SECOND FIELD RATHER THAN A REASON ON THE FIRST. The render loop must keep exactly one stop
    /// checkpoint and one stop error; widening what it throws would mean a second place a half-written frame
    /// could hide. The cause is a scheduling fact, so it lives with the scheduler and is read once, at the
    /// catch, where the outcome is decided.
    private var backgroundExpiredID: UUID?
    /// Clips whose Pass-1 timeline was persisted before a stop, so a resume can skip re-recognising the whole
    /// clip. Kept EXPLICITLY rather than inferred: `pass1Override`'s other branch demands a PRODUCED render on
    /// the record (`hasProducedVideoRender`), which is how it tells a re-render (a #669 correction, an A-T91
    /// Render again) from a first-ever render — and a paused clip has a timeline but no render. Loosening that
    /// check would let any clip with a stray timeline skip recognition; naming the resumable ones cannot.
    private var resumableFromPass1: Set<UUID> = []
    private var recordingInProgress = false
    /// Closes while a clip is recording, so a render ALREADY in flight parks at its next frame boundary instead
    /// of grinding on through the capture (AN4 A21 phase 3a). `recordingInProgress` beside it still governs
    /// whether the NEXT render may start; the two are driven together from `setRecording` and answer the two
    /// halves of the same question. Its own `NSCondition` — never taken while `lock` is held, and `lock` is never
    /// taken while a thread is parked on it.
    private let pauseGate = RenderPauseGate()
    /// A72 — background execution for the length of one render. See `RenderBackgroundTasking`.
    private let backgroundTask: RenderBackgroundTasking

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

    /// How long a Pass-2 video ready-wait tolerates having placed NO audio before it finishes the audio input
    /// outright (the belt-and-braces half of the A12 fix).
    ///
    /// THE INVARIANT THIS DEFENDS: a sibling input with nothing more to say always gets finished. Build 2230 proved
    /// that invariant was resting on one narrow path — the pump's nil-return — and that a single unplaceable sample
    /// upstream of that path leaves the audio input open forever and the video input waiting on it until the 10 s
    /// guard kills the whole render. The `isNumeric` guard closes the one hole we found; this closes the SHAPE of
    /// the hole, whatever else turns out to sit in it.
    ///
    /// One second is far outside healthy behaviour: an `expectsMediaDataInRealTime = false` writer with a
    /// placeable sample in hand takes it in milliseconds, and a whole second in which the video input is refusing
    /// AND the pump placed nothing is already a wedge, not a slow encode.
    ///
    /// IT IS A REAL DEGRADATION AND IS TREATED AS ONE. Finishing audio early truncates the clip's sound. The trade
    /// is deliberate and one-sided: truncated sound on a clip that develops beats a clip that never develops at
    /// all, which is what every mic-on capture did for three builds. It is never silent — an error log names it and
    /// `diag.audioForcedFinishes` counts it, so a render that took this escape says so.
    static let audioSiblingFinishGrace: TimeInterval = 1

    /// How long the stall probe polls the video input after finishing the audio input, before concluding that
    /// finishing the sibling did not release it. Throw path only, so it costs nothing on a healthy render.
    static let stallFinishProbeWindow: TimeInterval = 2

    /// What the audio pump should do with the sample in its hand. ONE predicate, THREE callers (`VideoRenderWorker`,
    /// `LivePhotoPairing`, `StreamVideoTrimmer`), because the interleave design is shared and so the trap must be
    /// too — all three grew the identical defect from the identical line, and the only durable fix for that is to
    /// stop having three copies of the line.
    enum AudioPumpDecision: Equatable {
        /// Placeable and inside the ceiling — hand it to the writer input.
        case place
        /// Past the ceiling. HOLD it in the lookahead; a later pump with a later ceiling will place it.
        case holdForCeiling
        /// Unplaceable: the PTS is non-numeric, so nothing can be reasoned about it — not its order against the
        /// video, not whether the writer would take it. RELEASE it and end the audio leg.
        case unplaceable
    }

    /// Decide what to do with an audio sample at `samplePTS` against an OPTIONAL ceiling.
    ///
    /// `limit == nil` MEANS "no ceiling" AND IS NOT SPELLABLE AS A `CMTime`. That is the whole scar. The ready-wait
    /// used to express "no ceiling" as `.positiveInfinity` and compare through `CMTimeCompare`, on the reasonable-
    /// sounding assumption that nothing compares greater than infinity. Measured, CoreMedia says otherwise:
    ///
    ///     CMTimeCompare(normal 4.011,      .positiveInfinity) = -1   passes
    ///     CMTimeCompare(.indefinite,       .positiveInfinity) = -1   passes
    ///     CMTimeCompare(.negativeInfinity, .positiveInfinity) = -1   passes
    ///     CMTimeCompare(.invalid,          .positiveInfinity) =  1   FAILS
    ///
    /// `.positiveInfinity` is a no-op ceiling for every NUMERIC time and a HARD BLOCKING ceiling for exactly one
    /// class of value: an invalid `CMTime` — which is precisely what `copyNextSampleBuffer()` returned on device
    /// when it read one past the end of the audio track. The sample failed the ceiling, parked in the one-sample
    /// lookahead, and every later iteration skipped the read, re-failed the same compare and returned — about five
    /// thousand times — so the audio input was never finished and the video input was never released.
    ///
    /// THE NEXT PERSON WILL REACH FOR THE SENTINEL AGAIN. That is why the ceiling is `CMTime?` rather than a
    /// documented convention: "no ceiling" now has no `CMTime` spelling to get wrong, and the compare is SKIPPED
    /// rather than made vacuous.
    ///
    /// The `isNumeric` test comes FIRST and is not merely defensive. A non-numeric PTS cannot be ordered against
    /// anything, so no ceiling — nil or otherwise — is a sound thing to judge it by, and a sample that cannot be
    /// judged must never enter the lookahead.
    static func audioPumpDecision(samplePTS: CMTime, limit: CMTime?) -> AudioPumpDecision {
        guard samplePTS.isNumeric else { return .unplaceable }
        if let limit, CMTimeCompare(samplePTS, limit) > 0 { return .holdForCeiling }
        return .place
    }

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

    /// A70 — THE WORKER'S DEFAULT OBSCURER CARRIES A STAGE-TIMING SINK, and it is the only
    /// `SegmentationObscurer` in the app that does. The still-capture path, the Light Table and the Stream
    /// re-mask all keep the nil-sink default, so nothing outside a video render pays for it and no two paths
    /// can share an accumulator. Instrumentation only — see `ObscureStageTimings`.
    ///
    /// `backgroundTask` (A72) defaults to the REAL `UIApplication` assertion, so production gets it by
    /// construction and nothing has to remember to wire it — the mistake `setOnRenderFailed` made, sitting
    /// unbound for the whole life of the X63 stall guard. Tests substitute a fake to drive the expiry.
    init(store: EncryptedPocketStore,
         obscurer: ImageObscuring = SegmentationObscurer(stageTimings: ObscureStageTimings()),
         rosterProvider: @escaping @Sendable () -> [EnrolledPerson] = { [] },
         thresholdProvider: @escaping @Sendable () -> Double = { Matcher.defaultThreshold },
         backgroundTask: RenderBackgroundTasking = UIApplicationRenderBackgroundTask(),
         onRendered: (@Sendable (Rendered) -> Void)? = nil) {
        self.store = store
        self.obscurer = obscurer
        self._rosterProvider = rosterProvider
        self._thresholdProvider = thresholdProvider
        self.backgroundTask = backgroundTask
        self._onRendered = onRendered
    }

    func setOnRendered(_ handler: @escaping @Sendable (Rendered) -> Void) {
        lock.lock(); _onRendered = handler; lock.unlock()
    }

    func setOnRenderFailed(_ handler: @escaping @Sendable (UUID, String, Bool) -> Void) {
        lock.lock(); _onRenderFailed = handler; lock.unlock()
    }

    /// Bind the user-asked-for-stop handler. MUST be bound by the owner: `setOnRenderFailed` sat unbound for the
    /// whole life of the X63 stall guard and every video render failure went silent, which is exactly the shape
    /// of bug this one would repeat if nobody wired it.
    func setOnRenderCancelled(_ handler: @escaping @Sendable (UUID) -> Void) {
        lock.lock(); _onRenderCancelled = handler; lock.unlock()
    }

    /// A72 (repaired) — bind the "iOS took the background time back" handler. MUST be bound by the owner for the
    /// same reason as the two above: unbound, an expiry is a clip that goes quiet with no state and no message,
    /// which is the silent suspension A72 exists to end.
    func setOnRenderPausedForBackground(_ handler: @escaping @Sendable (UUID) -> Void) {
        lock.lock(); _onRenderPausedForBackground = handler; lock.unlock()
    }

    /// Bind the live-frame handler, so a rendering tile can show the work instead of a grey rectangle.
    func setOnLatestRenderedFrame(_ handler: @escaping @Sendable (UUID, CGImage) -> Void) {
        lock.lock(); _onLatestRenderedFrame = handler; lock.unlock()
    }

    /// Stop a render the user no longer wants to wait for — Discard, or Pause-to-the-back-of-the-queue.
    ///
    /// TWO CASES, and they are different. If `id` is merely QUEUED, dropping it from `pending` is the whole job
    /// and nothing is interrupted. If it is the one IN FLIGHT, the render thread has to be told: the flag is set
    /// and the gate is broadcast, so a render parked for a recording wakes and finds it. Either way the caller
    /// gets its `_onRenderCancelled` and decides what happens to the clip.
    ///
    /// Returns true if anything was actually stopped, so a caller can tell a real cancel from a no-op on a clip
    /// that had already finished — the difference between "we freed the worker" and "you were already done".
    @discardableResult
    func cancel(_ id: UUID) -> Bool {
        lock.lock()
        if let index = pending.firstIndex(of: id) {
            pending.remove(at: index)
            lock.unlock()
            Self.log.info("video render: dropped a QUEUED clip at the user's request")
            lock.lock(); let handler = _onRenderCancelled; lock.unlock()
            handler?(id)
            return true
        }
        guard renderingID == id else { lock.unlock(); return false }
        cancelRequestedID = id
        // A72 — AN EXPLICIT USER STOP ALWAYS WINS THE OUTCOME. If the background-time expiry had already asked
        // for this same stop, clearing its mark here is what stops the catch raising a failure tile with a Retry
        // at somebody who just pressed Discard.
        backgroundExpiredID = nil
        lock.unlock()
        Self.log.info("video render: stopping the IN-FLIGHT clip at the user's request")
        pauseGate.cancel()
        return true
    }

    /// A72 — stop the IN-FLIGHT render because iOS is about to take our background execution time back.
    ///
    /// Reuses the ONE stop mechanism the worker already has — mark the id, broadcast the gate, let the render
    /// throw at its next frame boundary — so a render parked for a recording wakes and finds it, and nothing is
    /// half-written. What it adds is the CAUSE, which is what stops the outcome being reported as a Discard.
    ///
    /// A user-asked stop already in flight is left alone: whoever asked first owns the outcome, and the
    /// photographer's own request is the one that must never be relabelled.
    ///
    /// MUST STAY NON-BLOCKING. `UIApplicationRenderBackgroundTask` calls this BEFORE releasing the assertion, so
    /// that the render is never left un-told across the window in which the process can be suspended. Everything
    /// here is a lock, two field writes, one log line and a broadcast; nothing waits on the render. Adding
    /// anything that can block would make the expiration handler overstay, and an overstayed handler is the OS
    /// killing the app rather than warning it.
    private func stopForExpiredBackgroundTime() {
        lock.lock()
        guard let id = renderingID, cancelRequestedID == nil else { lock.unlock(); return }
        cancelRequestedID = id
        backgroundExpiredID = id
        lock.unlock()
        Self.log.error("video render: background time expired — stopping the in-flight clip at its next frame boundary so it ends where the photographer can see it rather than being suspended mid-frame")
        pauseGate.cancel()
    }

    func setOnProgress(_ handler: @escaping @Sendable (UUID, VideoRenderPhase, Double, Int, Int) -> Void) {
        lock.lock(); _onProgress = handler; lock.unlock()
    }

    /// A46 — late-bind the in-flight-id hook. Fires with the id when a render starts and with nil when the worker
    /// goes idle, both off the worker queue; the owner hops to the main actor.
    func setOnRenderingIDChanged(_ handler: @escaping @Sendable (UUID?) -> Void) {
        lock.lock(); _onRenderingIDChanged = handler; lock.unlock()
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

    /// Test-only (A72): leave a STRAY STOP on the pause gate with no render in flight — exactly the state a
    /// `cancel(_:)` or a background-time expiry leaves behind when it lands in `kick()`'s unwind window, after
    /// the tail has disarmed the gate and before the lock clears `renderingID`.
    ///
    /// THERE IS NO PRODUCTION ROUTE TO THIS AND THAT IS THE POINT. Reproducing the race by timing it would be
    /// flaky, and a flaky test for a race is worse than no test — it teaches people to re-run the suite. This
    /// puts the worker in the state the race produces and lets the assertion be about the consequence.
    func armPauseGateForTesting() { pauseGate.cancel() }

    /// Test-only (A72): is a stop currently armed on the gate? Read from inside a render (via the obscurer) it
    /// says whether `kick()` disarmed before the first frame; a stray arm that survives into a render silently
    /// disables the suspend-while-recording park, because `waitWhilePaused` declines to park a cancelled render.
    var isPauseGateArmedForTesting: Bool { pauseGate.isCancelled }
    #endif

    // MARK: - Scheduling

    /// Tell the worker a recording started (`true`) or ended (`false`). BOTH halves of the suspension are driven
    /// from here, and they are different questions:
    ///
    ///   * `recordingInProgress` stops `kick()` from STARTING the next render;
    ///   * `pauseGate` parks a render ALREADY RUNNING at its next frame boundary (AN4 A21 phase 3a).
    ///
    /// Only the first existed until A21, which is why build 2235 could record `renderInFlight=1` against a clip
    /// that lost 39% of its frames: the flag was set, and the render carried on regardless.
    ///
    /// Ordering matters on the way out. Open the gate FIRST so a parked render resumes, and only then `kick()` —
    /// which will find `isRendering` still true and correctly decline to start a second one alongside it.
    func setRecording(_ recording: Bool) {
        lock.lock(); recordingInProgress = recording; lock.unlock()
        pauseGate.setPaused(recording)
        if !recording { kick() }
    }

    /// IS A RENDER RUNNING RIGHT NOW? Read-only, diagnostics-only (AN4 A20 — the capture-audio diagnostic records
    /// it at the shutter as `renderInFlight`).
    ///
    /// TRUE INCLUDES PARKED (A21). A render held at a frame boundary by `pauseGate` is still "in flight" as far as
    /// this reads — it owns the single-flight slot and its decrypted temp original is still staged — it is simply
    /// not consuming anything while it waits. So `renderInFlight=1` in a capture diag line no longer means the
    /// phone was rendering during the clip; it means a render was OUTSTANDING, and A21 is the reason those two
    /// stopped being the same statement. Read it against the frame rate rather than instead of it.
    var isRenderInFlight: Bool {
        lock.lock(); defer { lock.unlock() }
        return isRendering
    }

    /// Diagnostics / tests: is an in-flight render currently parked for a recording? Nothing on the render path
    /// reads it — `waitWhilePaused()` is the only correct observation there.
    var isRenderPaused: Bool { pauseGate.isPaused }

    /// IS A RENDER FOR `id` OUTSTANDING RIGHT NOW — the one in flight (parked included), or waiting its turn
    /// in `pending`? Answered under the worker's own lock, so it is the queue's truth at the instant of the
    /// ask — not the session's `renderInFlightID` mirror, which is published a main-actor hop behind the
    /// queue and can miss a render that has just turned over.
    ///
    /// WHY THIS EXISTS (A-T91 "Render again"). `enqueue` de-duplicates against `pending` but deliberately NOT
    /// against the render in flight — a Resume must be able to re-enqueue the very clip the worker is still
    /// unwinding from a cancel. That leaves a hole for a repeat-the-same-work action: asked for twice during
    /// one render, the second ask would queue a second, identical pass behind the first. The session's
    /// `renderAgain` reads this before enqueueing so a second tap stays a no-op.
    func isOutstanding(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return renderingID == id || pending.contains(id)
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
        renderingID = next
        let started = _onRenderingIDChanged
        lock.unlock()
        // OUTSIDE THE LOCK, like every other handler call in this file: the owner hops to the main actor, and a
        // handler that ever ran anything back into the worker under `lock` would deadlock it.
        started?(next)

        queue.async { [weak self] in
            guard let self else { return }
            // A72 — HOLD BACKGROUND EXECUTION FOR THE LENGTH OF THIS RENDER, and release it on every way out.
            //
            // Without it, a render turning over when the photographer switched apps was suspended MID-FRAME and
            // left `.rendering`, and the launch drain re-enqueued it on every cold start to re-run a full Pass 1.
            // The assertion does not make the render unbounded — iOS grants tens of seconds and kills anything
            // that overstays — it buys the render a window to finish, or to stop at a frame boundary of its own
            // choosing with Pass 1 already checkpointed.
            //
            // The `defer` is declared BEFORE the work and so runs last, after the `kick()` at the tail. That
            // ordering is load-bearing: `queue` is serial, so the next render's `begin` cannot run until this
            // block returns, and it therefore cannot land before this `end`.
            self.backgroundTask.begin(name: "VideoRender") { [weak self] in
                self?.stopForExpiredBackgroundTime()
            }
            defer { self.backgroundTask.end() }
            // START THIS RENDER WITH THE GATE DISARMED, whatever happened between clips.
            //
            // The tail below already disarms on every outcome, but it does so OUTSIDE the lock that clears
            // `renderingID` — so a stop request landing in that window arms the gate for a render that has
            // already finished, and the NEXT clip throws at its first frame boundary. A user Discard could
            // always reach that window and it was microseconds wide; A72 added an OS-driven caller
            // (`stopForExpiredBackgroundTime`, fired from the main thread by the expiration handler) that can
            // land there without anyone touching the phone, so it is now a race that happens on its own.
            //
            // Disarming HERE cannot swallow a real stop: the gate flag only WAKES a parked render, and the stop
            // DECISION lives in `cancelRequestedID`, which the render loop reads at every frame boundary
            // (`cancelledRenderID`). A Discard that landed after `renderingID` became this clip is therefore
            // still honoured — it is read from the field, not from the gate.
            self.pauseGate.resetCancellation()
            do {
                // THE PASS-1 SKIP DECISION. Three callers legitimately reach this branch with a sealed timeline
                // to hand back, and none of them may fall back to a fresh Pass 1:
                //   * a RE-RENDER after a Show-anyway / loupe correction (#669) — the sidecar holds the
                //     corrected timeline (editorialReveal, etc.), and re-running Pass 1 would wipe those
                //     editorial calls;
                //   * a RE-RENDER from the Light Table's "Render again" (A-T91) — the timeline is deliberately
                //     UNTOUCHED; the whole point is re-applying the CURRENT verdict-application rules to the
                //     sealed record, and re-running Pass 1 would re-derive the verdicts it promises not to move;
                //   * a RESUME after a pause (A72) — no render movie exists yet, but the Pass-1 analysis was
                //     persisted before the stop and is exactly as valid; that head start is the entire reason
                //     pausing beats discarding.
                // First-time `.rendering` items have no usable override → Pass 1 as usual. `pass1Override`
                // carries the fail-loud law: a developed clip whose sealed timeline cannot be read THROWS into
                // the ordinary catch below, never degrades into a silent re-analysis.
                self.lock.lock(); let isResume = self.resumableFromPass1.contains(next); self.lock.unlock()
                let timelineOverride = try self.pass1Override(for: next, isResume: isResume)
                let rendered = try self.renderOne(id: next, timelineOverride: timelineOverride)
                self.lock.lock(); let handler = self._onRendered; self.lock.unlock()
                handler?(rendered)
            } catch VideoRenderError.cancelled(let cancelledID) {
                // A72 — WHO ASKED FOR THE STOP DECIDES WHAT THE PHOTOGRAPHER SEES. The render loop raises one
                // error for both, because it has one stop checkpoint; the cause was recorded when the stop was
                // requested.
                //
                // THREE OUTCOMES, NOT TWO, AND THE MIDDLE ONE IS THE REPAIR. An EXPIRY is not somebody asking and
                // it is not a failure either: the clip is fine, the phone simply went in a pocket. Routing it to
                // `_onRenderFailed` (A72's first cut) raised "Couldn't finish this video" with a Retry at
                // somebody who did the most ordinary thing there is — and before A72 that same act just froze the
                // render, which then completed when they came back. So it takes its own route: the clip is SET
                // ASIDE in the paused state, keeps its Pass-1 head start, and the owner resumes it on the next
                // foreground. Neither "went quiet" nor "failed" — parked, visibly, and picked back up.
                self.lock.lock()
                let expired = self.backgroundExpiredID == cancelledID
                let cancelHandler = self._onRenderCancelled
                let expiryHandler = self._onRenderPausedForBackground
                self.lock.unlock()
                if expired {
                    let outcome = VideoRenderError.backgroundTimeExpired(cancelledID)
                    Self.log.error("video render: stopped because background time expired — setting the clip aside to resume on the next foreground — \(String(describing: outcome), privacy: .public)")
                    expiryHandler?(cancelledID)
                } else {
                    // AN ASKED-FOR STOP IS NOT A FAILURE. Routing it to `_onRenderFailed` would raise the A13
                    // "Couldn't finish this video" tile with a Retry at somebody who just pressed Discard. The
                    // owner gets its own signal and decides: shred it, or put it back for a Pause.
                    Self.log.info("video render: stopped at the user's request")
                    cancelHandler?(cancelledID)
                }
            } catch {
                let reason = String(describing: error)
                Self.log.error("video render failed for \(next.uuidString, privacy: .public): \(reason, privacy: .public)")
                // A69/A13 — WRITE THE FAILURE DOWN BEFORE ANNOUNCING IT.
                //
                // The failure state lived only in `LightTableSession.renderFailures`, and a failure changed
                // nothing about the item's `.rendering` state on disk — so the launch drain re-enqueued the same
                // clip on EVERY cold start and burned a full Pass-1 sweep before failing identically. A69 made a
                // Pass-2 obscure failure throw rather than write the frame in the clear, which turned that from
                // a rare event into a reproducible one, and a reproducible one is a loop.
                //
                // FAIL-SOFT, LOUDLY, on the write itself: losing the record costs the drain its memory and puts
                // us back where we were, and refusing to tell the photographer their render failed because we
                // could not write a note about it would be strictly worse.
                var repeats = 1
                do {
                    repeats = try self.store.recordRenderFailure(
                        id: next, reason: reason, signature: Self.failureSignature(of: error))
                } catch {
                    Self.log.error("video render: could not write down the failure — the launch drain will try this clip again: \(String(describing: error), privacy: .public)")
                }
                self.lock.lock(); let failureHandler = self._onRenderFailed; self.lock.unlock()
                failureHandler?(next, reason, repeats >= Self.terminalFailureRepeats)
            }
            // CLEAR THE STOP BEFORE THE NEXT CLIP. The gate is shared across renders, so a cancellation left
            // armed would make the very next clip throw at its first frame — the user discards one clip and
            // silently loses the next. Reset both the gate and the requested id, whatever the outcome was.
            self.pauseGate.resetCancellation()
            self.lock.lock()
            self.isRendering = false
            self.renderingID = nil
            self.cancelRequestedID = nil
            // A72 — and the CAUSE of that stop, for the same reason: a mark left armed would make the next
            // clip's ordinary Discard report itself as an expired background window.
            self.backgroundExpiredID = nil
            let idle = self._onRenderingIDChanged
            self.lock.unlock()
            // IDLE FIRST, THEN `kick()`. The pump may start the next clip immediately and fire the handler again
            // with that id; publishing nil after it would leave the UI believing nothing is running while a render
            // turns over, and every queued tile would caption itself "Waiting" including the one being worked on.
            idle?(nil)
            self.kick()
        }
    }

    /// The Pass-1 skip decision for one pump turn — see the three-way enumeration at the call site in `kick()`.
    /// Split out and internal so the FAIL-LOUD law is pinned by a test without scheduling a render.
    ///
    /// THE GUARD IS THE POINT. A clip that already holds a produced render (`hasProducedVideoRender` — the
    /// journal record, O(1), no decrypt; it replaces the old probe that decrypted the whole render movie just to
    /// see whether it exists) has SEALED verdicts, so for such a clip an absent or unreadable sealed timeline
    /// THROWS (`sealedTimelineMissing`, or the store's own read error) instead of degrading to a fresh Pass 1.
    /// The old `try?` fallback silently re-ran recognition and then OVERWROTE the sealed timeline via
    /// `onPass1Complete` → `setVideoTracks`, wiping editorial Show-anyway reveals and re-deriving verdicts
    /// behind "Render again"'s mutates-nothing contract. The throw rides `kick()`'s ordinary catch →
    /// `recordRenderFailure` → the session's failure surface, and the clip keeps the render it already has.
    ///
    /// A RESUME reads its checkpointed timeline loudly too — a torn sidecar throws rather than silently
    /// re-analysing. nil is NOT an error there: paused during Pass 1 means no checkpoint yet, and re-running
    /// Pass 1 for a FIRST render loses only the head start; it wipes nothing.
    func pass1Override(for id: UUID, isResume: Bool) throws -> VideoTrackTimeline? {
        if try store.hasProducedVideoRender(id) {
            guard let tracks = try store.videoTracks(for: id) else {
                throw VideoRenderError.sealedTimelineMissing(id)
            }
            return tracks
        }
        guard isResume else { return nil }
        return try store.videoTracks(for: id)
    }

    // MARK: - The render (exposed for the simulator test — synchronous, no scheduling)

    /// Render ONE `.rendering` item: Pass 1 timeline → Pass 2 obscured movie + poster → seal.
    /// Optional `timelineOverride` skips Pass 1 — a re-render (a #669 Show-anyway / loupe correction, or an
    /// A-T91 "Render again" with the timeline untouched), or an A72 resume riding its checkpointed analysis.
    @discardableResult
    func renderOne(id: UUID, timelineOverride: VideoTrackTimeline? = nil) throws -> Rendered {
        // THE GEOMETRY IS RESOLVED FIRST, AND BEFORE ANY CLEARTEXT IS STAGED (A24). Capture no longer bakes the
        // upright + aspect crop + quality scale into the recorded pixels, so this stamp is the ONLY statement of
        // how the clip is framed — there is no second source and nothing sensible to guess. A video item without
        // one cannot be rendered, and refusing it HERE means we never decrypt the original movie onto disk for a
        // clip we were always going to fail on.
        //
        // AFTER MIGRATION THIS IS AN ASSERTION, NOT A CASE WE EXPECT. `EncryptedPocketStore.reconcile` stamps
        // every pre-existing video record `.legacyPreBaked` on its first sweep, so a nil here means a record was
        // WRITTEN wrong rather than written early.
        guard let geometry = try store.captureGeometry(for: id) else {
            throw VideoRenderError.captureGeometryMissing(id)
        }
        // LOUD, ONCE PER LEGACY CLIP. A clip recorded before the deferral renders in its own baked geometry and
        // comes out correct — but it is a genuinely different code path through this function, and it should
        // never be the one a freshly captured clip takes. Say so where it can be seen rather than let the two
        // branches be indistinguishable in a log. (The Stream re-mask and the tests reach `renderMovie` directly
        // and never come through here, so this cannot become per-publish noise.)
        if case .legacyPreBaked = geometry {
            os_log("video render: item %{public}@ predates deferred capture geometry — its upright + crop + scale are already in its pixels, rendering in the movie's own geometry",
                   log: .default, type: .info, id.uuidString)
        }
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
        let onFrameProgress: ((VideoRenderPhase, Double, Int, Int) -> Void)? = progress.map { handler in
            { phase, fraction, current, total in handler(id, phase, fraction, current, total) }
        }

        // The DECRYPTED UNOBSCURED ORIGINAL is staged on disk (protected + backup-excluded) so AVFoundation
        // can stream it; the obscured output lands beside it. The `defer` below is the primary deletion, but
        // a jetsam / force-quit mid-render outlives any in-process `defer` — the crash backstop is the launch
        // reaper: both prefixes are registered in `LightTablePlaybackTemp.sweptPrefixes` (see the prefix
        // constants above), so a stranded cleartext original never survives past the next launch.
        //
        // A PAUSED RENDER IS STILL INSIDE THIS SCOPE (A21 phase 3a), so the `defer` still runs on every exit —
        // normal return, thrown render error, or a throw raised after a pause. What the pause lengthens is the
        // window in which this cleartext file exists, not the set of paths that delete it. Both facts above
        // (file protection, launch reaper) hold for that longer window unchanged.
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
            onProgress: onFrameProgress,
            // The worker's own gate (A21 phase 3a) — this is the ONE call site that supplies one. The Stream
            // recipient re-mask path deliberately does not: it is not racing the camera, so parking it for a
            // recording would delay a publish for no gain.
            pauseGate: pauseGate,
            // The user-asked-for stop, read at each frame boundary. A closure rather than a value because the
            // answer changes DURING the render — that is the whole point — and the render must see the change.
            cancelledRenderID: { [weak self] in
                guard let self else { return nil }
                self.lock.lock(); defer { self.lock.unlock() }
                return self.cancelRequestedID
            },
            // Save the analysis as soon as it exists, and remember that this clip can resume from it. Costs one
            // sidecar write per render on the ordinary path too, which is the price of a pause being worth using.
            onPass1Complete: { [weak self] timeline in
                guard let self else { return }
                do {
                    try self.store.setVideoTracks(id: id, timeline: timeline)
                    self.lock.lock(); self.resumableFromPass1.insert(id); self.lock.unlock()
                } catch {
                    // FAIL SOFT, LOUDLY. Losing this costs a resume its head start; it does not corrupt anything
                    // and must not abort a render that is otherwise fine.
                    Self.log.error("video render: could not persist the Pass 1 timeline — a pause on this clip will re-analyse: \(String(describing: error), privacy: .public)")
                }
            },
            onLatestRenderedFrame: { [weak self] image in
                guard let self else { return }
                self.lock.lock(); let handler = self._onLatestRenderedFrame; self.lock.unlock()
                handler?(id, image)
            },
            // Read from the pocket above, never re-derived from the live camera settings — see
            // `VideoSampleRecorder.capturedGeometry` for why a second read is a read across a rotation.
            captureGeometry: geometry)
        let renderData = try Data(contentsOf: outURL)
        try store.setVideoRender(id: id, renderMovie: renderData, posterRender: poster,
                                 faces: faces, videoTracks: timeline, styleToken: style.token)
        // A69/A13 — THIS ONE WORKED, so forget the failure it may have been carrying. Left behind, a clip that
        // failed once and then rendered fine would count its NEXT, unrelated failure as a repeat and call itself
        // terminal on the first go. Runs after the seal, so a clip is only ever forgiven for a render that
        // actually landed.
        store.clearRenderFailure(id: id)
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
    ///
    /// `pauseGate` (A21 phase 3a) parks both passes at a frame boundary while a clip is recording. Optional and
    /// nil-by-default, and LAST in the list, so the Stream re-mask path and every test call site read exactly as
    /// they did — only the capture worker, which is the one that races the camera, supplies one.
    ///
    /// `captureGeometry` (A24) is the upright + aspect crop + quality scale the source movie still OWES. Capture
    /// used to do all three on the camera queue, per frame, inside a 33 ms budget it did not fit — about a
    /// quarter of every clip's frames were lost to `FrameWasLate`. They happen HERE instead, inside the decode
    /// this render was already paying for, so every frame reaching Pass 1, Pass 2, the timeline and the poster is
    /// framed exactly as capture used to bake it and the movie this writes is unchanged.
    ///
    /// IT DEFAULTS TO `.legacyPreBaked`, WHICH IS A STATEMENT AND NOT A FALLBACK: "this movie is already in its
    /// final geometry; render it in its own." That is the literal truth for every caller that takes the default —
    /// the Stream recipient re-mask, which feeds back an already-rendered movie, and the synthetic
    /// identity-transform movies the tests build. The one caller whose input is a raw camera scratch
    /// (`renderOne`) always states its geometry, and refuses the clip outright if the pocket has none.
    static func renderMovie(at inURL: URL, to outURL: URL,
                            engine: RecognitionEngine, obscurer: ImageObscuring,
                            roster: [EnrolledPerson],
                            style: ObscureStyle = AppSettings.storedObscureStyle(),
                            timelineOverride: VideoTrackTimeline? = nil,
                            shutterStill: CGImage? = nil,
                            onProgress: ((VideoRenderPhase, Double, Int, Int) -> Void)? = nil,
                            pauseGate: RenderPauseGate? = nil,
                            cancelledRenderID: (() -> UUID?)? = nil,
                            onPass1Complete: ((VideoTrackTimeline) -> Void)? = nil,
                            onLatestRenderedFrame: ((CGImage) -> Void)? = nil,
                            captureGeometry: CaptureGeometry = .legacyPreBaked)
                            throws -> (CGImage, [FaceRecord], VideoTrackTimeline) {
        // MEASURE ON BOTH PATHS. The diagnostic line is written from a `defer`, so a render that THROWS leaves a
        // line describing the failure instead of leaving nothing — the file exists to explain the bad renders,
        // and until this it only ever recorded the good ones.
        let diag = RenderDiag()
        // A91 — AND A LINE AT ENTRY, so a render that never reaches its `defer` leaves evidence too. The
        // outcome line covers a return and a throw; it does NOT cover a render the process died inside (a
        // kill, a Jetsam, a crash) — which is exactly the render somebody goes to this file to explain, and
        // until this it left NOTHING. The start line is the same fixed field shape with every counter still
        // zero (`OUTCOME=started`); a started line with no outcome line after it IS the finding: a render
        // was in flight when the process ended.
        appendVideoRenderDiag(diag, asStart: true)
        defer { appendVideoRenderDiag(diag) }
        do {
            return try renderMovieMeasured(at: inURL, to: outURL,
                                           engine: engine, obscurer: obscurer, roster: roster,
                                           style: style, timelineOverride: timelineOverride,
                                           shutterStill: shutterStill, onProgress: onProgress,
                                           pauseGate: pauseGate, cancelledRenderID: cancelledRenderID,
                                           onPass1Complete: onPass1Complete,
                                           onLatestRenderedFrame: onLatestRenderedFrame,
                                           captureGeometry: captureGeometry,
                                           diag: diag)
        } catch {
            diag.error = String(describing: error)
            throw error
        }
    }

    /// The render itself. Split out from `renderMovie` only so the diagnostic `defer` above can wrap it and see
    /// the thrown error; everything about the two passes lives here.
    ///
    /// Internal rather than private because it is the only entry point that takes a `RenderDiag` the caller owns,
    /// and therefore the only one a test can read a counter back out of — `renderMovie` builds its diag, writes it
    /// to a file, and drops it. Same precedent as `audioPumpDecision` / `posterFramingMatches` / `diagSeconds`:
    /// production still calls `renderMovie`, and nothing about the render changes by widening this.
    static func renderMovieMeasured(at inURL: URL, to outURL: URL,
                                    engine: RecognitionEngine, obscurer: ImageObscuring,
                                    roster: [EnrolledPerson],
                                    style: ObscureStyle,
                                    timelineOverride: VideoTrackTimeline?,
                                    shutterStill: CGImage?,
                                    onProgress: ((VideoRenderPhase, Double, Int, Int) -> Void)?,
                                    pauseGate: RenderPauseGate?,
                                    cancelledRenderID: (() -> UUID?)?,
                                    onPass1Complete: ((VideoTrackTimeline) -> Void)?,
                                    onLatestRenderedFrame: ((CGImage) -> Void)?,
                                    captureGeometry: CaptureGeometry,
                                    diag: RenderDiag) throws -> (CGImage, [FaceRecord], VideoTrackTimeline) {
        // A70 — THE TWO STAGE-TIMING SINKS, RESET UP FRONT AND DRAINED FROM A `defer`.
        //
        // The `defer` is the whole point, and it is the same lesson `renderMovie`'s diag `defer` learned: a
        // render that THROWS is the one somebody actually reads the file for, so its split has to reach the
        // line too. `reset()` matters because the worker owns ONE obscurer across every clip it renders —
        // without it a render would report the sum of every clip since launch.
        //
        // The recognition sink is made here rather than in the Pass-1 branch for the same reason: a throw
        // inside Pass 1 must still leave the detect / embed split behind. It is attached to a local COPY of
        // the engine (`RecognitionEngine` is a struct), so nothing outside this render can see it.
        //
        // A nil obscure sink is normal, not a fault: only the video worker's own obscurer carries one, so
        // the Stream re-mask path and the tests report zeros there and the field says so by being zero.
        let recogTimings = RecognitionStageTimings()
        let obscureTimings = obscurer.stageTimings
        obscureTimings?.reset()
        defer {
            diag.p1DetectFanOut = recogTimings.detectFanOut
            diag.p1DetectTiled = recogTimings.detectTiled
            diag.p1DetectRotations = recogTimings.detectRotations
            diag.p1Merge = recogTimings.merge
            diag.p1EmbedMatch = recogTimings.embedMatch
            diag.p2Segmentation = obscureTimings?.segmentation ?? 0
            diag.p2MaskGraph = obscureTimings?.maskGraph ?? 0
            diag.p2Rasterise = obscureTimings?.rasterise ?? 0
        }

        let asset = AVURLAsset(url: inURL)
        let track = try loadFirstVideoTrack(asset)
        let (sourceNaturalSize, sourceTransform) = try loadTrackGeometry(track)

        // THE RENDER'S PIXEL SPACE, RESOLVED ONCE (A24). Everything downstream — the Pass-2 writer's dimensions,
        // its display transform, the poster's `movieExtent`, `posterFaces` and `blurBoxes` — reads these two, so
        // they are the single place the two branches diverge.
        //
        //   * `.deferred` — the source is a RAW camera scratch. `streamFrames` orients, crops and scales every
        //     frame, so the render's space is that derived size and the rotation is now IN THE PIXELS: the writer
        //     must therefore carry `.identity`, not the scratch's own transform, or the movie comes out rotated
        //     twice. The derived size is computed from the same two calls `CaptureGeometry.prepare` applies, so
        //     the writer's dimensions and the frames it is fed cannot drift apart.
        //   * `.legacyPreBaked` — the movie is already in its final geometry. Take the track's own natural size
        //     and preferred transform, exactly as this function always did.
        //
        // THE POSTER PATH IS THE SILENT ONE TO GET WRONG. `posterFramingMatches` compares the shutter still's
        // aspect against `movieExtent`; hand it the SOURCE size for a `.deferred` clip and a portrait 4:3 movie
        // reads as landscape, the match fails, and every Live Photo quietly loses its full-res key still to the
        // movie-derived fallback. It logs loudly when it fires — that log staying silent is the check.
        let naturalSize: CGSize
        let transform: CGAffineTransform
        if let derived = captureGeometry.renderedSize(forSourceSize: sourceNaturalSize) {
            naturalSize = CGSize(width: derived.width, height: derived.height)
            transform = .identity
        } else {
            naturalSize = sourceNaturalSize
            transform = sourceTransform
        }

        // The origin test, half one (A12 instrumentation). Pass 2 opens the writer session at `.zero` while every
        // sample it is fed carries its SOURCE track's own presentation timestamp, so the two tracks' time ranges
        // are the thing that decides whether that is coherent. Read here, at load, because a render that throws
        // mid-Pass-2 must still leave both ranges in the diag line. NON-THROWING on purpose: a measurement is
        // never allowed to become a new way for a render to fail (an unreadable range prints `none`).
        // The A39 movie-truth seal below reads the same result, so it is held in a local rather than re-loaded.
        let trackTiming = loadTrackTiming(track)
        if let (range, scale) = trackTiming {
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
        // COALESCED TO `progressPublishInterval`, and this is a rate limit rather than a sampling accident.
        // Every tick lands on `LightTableSession`'s `@Published` render progress, and `ViewfinderModel`'s
        // session observer relays that onto the shell — so a per-frame emit republished the whole model once
        // per frame per pass. A 2-minute clip is ~3750 frames, so ~7500 republishes, and the Light Table stops
        // answering the user for the length of the render. Nothing is locked; the interface is simply too busy
        // repainting to respond. Publishing four times a second is indistinguishable to a human reading a
        // counter and costs two orders of magnitude less.
        //
        // WHAT IS NEVER COALESCED: `force`. A pass BOUNDARY publishes unconditionally, because that is a state
        // change and not a sample — without it a clip can sit reading 97% for the whole of Pass 2's tail, which
        // is precisely the "is it stuck?" question the counter exists to answer.
        //
        // The number itself is untouched. This changes HOW OFTEN progress is published, never what it says.
        var lastProgressEmit: CFAbsoluteTime = 0
        /// Its own clock rather than sharing the progress one: the two are published at the same RATE but are
        /// not the same event, and coupling them would mean a forced pass-boundary tick also shipped an image.
        var lastRenderedFramePublish: CFAbsoluteTime = 0
        func emitProgress(pass: VideoRenderPhase, frameIndex: Int, force: Bool = false) {
            guard let onProgress, estimatedFrames > 0 else { return }
            let now = CFAbsoluteTimeGetCurrent()
            guard Self.shouldPublishProgress(now: now, lastPublish: lastProgressEmit, force: force) else { return }
            lastProgressEmit = now
            let within = min(1.0, Double(frameIndex + 1) / Double(estimatedFrames))
            let overall = hasPass1 ? (pass == .findingFaces ? within * 0.5 : 0.5 + within * 0.5) : within
            // Frame counts for the tile's caption. Total is the estimated clip length; current maps the OVERALL
            // (both-pass) progress onto it, so the number tracks the bar exactly and counts monotonically once
            // from 1 to M across analyse+render — it never resets between the passes. A47 names the PASS beside
            // that count; the count itself is unchanged and has to stay monotonic.
            let currentFrame = min(estimatedFrames, max(0, Int((overall * Double(estimatedFrames)).rounded())))
            // THE PASS IS CARRIED, NOT LEFT TO BE INFERRED FROM `overall`. With `hasPass1` false — a resume after
            // a pause, or a re-render after a correction — Pass 2 owns the WHOLE bar, so "under 0.5 means Pass 1"
            // is wrong for exactly the clips a photographer is most likely to be watching. See `VideoRenderPhase`.
            onProgress(pass, min(0.99, max(0, overall)), currentFrame, estimatedFrames)   // reserve 1.0 for the .rendering → .undecided flip
        }

        // --- Pass 1: analyse, track, decide (or reuse a loupe-corrected timeline) ---
        diag.loadWall = CFAbsoluteTimeGetCurrent() - diag.t0   // X63: async-load boundary
        let timeline: VideoTrackTimeline
        if let timelineOverride {
            timeline = timelineOverride
        } else {
            // A70 — MEASURE ON A COPY. `RecognitionEngine` is a struct, so attaching the hoisted sink to a
            // local copy keeps the split entirely inside THIS render: no construction site changes, and the
            // still-capture path's own engine can never share an accumulator with a video render.
            var measuredEngine = engine
            measuredEngine.stageTimings = recogTimings
            var analyser = VideoTrackAnalyser(engine: measuredEngine)
            let _p1s = CFAbsoluteTimeGetCurrent()
            // A39 PART B — the decoded-frame count the movie-truth seal below writes. The last frame's
            // 0-based decode index + 1, which is also the render movie's frame count: Pass 2 re-runs the
            // same decode and appends exactly one output frame per frame here, carrying the source PTS.
            var decodedFrames = 0
            try streamFrames(asset: asset, track: track, geometry: captureGeometry,
                             pauseGate: pauseGate, cancelledRenderID: cancelledRenderID) { frame, _ in
                decodedFrames = frame.frameIndex + 1
                // A70 — the render's pixel size, from the first frame that reaches either pass. Two ints off
                // a CGImage that is already in hand; nothing is decoded to read them.
                if diag.frameWidth == 0 {
                    diag.frameWidth = frame.image.width
                    diag.frameHeight = frame.image.height
                }
                let _r0 = CFAbsoluteTimeGetCurrent()
                // `VideoTrackAnalyser` recognises at `orientation: .up`, and that stays correct precisely
                // BECAUSE the geometry is applied before ingest: the frame handed in here is upright and cropped,
                // exactly as it was when capture baked it.
                analyser.ingest(frame: frame.image, roster: roster)
                diag.p1Recognize += CFAbsoluteTimeGetCurrent() - _r0
                diag.p1Frames += 1
                // A70 — copied out per frame rather than once after the pass, so a Pass 1 that THROWS still
                // leaves the count behind. One integer store against a ~690 ms/frame recognition.
                diag.p1FailClosedFrames = analyser.failClosedFrames
                emitProgress(pass: .findingFaces, frameIndex: frame.frameIndex)

                // SHOW THE WORK DURING PASS 1 TOO (A50). Pass 2 has always been able to hand the tile an
                // obscured frame; Pass 1 cannot, because the verdicts do not exist yet — the whole reason
                // there are two passes is that a track recognised at frame 900 reaches BACKWARDS and clears
                // the blur off frame 1 (PROTOCOL §8.15). So for the first half of every render the tile had
                // nothing to show and sat black, which on a 1562-frame clip is minutes of blank rectangle:
                // exactly the "is it stuck?" state the live frame was built to end.
                //
                // These frames are turned the way the finished clip will be (`displayOriented`, applying the
                // render's own transform) and are otherwise untouched — a no-op on the `.deferred` path, where
                // `streamFrames` has already put the rotation in the pixels.
                //
                // This publishes the UN-OBSCURED frame, and that is Carl's explicit call (2026-08-06). The argument
                // is not that these pixels are harmless — it is WHO is looking. This image never leaves the
                // device, never reaches a Click, and never touches the render: it is one CGImage held in
                // memory for the photographer who was standing there when it was taken. The Mode A promise
                // is that no recoverable cleartext ORIGINAL persists, and nothing here is written.
                //
                // The exposure this DOES open is the app-switcher snapshot — iOS photographs the screen on
                // resign-active and writes that to disk — and it is closed by the privacy cover in
                // `MyClickApp`, which was landed with this change rather than after it.
                if let onLatestRenderedFrame {
                    let now = CFAbsoluteTimeGetCurrent()
                    if Self.shouldPublishProgress(now: now, lastPublish: lastRenderedFramePublish, force: false) {
                        lastRenderedFramePublish = now
                        onLatestRenderedFrame(Self.displayOriented(frame.image, transform: transform))
                    }
                }
            }
            diag.p1Wall = CFAbsoluteTimeGetCurrent() - _p1s
            // PASS BOUNDARY — forced. Analyse is done and the bar must read half, whatever the coalescer's
            // clock says. Without this a clip whose Pass 1 ends mid-interval shows a stale sub-50% figure for
            // however long Pass 2's first frames take, which reads as a stall at exactly the moment it is not.
            emitProgress(pass: .findingFaces, frameIndex: estimatedFrames - 1, force: true)
            var sealed = analyser.finalize()
            // A39 PART B — SEAL THE MOVIE TRUTH so future time -> frame mapping is exact instead of
            // estimated: the total decoded frame count and the measured frame rate (that count over the
            // source VIDEO track's duration — actual, not nominal; and the TRACK's duration, not the
            // asset's, because the audio tail outlives the video on a mic-on clip). Both fields are
            // optional-with-default on the persisted `VideoTrackTimeline`, so legacy sidecars keep
            // decoding (PocketJournal decode is fail-loud); a legacy timeline maps by the surface's
            // measured movie truth instead. Written BEFORE `onPass1Complete` persists the timeline, so a
            // render paused during Pass 2 already carries the truth.
            let videoSeconds = trackTiming.map { CMTimeGetSeconds($0.0.duration) } ?? .nan
            if decodedFrames > 0, videoSeconds.isFinite, videoSeconds > 0 {
                sealed.sealedFrameCount = decodedFrames
                sealed.sealedFrameRate = Double(decodedFrames) / videoSeconds
            } else {
                // FAIL LOUD, DEGRADE HONESTLY: a measurement must not fail the render, but an unsealable
                // truth is said on the record — this clip's markers will map by the measured movie truth.
                Self.log.error("""
                    video render A39: could not seal the movie truth \
                    (decodedFrames=\(decodedFrames, privacy: .public) \
                    videoSeconds=\(videoSeconds, privacy: .public)) — \
                    markers on this clip map by the surface-measured movie truth instead
                    """)
            }
            timeline = sealed
            // A67 sizing. Counted once, off the sealed timeline, so the next real render says on the record
            // how often the detector dropped a track it was mid-way through following. `missed` is the size
            // of the defect (frames that used to ship a face in the clear); `held` is the blast radius of
            // the fix, and every interior miss is now inside it. `longestGap` cannot exceed the expiry
            // horizon any more, so `expiredTracks` is the field that says whether the horizon is biting.
            let missStats = timeline.missedFrameStats()
            diag.p1MissedTrackFrames = missStats.missedTrackFrames
            diag.p1LongestGap = missStats.longestGap
            diag.p1HeldTrackFrames = missStats.heldTrackFrames
            diag.p1ExpiredTracks = analyser.expiredTrackCount
            // A82 sizing, off the SAME sealed timeline. This is the one point in a render that sees every
            // track for the clip at once, which is what a handoff is defined over — a per-frame or per-track
            // hook could not compute it. It is the AFTER instrument for the tracker rewrite; the BEFORE
            // number for clips already rendered comes from `VideoSweepCadenceReport`, because `kick()` hands
            // an already-rendered clip a `timelineOverride` and Pass 1 never re-runs on it.
            diag.p1TrackCount = missStats.trackCount
            diag.p1Obs1Tracks = missStats.singleObservationTracks
            diag.p1Obs2to5Tracks = missStats.tracksWith2to5Observations
            diag.p1Obs6to30Tracks = missStats.tracksWith6to30Observations
            diag.p1Obs31PlusTracks = missStats.tracksWith31PlusObservations
            diag.p1HandoffCount = missStats.handoffCount
            diag.p1ZeroGapHandoffs = missStats.zeroGapHandoffs
            diag.p1MedianHandoffGap = missStats.medianHandoffGap
            diag.p1MedianObservations = missStats.medianObservations
            Self.log.info("""
                video render A67: tracks=\(missStats.trackCount, privacy: .public) \
                frames=\(missStats.frameCount, privacy: .public) \
                missedTrackFrames=\(missStats.missedTrackFrames, privacy: .public) \
                longestGap=\(missStats.longestGap, privacy: .public) \
                heldTrackFrames=\(missStats.heldTrackFrames, privacy: .public) \
                expiredTracks=\(analyser.expiredTrackCount, privacy: .public)
                """)
            Self.log.info("""
                video render A82: tracks=\(missStats.trackCount, privacy: .public) \
                singleObsTracks=\(missStats.singleObservationTracks, privacy: .public) \
                handoffs=\(missStats.handoffCount, privacy: .public) \
                zeroGapHandoffs=\(missStats.zeroGapHandoffs, privacy: .public)
                """)
            // PERSIST THE ANALYSIS THE MOMENT IT EXISTS, not at the end of the whole render.
            //
            // This is what makes Pause worth having. Pass 1 runs the recognition engine over every frame and is
            // roughly half the wall clock on a long clip; Pass 2 only needs its verdicts. The machinery to skip
            // Pass 1 already exists — `timelineOverride`, built for the re-render-after-correction path — and
            // `kick()` already hands a stored timeline back as an override. The single reason a paused clip could
            // not use it was that the timeline was returned at the END and so never survived an interrupted
            // render. Saving it here means a clip stopped during Pass 2 resumes at the halfway mark instead of
            // re-recognising everything it had already recognised.
            //
            // The clip stays `.rendering`: only the timeline is stored, and nothing keys reviewability off its
            // presence — `kick()`'s override branch additionally requires a decryptable RENDER movie, which does
            // not exist yet, so a mid-render timeline cannot make a clip look finished.
            onPass1Complete?(timeline)
        }

        // A87 sizing — off the timeline Pass 2 will actually apply, on BOTH paths (fresh analysis and
        // `timelineOverride`), because the floor is enforced at verdict-application time and so bites on
        // re-renders of already-sealed timelines too. A82F above fills only when Pass 1 runs; this must not
        // share that blind spot — the sealed-timeline re-render is exactly where the floor's work shows.
        let clearance = timeline.clearanceStats()
        diag.a87FloorDemoted = clearance.floorDemotedObservations
        diag.a87BridgeHeld = clearance.bridgeHeldObservations
        // G12 sizing — the same call, the same both-paths placement (fresh analysis AND
        // `timelineOverride`), because the backfill, like the floor, is applied at render time and so
        // bites on re-renders of already-sealed timelines — that is the whole reason it is render-time.
        diag.g12Backfilled = clearance.backfilledObservations
        diag.g12Segments = clearance.segments
        diag.g12Anchorless = clearance.anchorlessSegments
        diag.g12HeldAmb = clearance.ambiguityHolds
        diag.g12HeldJump = clearance.jumpBarriers
        diag.g12HeldGap = clearance.gapBarriers
        diag.g12HeldRival = clearance.rivalBarriers
        diag.g12HeldEdge = clearance.edgeCapHeldObservations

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
            // ITS OWN `AVURLAsset`, not the one Pass 1 and Pass 2 stream video from. Two readers were chosen to make
            // reader-side cross-starvation impossible; hanging both off ONE asset instance hands them back a shared
            // object to contend on and undoes half of what the split was for. A second `AVURLAsset` over the same
            // file costs one lazy header parse and buys the isolation the two-reader decision was actually asking
            // for. Nothing else in this function may use it — `asset` stays the video lane's.
            let audioAsset = AVURLAsset(url: inURL)
            let reader = try AVAssetReader(asset: audioAsset)
            // The audio track must be resolved against the SAME asset its reader is built on; a track object
            // belongs to the asset that vended it.
            guard let isolatedAudioTrack = try loadFirstAudioTrack(audioAsset) else {
                throw VideoRenderError.readerFailed("audio track vanished from a second read of the same file")
            }
            let out = AVAssetReaderTrackOutput(track: isolatedAudioTrack, outputSettings: nil)   // passthrough, no re-encode
            // COPIES, deliberately — this was `false` and that was a documented misuse of the flag given this
            // design. `alwaysCopiesSampleData = false` hands back memory the reader may reclaim on the next read,
            // and the one-sample LOOKAHEAD's entire purpose is to hold a buffer across arbitrary wall-clock time
            // while the writer grinds through video frames. Audio buffers are tiny; correctness is not.
            out.alwaysCopiesSampleData = true
            guard reader.canAdd(out) else { throw VideoRenderError.readerFailed("cannot add audio output") }
            reader.add(out)
            guard reader.startReading() else {
                throw VideoRenderError.readerFailed(reader.error.map { String(describing: $0) } ?? "audio startReading failed")
            }
            audioOut = out
            audioReader = reader
        }
        // A mid-stream throw used to leave this reader alive and reading. Cancel it on EVERY exit — but RECORD the
        // reader's terminal state first, on every path including a throw, because the diag line's whole job is to
        // explain the exits that failed and the reader's status is now load-bearing evidence rather than trivia.
        defer {
            diag.audioReaderStatus = audioReader?.status.rawValue
            diag.audioReaderError = audioReader?.error.map { String(describing: $0) }
            audioReader?.cancelReading()
        }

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

        /// Drain audio up to `limit`, then return. `nil` means NO CEILING — see `audioPumpDecision`, which owns the
        /// reason that is a `CMTime?` and not a `.positiveInfinity` sentinel.
        ///
        /// RETURNS RATHER THAN SPINS when the audio input is not ready — that is the load-bearing half. Video
        /// advances, and the next frame (or the next turn of the ready-wait) tries again. If this waited for
        /// audio while the video loop waits for video, the two waits would be the deadlock again wearing a
        /// different hat.
        ///
        /// THE READY-WAIT PASSES `nil`, and that is deliberate rather than lazy. Feeding audio only as far as the
        /// CURRENT video PTS is not enough to release a video input that has already gone non-ready: the writer
        /// wants the lagging input to reach PAST the point video is stuck at, so a pump ceilinged at that exact
        /// point appends nothing and both sides sit still — the original deadlock, one frame narrower. Uncapped is
        /// safe because it is self-limiting: the audio input goes non-ready once it is a window ahead of video, and
        /// the pump returns there. The invariant that matters is "always feed whichever input will take data", and
        /// no PTS ceiling can be part of it.
        ///
        /// END OF AUDIO IS A READER-STATUS FACT, not only a nil-return fact. The nil return is the ordinary signal,
        /// but it is ONE signal, and build 2230 was the case where a read past the end came back non-nil carrying
        /// an invalid timestamp — so the one signal never fired and the input was never finished. Asking the reader
        /// what it thinks, every pump, means the leg ends when the TRACK ends rather than when one particular API
        /// happens to say so.
        func pumpAudio(upTo limit: CMTime?) throws {
            guard !audioFinished, let audioOut, let audioWriterIn else { return }
            // The reader's own failure used to be discovered only by the POST-loop check, which a stall never
            // reaches: a wedged render died on the 10 s writer guard and reported a writer fault for what was
            // actually a dead reader. Ask here, where the stall actually lives.
            if let audioReader, audioReader.status == .failed {
                throw VideoRenderError.readerFailed(
                    audioReader.error.map { String(describing: $0) } ?? "audio reader failed mid-stream")
            }
            while true {
                if pendingAudio == nil {
                    // Reader says the track is done — finish before asking it for anything more. Checked BEFORE the
                    // read because `.completed` is exactly the state in which a further `copyNextSampleBuffer()`
                    // has nothing legitimate left to hand back, and the whole defect was trusting what it handed
                    // back anyway. (`.completed` means all media data has been read; it cannot be set while real
                    // samples remain, so this never truncates a healthy track.)
                    if let audioReader, audioReader.status == .completed {
                        finishAudioInput()
                        return
                    }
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
                // Read the PTS ONCE and reuse it for the decision and the telemetry — the decision needed it
                // anyway, so recording the held sample's timestamp costs nothing extra on the per-sample path.
                let samplePTS = CMSampleBufferGetPresentationTimeStamp(sample)
                diag.pendingAudioPTS = samplePTS
                switch Self.audioPumpDecision(samplePTS: samplePTS, limit: limit) {
                case .place:
                    break
                case .holdForCeiling:
                    // The TWIN of the notReady counter below. Instrumenting only one arm of this branch is what
                    // hid the defect: the ceiling arm could not be seen, so a pump returning here five thousand
                    // times looked identical to a pump that was never called.
                    diag.ceilingReturns += 1
                    return
                case .unplaceable:
                    // A NON-NUMERIC PTS CANNOT ENTER THE LOOKAHEAD. Nothing can be reasoned about it — not its
                    // order against the video, not whether the writer would take it — so parking it means parking
                    // it forever, which is the build-2230 wedge exactly: ~5000 iterations re-failing one compare
                    // on one sample, the audio input never finished, the video input never released, the render
                    // dead on the 10 s guard.
                    //
                    // TREATED AS END-OF-AUDIO, AND NOT THROWN. On device this arrived as the FIRST read past the
                    // end of a fully-drained track — buffer 9 at 4.011 plus its 0.357 duration is 4.368, the audio
                    // track's duration to the millisecond — so everything the photographer actually recorded was
                    // already placed. Throwing would fail every mic-on clip over one artefact buffer past the last
                    // real sample; ending the leg degrades nothing placeable. It is LOUD in both places that
                    // matter — this log and the diag file — because a silent version of this is how it hid.
                    diag.audioUnplaceable += 1
                    os_log("video render: the audio reader returned a sample with a NON-NUMERIC presentation timestamp (flags=%{public}u) after %{public}d placed samples — treating it as end-of-audio and finishing the audio input rather than parking a sample that can never be placed",
                           log: .default, type: .error,
                           samplePTS.flags.rawValue, diag.audioSamples)
                    pendingAudio = nil
                    diag.pendingAudioPTS = nil
                    finishAudioInput()
                    return
                }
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
        try streamFrames(asset: asset, track: track, geometry: captureGeometry,
                         pauseGate: pauseGate, cancelledRenderID: cancelledRenderID) { frame, pts in
            // Interleave point 1 (A12): place every audio sample due at or before this frame BEFORE asking the
            // writer for the frame, so the writer never sees video get ahead of an unfed sibling input.
            try pumpAudio(upTo: pts)

            // A70 — Pass 2 records the dimensions too, so a RESUMED render (Pass 1 skipped by a
            // `timelineOverride`) still says what resolution it worked at.
            if diag.frameWidth == 0 {
                diag.frameWidth = frame.image.width
                diag.frameHeight = frame.image.height
            }
            let _o0 = CFAbsoluteTimeGetCurrent()
            let blur = timeline.blurBoxes(onFrame: frame.frameIndex)
            // A70 sizing. One pass over a box list that is already in hand, before the obscurer is called.
            diag.p2Boxes += blur.count
            if blur.isEmpty { diag.p2EmptyBoxFrames += 1 }
            for box in blur where box.width > diag.p2MaxBoxWidth { diag.p2MaxBoxWidth = box.width }
            // A69 — THROW RATHER THAN WRITE THE CLEAR FRAME. Carl's call, taken against the measurement below.
            //
            // A nil back from the obscurer means the mask could not be built for this frame. This used to
            // coalesce (`?? frame.image`) and write the CLEAR frame into the render: every face the frame was
            // supposed to hide shipped unobscured, silently, with nothing thrown and nothing logged. Worse,
            // `VideoStreamSharedCopy` builds the Stream RECIPIENT copy through this same function with a
            // stricter recipient timeline, so the same nil could publish a sharing-off child in the clear onto
            // other people's devices. Fail-OPEN, in the one place the product's whole posture is fail-CLOSED.
            //
            // THE STILL TWIN ALREADY THREW ON EXACTLY THIS NIL — `StreamSharedCopy` guards the same call and
            // raises `StreamSharedCopyError.obscureFailed` rather than "publish an un-blurred copy". The two
            // paths now hold the identical posture.
            //
            // A LOST RENDER IS RECOVERABLE AND A LEAKED FACE IS NOT, which is the whole trade. Nothing is
            // sealed by a throw here: `renderOne` reaches `setVideoRender` only on success and its `defer`
            // removes both temps on every exit, so the clip keeps its intact sealed original. The throw lands in
            // `kick()`'s catch -> `_onRenderFailed` -> `LightTableSession.markRenderFailed`, which raises the
            // A13 tile ("Couldn't finish this video / Nothing was saved to Photos. Your clip is still here.")
            // with a Retry. The clip is not trapped: Retry re-enqueues it, and the swipe-up cut still destroys
            // it (a failed frame is still `.rendering`, so `finishCut` runs `stopRenderForCut`).
            //
            // `p2ObscureFailures` STAYS, and now reads 0 or 1 per render rather than a per-frame tally — the
            // throw ends the render on the first nil. Zero on a render that failed some other way, one on a
            // render this raised: which is exactly the question the diag line is read for.
            guard let obscured = obscurer.obscure(frame.image, blurring: blur, style: style, quality: .develop)
            else {
                diag.p2ObscureFailures += 1
                throw VideoRenderError.obscureFailed(frameIndex: frame.frameIndex, boxCount: blur.count)
            }
            diag.p2Obscure += CFAbsoluteTimeGetCurrent() - _o0   // TEMP diagnostic (X63)

            // SHOW THE WORK. The tile has always been a grey placeholder while a clip renders, and on a long clip
            // that is a blank rectangle for minutes with no way to tell progress from a stall. Carl asked for the
            // latest render instead.
            //
            // `obscured` is the frame AFTER the obscurer has run — the exact pixels about to be written into the
            // sealed render, so from the pass boundary onward the tile shows the user precisely what they are
            // getting. Pass 1 publishes the un-obscured frame instead (see there): it has no verdicts yet, and the
            // tile is a local surface for the photographer who was present. Neither image is ever written or sent.
            //
            // TURNED THE WAY THE FINISHED CLIP WILL BE, and only ever turned — `displayOriented` applies the
            // render's own `transform`, the same one `writerInput` carries, so the tile cannot disagree with the
            // movie about which way up it is. A no-op on the `.deferred` path, where the rotation is already in
            // these pixels; see `displayOriented` for why that matters rather than being tidied away.
            //
            // Rate-limited on the SAME clock as the progress tick, so a 3758-frame clip hands out about four
            // images a second rather than 3758. A human reads that as live.
            if let onLatestRenderedFrame {
                let now = CFAbsoluteTimeGetCurrent()
                if Self.shouldPublishProgress(now: now, lastPublish: lastRenderedFramePublish, force: false) {
                    lastRenderedFramePublish = now
                    onLatestRenderedFrame(Self.displayOriented(obscured, transform: transform))
                }
            }

            let _w0 = CFAbsoluteTimeGetCurrent()
            // X63 fail-loud escape — a stalled/failed AVAssetWriter leaves isReadyForMoreMediaData
            // false forever, sticking the progress bar with nothing thrown. Bound the wait: throw on
            // an explicit writer failure, or after writerReadyStallTimeout of a NON-ready writer, so
            // the kick() catch runs _onRenderFailed and clears the tile (loud Retry, not silent hang).
            let _readyWaitStart = CFAbsoluteTimeGetCurrent()
            // Belt-and-braces bookkeeping (see `audioSiblingFinishGrace`): the audio count this wait STARTED at, so
            // "the pump has produced nothing placeable during this wait" is a fact rather than an impression.
            let _audioAtWaitStart = diag.audioSamples
            var _forcedFinishAttempted = false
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
                    // Authoritative re-read of the lookahead: `none` here genuinely means nothing was held, and
                    // `invalid` means a sample was held that could never have been placed.
                    diag.pendingAudioPTS = pendingAudio.map { CMSampleBufferGetPresentationTimeStamp($0) }

                    // THE PROBE — the one measurement that settles what is still NOT established: WHY the video
                    // input goes permanently non-ready. An unfinished sibling input is the necessary condition we
                    // keep assuming, but the obvious model does not fit the device data (video sat at 3.670,
                    // BEHIND audio at 4.011, and "the writer holds whichever input is ahead" predicts video should
                    // have been free). So finish the sibling and WATCH, rather than argue about it for a fourth
                    // build. If video flips ready inside the window, the unfinished sibling is proven to be the
                    // cause; if it does not, that whole theory is dead and we look elsewhere. Either result is
                    // decisive, and this runs on the throw path only — the render is already lost, so a two-second
                    // poll costs a failing render nothing and a healthy one not even that.
                    if audioWriterIn != nil, !audioFinished {
                        finishAudioInput()
                        var released = false
                        let probeStart = CFAbsoluteTimeGetCurrent()
                        while CFAbsoluteTimeGetCurrent() - probeStart < Self.stallFinishProbeWindow {
                            if writerInput.isReadyForMoreMediaData { released = true; break }
                            Thread.sleep(forTimeInterval: 0.01)
                        }
                        diag.stallReleasedByFinish = released
                    }
                    throw VideoRenderError.writerFailed(
                        "video writer stalled: not ready for more media for \(Int(Self.writerReadyStallTimeout))s "
                        + "(status=\(writer.status.rawValue))\(underlying)"
                        + " frame=\(frame.frameIndex) vpts=\(diagSeconds(pts))"
                        + " audioReady=\(diagBool(diag.stallAudioReady)) audioFinished=\(diagBool(diag.stallAudioFinished))"
                        + " audioAppended=\(diag.audioSamples) audioPendingPTS=\(diagSeconds(diag.pendingAudioPTS))"
                        + " audioNotReady=\(diag.audioNotReadyReturns) audioCeiling=\(diag.ceilingReturns)"
                        + " audioUnplaceable=\(diag.audioUnplaceable)"
                        + " stallReleasedByFinish=\(diagBool(diag.stallReleasedByFinish))")
                }
                // Interleave point 2 (A12), and the load-bearing one. When the video input goes non-ready on a
                // two-track writer, feeding the AUDIO input is the only thing that releases it. A spin that does
                // not drain here can only ever time out — which is precisely what every mic-on clip did.
                //
                // NO PTS CEILING HERE, AND `nil` IS HOW THAT IS SAID. Video is stuck AT `pts`, so a pump that
                // stops at `pts` appends nothing and the wait cannot end. It used to say the same thing with
                // `.positiveInfinity`, which is a TRAP and cost three builds: measured, `CMTimeCompare` puts an
                // INVALID `CMTime` GREATER than positive infinity (= 1), so the sentinel that is a no-op ceiling
                // for every numeric time is a hard blocking ceiling for exactly the class of value a read past the
                // end of the audio track returns. The sample parked in the lookahead and wedged the pump forever.
                // `nil` skips the compare instead of making it vacuous — see `audioPumpDecision`. Do not put a
                // `CMTime` back here.
                try pumpAudio(upTo: nil)

                // BELT AND BRACES (see `audioSiblingFinishGrace`). The `isNumeric` guard closes the hole we found;
                // this closes the SHAPE of it. If a whole second of waiting has produced no placed audio, the
                // sibling has nothing this writer will take, and leaving it open can only end in the 10 s guard
                // killing a render that was one `markAsFinished()` away from completing. Finish it and wait out
                // the rest of the grace — the invariant "a sibling with nothing more to say always gets finished"
                // becomes structural instead of resting on one narrow path, which is exactly what failed here.
                if !_forcedFinishAttempted, !audioFinished,
                   diag.audioSamples == _audioAtWaitStart,
                   CFAbsoluteTimeGetCurrent() - _readyWaitStart > Self.audioSiblingFinishGrace {
                    _forcedFinishAttempted = true
                    diag.audioForcedFinishes += 1
                    os_log("video render: the video input has refused data for %{public}.1fs at frame %{public}d while the audio pump placed nothing — finishing the audio input to release the writer. The render's sound may be cut short; a failed render would have lost the whole clip.",
                           log: .default, type: .error,
                           Self.audioSiblingFinishGrace, frame.frameIndex)
                    finishAudioInput()
                }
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
            emitProgress(pass: .obscuring, frameIndex: frame.frameIndex)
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
    ///
    /// THIS LOOP IS THE RENDER'S ONLY CHECKPOINT (AN4 A21 phase 3a). Both passes go through it, so parking here
    /// parks the whole render, and it is the one place in the render where nothing is half-done: the previous
    /// frame has been fully analysed or fully written, and the next sample has not been copied yet. Everything
    /// downstream of `copyNextSampleBuffer` — the decode, the obscure, Pass 2's audio interleave and its bounded
    /// ready-wait — is mid-frame work and none of it may be interrupted. In particular the wait sits AHEAD of
    /// Pass 2's `writerReadyStallTimeout` clock, so a paused render can never be mistaken for a wedged one.
    ///
    /// `pauseGate` is nil for every caller except the capture worker, which is the only one racing the camera.
    /// A nil gate costs one optional test per frame.
    ///
    /// IT IS ALSO WHERE THE CAPTURE GEOMETRY IS APPLIED (A24), and that is precisely why it goes here rather than
    /// in either pass. Both passes funnel through this loop, and both already pay for a
    /// `CIImage(cvPixelBuffer:)` -> `createCGImage` round trip on every frame — so inserting the upright, the
    /// aspect crop and the quality scale between those two lines costs one more CoreImage node in a rasterisation
    /// that was happening anyway, and it means Pass 1's timeline, Pass 2's pixels, the poster and the movie all
    /// see the SAME frame by construction. Doing it in the two passes separately would be two chances to disagree.
    private static func streamFrames(asset: AVURLAsset, track: AVAssetTrack,
                                     geometry: CaptureGeometry = .legacyPreBaked,
                                     pauseGate: RenderPauseGate? = nil,
                                     cancelledRenderID: (() -> UUID?)? = nil,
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
        while true {
            // THE CHECKPOINT. Before the next sample is copied, and therefore before anything is half-done. The
            // reader's status is re-read AFTER the wait rather than before it, because an arbitrary amount of
            // wall-clock time can pass in here and a status read from before the pause would be stale.
            pauseGate?.waitWhilePaused()
            // AND THE STOP, at the same checkpoint and no other. A user-asked-for Discard or Pause throws here,
            // where the previous frame is fully handled and the next sample has not been copied — so nothing is
            // half-written. It sits AFTER the pause wait deliberately: a render parked for a recording wakes on
            // the gate's broadcast and then finds this, rather than staying parked until the recording ends.
            // It is also ahead of Pass 2's ready-wait, so the 10-second writer-stall clock can never span a stop.
            if let cancelledID = cancelledRenderID?() { throw VideoRenderError.cancelled(cancelledID) }
            guard reader.status == .reading, let sample = readerOutput.copyNextSampleBuffer() else { break }
            try autoreleasepoolThrowing {
                defer { CMSampleBufferInvalidate(sample) }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { return }
                let sourceCI = CIImage(cvPixelBuffer: pixelBuffer)
                // The geometry, applied in the SAME rasterisation the decode already needed. A `.legacyPreBaked`
                // clip gets the image and its own extent back untouched, so this line is a no-op for every
                // already-final movie and the legacy branch renders exactly as it always did.
                let (prepared, bounds) = geometry.prepare(sourceCI)
                guard let frameCG = sharedObscurerContext.createCGImage(prepared, from: bounds) else { return }
                try body(FrameRef(image: frameCG, frameIndex: frameIndex), pts)
                frameIndex += 1
            }
        }
        if reader.status == .failed {
            throw VideoRenderError.readerFailed(reader.error.map { String(describing: $0) } ?? "reader failed mid-stream")
        }
    }

    /// THE DEVELOPING PICTURE, TURNED THE WAY THE FINISHED CLIP WILL BE (Carl, 2026-08-07: "turn it the way it
    /// would look when finished").
    ///
    /// The Light Table draws `latestRenderedFrame` on two surfaces — the strip tile (`scaledToFill`) and the loupe
    /// (aspect-FIT) — and NEITHER applies an orientation of its own: both hand the image straight to
    /// `Image(decorative:scale:orientation: .up)`. So whatever shape leaves here is the shape the photographer
    /// sees for the length of the render. Orienting once, HERE, is what makes the two surfaces incapable of
    /// disagreeing; correcting it in each view is the shape that drifts apart the first time one of them changes.
    ///
    /// `transform` is the render's OWN — the same value `writerInput.transform` is about to carry — so the preview
    /// and the sealed movie are turned by one number, read once, and cannot diverge. Which branch is running
    /// decides whether there is anything to do:
    ///
    ///   * `.deferred` (every clip captured since A24) — `streamFrames` already ran `CaptureGeometry.prepare`, so
    ///     the rotation is IN THE PIXELS and the transform is `.identity`. This returns the image untouched, and
    ///     that is not an accident to be tidied away later: rotating here as well would turn every portrait clip
    ///     on its side, which is precisely the bug this function is named for.
    ///   * `.legacyPreBaked` (a pre-A24 clip, a Stream recipient re-mask) — the rotation lives on the TRACK, so
    ///     every streamed frame is in the movie's native, unrotated space while the sealed movie will display
    ///     turned. That is the only branch where a preview frame can lie about which way up the clip is, and this
    ///     is where that stops.
    ///
    /// DISPLAY-ONLY, AND OUT OF THE RENDER'S WAY. Nothing downstream reads this image: Pass 2 writes `obscured`,
    /// not this, and the timeline's boxes stay in the render's own space. A rotation applied here therefore cannot
    /// reach the sealed movie, the poster, or any face geometry. It costs one CIImage pass at most four times a
    /// second, and on the common path it costs nothing at all.
    ///
    /// A frame that will not rasterise comes back unrotated rather than failing the render — the render is the
    /// load-bearing thing here and a preview tile is not worth throwing it away for.
    static func displayOriented(_ image: CGImage, transform: CGAffineTransform) -> CGImage {
        guard !transform.isIdentity else { return image }
        let rotated = CIImage(cgImage: image).transformed(by: transform)
        let extent = rotated.extent
        guard extent.width >= 1, extent.height >= 1,
              extent.minX.isFinite, extent.minY.isFinite,
              extent.width.isFinite, extent.height.isFinite else { return image }
        // A rotation about the origin leaves the extent off in a negative quadrant; move it back so the
        // rasterised image starts at zero rather than being cropped to whatever happens to overlap it.
        let normalized = rotated.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        return sharedObscurerContext.createCGImage(normalized,
                                                   from: CGRect(origin: .zero, size: extent.size)) ?? image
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

    /// Format a `CMTime` for the diagnostic line: seconds to 3 decimals, `none` for nil, `invalid` for a time that
    /// is not numeric.
    ///
    /// TWO WORDS, NOT ONE, AND THAT DISTINCTION IS THE POINT. This used to collapse both cases into `none`, and
    /// collapsing them is what concealed the build-2230 wedge: the diag line read `pendingPTS=none`, which every
    /// reader took to mean "the lookahead was empty" — while the lookahead was in fact holding one unplaceable
    /// sample and re-failing on it about five thousand times. A field that reports "nothing is wrong" and "the
    /// exact thing that is wrong" with the same word is worse than no field. `nan`/`inf`/a garbage magnitude are
    /// still never printed: a diagnostic that can print plausible nonsense is worse than one that prints nothing.
    static func diagSeconds(_ time: CMTime?) -> String {
        guard let time else { return "none" }
        guard time.isNumeric else { return "invalid" }
        let seconds = CMTimeGetSeconds(time)
        guard seconds.isFinite else { return "invalid" }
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

    // TEMP diagnostic (X63) — REMOVE after measuring. Appends TWO lines per video render ATTEMPT to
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
    // TWO LINES SINCE A91: a START line at `renderMovie` entry (`OUTCOME=started`, same fixed field shape,
    // every counter still zero) and the OUTCOME line from the `defer` (`OUTCOME=ok` / `OUTCOME=FAILED`). The
    // `defer` covers a return and a throw, but not a render the PROCESS DIED INSIDE — a kill, a Jetsam, a
    // crash — which used to leave no evidence at all. A started line with no outcome line after it is the
    // finding: a render was in flight when the process ended. Readers that want outcomes must therefore
    // select on `OUTCOME=ok` / `OUTCOME=FAILED`, never take "the last line" as a finished render.
    //
    // The line also carries the A12 audio-interleave sections — `VTR` / `ATR` (both source tracks' time ranges,
    // the timestamp-origin comparison), `AUD` (how the audio input was configured, what actually went through it,
    // and BOTH arms of the pump's early-return branch — `notReady` and `ceilingReturns` — plus the reader's own
    // terminal status), and `STALL` (both inputs' state at the instant a Pass-2 ready-wait gave up, including the
    // `releasedByFinish` probe). See `RenderDiag` for why each one is there.
    //
    // The full current shape of one line, so two device runs can be diffed field-by-field:
    //   <ISO-8601 wall-clock start, e.g. 2026-08-08T09:41:07Z>
    //   estFrames=<n> hasPass1=<bool> frame=<w>x<h> total=<ms>ms load=<ms>ms
    //   P1[wall=<ms> recog=<ms> frames=<n> recogPerFrame=<ms>ms]
    //   A70R[fanOut=<ms> tiled=<ms> rot=<ms> merge=<ms> embed=<ms> failClosedFrames=<n>]
    //   A67[missedTrackFrames=<n> longestGap=<n> heldTrackFrames=<n> expiredTracks=<n>]
    //   A82F[tracks=<n> obs1=<n> obs2to5=<n> obs6to30=<n> obs31plus=<n>
    //        handoffs=<n> zeroGap=<n> medGap=<f|-> medObs=<f|->]
    //   A87[demoted=<n> bridged=<n>]
    //   G12[backfilled=<n> segs=<n> anchorless=<n> heldAmb=<n> heldJump=<n> heldGap=<n>
    //       heldRival=<n> heldEdge=<n>]
    //   P2[wall=<ms> obscure=<ms> write=<ms> frames=<n> obscurePerFrame=<ms>ms]
    //   A69[obscureFailures=<n>]
    //   A70O[seg=<ms> graph=<ms> raster=<ms> boxes=<n> boxesPerFrame=<f> maxBoxW=<px> emptyBoxFrames=<n>]
    //   audioSamples=<n> finish=<ms>ms
    //   VTR[start=<s|none|invalid> dur=<s> scale=<n>] ATR[<same, or none>]
    //   AUD[cfg=<settings|passthrough|none> canAdd=<bool|none> firstPTS=<s> lastPTS=<s> pendingPTS=<s|none|invalid>
    //       notReady=<n> ceilingReturns=<n> unplaceable=<n> forcedFinish=<n> readerStatus=<n|none> readerError=<s|none>]
    //   STALL[none] | STALL[frame=<n> vpts=<s> audioReady=<bool|none> audioFinished=<bool|none> status=<n>
    //                      appended=<n> releasedByFinish=<bool|none>]
    //   OUTCOME=started | OUTCOME=ok | OUTCOME=FAILED error=<description>
    private static func appendVideoRenderDiag(_ diag: RenderDiag, asStart: Bool = false) {
        let line = diagLine(diag, asStart: asStart)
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

    /// A70 — the diag line's leading wall-clock stamp. ISO-8601 in UTC with an explicit POSIX locale and a
    /// fixed format, so the stamp does NOT move with the phone's region settings: two devices in two
    /// timezones have to produce lines that sort and diff against each other, which is the whole use of this
    /// file. Built once (a `DateFormatter` is expensive to construct, and this runs on every render).
    private static let diagTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f
    }()

    /// THE LOCALE EVERY DECIMAL ON THE DIAG LINE IS FORMATTED IN: none. `String(format:)` handed a nil locale
    /// formats in the C locale, so the separator is a dot on every device. A locale-aware formatter would write
    /// `medObs=13,5` and break every downstream diff of this file — and that is not a hypothetical about some
    /// other continent: the region on this project's own simulator and phones is South Africa, which formats
    /// decimals with a comma. `Locale.current` here ALREADY writes `13,5`.
    ///
    /// IT IS A NAMED CONSTANT BECAUSE THE OUTPUT ALONE CANNOT PROVE THE PROPERTY. Whether a device-locale
    /// formatter is visible in the text depends entirely on the region the host happens to be set to — a
    /// default en_US simulator (which is what CI runs) prints a dot either way, so "assert the line contains a
    /// dot" would pass under the bug there while failing here. A test may not rest on a host setting. Naming
    /// the choice makes it assertable directly (`XCTAssertNil`), and `diagDecimal` taking it as a parameter it
    /// must HONOUR makes a hard-coded locale in the body assertable too. Both are checked, on any host, by
    /// `test_a82f_medianUsesADotDecimalSeparator`.
    static let diagDecimalLocale: Locale? = nil

    /// A one-decimal statistic for the diag line, or `-` when there was no distribution at all — which is NOT
    /// the same fact as a value of zero and must not print as one.
    ///
    /// One decimal because the median of an even-sized set of frame counts is genuinely a `.5`, and rounding it
    /// away would invent a number nobody measured. `locale` defaults to `diagDecimalLocale` (nil, the C locale);
    /// it is a parameter only so a test can prove the function honours it rather than reaching for the device's.
    static func diagDecimal(_ value: Double?,
                            locale: Locale? = VideoRenderWorker.diagDecimalLocale) -> String {
        guard let value else { return "-" }
        return String(format: "%.1f", locale: locale, value)
    }

    /// The line itself, split out of the append so a test can read what a render WOULD write without going near
    /// Application Support. Pure — it formats `diag` and touches nothing else — which is the only reason a field
    /// like `A69` can be asserted on at all: the append it used to live inside writes to a real file and returns
    /// nothing, so the one thing worth checking (that the number reaches the line) had no seam to check it from.
    ///
    /// The A70 wall-clock stamp KEEPS that purity: it is read from `diag.startedAt`, captured when the diag was
    /// made, not from the clock at write time — so the same diag still formats to the same string.
    ///
    /// `asStart` (A91) formats the START line written at `renderMovie` entry: the SAME fixed field shape —
    /// every section present, every counter still zero — closed by `OUTCOME=started` instead of ok/FAILED.
    /// One formatter for both lines on purpose: the shapes cannot drift apart if only one function builds them.
    static func diagLine(_ diag: RenderDiag, asStart: Bool = false) -> String {
        func ms(_ s: Double) -> String { String(format: "%.0f", s * 1000) }
        func per(_ s: Double, _ n: Int) -> String { n > 0 ? String(format: "%.1f", s * 1000 / Double(n)) : "-" }
        // A track's range, or the single word `none` when there was no such track (or its properties would not
        // read). Printed for BOTH tracks so the two origins can be compared at a glance.
        func range(_ r: CMTimeRange?, _ scale: CMTimeScale?) -> String {
            guard let r else { return "none" }
            return "start=\(diagSeconds(r.start)) dur=\(diagSeconds(r.duration)) scale=\(scale.map { "\($0)" } ?? "-")"
        }
        func px(_ v: CGFloat) -> String { String(format: "%.0f", v) }
        func mean(_ total: Int, _ n: Int) -> String { n > 0 ? String(format: "%.2f", Double(total) / Double(n)) : "-" }
        let totalWall = CFAbsoluteTimeGetCurrent() - diag.t0
        // A91 — `started` names the entry line; the outcome pair keeps its exact former shape. A start line
        // never carries an error: it is written before anything can fail.
        let outcome = asStart
            ? " OUTCOME=started"
            : (diag.error.map { " OUTCOME=FAILED error=\($0)" } ?? " OUTCOME=ok")
        // A70 — THE LINE IS DATED. Everything else here is relative, so a diag file pulled off a phone could
        // not be placed in time at all: the last investigation dated its lines from the file's mtime plus
        // which fields happened to be present, and lost an hour to it. ISO-8601 in UTC with a fixed POSIX
        // locale, so two phones in two timezones produce lines that sort and diff against each other.
        let stamp = Self.diagTimestampFormatter.string(from: diag.startedAt)
        // A70R — the recognition split, INSIDE `P1[recog=]`. `tiled` and `rot` are CPU time in slots that run
        // CONCURRENTLY, so they do not sum to `fanOut` and must not be read as if they did; `fanOut` is the
        // wall figure. `failClosedFrames` is how many frames the detector could not decide, each of which put
        // a WHOLE-FRAME box into Pass 2 — read it against `P1[frames=]` and against A70O's `maxBoxW`.
        let recogSection = "A70R[fanOut=\(ms(diag.p1DetectFanOut)) tiled=\(ms(diag.p1DetectTiled)) "
            + "rot=\(ms(diag.p1DetectRotations)) merge=\(ms(diag.p1Merge)) "
            + "embed=\(ms(diag.p1EmbedMatch)) failClosedFrames=\(diag.p1FailClosedFrames)]"
        // A70O — the obscure split, INSIDE `P2[obscure=]`, plus the box sizing that is the prime suspect for
        // two clips differing 3x in obscure cost. `graph` near zero with `raster` carrying the cost is the
        // EXPECTED reading (CoreImage is lazy); `emptyBoxFrames` are frames the obscurer early-returned on
        // and so are nearly free, and `maxBoxW` drives the feather radius and therefore two full-resolution
        // morphology + Gaussian chains.
        // A82F — TRACK FRAGMENTATION, the instrument the A70 tracker rewrite is measured against. A67 above
        // measures holes INSIDE a track's span; this measures the track ENDING and another one starting,
        // which is what fragmentation actually is and what A67 reads as zero. `handoffs` is how many tracks
        // are followed by a later-starting track; `zeroGap` is how many of those successors began the VERY
        // NEXT frame, which is one person cut in two rather than two people minutes apart. `obs1` IS the
        // single-observation track count — the same fact, so it is not printed twice.
        //
        // THE HANDOFF RULE IS PURELY TEMPORAL: it does not check the two boxes are near each other. Coupling
        // this meter to the geometry the rewrite is about to change would destroy the before/after
        // comparability it exists for. See `VideoTrackTimeline.MissedFrameStats.handoffGaps`.
        let fragmentSection = "A82F[tracks=\(diag.p1TrackCount) obs1=\(diag.p1Obs1Tracks) "
            + "obs2to5=\(diag.p1Obs2to5Tracks) obs6to30=\(diag.p1Obs6to30Tracks) "
            + "obs31plus=\(diag.p1Obs31PlusTracks) handoffs=\(diag.p1HandoffCount) "
            + "zeroGap=\(diag.p1ZeroGapHandoffs) medGap=\(Self.diagDecimal(diag.p1MedianHandoffGap)) "
            + "medObs=\(Self.diagDecimal(diag.p1MedianObservations))]"
        // A87 — the corroboration floor's work on this render: observations demoted to blur on kept tracks,
        // and evidence-less dips the fail-closed bridge held clear. Filled at the Pass-2 boundary on BOTH the
        // fresh-analysis and timeline-override paths (unlike A82F, which only Pass 1 fills), because the
        // floor is applied at render time and bites on re-renders of sealed timelines. Both fields present
        // on every line, including OUTCOME=FAILED — a render that failed before the Pass-2 boundary simply
        // reads 0, which is the fixed-shape rule every section on this line follows.
        let clearanceSection = "A87[demoted=\(diag.a87FloorDemoted) bridged=\(diag.a87BridgeHeld)]"
        // G12 — the continuity backfill's work, as its OWN sibling section so A87 stays byte-identical
        // between pre- and post-G12 lines (diffing device runs is the entire use of this file). Same
        // fixed-shape rule as every section: all eight fields on every line, zeros included, failures
        // included. Invariant against A87: demoted + bridged + backfilled = the evidence-less
        // non-ambiguous observations on kept, non-editorial tracks.
        let backfillSection = "G12[backfilled=\(diag.g12Backfilled) segs=\(diag.g12Segments) "
            + "anchorless=\(diag.g12Anchorless) heldAmb=\(diag.g12HeldAmb) "
            + "heldJump=\(diag.g12HeldJump) heldGap=\(diag.g12HeldGap) "
            + "heldRival=\(diag.g12HeldRival) heldEdge=\(diag.g12HeldEdge)]"
        let obscureSection = "A70O[seg=\(ms(diag.p2Segmentation)) graph=\(ms(diag.p2MaskGraph)) "
            + "raster=\(ms(diag.p2Rasterise)) boxes=\(diag.p2Boxes) "
            + "boxesPerFrame=\(mean(diag.p2Boxes, diag.p2Frames)) maxBoxW=\(px(diag.p2MaxBoxWidth)) "
            + "emptyBoxFrames=\(diag.p2EmptyBoxFrames)]"
        // VTR / ATR — the two source tracks' time ranges: the origin comparison.
        // AUD — what the audio input was configured as, and what actually went through it.
        // STALL — the state of both inputs at the instant the Pass-2 ready-wait gave up (`none` = no stall).
        // Always emitted, in a fixed order, present-or-`none`: a line whose fields come and go cannot be diffed
        // between two device runs, and diffing runs is the entire use of this file.
        let audioSection = "AUD[cfg=\(diag.audioConfig ?? "none") canAdd=\(diagBool(diag.audioCanAdd)) "
            + "firstPTS=\(diagSeconds(diag.firstAudioPTS)) lastPTS=\(diagSeconds(diag.lastAudioPTS)) "
            + "pendingPTS=\(diagSeconds(diag.pendingAudioPTS)) notReady=\(diag.audioNotReadyReturns) "
            + "ceilingReturns=\(diag.ceilingReturns) unplaceable=\(diag.audioUnplaceable) "
            + "forcedFinish=\(diag.audioForcedFinishes) "
            + "readerStatus=\(diag.audioReaderStatus.map { "\($0)" } ?? "none") "
            + "readerError=\(diag.audioReaderError ?? "none")]"
        let stallSection: String
        if let stallFrame = diag.stallFrameIndex {
            stallSection = "STALL[frame=\(stallFrame) vpts=\(diagSeconds(diag.stallVideoPTS)) "
                + "audioReady=\(diagBool(diag.stallAudioReady)) audioFinished=\(diagBool(diag.stallAudioFinished)) "
                + "status=\(diag.stallWriterStatus.map { "\($0)" } ?? "-") "
                + "appended=\(diag.stallAudioSamples.map { "\($0)" } ?? "-") "
                + "releasedByFinish=\(diagBool(diag.stallReleasedByFinish))]"
        } else {
            stallSection = "STALL[none]"
        }
        let line = "\(stamp) "
            + "estFrames=\(diag.estimatedFrames) hasPass1=\(diag.hasPass1) "
            // A70 — THE RESOLUTION, and the field whose absence made any two runs incomparable. Every cost on
            // this line is per-pixel and video ships at 1080p or 4K: a 4x swing with nothing recorded.
            + "frame=\(diag.frameWidth)x\(diag.frameHeight) "
            + "total=\(ms(totalWall))ms load=\(ms(diag.loadWall))ms "
            + "P1[wall=\(ms(diag.p1Wall)) recog=\(ms(diag.p1Recognize)) frames=\(diag.p1Frames) recogPerFrame=\(per(diag.p1Recognize, diag.p1Frames))ms] "
            + "\(recogSection) "
            // A67 — `longestGap` is capped by `VideoTrackAnalyser.trackExpiryFrames` by construction, so
            // `expiredTracks` is the field that says whether that horizon is biting. Read them together.
            + "A67[missedTrackFrames=\(diag.p1MissedTrackFrames) longestGap=\(diag.p1LongestGap) heldTrackFrames=\(diag.p1HeldTrackFrames) expiredTracks=\(diag.p1ExpiredTracks)] "
            // A82F — fragmentation, immediately after A67 because it is the SAME sealed timeline read for the
            // defect A67 cannot see. Read the two together: A67 all-zero with A82F handoffs non-zero is the
            // shape that says "the tracker is not gapping, it is giving up and starting again".
            + "\(fragmentSection) "
            // A87 — beside A82F: fragmentation says how the tracker cut people up, this says how much of a
            // kept track's clearance the corroboration floor took back at render time.
            // G12 — beside A87: what the continuity backfill gave back, and which holds kept the rest.
            + "\(clearanceSection) \(backfillSection) "
            + "P2[wall=\(ms(diag.p2Wall)) obscure=\(ms(diag.p2Obscure)) write=\(ms(diag.p2Write)) frames=\(diag.p2Frames) obscurePerFrame=\(per(diag.p2Obscure, diag.p2Frames))ms] "
            // A69 — the obscure-failure count, in the SAME bracketed shape as A67 above so the two read alike.
            // It sits next to P2 because that is the pass it happened in. Now that the render THROWS on the
            // first nil it reads 0 or 1: a 1 beside `OUTCOME=FAILED` names the obscurer as the cause of that
            // failure, which is what separates it from a writer stall on the same line.
            + "A69[obscureFailures=\(diag.p2ObscureFailures)] "
            + "\(obscureSection) "
            + "audioSamples=\(diag.audioSamples) finish=\(ms(diag.finishWall))ms "
            + "VTR[\(range(diag.videoTimeRange, diag.videoTimeScale))] ATR[\(range(diag.audioTimeRange, diag.audioTimeScale))] "
            + "\(audioSection) \(stallSection)\(outcome)\n"
        return line
    }
}

private func autoreleasepoolThrowing(_ body: () throws -> Void) throws {
    var thrown: Error?
    autoreleasepool {
        do { try body() } catch { thrown = error }
    }
    if let thrown { throw thrown }
}
