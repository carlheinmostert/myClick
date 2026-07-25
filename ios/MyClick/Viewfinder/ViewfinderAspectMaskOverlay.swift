// MyClick/Viewfinder/ViewfinderAspectMaskOverlay.swift
//
// Preview-only Format aspect masks — active frame is full viewfinder width in
// portrait (letterbox top/bottom only). Must match the center crop at shutter/stop.

import SwiftUI

/// Dimmed letterbox (portrait) / side masks (landscape) over the live preview for
/// the active `CaptureAspectRatio`. Never pillarboxes the portrait live preview.
struct ViewfinderAspectMaskOverlay: View {
    let imageSize: CGSize
    let aspect: CaptureAspectRatio
    /// Mask opacity outside the active frame (mock uses ~0.55).
    var maskOpacity: Double = 0.55
    /// Optional light border on the active rectangle.
    var showsActiveFrameBorder: Bool = true

    var body: some View {
        GeometryReader { geo in
            let pair = CaptureAspectMaskGeometry.presentation(
                imageSize: imageSize,
                viewSize: geo.size,
                aspect: aspect
            )
            let presented = pair.presentedImage
            let active = pair.active
            ZStack {
                // Dim the full view, then punch a clear hole for the active frame.
                // Using even-odd fill so the active rect stays fully bright.
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: geo.size))
                    path.addRect(active)
                }
                .fill(Color.black.opacity(maskOpacity), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                if showsActiveFrameBorder, active.width > 0, active.height > 0 {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .stroke(Color.white.opacity(0.35), lineWidth: 1)
                        .frame(width: active.width, height: active.height)
                        .position(x: active.midX, y: active.midY)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityHidden(true)
            .preference(key: ViewfinderFittedImageRectKey.self, value: presented)
        }
    }
}

/// Exposes the presented sensor rect (export-crop → active frame) for optional consumers.
struct ViewfinderFittedImageRectKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}
