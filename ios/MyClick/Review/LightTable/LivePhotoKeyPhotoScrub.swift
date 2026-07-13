import SwiftUI
import AVFoundation

/// Loupe key-photo scrub for Live Photo items (#669 / D15). Appears ONLY for Live Photos.
/// Scrubs the OBSCURED render movie — never the sealed original. A pick stores movie-timeline
/// seconds (movie-res key still); "Use shutter still" restores the full-res default when available.
///
/// X34 — WHY THE DRAG IS A `.highPriorityGesture`, not the bare `ExclusiveScrubSlider` touch. Even mounted as a
/// sibling of `trueGlass` with an `isExclusiveTouch` UISlider (matching `EmbeddedVideoPlaybackControls`), the
/// slider's bare UIKit touch-down still LOST the arbitration to the loupe container's SwiftUI high-priority pan —
/// the photo panned instead of the scrubber (build 1616; a prior "match the video chrome" mirror-fix did not fix
/// it). A SwiftUI `.highPriorityGesture` drag competes in the SAME arbitration domain as that container pan and,
/// on the frontmost track, WINS it. Because it is scoped to the track's own frame it never steals the photo-area
/// keep/cut/slide swipe. The `ExclusiveScrubSlider` stays as the VISUAL track only (`isInteractive: false`) so
/// the chrome still reads identically to the video scrubber; the gesture drives its value.
struct LivePhotoKeyPhotoScrub: View {
    let frameID: UUID
    let session: LightTableSession
    /// Current key time (nil = default full-res shutter / t≈0).
    let currentTimeSeconds: Double?
    let isFullResShutter: Bool

    @State private var scrub: Double = 0
    @State private var duration: Double = 1
    @State private var isScrubbing = false

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 4) {
                // X34 — the track is driven by a `.highPriorityGesture` drag (see the type doc), scoped to the
                // track's frame so it wins the loupe pan without stealing the photo-area keep/cut/slide swipe.
                // The `ExclusiveScrubSlider` is a NON-INTERACTIVE visual track that reflects `scrub`.
                GeometryReader { geo in
                    ExclusiveScrubSlider(
                        value: $scrub,
                        range: 0...max(duration, 0.01),
                        onEditingChanged: { _ in },
                        isInteractive: false)
                        .frame(width: geo.size.width, height: 36)
                        .contentShape(Rectangle())
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { v in
                                    isScrubbing = true
                                    let frac = min(max(v.location.x / max(geo.size.width, 1), 0), 1)
                                    scrub = frac * max(duration, 0.01)
                                }
                                .onEnded { _ in
                                    _ = session.setKeyPhoto(id: frameID, timeSeconds: scrub)
                                    isScrubbing = false
                                })
                }
                .frame(height: 36)

                HStack {
                    Text(isFullResShutter && !isScrubbing
                         ? "Key · shutter"
                         : String(format: "%.1fs", scrub))
                    Spacer()
                    Text(String(format: "%.1fs", duration))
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
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))
                .accessibilityIdentifier("loupe.live-key-photo-shutter")
            }
        }
        .accessibilityIdentifier("loupe.live-key-photo-scrub")
        .onAppear {
            scrub = currentTimeSeconds ?? 0
            loadDuration()
        }
        .onChange(of: currentTimeSeconds) { _, new in
            if !isScrubbing {
                scrub = new ?? 0
            }
        }
        .onChange(of: frameID) { _, _ in
            scrub = currentTimeSeconds ?? 0
            duration = 1
            loadDuration()
        }
    }

    private func loadDuration() {
        // Keep the temp file until AFTER async duration load (same ORTU 1566 race as video scrub).
        guard let url = try? session.renderMovieTempFileURL(for: frameID) else { return }
        let asset = AVURLAsset(url: url)
        Task {
            defer { try? FileManager.default.removeItem(at: url) }
            if let d = try? await asset.load(.duration) {
                let seconds = CMTimeGetSeconds(d)
                await MainActor.run {
                    if seconds.isFinite, seconds > 0 { duration = seconds }
                }
            }
        }
    }
}
