// MyClick/Review/LightTable/Pill/CaptureMode.swift
//
// THE CAMERA CAPTURE MODE (#666 / D14) — Photo / Video / Live. The three-way selector lives in the
// FloatingToolPill; its icons are miniatures of the real shutter in that mode so the two always-on
// signals (pill indicator + shutter look) stay one visual family. Pure value types here; the views
// that draw the shutter and the pill chrome live beside them.

import Foundation

/// The three Mode A capture modes. Photo is the default; Video and Live share the async pocket-render
/// spine (ADR-0034). Selecting a mode never starts a capture — it only changes what the shutter will do.
enum CaptureMode: String, CaseIterable, Equatable, Codable {
    case photo
    case video
    case live

    /// Short VoiceOver / a11y name.
    var accessibilityName: String {
        switch self {
        case .photo: return "Photo"
        case .video: return "Video"
        case .live:  return "Live Photo"
        }
    }

    /// Compact bar label (unused on the icon-only chip; kept for tests / future worded chrome).
    var shortLabel: String {
        switch self {
        case .photo: return "Photo"
        case .video: return "Video"
        case .live:  return "Live"
        }
    }
}

/// Which in-place row the FloatingToolPill capsule currently has grown (#667 / D16). At most one row is
/// expanded at a time — opening another collapses the previous. `nil` = capsule is the single primary row.
enum PillExpandedRow: Equatable {
    case captureMode
    case styles
    /// Reserved for the loupe Live-Photo key-photo scrub (#668 / D15) — not wired this slice.
    case keyPhoto
    /// Reserved for zoom (#664) — not wired this slice.
    case zoom
}

/// Viewfinder chrome handed to `FloatingToolPill` so the bar can show the always-on mode indicator and
/// grow the three-way selector row. Pure display state + closures — the pill never owns the mode.
struct CaptureModeChrome {
    /// The currently selected capture mode (drives the always-on mini-shutter on the primary row).
    var mode: CaptureMode
    /// True WHILE a video recording is in progress — the second always-on signal on the pill (alongside the
    /// mode indicator). The real shutter also goes red; this keeps the pill honest when the shutter is off-screen.
    var isRecording: Bool
    /// Select a mode (and collapse the expanded row). The host owns persistence + shutter behaviour.
    var onSelect: (CaptureMode) -> Void
}

/// Light Table Styles chrome handed to `FloatingToolPill` so the Styles toggle grows an in-place rack row
/// instead of a detached slab (#667). The rack content itself stays in `StyleRackView`; this is just the
/// host wiring.
struct StyleRackChrome {
    var selected: ObscureStyle
    var isOverridden: Bool
    var onSelect: (ObscureStyle) -> Void
    var onClear: () -> Void
}

/// Pure helpers for the capture-mode selector — unit-testable with no SwiftUI host.
enum CaptureModeSelection {
    /// Tapping an already-selected mode collapses the row; tapping a different mode selects it AND collapses.
    /// Returns the mode to keep selected and whether the expanded row should stay open.
    static func resolveTap(current: CaptureMode, tapped: CaptureMode) -> (mode: CaptureMode, keepExpanded: Bool) {
        if tapped == current { return (current, false) }
        return (tapped, false)
    }

    /// Opening the mode row collapses any other expanded row (single-expand invariant).
    static func expandMode(collapsing other: PillExpandedRow?) -> PillExpandedRow {
        _ = other
        return .captureMode
    }

    /// Opening Styles collapses any other expanded row.
    static func expandStyles(collapsing other: PillExpandedRow?) -> PillExpandedRow {
        _ = other
        return .styles
    }
}
