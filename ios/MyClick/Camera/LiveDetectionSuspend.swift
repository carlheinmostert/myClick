import Foundation

/// THE ONE PLACE the live viewfinder decides whether the recognition OVERLAY pass should be SUSPENDED
/// because a capture burst is being obscured (wave-suspend-detect — the rapid-fire MEMORY / Jetsam fix).
///
/// WHY THIS EXISTS. The remaining memory hog during a rapid-fire burst is the LIVE PREVIEW recognition: the
/// per-frame detect -> embed -> match (Vision + MobileFaceNet) that draws the live face overlay keeps
/// running at the throttled cadence WHILE the capture obscure pass (already capped at one in flight) churns
/// through full-res person-segmentation. The live overlay's working set sits ON TOP of the obscure pass and
/// is what tips the process over. So while a burst is in flight we SKIP the live overlay pass entirely — no
/// Vision request, no embedding on preview frames — freeing its memory / GPU working set for the obscure
/// pass. The preview IMAGE keeps drawing (framing is unaffected); only the recognition overlay pauses.
///
/// This is LIVE PREVIEW ONLY. It NEVER touches capture-time obscuring: every captured photo still gets the
/// full detection + obscure pass on the `CapturePipeline` (fail-closed), so a photo captured DURING the
/// suspend window is still fully obscured. The decision is a pure two-input boolean so it can be unit-tested
/// with no camera, no images, and no timing.
enum LiveDetectionSuspend {
    /// The pure decision: should the live preview run its detect -> embed -> match overlay pass right now?
    ///
    /// Returns `false` (SKIP the overlay pass) ONLY when BOTH a burst is in flight AND the lever is enabled.
    /// In every other case it returns `true` (run detection as normal):
    ///   - lever OFF  -> always run (the A/B baseline / old behaviour), even mid-burst;
    ///   - no burst   -> always run, regardless of the lever.
    /// Pure and total — no side effects, no clock — so it pins the lever's contract directly.
    static func shouldRunLiveDetection(burstInFlight: Bool, pauseEnabled: Bool) -> Bool {
        !(burstInFlight && pauseEnabled)
    }

    /// The complement, for readers that want the affirmative "are we suspended right now?" phrasing. True
    /// exactly when the overlay pass is skipped: a burst is in flight AND the lever is on.
    static func isSuspended(burstInFlight: Bool, pauseEnabled: Bool) -> Bool {
        burstInFlight && pauseEnabled
    }
}

/// A tiny lock-guarded mirror of the two suspend inputs, so the CAMERA BACKGROUND QUEUE (the frame callback)
/// can read the live suspend decision without touching main-actor `@Published` state or `AppSettings`
/// directly (which would be a data race across queues). Both inputs are written from the main thread — the
/// `pauseEnabled` lever when the toggle changes / the camera opens, and `burstInFlight` whenever
/// `processingCount` crosses zero — and read on the camera queue via `shouldRunLiveDetection()`. The lock is
/// held only around two `Bool` reads/writes, so it is effectively free on the frame path.
final class LiveDetectionSuspendController {
    private let lock = NSLock()
    private var pauseEnabled: Bool
    private var burstInFlight: Bool

    /// Seed the lever from the persisted setting (the camera reads it live thereafter). `burstInFlight`
    /// starts false — no capture is in flight at construction.
    init(pauseEnabled: Bool = AppSettings.pauseDetectionDuringBurstDefault) {
        self.pauseEnabled = pauseEnabled
        self.burstInFlight = false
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

    /// The live decision read on the CAMERA QUEUE: run the overlay detect pass this frame, or skip it?
    /// Snapshots both inputs under the lock and defers to the pure `LiveDetectionSuspend` decision.
    func shouldRunLiveDetection() -> Bool {
        lock.lock(); let p = pauseEnabled, b = burstInFlight; lock.unlock()
        return LiveDetectionSuspend.shouldRunLiveDetection(burstInFlight: b, pauseEnabled: p)
    }
}
