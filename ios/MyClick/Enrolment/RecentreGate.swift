// MyClick/Enrolment/RecentreGate.swift
//
// The PURE held-stability decision for the re-centre beat between directed enrolment poses.
//
// The per-pose cadence is: SNAP (a pose banks) -> CONFIRM (shutter sound + haptic) -> RE-CENTRE (ask the
// subject to look straight again, and WAIT until they actually are) -> NEXT (announce the next pose). This
// gate owns the RE-CENTRE wait: fed each frame's "is the face frontal right now?" boolean plus the current
// time, it reports whether frontal has been HELD continuously for long enough that a single transient frame
// can't trip the advance.
//
// Why a held check, not a single frontal frame: a subject turning back to centre after a profile sweeps
// THROUGH frontal for a frame or two on the way to the next pose. Requiring a short continuous hold means
// the gate only opens when they have genuinely settled facing the camera, not merely passed through.
//
// Kept pure (no time source of its own, no AVFoundation, no model state) so the "held for N seconds"
// decision is unit-tested by feeding a scripted sequence of (frontal, time) pairs — see RecentreGateTests.

import Foundation

/// Tracks a continuous "looking straight at the camera" hold and reports when it has lasted long enough.
///
/// Drive it with `update(isFrontal:at:)` every frame during the re-centre beat. It returns the gate's state
/// for that frame:
///   - `.waiting` — not frontal yet (or the hold was just broken and is restarting).
///   - `.holding` — frontal, but not yet for the full required duration.
///   - `.satisfied` — frontal has been held continuously for at least `holdSeconds`; the caller advances to
///     the next pose. (Once satisfied, the caller stops feeding this gate and resets it for the next beat.)
///
/// A value type with `mutating` updates, so it is trivially testable with an injected clock and no engine.
struct RecentreGate {
    /// What the gate reports for the frame just fed.
    enum State: Equatable {
        /// Not frontal this frame — the hold has not started (or was broken). Keep prompting "look straight".
        case waiting
        /// Frontal, but the continuous hold is shorter than `holdSeconds`. Keep waiting.
        case holding
        /// Frontal held for the full `holdSeconds`: re-centred. The caller advances to the next pose.
        case satisfied
    }

    /// How long (seconds) a continuous frontal hold must last before the gate is satisfied. A short, calm
    /// beat: long enough that a frame passing through frontal mid-turn doesn't advance the sweep, short
    /// enough that a settled subject isn't kept waiting. Tuned on device.
    let holdSeconds: Double

    /// The time the CURRENT continuous frontal hold began, or nil when not currently frontal. Reset to nil
    /// the instant a non-frontal frame arrives, so the hold must be unbroken.
    private(set) var frontalSince: Double?

    init(holdSeconds: Double) {
        self.holdSeconds = holdSeconds
    }

    /// Advance the gate with this frame's frontal reading and timestamp. Returns the gate state for the frame.
    ///
    /// - A non-frontal frame breaks the hold (`frontalSince = nil`) and reports `.waiting`.
    /// - The first frontal frame after a break starts the hold and reports `.holding`.
    /// - A frontal frame whose hold has reached `holdSeconds` reports `.satisfied`.
    mutating func update(isFrontal: Bool, at time: Double) -> State {
        guard isFrontal else {
            frontalSince = nil
            return .waiting
        }
        let start: Double
        if let s = frontalSince {
            start = s
        } else {
            // Hold begins this frame.
            frontalSince = time
            start = time
        }
        return (time - start >= holdSeconds) ? .satisfied : .holding
    }

    /// Forget any in-progress hold, so the next frontal frame starts a fresh hold. Call when the re-centre
    /// beat begins (a pose just banked) and when it ends (the gate satisfied, or the beat abandoned).
    mutating func reset() {
        frontalSince = nil
    }
}
