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
    /// Called when duration / transform / native size are known (once per appear / reload).
    var onMovieMeta: (_ duration: Double, _ nativeSize: CGSize, _ transform: CGAffineTransform) -> Void
    /// Finger down/up on the exclusive scrub slider — parent pauses the embedded player while dragging.
    var onEditingChanged: (Bool) -> Void = { _ in }
    /// Called when the scrub settles (or while dragging) so the parent can refresh markers + frame.
    var onScrub: (Double) -> Void

    @State private var duration: Double = 1
    @State private var isEditing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Scrub to find a face · Show anyway keeps them clear for the whole clip")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .accessibilityIdentifier("loupe.video-show-anyway-scrub.caption")
            ExclusiveScrubSlider(
                value: $scrubSeconds,
                range: 0...max(duration, 0.01),
                onEditingChanged: { editing in
                    isEditing = editing
                    onEditingChanged(editing)
                    onScrub(scrubSeconds)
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
                Text(String(format: "%.1fs", duration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .onAppear { loadMeta() }
        .onChange(of: frameID) { _, _ in
            scrubSeconds = 0
            loadMeta()
        }
    }

    private func loadMeta() {
        // Meta-only decrypt: read duration/transform then shred. The loupe's embedded player
        // owns its own temp file for the visible surface (ORTU 1565).
        guard let url = try? session.renderMovieTempFileURL(for: frameID) else { return }
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        Task {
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
                duration = seconds
                onMovieMeta(seconds, native, transform)
                onScrub(scrubSeconds)
            }
        }
    }
}
