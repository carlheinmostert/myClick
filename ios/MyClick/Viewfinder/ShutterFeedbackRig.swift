#if DEBUG
import SwiftUI
import RecognitionKit

/// THE SHUTTER-FEEDBACK RIG (issue #153 item 55). A launch-arg-gated, sim-runnable harness that mounts the
/// REAL `ViewfinderView` + REAL `ViewfinderModel` over a CAMERA-LESS-SAFE `CameraSession`, so a rig can
/// REAL-TAP the actual shutter button rapidly and assert the synchronous-feedback contract from the
/// `ShutterEventLog` timeline — the bug Carl reported was audible/tactile, which no unit test alone can prove
/// lands with the finger end-to-end (item 55).
///
/// WHY A LIVE RIG (not only the pure tests). The pure `RecordingShutterFeedback` tests pin the TRIGGER law (N
/// presses -> N fires at press, zero on completion). But the cue travels view-button -> `model.shutter()` ->
/// seam, and the trailing bug was a SECOND sound source (the OS `capturePhoto` commit). Only driving the real
/// button over the real model+camera proves the wiring: one cue per real tap, none after the last tap, and the
/// async pipeline free to trail. The sim has no camera (the app normally fatal-asserts in `CameraSession`), so
/// this runs `CameraSession` in SimRig mode — input attach is skipped, the developer assert is gated off, and
/// the still grab is seeded with a DEVICE-SHAPED frame (`DeviceShapedImage.portrait()`), so the real press path
/// runs end to end without hardware.
///
/// GATING. `#if DEBUG` + the `-ShutterFeedbackRig` launch argument. The harness force-enables `SimRig.active`
/// (so `CameraSession` takes the camera-less path) and turns on the `ShutterEventLog` regardless of the separate
/// `-ShutterEventLog` flag, so a rig launched with just `-ShutterFeedbackRig` gets a populated timeline. Absent
/// from release; no production path references it.
///
/// HOW A RIG DRIVES IT.
///   Launch args:  `-ShutterFeedbackRig`   mount this harness instead of the camera.
///   Real-tap:     the shutter button keeps its normal hit target; tap it N times rapidly (the rig taps the
///                 element with accessibility id `viewfinder.shutter`).
///   Read back:    the on-screen `shutterRig.readout` label (accessibility id) reports the live counts —
///                 presses, feedback fires, and pipeline completions — and the WORST gap (ms) between any
///                 `feedbackFired` and its `shutterPressed`. A rig asserts: fires == presses, every gap <=
///                 150ms, and (after waiting past the last press + 150ms) zero fires arrived late. The full
///                 ordered timeline is also in `os_log` (category `shutter-rig`) and `ShutterEventLog.shared`.
struct ShutterFeedbackRig: View {
    @StateObject private var model: ViewfinderModel
    @StateObject private var settings = AppSettings()
    // The real `ViewfinderView` declares `@EnvironmentObject private var session: AuthSessionModel`
    // (the Slice-4 soft-gate card's "Try again" CTA re-provisions through it). Production injects it in
    // `mainScene`; this rig must too, or SwiftUI traps when the body resolves the missing env object.
    // The rig never signs in, so a fresh signed-out `AuthSessionModel` is the right self-contained instance.
    @StateObject private var session = AuthSessionModel()

    init() {
        // Force the camera-less SimRig path on for this process BEFORE the model builds its `CameraSession`,
        // and switch the event log on so a bare `-ShutterFeedbackRig` launch records a timeline.
        SimRig.forceActiveForShutterRig()
        ShutterEventLog.activateForRig()
        _model = StateObject(wrappedValue: ViewfinderModel(store: ShutterFeedbackRig.makeStore()))
    }

    /// A throwaway, isolated roster store so the rig never touches a real enrolment. Empty roster is fine —
    /// the feedback contract is independent of recognition (every face would just be obscured).
    private static func makeStore() -> RosterStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("shutter-rig-\(UUID().uuidString).json")
        return RosterStore(fileURL: url)
    }

    var body: some View {
        ZStack(alignment: .top) {
            // The REAL viewfinder + its REAL shutter button. `onAppear` starts the SimRig camera (which seeds
            // device-shaped frames instead of opening hardware), so the real press path runs end to end.
            ViewfinderView(model: model, queue: model.reviewQueue, settings: settings)
                .tint(.white)
                // Mirror mainScene's injection: the real ViewfinderView reads `session` via
                // @EnvironmentObject, so supply the rig's self-contained instance.
                .environmentObject(session)
                // K14: ViewfinderView reads `connectivity` via @EnvironmentObject (offline indicator).
                .environmentObject(ConnectivityModel())

            ShutterRigReadout()
                .padding(.top, 8)
        }
    }
}

/// The live readout overlay — a single accessibility-labelled line a rig reads after a burst. Polls the shared
/// `ShutterEventLog` so the rig can assert without parsing os_log: press/fire/complete counts and the worst
/// press->feedback gap (ms). Counts are derived purely from the event timeline (observability only).
private struct ShutterRigReadout: View {
    @State private var line = "presses 0 · fires 0 · completes 0 · worstGap -"

    var body: some View {
        Text(line)
            .font(.caption.monospaced())
            .foregroundStyle(.white)
            .padding(6)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityIdentifier("shutterRig.readout")
            .onReceive(Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()) { _ in
                line = Self.summary()
            }
    }

    /// Compute the readout from the event timeline: counts per kind + the worst gap between any `feedbackFired`
    /// and the most-recent preceding `shutterPressed`. A gap over `ShutterTiming.feedbackWindowMs` is the bug.
    static func summary() -> String {
        guard let log = ShutterEventLog.shared else { return "rig log off" }
        let events = log.events
        let presses = events.filter { $0.kind == .shutterPressed }
        let fires = events.filter { $0.kind == .feedbackFired }
        let completes = events.filter { $0.kind == .pipelineCompleted }
        let worst = ShutterTiming.worstFeedbackGapMs(in: events)
        let gapText = worst.map { String(format: "%.0fms", $0) } ?? "-"
        return "presses \(presses.count) · fires \(fires.count) · completes \(completes.count) · worstGap \(gapText)"
    }
}
#endif
