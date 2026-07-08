import SwiftUI
import AVKit

/// A playable video reference for the Light Table's in-loupe playback (video/Live-Photo spine, Stage B). Wraps
/// the frame id so it can key a `.sheet(item:)`. The URL is the DECRYPTED OBSCURED render movie in a temp file
/// (never the sealed original) — produced on demand by `LightTableSession.renderMovieTempFileURL(for:)` and
/// deleted when playback dismisses.
struct PlayableVideo: Identifiable {
    let id: UUID
    let url: URL
}

/// Minimal AVPlayer playback for a rendered video frame (video/Live-Photo spine, Stage B). A human uses this to
/// CONFIRM faces are obscured in motion — it plays the obscured render movie, nothing more. Full scrub + key-photo
/// selection is a later slice (#669). Auto-plays on appear; deletes its temp file on disappear.
struct VideoPlaybackView: View {
    let video: PlayableVideo
    @Environment(\.dismiss) private var dismiss

    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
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
            // The temp render movie was written just for this playback — remove it now.
            try? FileManager.default.removeItem(at: video.url)
        }
    }
}
