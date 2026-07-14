import SwiftUI
import AVFoundation

/// Loupe key-photo scrub for Live Photo items (#669 / D15). Appears ONLY for Live Photos.
/// Scrubs the OBSCURED render movie — never the sealed original. A pick stores movie-timeline
/// seconds (movie-res key still); "Use shutter still" restores the full-res default when available.
///
/// X34 (Carl 2026-07-14) — the scrubber is now backed by a REAL `EmbeddedRenderMovieController` (an
/// `AVPlayer` over the decrypted obscured render movie), EXACTLY like the working loupe VIDEO scrubber
/// (`EmbeddedVideoPlaybackControls`). The bar range is the movie's TRUE `durationSeconds` (loaded once from the
/// real asset — no more `@State duration = 1` placeholder with a silent `try?` fallback), the bar FOLLOWS the
/// controller's live `currentSeconds` play-head, and a drag SEEKS `controller.seek(to:)`. The play/pause button
/// drives the same controller, so pressing play SWEEPS the bar across the real ~1.5s timeline.
///
/// The Live-specific behaviour layered on top of the video machinery: (a) on scrub-END the picked movie time is
/// committed as the KEY PHOTO (`session.setKeyPhoto(id:timeSeconds:)`), and (b) "Use shutter still" restores the
/// full-res default (`setKeyPhoto(id:timeSeconds: nil)`). The X5 press-and-hold `PHLivePhotoView` motion preview
/// (`LivePhotoApertureController`) stays a SEPARATE Apple-style tactile preview — only this scrubber + its play
/// button ride the AVPlayer controller. Follows the repo "no silent fallback / no fake transport" rule: the bar
/// tracks a real player, and a decrypt failure surfaces via the controller rather than clamping to a fake 1.0s.
struct LivePhotoKeyPhotoScrub: View {
    let frameID: UUID
    let session: LightTableSession
    /// The real player over the obscured render movie. Drives the bar range (true duration), the play-head, and
    /// seeks. Loaded by the host (`loadLiveScrubSurface`) via the same off-main decrypt as the video surface.
    @ObservedObject var controller: EmbeddedRenderMovieController
    /// Current key time (nil = default full-res shutter / t≈0).
    let currentTimeSeconds: Double?
    let isFullResShutter: Bool

    @State private var scrub: Double = 0
    @State private var isScrubbing = false

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 4) {
                HStack(spacing: 10) {
                    // Play/pause drives the SAME controller as the bar, so pressing play sweeps the play-head
                    // (and the bar) across the movie's true duration. Disabled until the render movie is ready
                    // (honest — never a fake transport).
                    BandPlayPauseButton(isPlaying: controller.isPlaying, surface: .loupe,
                                        onToggle: { controller.togglePlayPause() })
                        .disabled(!controller.isReady)
                        .opacity(controller.isReady ? 1 : 0.5)
                    ExclusiveScrubSlider(
                        value: $scrub,
                        range: 0...max(controller.durationSeconds, 0.01),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            controller.setScrubbing(editing)
                            // Live addition: committing the picked movie time as the key photo happens on
                            // scrub-END only (a key-frame extract is expensive — never per-tick).
                            if !editing { _ = session.setKeyPhoto(id: frameID, timeSeconds: scrub) }
                        },
                        onValueChanged: { controller.seek(to: $0) })
                        .frame(height: 36)
                }

                HStack {
                    Text(isFullResShutter && !isScrubbing
                         ? "Key · shutter"
                         : String(format: "%.1fs", scrub))
                    Spacer()
                    Text(String(format: "%.1fs", controller.durationSeconds))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.8))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.5), in: Capsule())

            // Live-only: restore the full-res shutter key when a movie-frame pick is active.
            if !isFullResShutter || (currentTimeSeconds != nil) {
                Button("Use shutter still") {
                    _ = session.setKeyPhoto(id: frameID, timeSeconds: nil)
                    scrub = 0
                    controller.seek(to: 0)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))
                .accessibilityIdentifier("loupe.live-key-photo-shutter")
            }
        }
        .accessibilityIdentifier("loupe.live-key-photo-scrub")
        .onAppear {
            scrub = currentTimeSeconds ?? controller.currentSeconds
        }
        // Follow the play-head: while the controller plays (or settles onto its restored key position after the
        // real duration loads), the bar tracks `currentSeconds` — unless the finger currently owns the scrub.
        .onChange(of: controller.currentSeconds) { _, seconds in
            if !isScrubbing { scrub = seconds }
        }
        // A fresh render movie loaded (paged to a new Live frame): snap the bar to that frame's key.
        .onChange(of: controller.loadedFrameID) { _, _ in
            scrub = currentTimeSeconds ?? 0
        }
        // Reflect an external pick change (e.g. "Use shutter still" clearing the pick) when the bar is idle;
        // never while scrubbing or mid-play so it can't fight the play-head.
        .onChange(of: currentTimeSeconds) { _, new in
            if !isScrubbing, !controller.isPlaying {
                scrub = new ?? 0
            }
        }
    }
}
