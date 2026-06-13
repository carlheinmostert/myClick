import UIKit

/// THE SHUTTER-FEEDBACK SEAM (issue #153 item 55, Carl, verbatim: rapid shooting — "after I stop pressing,
/// the camera keeps audibly/haptically going off"). This is the one place the shutter's PRESS feedback is
/// DECIDED and FIRED, so there is exactly ONE trigger for it and it fires SYNCHRONOUSLY with the press, never
/// from anything that completes later.
///
/// WHY A SEAM, AND WHY HAPTIC-ONLY NOW (item 55 REVERT). Item 55 tried to fix the trailing sound by making the
/// capture SILENT (it read the still from the live video frame instead of `AVCapturePhotoOutput.capturePhoto`),
/// then made THIS seam play BOTH a haptic and the system camera-shutter sound (id 1108) as the sole audible cue.
/// That silent-capture topology wedged the camera on a real iPhone 17 Pro and broke the front/back flip, so the
/// camera path was reverted to the proven `AVCapturePhotoOutput.capturePhoto` — which makes iOS play its OWN
/// system shutter sound when the capture commits. So the audible cue is back, from the OS, and it must NOT be
/// played here too, or the user hears a DOUBLE sound. This seam is therefore HAPTIC-ONLY: the tactile cue at the
/// press, and iOS's own `capturePhoto` shutter sound is the audible cue. The trailing-sound bug is prevented
/// differently (see `ViewfinderModel.shutter`): `capturePhoto` is invoked SYNCHRONOUSLY at the press, so each OS
/// shutter sound tracks its press; the obscure pipeline (#232) runs async on the returned still. One synchronous
/// haptic + one press-synchronous OS sound per press — nothing doubles, nothing trails.
///
/// THE SEAM IS THE TESTABLE SURFACE. The real driver touches `UIImpactFeedbackGenerator`, which does nothing
/// measurable on a camera-less simulator, so the protocol — one verb, `fire()` — is what tests and the rig
/// observe. A spy counts calls and timestamps them; the rig's event log records a `feedbackFired` next to each
/// `shutterPressed`, so "every fire is at press, zero fires after the last press" is an assertion a real-tap rig
/// can make. Production wires `SystemShutterFeedback`; tests/rig wire a recording driver.
protocol ShutterFeedbackFiring: AnyObject {
    /// Fire the shutter's TACTILE press feedback ONCE, NOW. Called synchronously on the press path (main
    /// thread). Must not defer, queue, or hop threads — the whole point is that the cue lands with the finger.
    func fire()
}

/// The production driver: a firmer "you took the shot" impact (the `Haptics.shutter` weight). HAPTIC-ONLY by
/// design (item 55 revert) — the audible cue is iOS's own `capturePhoto` shutter sound, fired press-synchronously
/// from the proven capture path, so playing a sound here too would double it. UIKit is system-native — no
/// third-party SDKs (the project's hard rule).
final class SystemShutterFeedback: ShutterFeedbackFiring {
    func fire() {
        // A firmer impact than a plain control tap — the "you took the shot" weight (issue #100). One generator
        // per call: the shutter is a discrete, infrequent event, so a long-lived prepared generator buys nothing.
        // HAPTIC ONLY: the audible shutter cue comes from iOS's `capturePhoto` commit (the proven path, item 55
        // revert), fired synchronously at the press, so there is no app-played sound to double it or trail it.
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
}

/// A recording driver for tests and the rig: counts fires and timestamps each one, and never touches the real
/// haptic APIs (which are inert on the simulator anyway). `firedAt` lets a timing test assert that every fire
/// happened at its press and none trailed; `count` lets a pure test assert N presses -> N fires.
final class RecordingShutterFeedback: ShutterFeedbackFiring {
    private(set) var count = 0
    /// Wall-clock instants (`Date`) at which `fire()` was called, in order. The rig + timing tests read this to
    /// prove each fire sits within the press window and nothing fires after the last press.
    private(set) var firedAt: [Date] = []
    /// Optional hook so a harness can observe each fire as it happens (e.g. to write the rig event log). Called
    /// synchronously inside `fire()`, after the count/timestamp are recorded.
    var onFire: (() -> Void)?

    func fire() {
        count += 1
        firedAt.append(Date())
        onFire?()
    }
}
