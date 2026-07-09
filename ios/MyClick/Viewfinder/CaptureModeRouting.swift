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

/// Testable mode → shutter-action map. Hosts (stub chips or #666 CaptureMode) feed the same three cases.
enum CaptureModeRouting {
    /// Wall-clock Live Photo clip length AFTER shutter press (PROTOCOL §8.13 — ~1.5 s movie paired with a still).
    ///
    /// HONEST LIMIT (build-1542 feedback): today's pipeline records **from press forward only**.
    /// There is no rolling pre-shutter movie buffer yet, so the paired clip does **not** include the
    /// moment before the shutter (unlike Apple Camera Live Photos, which span ~before + after).
    /// The key still is the press-instant preview frame. A true before+after buffer is a later
    /// CameraSession change; until then, Live chrome must not look like Video (no elapsed timer /
    /// stop affordance that implies "you must pause").
    static let livePhotoDuration: TimeInterval = 1.5

    /// Resolve the shutter action for a mode named like CaptureMode / CaptureModeStub raw values.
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

    /// Whether the Apple Camera–like elapsed recording timer should show while a clip is rolling.
    /// Video only — Live auto-stops (~1.5 s) and a ticking timer makes the capture feel like
    /// "you must tap stop" (ORTU build 1542 item 5).
    static func showsRecordingElapsedTimer(modeRawValue raw: String) -> Bool {
        raw == "video"
    }

    /// Whether the shutter / mode chrome should show a Video-style "recording / stop" affordance
    /// (red fill, "Stops recording" hint). Live keeps a still-like shutter while the short clip runs.
    static func showsRecordingStopAffordance(modeRawValue raw: String) -> Bool {
        raw == "video"
    }

    /// Whether today's Live capture includes frames from before the shutter press.
    /// Always false until a rolling pre-shutter movie buffer lands in CameraSession.
    static var livePhotoIncludesMomentBeforeShutter: Bool { false }
}
