import SwiftUI
import AVFoundation

/// Loupe key-photo scrub for Live Photo items (#669 / D15). Appears ONLY for Live Photos.
/// Scrubs the OBSCURED render movie — never the sealed original. A pick stores movie-timeline
/// seconds (movie-res key still); "Use shutter still" restores the full-res default when available.
///
/// X34 (Carl 2026-07-14) — uses the SAME interactive `ExclusiveScrubSlider` (a real `UISlider`) as the working
/// STRIP band scrubber (`BandLivePlaybackRow`) and the loupe VIDEO scrubber (`EmbeddedVideoPlaybackControls`).
/// Two earlier attempts failed ON DEVICE: (1616) a "match the video chrome" mirror; (1708) a NON-interactive track
/// driven by a SwiftUI `.highPriorityGesture`. Root cause: the loupe pan is a SIBLING SwiftUI gesture (on
/// `trueGlass`), and `.highPriorityGesture` only elevates over DESCENDANT gestures — so it never beat the pan;
/// separately a Live-only window long-press (`LoupeTapCatcher`) was cancelling the scrub touch. The fix: a real
/// `UISlider` (a `UIControl`, `isExclusiveTouch`) WINS the touch by UIKit control-tracking (the same reason the
/// video + strip scrubbers work), and `LoupeTapCatcher.cancelsTouchesInView = false` stops the long-press stealing it.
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
                // X34 (Carl 2026-07-14) — the loupe Live key-photo scrub now uses the SAME interactive
                // `ExclusiveScrubSlider` (a real `UISlider`, `isExclusiveTouch`) as the working STRIP band scrubber
                // (`BandLivePlaybackRow`) and the loupe VIDEO scrubber. A `UISlider` is a `UIControl`: UIKit hit-tests
                // the touch straight to it and its control-tracking beats the loupe container's SIBLING SwiftUI pan —
                // so the thumb scrubs and the photo does not page. (The prior non-interactive track + a
                // `.highPriorityGesture` could not beat that sibling pan — high-priority only elevates over DESCENDANT
                // gestures, and the pan is a sibling on `trueGlass`; a Live-only long-press was also cancelling the
                // scrub touch — see `LoupeTapCatcher.cancelsTouchesInView`.)
                ExclusiveScrubSlider(
                    value: $scrub,
                    range: 0...max(duration, 0.01),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing { _ = session.setKeyPhoto(id: frameID, timeSeconds: scrub) }
                    })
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
