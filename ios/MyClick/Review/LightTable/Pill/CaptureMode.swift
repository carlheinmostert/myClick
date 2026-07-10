// MyClick/Review/LightTable/Pill/CaptureMode.swift
//
// THE CAMERA CAPTURE MODE (#67–#70) — Photo / Video / Live. The three-way selector lives in the
// FloatingToolPill L2 row; icons are ShutterModeIcon miniatures so the pill indicator and shutter
// stay one visual family. Pure value types here.

import Foundation

/// The three Mode A capture modes. Photo is the default; Video and Live share the async pocket-render
/// spine when wired. Selecting a mode never starts a capture — it only changes what the shutter will do.
enum CaptureMode: String, CaseIterable, Equatable, Codable {
    case photo
    case video
    case live

    var accessibilityName: String {
        switch self {
        case .photo: return "Photo"
        case .video: return "Video"
        case .live:  return "Live Photo"
        }
    }

    var shortLabel: String {
        switch self {
        case .photo: return "Photo"
        case .video: return "Video"
        case .live:  return "Live"
        }
    }
}

/// Pure helpers for the capture-mode selector — unit-testable with no SwiftUI host.
enum CaptureModeSelection {
    /// Tapping an already-selected mode collapses the row; tapping a different mode selects it AND collapses.
    static func resolveTap(current: CaptureMode, tapped: CaptureMode) -> (mode: CaptureMode, keepExpanded: Bool) {
        if tapped == current { return (current, false) }
        return (tapped, false)
    }
}
