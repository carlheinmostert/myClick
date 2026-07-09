// MyClick/Review/LightTable/Pill/ShutterModeIcon.swift
//
// THE SHUTTER-MIRRORING MODE ICON (#666 / D14) — one drawing of the shutter, at two sizes. The real
// shutter button and the pill's mode-option miniatures BOTH render through this view so the two
// always-on signals can never drift into unrelated glyph sets. Monochrome (white) at rest; Video
// goes solid red WHILE recording — the same cue the spine already used on the temp long-press shutter.

import SwiftUI

/// Draws the shutter for a given `CaptureMode` at any size. `isRecording` only affects `.video` (and is
/// ignored for Photo / Live). Used by the viewfinder shutter AND the pill's mode chips / expanded row.
struct ShutterModeIcon: View {
    let mode: CaptureMode
    /// Outer diameter of the shutter disc.
    let size: CGFloat
    /// True while a video recording is live — Video fills solid red (Photo / Live ignore this).
    var isRecording: Bool = false

    var body: some View {
        ZStack {
            switch mode {
            case .photo:
                photoShutter
            case .video:
                videoShutter
            case .live:
                liveShutter
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(mode.accessibilityName)
    }

    /// Photo — solid white disc with a thin dark ring (the classic still shutter).
    private var photoShutter: some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().stroke(Color.black.opacity(0.2), lineWidth: max(1.5, size * 0.028)))
    }

    /// Video — hollow white ring with a red inner disc; solid red while recording (the record cue).
    private var videoShutter: some View {
        let ring = max(2.0, size * 0.08)
        let inner = size * 0.55
        return ZStack {
            Circle()
                .stroke(Color.white, lineWidth: ring)
                .frame(width: size - ring, height: size - ring)
            if isRecording {
                // Recording: the whole inner fills red (unmistakable "you are rolling").
                Circle()
                    .fill(Color.red)
                    .frame(width: inner, height: inner)
            } else {
                // Armed to record: a red rounded-rect (the stop/record affordance at rest).
                RoundedRectangle(cornerRadius: inner * 0.22, style: .continuous)
                    .fill(Color.red)
                    .frame(width: inner * 0.72, height: inner * 0.72)
            }
        }
    }

    /// Live — white disc with a concentric inner ring (reads as "still + motion" at icon size).
    private var liveShutter: some View {
        let ring = max(1.5, size * 0.06)
        return ZStack {
            Circle()
                .fill(Color.white)
            Circle()
                .stroke(Color.black.opacity(0.35), lineWidth: ring)
                .frame(width: size * 0.62, height: size * 0.62)
            // Tiny filled centre — the "key photo" dot inside the Live ring.
            Circle()
                .fill(Color.black.opacity(0.45))
                .frame(width: size * 0.18, height: size * 0.18)
        }
        .overlay(Circle().stroke(Color.black.opacity(0.2), lineWidth: max(1.5, size * 0.028)))
    }
}
