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

    /// A40 — WHETHER THIS MODE MAY CLAIM A RECORD-CAPABLE AUDIO SESSION.
    ///
    /// Only the modes that can actually record sound: Video, and Live (whose paired ~1.5 s movie carries an
    /// audio track). PHOTO NEVER DOES, and that is the whole point of this predicate — Carl: "the objective is
    /// to not interrupt music when switching to our app."
    ///
    /// A still cannot record audio, so a mic-on Photo session was claiming `.playAndRecord` (deliberately
    /// WITHOUT `.mixWithOthers`, see `AppAudioSessionPlan.resolve`) for a capture that could never use it —
    /// and the photographer's music stopped the moment the camera opened, for nothing. Gating the CLAIM on the
    /// mode leaves Photo at the polite `.ambient` posture that keeps other audio playing.
    ///
    /// This gates the SESSION CLAIM ONLY, never the photographer's setting: the mic toggle stays exactly where
    /// they left it, and switching to Video re-claims the session (`ViewfinderView`'s capture-mode `onChange`).
    /// Fail-closed on an unknown mode — an unrecognised mode gets the polite posture, and a mode that really
    /// does record has to say so here.
    static func claimsMicrophoneSession(modeRawValue raw: String) -> Bool {
        raw == "video" || raw == "live"
    }

    /// False until CameraSession grows a rolling pre-shutter movie buffer (X11, deliberately excluded here).
    static var livePhotoIncludesMomentBeforeShutter: Bool { false }
}
