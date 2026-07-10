import SwiftUI
import AVFoundation
import CoreGraphics

/// Loupe scrub for Mode A video Show-anyway (#679). Lets the photographer reach a mid-clip frame
/// where an obscured person is visible, then tap that track marker → whole-clip Show anyway
/// (product call A). Scrubs the OBSCURED render movie only — never the sealed original.
///
/// Markers and the empty-state copy are owned by `LightTableInspectEditor`; this control only
/// reports the scrub time + loads duration / preferredTransform for Pass-1 frame mapping.
struct VideoShowAnywayScrub: View {
    let frameID: UUID
    let session: LightTableSession
    /// Live scrub seconds (0…duration). Parent owns the value so marker refresh stays in sync.
    @Binding var scrubSeconds: Double
    /// Duration already known from the embedded player (preferred). Avoids a second decrypt race
    /// that previously left the scrub max stuck at 1.0s (ORTU 1566).
    var knownDuration: Double = 0
    /// Embedded player play state — drives the scrub-chrome play/pause control (ORTU 1567).
    var isPlaying: Bool = false
    /// Play/pause lives HERE (not a center overlay) so face-marker taps stay free for Show-anyway.
    var onTogglePlayPause: (() -> Void)? = nil
    /// Called when duration / transform / native size are known (once per appear / reload).
    var onMovieMeta: (_ duration: Double, _ nativeSize: CGSize, _ transform: CGAffineTransform) -> Void
    /// Finger down/up on the exclusive scrub slider — parent pauses the embedded player while dragging.
    var onEditingChanged: (Bool) -> Void = { _ in }
    /// Called when the scrub settles (or while dragging) so the parent can refresh markers + frame.
    /// Receives the live slider seconds (not a stale binding read).
    var onScrub: (Double) -> Void

    @State private var loadedDuration: Double = 0
    @State private var isEditing = false

    private var effectiveDuration: Double {
        max(knownDuration, loadedDuration, 0.01)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                if let onTogglePlayPause {
                    Button(action: onTogglePlayPause) {
                        Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(.white.opacity(0.95))
                    }
                    .accessibilityIdentifier(isPlaying ? "loupe.video.pause" : "loupe.video.play")
                }
                Text("Scrub to find a face · Show anyway keeps them clear for the whole clip")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .accessibilityIdentifier("loupe.video-show-anyway-scrub.caption")
            }
            ExclusiveScrubSlider(
                value: $scrubSeconds,
                range: 0...effectiveDuration,
                onEditingChanged: { editing in
                    isEditing = editing
                    onEditingChanged(editing)
                },
                onValueChanged: { seconds in
                    onScrub(seconds)
                })
            .frame(height: 44)
            .accessibilityIdentifier("loupe.video-show-anyway-scrub")
            HStack {
                Text("0s")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                Text(String(format: "%.1fs", scrubSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text(String(format: "%.1fs", effectiveDuration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .onAppear { loadMeta() }
        .onChange(of: frameID) { _, _ in
            scrubSeconds = 0
            loadedDuration = 0
            loadMeta()
        }
    }

    private func loadMeta() {
        // Keep the temp file until AFTER async duration/transform load completes.
        // ORTU 1566: a `defer { remove }` before `await asset.load` shredded the file while
        // the load was in flight, so duration fell back to the 1.0s placeholder.
        guard let url = try? session.renderMovieTempFileURL(for: frameID) else { return }
        let asset = AVURLAsset(url: url)
        Task {
            defer { try? FileManager.default.removeItem(at: url) }
            let seconds: Double
            if let d = try? await asset.load(.duration) {
                let s = CMTimeGetSeconds(d)
                seconds = (s.isFinite && s > 0) ? s : 1
            } else {
                seconds = 1
            }
            var native = CGSize(width: 1, height: 1)
            var transform = CGAffineTransform.identity
            if let track = try? await asset.loadTracks(withMediaType: .video).first {
                if let size = try? await track.load(.naturalSize) { native = size }
                if let t = try? await track.load(.preferredTransform) { transform = t }
            }
            await MainActor.run {
                loadedDuration = seconds
                onMovieMeta(seconds, native, transform)
                onScrub(scrubSeconds)
            }
        }
    }
}
