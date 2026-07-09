import SwiftUI
import AVFoundation

/// Loupe key-photo scrub for Live Photo items (#669 / D15). Appears ONLY for Live Photos.
/// Scrubs the OBSCURED render movie — never the sealed original. A pick stores movie-timeline
/// seconds (movie-res key still); "Use shutter still" restores the full-res default when available.
///
/// TEMP pill grammar: a compact bottom scrub until #667 migrates this into the self-expanding
/// FloatingToolPill row. Marked so Stream A's pill work can absorb it without a second control.
struct LivePhotoKeyPhotoScrub: View {
    let frameID: UUID
    let session: LightTableSession
    /// Current key time (nil = default full-res shutter / t≈0).
    let currentTimeSeconds: Double?
    let isFullResShutter: Bool

    @State private var scrub: Double = 0
    @State private var duration: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(isFullResShutter ? "Key photo · full-res shutter" : "Key photo · movie frame")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
            ExclusiveScrubSlider(
                value: $scrub,
                range: 0...max(duration, 0.01),
                onEditingChanged: { editing in
                    if !editing {
                        _ = session.setKeyPhoto(id: frameID, timeSeconds: scrub)
                    }
                })
            .frame(height: 44)
            .accessibilityIdentifier("loupe.live-key-photo-scrub")
            HStack {
                Button("Use shutter still") {
                    _ = session.setKeyPhoto(id: frameID, timeSeconds: nil)
                    scrub = 0
                }
                .font(.caption)
                .foregroundStyle(.white)
                .accessibilityIdentifier("loupe.live-key-photo-shutter")
                Spacer()
                Text(String(format: "%.2fs", scrub))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .onAppear {
            scrub = currentTimeSeconds ?? 0
            loadDuration()
        }
        .onChange(of: currentTimeSeconds) { _, new in
            if let new { scrub = new }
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
