import SwiftUI
import AVKit

/// A playable video reference for the Light Table (video/Live-Photo spine).
/// Historically keyed a `.sheet(item:)` that presented `VideoPlaybackView` as a detached
/// full-screen `VideoPlayer` (AVPlayerViewController). That path is RETIRED (ORTU 1565) —
/// play/scrub now live in the loupe via `EmbeddedRenderMovieController` / `EmbeddedRenderMovieLayer`.
/// Kept as a typed URL wrapper for any remaining call sites / tests that need a temp render movie id.
struct PlayableVideo: Identifiable {
    let id: UUID
    let url: URL
}

/// RETIRED (ORTU 1565). Do not present this view — it wraps SwiftUI `VideoPlayer` and pops a
/// detached full-screen surface over the loupe/strip, orphaning scrub + face markers.
/// Use `EmbeddedRenderMovieLayer` inside `LightTableInspectEditor` instead.
@available(*, deprecated, message: "ORTU 1565: use EmbeddedRenderMovieLayer in the loupe, not a modal VideoPlayer")
struct VideoPlaybackView: View {
    let video: PlayableVideo
    @Environment(\.dismiss) private var dismiss

    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                // Intentionally retained only so deprecated call sites still compile; must not ship in UI.
                VideoPlayer(player: player)
                    .ignoresSafeArea()
            } else {
                ProgressView().tint(.white)
            }
            VStack {
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title)
                            .foregroundStyle(.white.opacity(0.9))
                            .padding()
                    }
                    .accessibilityIdentifier("lighttable.video.close")
                }
                Spacer()
            }
        }
        .onAppear {
            let p = AVPlayer(url: video.url)
            player = p
            p.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
            try? FileManager.default.removeItem(at: video.url)
        }
    }
}
