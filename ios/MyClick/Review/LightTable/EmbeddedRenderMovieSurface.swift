// MyClick/Review/LightTable/EmbeddedRenderMovieSurface.swift
//
// Chrome-free AVPlayerLayer surface for Light Table video — loupe Show-anyway scrub
// and in-place play/pause. NEVER use SwiftUI `VideoPlayer` / AVPlayerViewController here:
// that presents a detached full-screen transport surface (ORTU 1565) and orphans the
// loupe scrubber + face markers. Same lesson as Live Photo strip peek (ORTU 1542).

import AVFoundation
import Combine
import SwiftUI
import UIKit

/// Owns a decrypted OBSCURED render-movie temp file + AVPlayer for in-loupe playback.
/// Scrub seeks the visible layer; play/pause toggles in place. Deletes the temp on teardown.
@MainActor
final class EmbeddedRenderMovieController: ObservableObject {
    @Published private(set) var isReady = false
    @Published var isPlaying = false
    @Published private(set) var durationSeconds: Double = 1
    @Published private(set) var currentSeconds: Double = 0

    private(set) var player: AVPlayer?
    private var tempURL: URL?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var isSeeking = false
    /// Suppress time-observer echoes while the loupe scrubber owns the playhead.
    private var scrubbing = false

    func load(url: URL) {
        tearDown(deleteTemp: true)
        tempURL = url
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        p.allowsExternalPlayback = false
        player = p
        isReady = true
        isPlaying = false
        currentSeconds = 0

        let duration = item.asset.duration
        let seconds = CMTimeGetSeconds(duration)
        durationSeconds = (seconds.isFinite && seconds > 0) ? seconds : 1

        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard !self.scrubbing, !self.isSeeking else { return }
                let s = CMTimeGetSeconds(time)
                guard s.isFinite else { return }
                self.currentSeconds = max(0, s)
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.player?.seek(to: .zero)
                self.player?.pause()
                self.isPlaying = false
                self.currentSeconds = 0
            }
        }
        // Paint the first frame immediately so scrub/markers aren't over a blank layer.
        p.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setScrubbing(_ active: Bool) {
        scrubbing = active
        if active, isPlaying {
            player?.pause()
            isPlaying = false
        }
    }

    func seek(to seconds: Double, exact: Bool = true) {
        guard let player else { return }
        let clamped = min(max(0, seconds), durationSeconds)
        currentSeconds = clamped
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        isSeeking = true
        let before = exact ? CMTime.zero : CMTime(seconds: 0.05, preferredTimescale: 600)
        let after = exact ? CMTime.zero : CMTime(seconds: 0.05, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: before, toleranceAfter: after) { [weak self] finished in
            Task { @MainActor in
                guard let self else { return }
                if finished { self.isSeeking = false }
            }
        }
    }

    func togglePlayPause() {
        guard let player, isReady else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            // Restart from start if we finished at the end.
            if currentSeconds >= durationSeconds - 0.05 {
                seek(to: 0, exact: true)
            }
            player.play()
            isPlaying = true
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func tearDown(deleteTemp: Bool = true) {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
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
        if deleteTemp, let tempURL {
            try? FileManager.default.removeItem(at: tempURL)
            self.tempURL = nil
        }
    }

    deinit {
        // Best-effort; MainActor teardown is preferred from the view lifecycle.
        if let url = tempURL {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// Chrome-free video surface — AVPlayerLayer only, no AVKit controls.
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

    func updateUIView(_ uiView: EmbeddedRenderMovieUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        uiView.playerLayer.videoGravity = videoGravity
        uiView.clipsToBounds = true
    }

    static func dismantleUIView(_ uiView: EmbeddedRenderMovieUIView, coordinator: ()) {
        uiView.playerLayer.player = nil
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
