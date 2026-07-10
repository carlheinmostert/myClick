// MyClick/Review/LightTable/EmbeddedRenderMovieSurface.swift
//
// Chrome-free AVPlayerLayer surface for Light Table video — loupe Show-anyway scrub
// and in-place play/pause (loupe + Film Strip). NEVER use SwiftUI `VideoPlayer` /
// AVPlayerViewController here: that presents a detached full-screen transport surface
// (ORTU 1565) and orphans the loupe scrubber + face markers. Same lesson as Live Photo
// strip peek (ORTU 1542).

import AVFoundation
import Combine
import SwiftUI
import UIKit

/// Owns a decrypted OBSCURED render-movie temp file + AVPlayer for in-place playback.
/// Scrub seeks the visible layer; play/pause toggles in place. Deletes the temp on teardown.
///
/// Duration is loaded asynchronously via `AVAsset.load(.duration)` — reading
/// `item.asset.duration` synchronously often returns an invalid / zero CMTime before the
/// asset is ready, which previously forced the scrubber max to the 1.0s placeholder
/// (ORTU 1566 Carl device Fail).
@MainActor
final class EmbeddedRenderMovieController: ObservableObject {
    @Published private(set) var isReady = false
    @Published var isPlaying = false
    @Published private(set) var durationSeconds: Double = 1
    @Published private(set) var currentSeconds: Double = 0
    @Published private(set) var nativeVideoSize: CGSize = .zero
    @Published private(set) var preferredTransform: CGAffineTransform = .identity
    /// Frame id whose render movie is currently loaded (nil when torn down).
    @Published private(set) var loadedFrameID: UUID?
    /// Session render revision the current player asset represents.
    @Published private(set) var loadedRevision: Int = 0
    /// Stable, development-diagnostic identity for the decrypted asset currently assigned to the player.
    @Published private(set) var loadedAssetIdentity: String?
    /// The time the current or next loaded asset is expected to display. This remains separate from
    /// `currentSeconds`, which is driven by playback after the player is ready.
    @Published private(set) var requestedSeconds: Double = 0
    /// A replacement must be a readable movie. This is intentionally explicit so a bad decrypted asset
    /// cannot leave the surface presenting a silent black player.
    @Published private(set) var loadFailure: String?

    private(set) var player: AVPlayer?
    private var tempURL: URL?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var isSeeking = false
    /// Suppress time-observer echoes while the loupe scrubber owns the playhead.
    private var scrubbing = false
    private var durationLoadTask: Task<Void, Never>?
    /// The requested position survives asset replacement. It is applied only after the
    /// new item's real duration is known, avoiding a 1-second placeholder clamp.
    private var pendingRestoreSeconds: Double = 0

    func load(url: URL, frameID: UUID? = nil, revision: Int = 0, restoringAt seconds: Double = 0) {
        tearDown(deleteTemp: true)
        tempURL = url
        loadedFrameID = frameID
        loadedRevision = revision
        pendingRestoreSeconds = max(0, seconds)
        requestedSeconds = pendingRestoreSeconds
        loadedAssetIdentity = url.lastPathComponent
        loadFailure = nil
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        p.allowsExternalPlayback = false
        player = p
        isReady = true
        isPlaying = false
        currentSeconds = 0
        durationSeconds = 1
        nativeVideoSize = .zero
        preferredTransform = .identity

        // Prefer async load — synchronous `asset.duration` is often invalid until ready.
        durationLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let playable = try await item.asset.load(.isPlayable)
                let duration = try await item.asset.load(.duration)
                let seconds = CMTimeGetSeconds(duration)
                let track = try await item.asset.loadTracks(withMediaType: .video).first
                guard playable, seconds.isFinite, seconds > 0, let track else {
                    throw MovieLoadError.unreadable
                }
                let native = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                await MainActor.run { [weak self] in
                    guard let self, self.tempURL == url else { return }
                    self.durationSeconds = seconds
                    self.nativeVideoSize = native
                    self.preferredTransform = transform
                    self.seek(to: min(self.pendingRestoreSeconds, seconds), exact: true)
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.tempURL == url else { return }
                    self.markLoadFailed(url: url)
                }
            }
        }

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
        // Paint a frame immediately. The precise restored position follows once duration
        // finishes loading above; never clamp it against the provisional 1-second value.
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
        let maxDuration = max(durationSeconds, 0.01)
        let clamped = min(max(0, seconds), maxDuration)
        currentSeconds = clamped
        pendingRestoreSeconds = clamped
        requestedSeconds = clamped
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
        durationLoadTask?.cancel()
        durationLoadTask = nil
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
        durationSeconds = 1
        nativeVideoSize = .zero
        preferredTransform = .identity
        loadedFrameID = nil
        loadedRevision = 0
        loadedAssetIdentity = nil
        pendingRestoreSeconds = 0
        requestedSeconds = 0
        loadFailure = nil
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

    private func markLoadFailed(url: URL) {
        // The old item was already torn down before this replacement started. Leaving the bad
        // replacement attached would render black and make it look like the old correction won.
        tearDown(deleteTemp: true)
        loadFailure = "The corrected video couldn't be opened."
    }
}

private enum MovieLoadError: Error {
    case unreadable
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
