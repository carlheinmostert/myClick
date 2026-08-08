// MyClick/Viewfinder/CaptureModeRouting.swift
//
// Pure shutter routing for Photo / Video / Live (#666 + #669).
// Live is NOT Video-with-a-label: one press captures a short Live Photo clip
// (~1.5 s, PROTOCOL §8.13) that auto-stops and seals as isLivePhoto.
// Video remains explicit start/stop recording.

import Foundation

/// What a shutter press should do for the selected capture mode.
enum CaptureShutterAction: Equatable {
    /// Take a still (Photo mode).
    case takeStill
    /// Start or stop a Video recording (second press stops).
    case toggleVideoRecording
    /// Capture a Live Photo: start a short clip that auto-stops, seal as Live.
    case captureLivePhoto
}

/// Testable mode → shutter-action map. Hosts feed the production `CaptureMode` raw values.
enum CaptureModeRouting {
    /// Wall-clock Live Photo clip length AFTER shutter press (PROTOCOL §8.13 — ~1.5 s movie paired with a still).
    ///
    /// Today's pipeline records from press forward only. There is no rolling pre-shutter movie buffer yet,
    /// so the paired clip does not include the moment before the shutter. The key still is the press-instant
    /// FULL-RESOLUTION photo-output frame (`ViewfinderModel.captureLivePhoto` fires `capturePhoto` at the press
    /// and seals the returned still). Live chrome therefore stays distinct from Video: no elapsed timer or stop affordance.
    static let livePhotoDuration: TimeInterval = 1.5

    /// Resolve the shutter action for a production `CaptureMode` raw value.
    static func shutterAction(forModeRawValue raw: String) -> CaptureShutterAction {
        switch raw {
        case "video": return .toggleVideoRecording
        case "live":  return .captureLivePhoto
        default:      return .takeStill   // photo + fail-closed unknown → still
        }
    }

    /// Whether this mode records a clip that should seal as a Live Photo pocket item.
    static func sealsAsLivePhoto(modeRawValue raw: String) -> Bool {
        raw == "live"
    }

    /// Whether hold-to-record (QuickTake) is allowed. Only Video — Live is single-press auto-stop.
    static func allowsHoldToRecord(modeRawValue raw: String) -> Bool {
        raw == "video"
    }

    /// Video alone carries elapsed-recording chrome; Live auto-stops.
    static func showsRecordingElapsedTimer(modeRawValue raw: String) -> Bool {
        raw == "video"
    }

    /// Video alone presents the red stop affordance while rolling.
    static func showsRecordingStopAffordance(modeRawValue raw: String) -> Bool {
        raw == "video"
    }

    /// Video alone emits begin/end recording sounds. Live uses Photo-like one-tap feedback.
    static func playsRecordingCues(modeRawValue raw: String) -> Bool {
        raw == "video"
    }

    // A40 LAYER 2 STOOD HERE — `claimsMicrophoneSession(modeRawValue:)`, gating the record-capable audio-session
    // claim on the capture mode so Photo left the photographer's music alone. IT IS REVERTED (build 2368), and
    // the reason belongs on this file rather than only in a commit message, because the idea is a good one and
    // somebody will reach for it again.
    //
    // WHAT IT DID TO THE CAMERA. Gating the claim also gated the CAPTURE-GRAPH attach behind it: with Photo
    // holding `microphoneEnabled == false` at the camera layer, `CameraSession.start()`'s mic attach — which
    // A24 had deliberately moved to land on a STOPPED session — became a no-op, and the attach instead landed
    // in `syncAudioCaptureGraph()` on a RUNNING session at every Photo -> Video switch. A24 had measured that
    // exact operation as the fault-prone one and cut it from 13 occurrences to the single one the photographer
    // asks for; this reintroduced it on the commonest path in the app.
    //
    // WHAT THE PHONE SAID (build 2368, `capture-audio-diag.txt`): three clips in a row after a mode switch,
    // each `videoArrivals=0 videoDropped=0 previewFrames=0 audioDelivered=0..1 inputBeforeSync=1`. The whole
    // capture session — video AND audio — stopped delivering sample buffers, with NO
    // `AVCaptureSessionRuntimeError` posted, and stayed dead until the app was force-quit. `inputBeforeSync=1`
    // says the attach had already happened at the mode change, so the shutter is not the actor here.
    //
    // IF YOU BRING IT BACK, the claim and the graph attach have to be separated: the polite posture may follow
    // the mode, but the mic INPUT must be attached once, on a stopped session, and left alone.

    /// False until CameraSession grows a rolling pre-shutter movie buffer (X11, deliberately excluded here).
    static var livePhotoIncludesMomentBeforeShutter: Bool { false }
}
