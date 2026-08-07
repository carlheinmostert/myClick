import AVFoundation
import XCTest
@testable import MyClick

/// A40 LAYER 2 — PHOTO MODE MUST NOT CLAIM A RECORD-CAPABLE AUDIO SESSION.
///
/// Carl: "the objective is to not interrupt music when switching to our app." A mic-on Photo session was
/// taking `.playAndRecord` deliberately WITHOUT `.mixWithOthers` (`AppAudioSessionPlan.resolve` row 1, which
/// interrupts other audio the way Apple Camera does) for a capture that cannot record sound at all — so the
/// photographer's music stopped the moment the camera opened, and stayed stopped, for nothing.
///
/// THE REGRESSION THIS SUITE GUARDS is the one deferring the claim re-opens: AN4 A19, "mic tile ON, session
/// not record-capable at the shutter" (`CameraSession.audioInputWouldRecordSilently`). If the switch to Video
/// does not re-claim the session, a photographer who switches and records immediately seals a silent clip
/// with the mic UI lit — which is worse than the interrupted music this fixes.
///
/// WHAT IS AND IS NOT PROVEN HERE. These run under `CameraSession.isHostedTest`, so `applyMicrophone` takes
/// its camera-less arm and `AppAudioSession` records the resolved posture without touching hardware: the
/// DECISION is fully exercised, the AVFoundation call is not. The capture-graph attach that follows the
/// session claim is queued on the camera queue and is NOT observable here — see the honest-limits note on
/// `test_photoToVideo_reclaimsTheSession_beforeAShutterCouldFire`.
@MainActor
final class MicSessionModeGateTests: XCTestCase {

    private func makeModel() -> ViewfinderModel {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        return ViewfinderModel(store: RosterStore(fileURL: url))
    }

    /// Drop this model's microphone demand so it cannot outlive the test in the shared `AppAudioSession`.
    private func quiesce(_ model: ViewfinderModel) {
        model.applyMicrophone(enabled: false, userInitiated: false, route: .onAppear)
    }

    // MARK: - The pure gate

    func test_onlyVideoAndLiveClaimTheMicrophoneSession() {
        XCTAssertTrue(CaptureModeRouting.claimsMicrophoneSession(modeRawValue: "video"))
        XCTAssertTrue(CaptureModeRouting.claimsMicrophoneSession(modeRawValue: "live"),
                      "a Live Photo's paired movie carries an audio track")
        XCTAssertFalse(CaptureModeRouting.claimsMicrophoneSession(modeRawValue: "photo"),
                       "a still cannot record sound — claiming the session only stops the user's music")
        XCTAssertFalse(CaptureModeRouting.claimsMicrophoneSession(modeRawValue: "cinematic"),
                       "fail closed: an unknown mode gets the polite posture")
        XCTAssertFalse(CaptureModeRouting.claimsMicrophoneSession(modeRawValue: ""))
    }

    /// The gate must stay in step with the mic control's own reach. A40 Layer 1 shows the mic in every mode,
    /// so this is the only thing left deciding when the session is claimed.
    func test_theClaimGateCoversEveryProductionCaptureMode() {
        for mode in CaptureMode.allCases {
            _ = CaptureModeRouting.claimsMicrophoneSession(modeRawValue: mode.rawValue)
        }
        XCTAssertEqual(CaptureModeRouting.claimsMicrophoneSession(modeRawValue: CaptureMode.photo.rawValue),
                       false)
        XCTAssertEqual(CaptureModeRouting.claimsMicrophoneSession(modeRawValue: CaptureMode.video.rawValue),
                       true)
    }

    // MARK: - What the gate does to the camera

    func test_photoMode_micOn_doesNotClaimTheSession() {
        let model = makeModel()
        defer { quiesce(model) }
        model.captureMode = .photo
        model.applyMicrophone(enabled: true, userInitiated: false, route: .onAppear)

        XCTAssertFalse(model.camera.microphoneEnabled,
                       "Photo must leave the microphone unclaimed so other audio keeps playing")
        // And the posture that follows from that is the polite, mixing, deactivated one.
        let plan = AppAudioSessionPlan.resolve(microphone: model.camera.microphoneEnabled, playback: false)
        XCTAssertEqual(plan.category, .ambient)
        XCTAssertFalse(plan.active)
        XCTAssertFalse(plan.isRecordCapable)
    }

