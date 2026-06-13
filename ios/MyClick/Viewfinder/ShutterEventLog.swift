import Foundation
import os

/// THE SHUTTER RIG EVENT LOG (issue #153 item 55). A launch-arg-gated, in-memory + os_log timeline of the
/// three events that prove the synchronous-feedback contract, so a rig can real-tap the shutter rapidly and
/// assert the timing instead of trusting a human ear:
///
///   - `shutterPressed`    — the press lands (the finger). Recorded at the TOP of the press path.
///   - `feedbackFired`     — the HAPTIC press cue fired (`ShutterFeedback.fire()`; haptic-only since the item-55
///                           revert — the audible cue is iOS's own `capturePhoto` sound, also fired at the press).
///                           MUST sit within the press window of its `shutterPressed`, and there must be ZERO
///                           after the last press.
///   - `pipelineCompleted` — the async obscure pass for a capture finished. FREE to trail the burst; it is the
///                           background obscure work (#232) and proves the pipeline still runs after the press.
///
/// GATING. Off entirely unless `-ShutterEventLog` is on the launch arguments AND the build is DEBUG, so it adds
/// nothing to release and nothing to a normal run. When on, every record is also mirrored to `os_log` (category
/// `shutter-rig`) so a device/sim rig can pull the timeline from the unified log without attaching Xcode; the
/// in-memory `events` array is what an in-process XCUITest/host rig reads directly. Thread-safe (a lock) because
/// `feedbackFired` is recorded on the main thread at the press while `pipelineCompleted` lands from the capture
/// task — the rig must see a consistent, totally-ordered timeline.
///
/// This is OBSERVABILITY ONLY. The log records what the press path already does; it changes no feedback or capture
/// behaviour. The production feedback decision lives in `ShutterFeedback`; this just timestamps it for the rig.
final class ShutterEventLog {
    enum Kind: String {
        case shutterPressed
        case feedbackFired
        case pipelineCompleted
    }

    struct Event {
        let kind: Kind
        /// Monotonic instant (`CACurrentMediaTime`-style seconds), so the rig can compute deltas without
        /// wall-clock skew. Recorded with `Date` here for human-readable os_log; the rig reads `at`.
        let at: TimeInterval
    }

    /// Lazily-built shared instance, present only when the rig is on (DEBUG). `nil` in release and in any run
    /// that did not ask for the rig, so the wiring is a cheap optional-chain no-op on the hot press path. Built
    /// on first access AFTER `activateForRig()` may have run, so the `-ShutterFeedbackRig` harness (which forces
    /// the log on in its `init`) gets a live log even without the separate `-ShutterEventLog` flag.
    private static let lock = NSLock()
    private static var forcedOn = false
    private static var instance: ShutterEventLog?
    static var shared: ShutterEventLog? {
        #if DEBUG
        lock.lock(); defer { lock.unlock() }
        if let instance { return instance }
        let argOn = ProcessInfo.processInfo.arguments.contains("-ShutterEventLog")
        guard argOn || forcedOn else { return nil }
        let made = ShutterEventLog()
        instance = made
        return made
        #else
        return nil
        #endif
    }

    /// Force the event log on for the shutter-feedback rig, so a bare `-ShutterFeedbackRig` launch records a
    /// timeline without also needing `-ShutterEventLog`. Called from `ShutterFeedbackRig.init`. DEBUG-only
    /// effect; a no-op in release.
    static func activateForRig() {
        #if DEBUG
        lock.lock(); forcedOn = true; lock.unlock()
        #endif
    }

    private let lock = NSLock()
    private var storage: [Event] = []
    private let log = Logger(subsystem: "camera.myclick", category: "shutter-rig")
    /// The epoch the log started, so recorded instants are small relative seconds the rig can read at a glance.
    private let epoch = Date()

    /// A totally-ordered snapshot of the timeline so far. The rig reads this to assert: every `feedbackFired`
    /// is within the feedback window of a `shutterPressed`, and none follow the last press.
    var events: [Event] {
        lock.lock(); defer { lock.unlock() }; return storage
    }

    /// Record one event NOW. Called synchronously from the press path (`shutterPressed`/`feedbackFired`) and
    /// from the capture task (`pipelineCompleted`). Cheap: a lock, an append, one os_log line.
    func record(_ kind: Kind) {
        let at = Date().timeIntervalSince(epoch)
        lock.lock(); storage.append(Event(kind: kind, at: at)); lock.unlock()
        log.debug("shutter-rig: \(kind.rawValue, privacy: .public) @\(at, privacy: .public)s")
    }

    /// Clear the timeline so a rig can run several bursts in one launch and assert each independently.
    func reset() {
        lock.lock(); storage.removeAll(); lock.unlock()
    }
}
