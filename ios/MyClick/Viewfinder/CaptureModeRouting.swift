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
    /// Wall-clock Live Photo clip length (PROTOCOL §8.13 — ~1.5 s movie paired with a still).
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
}
