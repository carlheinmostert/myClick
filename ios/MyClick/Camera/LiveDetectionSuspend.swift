import Foundation

/// THE ONE PLACE the live viewfinder decides whether the recognition OVERLAY pass should be SUSPENDED —
/// because a capture burst is being obscured (wave-suspend-detect — the rapid-fire MEMORY / Jetsam fix), or
/// because a CLIP IS RECORDING (workline AN4 A21 — the shared-queue STARVATION fix).
///
/// WHY THIS EXISTS (the burst arm). The remaining memory hog during a rapid-fire burst is the LIVE PREVIEW
/// recognition: the per-frame detect -> embed -> match (Vision + MobileFaceNet) that draws the live face
/// overlay keeps running at the throttled cadence WHILE the capture obscure pass (already capped at one in
/// flight) churns through full-res person-segmentation. The live overlay's working set sits ON TOP of the
/// obscure pass and is what tips the process over. So while a burst is in flight we SKIP the live overlay
/// pass entirely — no Vision request, no embedding on preview frames — freeing its memory / GPU working set
/// for the obscure pass. The preview IMAGE keeps drawing (framing is unaffected); only the overlay pauses.
///
/// WHY THE SECOND ARM EXISTS (the recording arm, AN4 A21). The same 4 Hz detect -> embed -> match runs
/// SYNCHRONOUSLY on the camera's sample-buffer queue, which is also the queue that feeds the recorder's
/// video track and — until A21 — the microphone's too. Build 2235 measured what that costs on a real phone
/// across one 11.6 s mic-on clip: 212 video frames over 11.60 s is 18.3 fps against a 30 fps target (39% of
/// the picture lost), and `maxAudioGapMs=871` says the delegate queue was blocked for the better part of a
/// second in one stretch. Earlier runs on 2234 lost ~40% of the AUDIO instead — same cause, different
/// victim depending on where the contention landed. The 4 Hz pass is the single heaviest item on that
/// queue, so it stands down for the length of a recording. There is no new mechanism here and no new
/// locking: it is the burst lever's own machinery given a second input.
///
/// THIS DOES NOT WEAKEN THE OBSCURING GUARANTEE, and the reason is structural rather than a judgement call.
/// The live preview is NEVER saved — not one pixel of it reaches Photos or the pocket. What IS saved is the
/// recorded original, and that is fully re-analysed frame by frame by `VideoRenderWorker` Pass 1 at develop
/// time, at the live operating point, fail-closed. So the recognition that decides what a viewer ever sees
/// happens in full, later, on the real frames. The visible cost is confined to the PREVIEW: while
/// recording, the stranger blur boxes drawn over the viewfinder go stale by up to one cadence interval
/// (~250 ms) plus however long the clip runs, because the last pre-recording boxes are composited forward.
/// Carl accepted that trade explicitly.
///
/// This is LIVE PREVIEW ONLY. It NEVER touches capture-time obscuring: every captured photo still gets the
/// full detection + obscure pass on the `CapturePipeline` (fail-closed), so a photo captured DURING the
/// suspend window is still fully obscured. The decision is a pure three-input boolean so it can be
/// unit-tested with no camera, no images, and no timing.
enum LiveDetectionSuspend {
    /// The pure decision: should the live preview run its detect -> embed -> match overlay pass right now?
    ///
    /// Returns `false` (SKIP the overlay pass) when EITHER
    ///   - a burst is in flight AND the lever is enabled (the memory arm), OR
    ///   - a clip is recording (the starvation arm).
    /// In every other case it returns `true` (run detection as normal).
    ///
    /// THE TWO ARMS ARE GATED DIFFERENTLY, ON PURPOSE. The burst arm answers to `pauseEnabled` — the
    /// user-facing "Pause detection during burst" toggle, whose OFF position exists to reproduce exactly the
    /// pre-lever behaviour for an A/B. The recording arm answers to NOTHING: it is the fix for a
    /// device-proven loss of picture and sound, not a memory optimisation, and letting a toggle named after
    /// bursts silently re-break a clip's audio would be precisely the silent fallback this project forbids.
    /// If a lever is ever wanted for it, it gets its own, named after what it does.
    ///
    /// Pure and total — no side effects, no clock — so it pins both contracts directly. `recordingInFlight`
    /// is defaulted so the burst arm's existing callers and tests read exactly as they did.
    static func shouldRunLiveDetection(burstInFlight: Bool,
                                       recordingInFlight: Bool = false,
                                       pauseEnabled: Bool) -> Bool {
        !((burstInFlight && pauseEnabled) || recordingInFlight)
    }

