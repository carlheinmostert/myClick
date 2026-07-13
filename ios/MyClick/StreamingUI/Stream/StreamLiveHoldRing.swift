import SwiftUI

// MARK: - StreamHoldRingProgress — the press-duration → 0…1 ring fraction (pure)
//
// The Live cell's centre affordance is a ring that RACES round over a fixed hold while the user presses and
// holds to play the Live motion. The racing fraction is a pure function of how long the press has been held,
// so it is unit-tested without a SwiftUI host and the view can never drift from it.
enum StreamHoldRingProgress {

    /// The default hold duration the ring races over (~1.5s), matching the iOS Live-Photo "press and hold to
    /// play" feel. Exposed so the view and its tests share one number.
    static let defaultDuration: TimeInterval = 1.5

    /// The 0…1 fraction of the hold elapsed so far, CLAMPED. Drives the racing ring's `trim(from:0, to:)`.
    /// A non-positive duration degrades to a step (0 before any hold, 1 once held) rather than dividing by
    /// zero — fail-closed, no silent NaN.
    static func fraction(elapsed: TimeInterval, duration: TimeInterval = defaultDuration) -> CGFloat {
        guard duration > 0 else { return elapsed > 0 ? 1 : 0 }
        return CGFloat(min(1, max(0, elapsed / duration)))
    }
}

// MARK: - StreamLiveHoldRing — the Live cell's centre press-and-hold-to-play glyph
//
// The Live media type gets a centre glyph DISTINCT from the video play/pause button: the SAME concentric Live
// rings the shutter + Light Table draw (`ShutterModeIcon(mode: .live)`), wrapped in a ring that races round
// over ~1.5s while the user PRESSES AND HOLDS (release stops and resets). The racing ring is drawn EXACTLY the
// way `ActionTile`'s arm-confirm ring is — `Circle().trim(from:0, to: progress).stroke(…)` rotated so 0 starts
// at 12 o'clock — so it reads as a native myClick affordance. The fraction is driven off the live press
// duration via `StreamHoldRingProgress`.
//
// REDUCE MOTION: with reduce-motion on, the ring does not sweep — it snaps to full while held and clears on
// release (the fill + glyph carry the "holding" signal, no animation), mirroring `ActionTile`.
//
// PRIVACY: a pure on-device affordance. No protocol, no server field, no EXIF/XMP — it only presses a local
// playback hook. (The Stream has no Live-Photo playback engine wired yet, so `onHoldToPlay` is currently a
// reserved seam; the affordance renders and races regardless.)
struct StreamLiveHoldRing: View {
    /// The overall diameter of the affordance.
    var size: CGFloat
    /// How long the ring races over before it reads "held" — the Live play window.
    var duration: TimeInterval = StreamHoldRingProgress.defaultDuration
    /// Reserved playback seam: called once the hold completes. No-op today (no Stream Live playback engine).
    var onHoldToPlay: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The wall-clock instant the current press began; nil when not pressing (release resets the ring).
    @State private var pressStart: Date?
    /// Latches so the completion seam fires once per hold, not every frame past full.
    @State private var didComplete = false

    private var ringWidth: CGFloat { max(2, size * 0.09) }

    var body: some View {
        // A TimelineView drives the racing fraction off the live press duration; it is PAUSED (no tick work)
        // whenever a press is not in flight, so an idle Live cell costs nothing.
        TimelineView(.animation(paused: pressStart == nil)) { context in
            let progress = currentProgress(now: context.date)
            ZStack {
                Circle().fill(.black.opacity(0.4))
                ShutterModeIcon(mode: .live, size: size * 0.58)
                // The racing ring — drawn the SAME way as `ActionTile`'s arm-confirm ring (trim a stroked
                // circle by the progress fraction, rotated so it starts at 12 o'clock).
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(.white, style: StrokeStyle(lineWidth: ringWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(ringWidth)
            }
            .frame(width: size, height: size)
            .onChange(of: progress >= 1) { _, full in
                guard full, !didComplete else { return }
                didComplete = true
                onHoldToPlay()
            }
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        // A zero-distance drag is the SwiftUI idiom for press-down / lift-off: onChanged first fire = press
        // began, onEnded = released. A stationary hold never moves, so it does not engage a parent scroll pan.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if pressStart == nil { pressStart = Date(); didComplete = false }
                }
                .onEnded { _ in
                    pressStart = nil
                    didComplete = false
                }
        )
        .accessibilityElement()
        .accessibilityLabel("Live Photo")
        .accessibilityHint("Press and hold to play")
    }

    /// The current 0…1 ring fraction. Reduce-motion snaps to full-while-held (no sweep); otherwise the fraction
    /// is `StreamHoldRingProgress.fraction` of the elapsed press.
    private func currentProgress(now: Date) -> CGFloat {
        guard let start = pressStart else { return 0 }
        if reduceMotion { return 1 }
        return StreamHoldRingProgress.fraction(elapsed: now.timeIntervalSince(start), duration: duration)
    }
}
