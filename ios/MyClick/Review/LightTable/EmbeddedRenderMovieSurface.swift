import AVFoundation
import Combine
import SwiftUI
import UIKit

/// Owns one decrypted, obscured render-movie temp file and its in-place AVPlayer.
/// Both the film-strip plate and loupe use this controller; teardown deletes the temp.
@MainActor
final class EmbeddedRenderMovieController: ObservableObject {
    @Published private(set) var isReady = false
    @Published private(set) var isPlaying = false
    @Published private(set) var durationSeconds: Double = 1
    @Published private(set) var currentSeconds: Double = 0
    @Published private(set) var loadedFrameID: UUID?

    private(set) var player: AVPlayer?
    private var tempURL: URL?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var isSeeking = false
    private var isScrubbing = false
    private var durationLoadTask: Task<Void, Never>?

    func load(url: URL, frameID: UUID? = nil) {
        tearDown()
        tempURL = url
        loadedFrameID = frameID

        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.allowsExternalPlayback = false
        self.player = player
        isReady = true
        isPlaying = false
        currentSeconds = 0
        durationSeconds = 1

        durationLoadTask = Task { [weak self] in
            let seconds: Double
            if let duration = try? await item.asset.load(.duration) {
                let value = CMTimeGetSeconds(duration)
                seconds = value.isFinite && value > 0 ? value : 1
            } else {
                seconds = 1
            }
            await MainActor.run { [weak self] in
                guard let self, self.tempURL == url else { return }
                self.durationSeconds = seconds
            }
        }

        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, !self.isScrubbing, !self.isSeeking else { return }
                let seconds = CMTimeGetSeconds(time)
                if seconds.isFinite { self.currentSeconds = max(0, seconds) }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.player?.seek(to: .zero)
                self?.player?.pause()
                self?.isPlaying = false
                self?.currentSeconds = 0
            }
        }
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setScrubbing(_ active: Bool) {
        isScrubbing = active
        if active { pause() }
    }

    func seek(to seconds: Double, exact: Bool = true) {
        guard let player else { return }
        let clamped = min(max(0, seconds), max(durationSeconds, 0.01))
        currentSeconds = clamped
        isSeeking = true
        let tolerance = exact ? CMTime.zero : CMTime(seconds: 0.05, preferredTimescale: 600)
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isSeeking = false
            }
        }
    }

    func togglePlayPause() {
        guard let player, isReady else { return }
        if isPlaying {
            pause()
        } else {
            if currentSeconds >= durationSeconds - 0.05 { seek(to: 0) }
            player.play()
            isPlaying = true
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func tearDown() {
        durationLoadTask?.cancel()
        durationLoadTask = nil
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player?.pause()
        player = nil
        isReady = false
        isPlaying = false
        currentSeconds = 0
        durationSeconds = 1
        loadedFrameID = nil
        if let tempURL {
            try? FileManager.default.removeItem(at: tempURL)
            self.tempURL = nil
        }
    }

    deinit {
        if let tempURL { try? FileManager.default.removeItem(at: tempURL) }
    }
}

/// Chrome-free playback surface. It has no AVKit controller or transport overlay.
struct EmbeddedRenderMovieLayer: UIViewRepresentable {
    let player: AVPlayer
    var videoGravity: AVLayerVideoGravity = .resizeAspect

    func makeUIView(context: Context) -> EmbeddedRenderMovieUIView {
        let view = EmbeddedRenderMovieUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        view.isUserInteractionEnabled = false
        view.clipsToBounds = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: EmbeddedRenderMovieUIView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        view.playerLayer.videoGravity = videoGravity
        view.clipsToBounds = true
    }

    static func dismantleUIView(_ view: EmbeddedRenderMovieUIView, coordinator: ()) {
        view.playerLayer.player = nil
    }
}

final class EmbeddedRenderMovieUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }
}