    /// The complement, for readers that want the affirmative "are we suspended right now?" phrasing. True
    /// exactly when the overlay pass is skipped: a burst is in flight AND the lever is on, or a clip is
    /// recording.
    static func isSuspended(burstInFlight: Bool,
                            recordingInFlight: Bool = false,
                            pauseEnabled: Bool) -> Bool {
        (burstInFlight && pauseEnabled) || recordingInFlight
    }
}

/// A tiny lock-guarded mirror of the three suspend inputs, so the CAMERA BACKGROUND QUEUE (the frame
/// callback) can read the live suspend decision without touching main-actor `@Published` state or
/// `AppSettings` directly (which would be a data race across queues). All three inputs are written from the
/// main thread — the `pauseEnabled` lever when the toggle changes / the camera opens, `burstInFlight`
/// whenever `processingCount` crosses zero, and `recordingInFlight` whenever `isRecordingVideo` flips — and
/// read on the camera queue via `shouldRunLiveDetection()`. The lock is held only around three `Bool`
/// reads/writes, so it is effectively free on the frame path.
final class LiveDetectionSuspendController {
    private let lock = NSLock()
    private var pauseEnabled: Bool
    private var burstInFlight: Bool
    private var recordingInFlight: Bool

    /// Seed the lever from the persisted setting (the camera reads it live thereafter). `burstInFlight` and
    /// `recordingInFlight` start false — no capture and no recording is in flight at construction.
    init(pauseEnabled: Bool = AppSettings.pauseDetectionDuringBurstDefault) {
        self.pauseEnabled = pauseEnabled
        self.burstInFlight = false
        self.recordingInFlight = false
    }

    /// Update the lever (main thread): the Settings toggle flipped, or the camera re-sourced it on open.
    func setPauseEnabled(_ enabled: Bool) {
        lock.lock(); pauseEnabled = enabled; lock.unlock()
    }

    /// Update the burst state (main thread): `true` while one or more captures are being obscured
    /// (`processingCount > 0`), `false` when the burst drains to zero.
    func setBurstInFlight(_ inFlight: Bool) {
        lock.lock(); burstInFlight = inFlight; lock.unlock()
    }

    /// Update the recording state (main thread): `true` from the moment a clip starts recording until the
    /// recorder hands the finished file back (AN4 A21). Driven from `ViewfinderModel.isRecordingVideo`'s
    /// `didSet` — the SAME shape `setBurstInFlight` is driven with from `processingCount`'s — so every path
    /// that starts or ends a recording, including ones added later, is covered by construction rather than
    /// by three hand-placed calls that a fourth path can forget.
    func setRecordingInFlight(_ inFlight: Bool) {
        lock.lock(); recordingInFlight = inFlight; lock.unlock()
    }

    /// The live decision read on the CAMERA QUEUE: run the overlay detect pass this frame, or skip it?
    /// Snapshots all three inputs under the lock and defers to the pure `LiveDetectionSuspend` decision.
    func shouldRunLiveDetection() -> Bool {
        lock.lock(); let p = pauseEnabled, b = burstInFlight, r = recordingInFlight; lock.unlock()
        return LiveDetectionSuspend.shouldRunLiveDetection(burstInFlight: b, recordingInFlight: r,
                                                          pauseEnabled: p)
    }
}
