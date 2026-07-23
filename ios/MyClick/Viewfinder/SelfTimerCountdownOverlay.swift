// MyClick/Viewfinder/SelfTimerCountdownOverlay.swift
//
// Pre-shutter self-timer chrome: light viewfinder dim + large digit only (no ring, no sound).
// Digit sits above the shutter cluster; dim taps cancel the countdown (armed delay stays).

import SwiftUI

/// Light dim over the preview while the self-timer counts down. Hits cancel; chrome above
/// this layer (shutter / flip) keeps its own targets.
struct SelfTimerCountdownDim: View {
    let onCancel: () -> Void

    var body: some View {
        Color.black.opacity(0.28)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture(perform: onCancel)
            .accessibilityLabel("Cancel timer countdown")
            .accessibilityAddTraits(.isButton)
    }
}

/// Large countdown digit shown above the shutter (design: number only).
struct SelfTimerCountdownDigit: View {
    let remainingSeconds: Int

    var body: some View {
        Text("\(remainingSeconds)")
            .font(.system(size: 96, weight: .ultraLight, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.55), radius: 20, y: 4)
            .accessibilityLabel("\(remainingSeconds)")
            .accessibilityAddTraits(.updatesFrequently)
    }
}
