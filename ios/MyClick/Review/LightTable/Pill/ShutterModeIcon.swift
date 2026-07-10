// MyClick/Review/LightTable/Pill/ShutterModeIcon.swift
//
// THE SHUTTER-MIRRORING MODE ICON (#67–#70) — one drawing of the shutter, at two sizes. The real
// shutter button and the pill's mode-option miniatures BOTH render through this view so the two
// always-on signals can never drift into unrelated glyph sets. Monochrome (white) at rest; Video
// goes solid red WHILE recording.

import SwiftUI

/// Draws the shutter for a given `CaptureMode` at any size. `isRecording` only affects `.video`.
struct ShutterModeIcon: View {
    let mode: CaptureMode
    let size: CGFloat
    var isRecording: Bool = false

    var body: some View {
        ZStack {
            switch mode {
            case .photo: photoShutter
            case .video: videoShutter
            case .live:  liveShutter
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(mode.accessibilityName)
    }

    private var photoShutter: some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().stroke(Color.black.opacity(0.2), lineWidth: max(1.5, size * 0.028)))
    }

    private var videoShutter: some View {
        let ring = max(2.0, size * 0.08)
        let inner = size * 0.55
        return ZStack {
            Circle()
                .stroke(Color.white, lineWidth: ring)
                .frame(width: size - ring, height: size - ring)
            if isRecording {
                Circle()
                    .fill(Color.red)
                    .frame(width: inner, height: inner)
            } else {
                RoundedRectangle(cornerRadius: inner * 0.22, style: .continuous)
                    .fill(Color.red)
                    .frame(width: inner * 0.72, height: inner * 0.72)
            }
        }
    }

    private var liveShutter: some View {
        let ring = max(1.5, size * 0.06)
        return ZStack {
            Circle()
                .fill(Color.white)
            Circle()
                .stroke(Color.black.opacity(0.35), lineWidth: ring)
                .frame(width: size * 0.62, height: size * 0.62)
            Circle()
                .fill(Color.black.opacity(0.45))
                .frame(width: size * 0.18, height: size * 0.18)
        }
        .overlay(Circle().stroke(Color.black.opacity(0.2), lineWidth: max(1.5, size * 0.028)))
    }
}
