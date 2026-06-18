import Foundation

/// THE SIMULATOR-RIG RUNTIME GATE. A single, RUNTIME (not `#if`) switch the camera-less rigs flip so
/// `CameraSession` takes a hardware-free path on a Simulator that has no camera. Runtime — read from
/// `ProcessInfo` and an explicit force-on — deliberately NOT a compile-time `#if`, because a `#if simulator`
/// branch COMPILES OUT of the device build and so can never be exercised the way the device path is; this gate
/// is the SAME code on device and sim, just defaulting OFF, so what the rig drives is what ships.
///
/// `active` is true when a rig launch argument is present OR a rig has explicitly forced it on for this process.
/// `CameraSession` reads it to (a) SKIP real `AVCaptureDevice` input attachment, (b) suppress ONLY the developer
/// `assertionFailure` that the camera-less attach failure would otherwise trip (the loud `.noInput` delegate
/// stays — no silent fallback), and (c) seed a device-shaped still that `capturePhoto` returns directly so the
/// real capture path runs end to end. It changes NOTHING on a real device or a normal launch: with no rig arg and no force,
/// `active` is false and every branch is the production one.
enum SimRig {
    /// The launch arguments that imply a camera-less rig is running and `CameraSession` should take the
    /// hardware-free path. Kept here as the one list both the gate and the harnesses agree on. The compass
    /// card rig (item 53) is here too: its person card pushes into the camera-less recapture / add-a-look
    /// enrolment surfaces, so it must force the same hardware-free path — without it, launching `-CompassCardRig`
    /// alone hit the `CameraSession` developer `assertionFailure` the moment a recapture push armed the camera.
    /// `-WhoIsThisRig` (item 52) mounts the live `LightTableInspectEditor`, which needs no camera itself; it is
    /// listed here so any incidental `CameraSession` construction at the app root takes the same hardware-free
    /// path the other rigs rely on (belt-and-braces, matching the `-CompassCardRig` precedent).
    static let launchArguments: [String] = ["-ShutterFeedbackRig", "-CompassCardRig", "-CompassCardRigPersonY",
                                            "-WhoIsThisRig"]

    /// Process-wide force flag, set by a harness in its `init` BEFORE `CameraSession` is constructed. Atomic
    /// enough for our use: written once on the main thread at harness construction, read on the camera queue.
    private static let lock = NSLock()
    private static var forced = false

    /// True when a camera-less rig is active for this process: a rig launch arg is present, OR a harness has
    /// forced it on. Read on the camera queue by `CameraSession`; the force flag is lock-guarded.
    static var active: Bool {
        let args = ProcessInfo.processInfo.arguments
        if launchArguments.contains(where: args.contains) { return true }
        lock.lock(); defer { lock.unlock() }; return forced
    }

    /// Force the gate on for the shutter-feedback rig. Called from `ShutterFeedbackRig.init` so the model's
    /// `CameraSession` (built moments later) takes the camera-less path even though the launch arg path would
    /// also have caught it — explicit and order-independent. DEBUG-only callers; harmless if never called.
    static func forceActiveForShutterRig() {
        lock.lock(); forced = true; lock.unlock()
    }
}