    func test_videoMode_micOn_claimsTheSession() {
        let model = makeModel()
        defer { quiesce(model) }
        model.captureMode = .video
        model.applyMicrophone(enabled: true, userInitiated: false, route: .onAppear)

        XCTAssertTrue(model.camera.microphoneEnabled)
        XCTAssertTrue(AppAudioSession.shared.isRaised(.microphone))
        XCTAssertEqual(AppAudioSession.shared.appliedPlan?.isRecordCapable, true)
    }

    func test_liveMode_micOn_claimsTheSession() {
        let model = makeModel()
        defer { quiesce(model) }
        model.captureMode = .live
        model.applyMicrophone(enabled: true, userInitiated: false, route: .onAppear)

        XCTAssertTrue(model.camera.microphoneEnabled,
                      "Live records a paired movie — muting it would lose the clip's sound")
    }

    func test_photoMode_micOff_isUnchanged() {
        let model = makeModel()
        model.captureMode = .photo
        model.applyMicrophone(enabled: false, userInitiated: false, route: .onAppear)
        XCTAssertFalse(model.camera.microphoneEnabled)
    }

    // MARK: - THE A19 GUARD: the transition

    /// Mic on, Photo → Video, record immediately. The clip must be able to carry sound and the posture guard
    /// must not fire.
    ///
    /// HONEST LIMIT, and it is the main risk in this item: what is proven here is the SESSION half —
    /// `applyMicrophone` re-claims a record-capable posture synchronously on the mode change, which is
    /// exactly what `CameraSession.audioInputWouldRecordSilently` interrogates and what A19 found missing.
    /// The CAPTURE-GRAPH half (`syncAudioCaptureGraph`'s input attach) is dispatched to the camera queue and
    /// is not attached at all under the test host, so no test on this machine can observe it. The ordering
    /// argument for it is structural rather than tested: the recording start goes through that same serial
    /// camera queue, so an attach enqueued at the mode change is dequeued before it. That argument is
    /// untested and is called out as such.
    func test_photoToVideo_reclaimsTheSession_beforeAShutterCouldFire() {
        let model = makeModel()
        defer { quiesce(model) }

        // 1. The camera opens in Photo with the mic tile ON — the polite posture, music still playing.
        model.captureMode = .photo
        model.applyMicrophone(enabled: true, userInitiated: false, route: .onAppear)
        XCTAssertFalse(model.camera.microphoneEnabled)

        // 2. The photographer switches to Video. This is what `ViewfinderView`'s capture-mode `onChange` does.
        model.captureMode = .video
        model.applyMicrophone(enabled: true, userInitiated: false, route: .unattributed)

        // 3. The shutter's own question, asked with the real facts, right now — no waiting, no async hop.
        XCTAssertTrue(model.camera.microphoneEnabled)
        let demandRaised = AppAudioSession.shared.isRaised(.microphone)
        let recordCapable = AppAudioSession.shared.appliedPlan?.isRecordCapable ?? false
        XCTAssertTrue(demandRaised)
        XCTAssertTrue(recordCapable)
        XCTAssertFalse(CameraSession.audioInputWouldRecordSilently(
            microphoneEnabled: model.camera.microphoneEnabled,
            demandRaised: demandRaised,
            recordCapable: recordCapable),
            "A19 — a clip started the instant after the switch to Video must not seal silent")
    }

    /// And back again: leaving Video hands the channel back rather than holding it for a still.
    func test_videoToPhoto_dropsTheClaim() {
        let model = makeModel()
        defer { quiesce(model) }
        model.captureMode = .video
        model.applyMicrophone(enabled: true, userInitiated: false, route: .onAppear)
        XCTAssertTrue(model.camera.microphoneEnabled)

        model.captureMode = .photo
        model.applyMicrophone(enabled: true, userInitiated: false, route: .unattributed)
        XCTAssertFalse(model.camera.microphoneEnabled,
                       "returning to Photo must let the photographer's music resume")
    }

    // MARK: - The setting is not the claim

    /// The gate must never look like a revert. `AppSettings.micEnabled` is owned by the VIEW and pushed back
    /// only through `onMicrophoneReverted` (a DENIED permission, AN4 decision 5). A Photo-mode gate that
    /// fired that callback would silently turn the photographer's mic tile off, and it would stay off when
    /// they switched to Video.
    func test_photoModeGate_neverRevertsTheUsersSetting() {
        let model = makeModel()
        defer { quiesce(model) }
        var reverted = false
        model.onMicrophoneReverted = { reverted = true }
        model.captureMode = .photo
        model.applyMicrophone(enabled: true, userInitiated: false, route: .onAppear)
        XCTAssertFalse(reverted, "the mic tile stays exactly where the photographer left it")
        XCTAssertNil(model.lastError, "holding the polite posture is not a failure to report")
    }
}
