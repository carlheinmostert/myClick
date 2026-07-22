import SwiftUI

/// Viewfinder zoom coach (variant G) — shown when the user taps the zoom capsule.
///
/// Discovery, not a one-time tip: each capsule tap can present it again. Dismiss with Got it,
/// tap outside the card, or when a real zoom drag/pinch starts (host clears `isPresented`).
///
/// The dimming scrim is **visual only** (`allowsHitTesting(false)`) so vertical drag / pinch on
/// the viewfinder still reach `ZoomGestureOverlay` under the coach. Tap-outside dismiss is owned
/// by that gesture layer’s idle-tap callback; only the card (Got it) claims hits here.
struct ZoomCoachOverlay: View {
    @Binding var isPresented: Bool

    var body: some View {
        if isPresented {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                VStack(spacing: 16) {
                    ZoomSwipeVerticalIcon()
                        .frame(width: 72, height: 72)
                        .foregroundStyle(.white)
                        .accessibilityHidden(true)

                    Text("Drag to zoom")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    Text("Slide up to zoom in, down to zoom out — anywhere on the viewfinder. Double-tap steps through the lenses.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.88))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    Button("Got it") { dismiss() }
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 10)
                        .background(Color.accentColor, in: Capsule())
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                        .accessibilityIdentifier("zoom-coach-got-it")
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 24)
                .frame(maxWidth: 300)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(.white.opacity(0.22), lineWidth: 1))
                .padding(.horizontal, 28)
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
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

/// Soft host for the zoom coach on the viewfinder. Capsule chrome flips `showCoach` on
/// tap. Real drag/pinch dismiss is owned by `ZoomCoachGestureDismiss` (observes
/// `ZoomController.isGestureActive` in a zero-size leaf — AF99c-safe). Tap-outside dismiss
/// is owned by `ZoomGestureOverlay`’s idle-tap callback while the coach is up.
///
/// `showZoomPill` is the Settings preference threaded into camera UI under that name so chrome can
/// read the same bool the Settings toggle writes (`AppSettings.showZoomPill`). Combine with
/// gesture-active via `ZoomPillVisibility.isVisible` when drawing the capsule.
struct ViewfinderZoomCoachChrome: ViewModifier {
    /// Settings › Viewfinder › Show zoom pill — wired through for chrome / visibility helpers.
    let showZoomPill: Bool
    @Binding var showCoach: Bool
    /// True while the Light Table / review covers the camera — coach stays down.
    let showReview: Bool

    func body(content: Content) -> some View {
        content
            .overlay {
                if !showReview {
                    ZoomCoachOverlay(isPresented: $showCoach)
                }
            }
            .onChange(of: showReview) { _, reviewing in
                if reviewing { showCoach = false }
            }
    }
}

// `ViewfinderZoomCapsuleHost` lives in ZoomCapsuleView.swift (canonical — do not duplicate here).
