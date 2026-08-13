import AVFoundation
import XCTest
@testable import MyClick

/// THE MICROPHONE CLAIM DOES NOT READ THE CAPTURE MODE — the regression guard for the A40 Layer 2 revert
/// (build 2368).
///
/// WHAT LAYER 2 DID. It gated the record-capable audio-session claim on
/// `CaptureModeRouting.claimsMicrophoneSession(modeRawValue:)`, so a mic-on camera opened in Photo left
/// `camera.microphoneEnabled == false` and the switch to Video set it true. The intent was good — a still
/// cannot record sound, and claiming `.playAndRecord` (deliberately without `.mixWithOthers`) for it only
/// stopped the photographer's music for nothing.
///
/// WHY IT CAME OUT. `camera.microphoneEnabled` is not only the audio-session posture: it is also what
/// `CameraSession.syncAudioCaptureGraph()` reads to decide whether the mic INPUT is attached to the capture
/// graph. Holding it false in Photo made `start()`'s attach — which A24 had deliberately arranged to land on
/// a STOPPED session — a no-op, and moved that attach onto a RUNNING session at every Photo -> Video switch.
/// On an iPhone 12 mini on build 2368 the whole capture session then stopped delivering: three clips in a row
/// after a mode switch recorded `videoArrivals=0 videoDropped=0 previewFrames=0 audioDelivered=0..1`, with no
/// `AVCaptureSessionRuntimeError` posted, and the camera stayed dead until the app was force-quit.
///
/// WHAT THESE TESTS ARE AND ARE NOT. They run under `CameraSession.isHostedTest`, so `applyMicrophone` takes
/// its camera-less arm: the DECISION is fully exercised and `AppAudioSession` records the posture that
/// follows, but no `AVCaptureSession` exists and the graph attach is never performed. So this pins the flag
/// the attach reads, not the attach. That is the honest limit, and it is the same limit Layer 2's own suite
/// declared — the difference is that the flag is now provably mode-independent, which is what keeps the
/// attach where A24 put it. The wedge itself is only observable on a phone.
@MainActor
final class MicSessionClaimTests: XCTestCase {

    private func makeModel() -> ViewfinderModel {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        return ViewfinderModel(store: RosterStore(fileURL: url))
    }

    /// Drop this model's microphone demand so it cannot outlive the test in the shared `AppAudioSession`.
    private func quiesce(_ model: ViewfinderModel) {
        model.applyMicrophone(enabled: false, userInitiated: false, route: .onAppear)
    }

    /// THE REGRESSION. Under Layer 2 this read `false` — the camera opened in Photo with the mic detached,
    /// and the switch to Video re-attached it on a live session. This assertion is what fails if the gate
    /// ever comes back on this path.
    func test_photoMode_micOn_claimsTheSession_soTheAttachStaysAtCameraOpen() {
        let model = makeModel()
        defer { quiesce(model) }
        model.captureMode = .photo
        model.applyMicrophone(enabled: true, userInitiated: false, route: .onAppear)

        XCTAssertTrue(model.camera.microphoneEnabled,
                      "the mic must be claimed at camera open in EVERY mode — this flag is what decides "
                      + "whether CameraSession.start() attaches the mic input to a stopped session")
    }

    /// Every mode agrees, which is the property the revert restores: the claim is a function of the
    /// photographer's setting alone, so a mode switch never moves the capture graph.
    func test_theClaimIsIdenticalInEveryCaptureMode() {
        for mode in CaptureMode.allCases {
            let model = makeModel()
            defer { quiesce(model) }
            model.captureMode = mode
            model.applyMicrophone(enabled: true, userInitiated: false, route: .onAppear)
            XCTAssertTrue(model.camera.microphoneEnabled,
                          "mode \(mode.rawValue) must not change whether the microphone is claimed")
        }
    }

    /// Mic ON, Photo -> Video, record immediately: the exact sequence that broke build 2368. Nothing about
    /// the microphone changes across the switch, so there is nothing for the shutter to race.
    func test_photoToVideo_withMicOn_changesNothingAboutTheMicrophone() {
        let model = makeModel()
        defer { quiesce(model) }

        model.captureMode = .photo
        model.applyMicrophone(enabled: true, userInitiated: false, route: .onAppear)
        let claimedInPhoto = model.camera.microphoneEnabled
        let raisedInPhoto = AppAudioSession.shared.isRaised(.microphone)
        let recordCapableInPhoto = AppAudioSession.shared.appliedPlan?.isRecordCapable ?? false

        model.captureMode = .video

        XCTAssertEqual(model.camera.microphoneEnabled, claimedInPhoto,
                       "a mode switch must not touch the capture graph's microphone state")
        XCTAssertEqual(AppAudioSession.shared.isRaised(.microphone), raisedInPhoto)
        XCTAssertEqual(AppAudioSession.shared.appliedPlan?.isRecordCapable ?? false, recordCapableInPhoto)
    }

    /// And the A19 question the shutter actually asks, in the state the revert leaves behind: a clip started
    /// the instant after the switch to Video must not seal silent.
    func test_afterTheSwitchToVideo_aClipWouldNotSealSilent() {
        let model = makeModel()
        defer { quiesce(model) }
        model.captureMode = .photo
        model.applyMicrophone(enabled: true, userInitiated: false, route: .onAppear)
        model.captureMode = .video

        let demandRaised = AppAudioSession.shared.isRaised(.microphone)
        let recordCapable = AppAudioSession.shared.appliedPlan?.isRecordCapable ?? false
        XCTAssertTrue(demandRaised)
        XCTAssertTrue(recordCapable)
        XCTAssertFalse(CameraSession.audioInputWouldRecordSilently(
            microphoneEnabled: model.camera.microphoneEnabled,
            demandRaised: demandRaised,
            recordCapable: recordCapable),
            "AN4 A19 — the mic tile reads ON, so the session must be record-capable at the shutter")
    }

    /// Mic OFF is untouched by the revert: it is still the polite default and still releases the hardware.
    func test_micOff_isUnclaimed_inEveryMode() {
        for mode in CaptureMode.allCases {
            let model = makeModel()
            model.captureMode = mode
            model.applyMicrophone(enabled: false, userInitiated: false, route: .onAppear)
            XCTAssertFalse(model.camera.microphoneEnabled)
        }
    }

    /// The claim must never look like a revert of the photographer's setting. `AppSettings.micEnabled` is
    /// owned by the VIEW and pushed back only through `onMicrophoneReverted` (a DENIED permission, AN4
    /// decision 5) — nothing on the ordinary path may fire it.
    func test_claimingTheMicrophone_neverRevertsTheUsersSetting() {
        let model = makeModel()
        defer { quiesce(model) }
        var reverted = false
        model.onMicrophoneReverted = { reverted = true }
        model.captureMode = .photo
        model.applyMicrophone(enabled: true, userInitiated: false, route: .onAppear)
        XCTAssertFalse(reverted, "the mic tile stays exactly where the photographer left it")
        XCTAssertNil(model.lastError)
    }
}
