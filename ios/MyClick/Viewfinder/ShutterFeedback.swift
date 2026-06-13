import UIKit
import AudioToolbox

/// THE SHUTTER-FEEDBACK SEAM (issue #153 item 55, Carl, verbatim: rapid shooting — "after I stop pressing,
/// the camera keeps audibly/haptically going off"). This is the one place a shutter's audible + tactile
/// feedback is DECIDED and FIRED, so there is exactly ONE trigger for it and it fires SYNCHRONOUSLY with the
/// press, never from anything that completes later.
///
/// WHY A SEAM. Before this, the feedback was scattered: a `Haptics.shutter()` in the view button, an
/// `AudioServicesPlaySystemSound(1108)` in the model, and — the actual trailing bug — `AVCapturePhotoOutput`'s
/// OWN system shutter sound, which iOS plays when each `capturePhoto` round-trip COMMITS. Under rapid fire those
/// commits queue and resolve a beat after the finger lifts, so the OS sound trailed the burst (item 55). The
/// fix is structural: capture the still SILENTLY (see `CameraSession` — the grab now reads the live video-data
/// frame, which emits no system sound) and make this seam the SOLE source of shutter feedback, fired at the
/// press instant. With the OS sound gone and one synchronous trigger, the feedback can neither double-fire nor
/// trail by construction.
///
/// THE SEAM IS THE TESTABLE SURFACE. The real driver touches `UIImpactFeedbackGenerator` + `AudioToolbox`, which
/// do nothing measurable on a camera-less simulator, so the protocol — one verb, `fire()` — is what tests and the
/// rig observe. A spy counts calls and timestamps them; the rig's event log records a `feedbackFired` next to each
/// `shutterPressed`, so "every fire is at press, zero fires after the last press" is an assertion a real-tap rig
/// can make. Production wires `SystemShutterFeedback`; tests/rig wire a recording driver.
protocol ShutterFeedbackFiring: AnyObject {
    /// Fire the shutter's audible + tactile feedback ONCE, NOW. Called synchronously on the press path (main
    /// thread). Must not defer, queue, or hop threads — the whole point is that the cue lands with the finger.
    func fire()
}

/// The production driver: a firmer "you took the shot" impact (the `Haptics.shutter` weight) plus the system
/// camera-shutter sound. AudioToolbox + UIKit are system-native — no third-party SDKs (the project's hard rule).
/// The sound here is the app's OWN cue at the press instant; the camera grab itself is silent (see
/// `CameraSession.capturePhoto`), so this is the only shutter sound the user hears and it cannot trail.
final class SystemShutterFeedback: ShutterFeedbackFiring {
    /// The system camera-shutter sound id. The app plays it itself at the press instant so the cue is
    /// synchronous with the finger; the capture grab is silent, so this never double-fires with an OS sound.
    private static let cameraShutterSoundID: SystemSoundID = 1108

    func fire() {
        // A firmer impact than a plain control tap — the "you took the shot" weight (issue #100). One generator
        // per call: the shutter is a discrete, infrequent event, so a long-lived prepared generator buys nothing.
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        AudioServicesPlaySystemSound(Self.cameraShutterSoundID)
    }
}

/// A recording driver for tests and the rig: counts fires and timestamps each one, and never touches the real
/// haptic/audio APIs (which are inert on the simulator anyway). `firedAt` lets a timing test assert that every
/// fire happened at its press and none trailed; `count` lets a pure test assert N presses -> N fires.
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
