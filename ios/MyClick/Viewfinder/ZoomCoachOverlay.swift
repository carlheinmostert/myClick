import SwiftUI

/// Viewfinder exposure coach (EV-mode pull tap).
///
/// Zoom-mode pull expands optical presets instead (see `ViewfinderZoomCapsuleHost`). Discovery,
/// not a one-time tip: each EV-mode pull tap can present this again.
///
/// **Non-modal** Focus Mode coach **card** chrome — same material / radius / type / icon as
/// `PullExpandDragTipOverlay`. No dimming scrim, not accessibility-modal, does not block
/// the viewfinder. Dismiss with Got it, tap outside the card (gesture layer), or when a
/// real EV / zoom drag starts (host clears `isPresented`). Only the card (Got it) claims hits.
struct ZoomCoachOverlay: View {
    @Binding var isPresented: Bool
    /// When true, show exposure coach copy; otherwise legacy zoom copy (unused by pull tap now).
    var isExposureMode: Bool = false
    /// EV coach keeps Got it; tip variant uses `FocusModeCoachCardContent(showsDismissButton: false)`.
    var showsDismissButton: Bool = true

    var body: some View {
        if isPresented {
            ZStack {
                // Pass-through — no scrim; taps / drags reach the viewfinder underneath.
                Color.clear
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                FocusModeCoachCardContent(
                    title: isExposureMode ? "Drag to adjust exposure" : "Drag to zoom",
                    bodyText: isExposureMode
                        ? "Slide up to brighten, down to darken — anywhere on the viewfinder."
                        : "Slide up to zoom in, down to zoom out — anywhere on the viewfinder. Double-tap steps through the lenses.",
                    showsDismissButton: showsDismissButton,
                    onDismiss: { dismiss() },
                    dismissAccessibilityIdentifier: "zoom-coach-got-it")
                .padding(.horizontal, FocusModeCoachCard.outerGutter)
                // Got it claims hits; tip / no-button variant is pass-through.
                .allowsHitTesting(showsDismissButton)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("zoom-coach-overlay")
            .transition(.opacity)
        }
    }

    private func dismiss() {
        withAnimation(.easeOut(duration: 0.18)) {
            isPresented = false
        }
    }
}

/// Soft host for the exposure coach on the viewfinder. EV-mode pull tap flips `showCoach`.
/// Real drag dismiss is owned by `ZoomCoachGestureDismiss`. Tap-outside dismiss is owned by
/// `ZoomGestureOverlay`’s single-tap callback while the coach is up.
struct ViewfinderZoomCoachChrome: ViewModifier {
    /// Settings › Viewfinder › Show zoom pill — wired through for chrome / visibility helpers.
    let showZoomPill: Bool
    @Binding var showCoach: Bool
    /// True while the Light Table / review covers the camera — coach stays down.
    let showReview: Bool
    /// Exposure coach copy (zoom-mode pull no longer opens this overlay).
    var isExposureMode: Bool = true

    func body(content: Content) -> some View {
        content
            .overlay {
                if !showReview {
                    ZoomCoachOverlay(
                        isPresented: $showCoach,
                        isExposureMode: isExposureMode,
                        showsDismissButton: true)
                }
            }
            .onChange(of: showReview) { _, reviewing in
                if reviewing { showCoach = false }
            }
    }
}

// `ViewfinderZoomCapsuleHost` lives in ZoomCapsuleView.swift (canonical — do not duplicate here).
