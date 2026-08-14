// MyClick/Review/LightTable/EmbeddedRenderMovieSurface.swift
//
// Chrome-free AVPlayerLayer surface for Light Table video — loupe Show-anyway scrub
// and in-place play/pause (loupe + Film Strip). NEVER use SwiftUI `VideoPlayer` /
// AVPlayerViewController here: that presents a detached full-screen transport surface
// (ORTU 1565) and orphans the loupe scrubber + face markers. Same lesson as Live Photo
// strip peek (ORTU 1542).
//
// "CHROME-FREE" IS ABOUT AVKit, NOT ABOUT HAVING NO CONTROLS — an honest exception, added with AN4 Part 2's
// sound control. This surface has never been control-free: the in-aperture play/pause
// (`EmbeddedVideoPlayPauseControl`, further down this file) and the strip's + loupe's transport rows are its
// controls, and they are built as ROOT-LEVEL SIBLING OVERLAYS rather than descendants of the player, so the
// film strip's `highPriorityGesture(drag)` cannot starve them (build 1594). AN4 Part 2 adds a third glyph —
// the three-state sound control — to those same rows, in the same posture. What stays forbidden is the AVKit
// transport: a `VideoPlayer` / `AVPlayerViewController` brings a DETACHED FULL-SCREEN surface, which is what
// orphaned the scrubber and the face markers. Our own glyph in our own row is not that.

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
    /// A39 — THE MEASURED MOVIE TRUTH the time -> frame mapping runs against on a LEGACY clip (one sealed
    /// before the timeline carried its own frame count): the VIDEO TRACK's duration and estimated frame
    /// count (nominal fps x track duration), read off the same async load as the geometry and landing in
    /// the SAME main-actor hop, so a non-nil value here is as proven as `nativeVideoSize`.
    ///
    /// THE VIDEO TRACK'S DURATION, NEVER `durationSeconds`. That property is the ASSET's duration — the
    /// scrubber's range, which must keep covering the audio tail — and Pass 2 flushes the whole audio tail
    /// after the last video frame, so on a mic-on clip the asset commonly outlives the video and a mapping
    /// keyed off it undershoots every frame index. Markers key off THIS; the transport keys off that.
    /// Nil until the probe resolves (and on a degenerate track): the mapping falls back to its documented
    /// proportional arm rather than divide by a placeholder.
    /// Pinned BEHAVIOURALLY: `EmbeddedRenderMovieControllerTests` loads an audio-tail fixture (audio 0.9 s
    /// past the video) and reads this off the production object — feeding the asset duration in here fails
    /// that test, whatever spelling the revert wears.
    @Published private(set) var movieTiming: VideoTrackTimeline.MovieTiming?
    /// Whether the loaded asset carries an AUDIO track — `nil` until the async probe resolves (AN4 Part 2).
    ///
    /// THE THREE-STATE SOUND CONTROL GATES ON THIS BEING NON-NIL, and it must not gate on `isReady` instead.
    /// `isReady` is set SYNCHRONOUSLY in `load`, before the probe below has run, so the transport row is
    /// already live and interactive during the probe window. A control keyed off `isReady` would therefore
    /// have to guess, and guessing "no audio" is a positive claim we cannot make yet — see
    /// `PlaybackSoundState.unknown`. Folding the probe into the existing duration load removes most of the
    /// flicker; this explicit nil gate removes the rest.
    @Published private(set) var hasAudioTrack: Bool?
    /// Whether the user has asked THIS player for sound. Mirrors `LightTableSession.playbackSoundOn` — which
    /// since A79 is a door onto `PlaybackSoundPreference.shared`, the APP-WIDE authority (one flag for the
    /// strip, the loupe, the Live key-photo scrub and the Stream's one-up — separate players that share no
    /// instance, which is exactly why the flag cannot live here or in a `@State`).
    /// The host re-applies it after every `load`; `tearDown` returns this to the muted default.
    @Published private(set) var soundOn = false
    /// Frame id whose render movie is currently loaded (nil when torn down).
    @Published private(set) var loadedFrameID: UUID?
    /// WHICH render of that frame this player's asset is — `LightTableSession.renderRevision(of:)` as it stood
    /// when the decrypt that produced this asset started (AN4 A19).
    ///
    /// A frame id alone does not identify a render movie. `applyVideoRender` lands again on a Retry and on a
    /// loupe Show-anyway re-render, replacing the movie bytes under the same id, and until A19 every host
    /// guarded on the id alone — so a surface that had already loaded a frame kept playing the SUPERSEDED asset
    /// forever. On a mic-on clip that meant silent playback and a "no audio in this clip" glyph over an asset
    /// that genuinely had no audio track, while Photos played the same clip with sound (device, build 2232).
    /// `isCurrent(frameID:revision:)` below is what the hosts ask; nothing should compare `loadedFrameID` alone.
    @Published private(set) var loadedRevision: Int = 0
    /// Stable, development-diagnostic identity for the decrypted asset currently assigned to the player.
    @Published private(set) var loadedAssetIdentity: String?
    /// The time the current or next loaded asset is expected to display. This remains separate from
    /// `currentSeconds`, which is driven by playback after the player is ready.
    @Published private(set) var requestedSeconds: Double = 0
    /// A replacement must be a readable movie. This is intentionally explicit so a bad decrypted asset
    /// cannot leave the surface presenting a silent black player.
    @Published private(set) var loadFailure: String?

    /// A92 — the display-side marker smoothing for THIS surface's playhead, one instance per controller.
    ///
    /// IT LIVES HERE BECAUSE THIS OBJECT IS THE ONE THAT KNOWS WHEN TO FORGET. A filter that survives a
    /// discontinuity in the playhead is not smoothing, it is lying: it starts drawing at the position the
    /// subject held BEFORE the jump and crawls to the new one. Measured on the device dump, a loop restart
    /// with no reset puts the marker up to 0.86 face widths off — most of a face away from its subject —
    /// on the first frame after the wrap, and one track takes 23 frames (0.77 s) to catch up. A seek
    /// backwards across a walking subject costs 0.69w. So the reset is not hygiene; it is the difference
    /// between a smoothed marker and a smeared one, and every producer of a discontinuity below calls it.
    ///
    /// The strip and the loupe hold SEPARATE controllers over separate players, so this also gives each
    /// surface its own state for free — neither can inherit the other's playhead.
    let markerSmoother = TrackMarkerSmoother()

    private(set) var player: AVPlayer?
    private var tempURL: URL?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var isSeeking = false
    /// Suppress time-observer echoes while the loupe scrubber owns the playhead. Published so a host aperture
    /// (X34 Live scrub) can show the render-movie layer WHILE the user drags — the scrubbed frame is WYSIWYG.
    @Published private(set) var isScrubbing = false
    private var durationLoadTask: Task<Void, Never>?
    /// The requested position survives asset replacement. It is applied only after the
    /// new item's real duration is known, avoiding a 1-second placeholder clamp.
    private var pendingRestoreSeconds: Double = 0
    /// Monotonic id for the CURRENT load, bumped by every `load` / `tearDown`. The async validation below uses it
    /// to decide whether it is still the live load, and it deliberately does NOT compare URLs.
    ///
    /// That was originally because `LightTableSession.writeRenderMovieTemp` returned a DETERMINISTIC path
    /// (`play-<frame id>.mov`): two overlapping loads of one frame shared a URL, so a URL comparison could not
    /// tell them apart and a superseded validation would tear down the healthy newer load. That path is now
    /// unique per decrypt (`LightTablePlaybackTemp`), but the generation id STAYS the authority — it is the only
    /// thing that also covers a repeat load of the SAME url and a plain `tearDown`, neither of which changes the
    /// path at all. Comparing URLs would silently regress both.
    private var loadGeneration: UInt64 = 0

    /// Whether this surface is live AND holding the CURRENT render of `frameID` (AN4 A19).
    ///
    /// THE ONLY QUESTION A HOST SHOULD ASK. Every host used to compare `loadedFrameID == frame.id` and treat a
    /// match as "nothing to do", which is what pinned a superseded render movie in place after a Retry or a
    /// Show-anyway re-render. Pass `LightTableSession.renderRevision(of:)` and a newer render reads as
    /// not-current — the reload guard reloads, and the "is the surface showing this frame" checks fall back to
    /// the poster for the beat it takes rather than showing (or playing) the stale clip.
    func isCurrent(frameID: UUID, revision: Int) -> Bool {
        isReady && loadedFrameID == frameID && loadedRevision == revision
    }

    /// Point the player at a decrypted render-movie temp. `revision` is the frame's render revision at the time
    /// the decrypt that produced `url` STARTED (`LightTableSession.renderRevision(of:)`) — every app call site
    /// passes it; the 0 default serves the revision-agnostic lifecycle tests only.
    func load(url: URL, frameID: UUID? = nil, revision: Int = 0, restoringAt seconds: Double = 0) {
        // NEVER delete the file we are about to play. An unconditional delete here unlinks the incoming asset
        // before `AVPlayerItem` ever opens it; the item then fails validation, `markLoadFailed` tears the surface
        // down, and the centred video sits dead until the user pages away and back (OCD3) — on the strip that is
        // no autoplay and a plate tap that toggles nothing; in the loupe, a disabled play/scrub transport.
        //
        // Decrypts now mint a UNIQUE path each (`LightTablePlaybackTemp`), so overlapping loads of one frame no
        // longer arrive on a shared URL and this guard rarely fires in practice. It stays, and stays pinned by a
        // test, because it is the correct behaviour regardless of who mints the path: any caller re-loading the
        // URL we already hold must not have its file shredded underneath it. Deleting a DIFFERENT path is still
        // unconditional — the superseded decrypted temp must not outlive its use.
        tearDown(deleteTemp: tempURL != url)
        let generation = loadGeneration   // captured AFTER tearDown's bump: this is THIS load's id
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
        // EVERY PLAYER IS BUILT MUTED (AN4 decision 2) — and this line is load-bearing rather than defensive.
        // `AVPlayer`'s own default is UNMUTED, and this controller never touched `isMuted` before AN4, so the
        // first mic-on clip would have played its audio in the loupe with no way to silence it. The host then
        // re-applies the remembered preference via `setSoundOn` right after this load, so "built muted" is the
        // SAFE FLOOR, not the answer — since A79 the answer is app-wide and the Stream reads the same one.
        p.isMuted = true
        player = p
        isReady = true
        isPlaying = false
        currentSeconds = 0
        durationSeconds = 1
        nativeVideoSize = .zero
        preferredTransform = .identity
        hasAudioTrack = nil
        movieTiming = nil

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
                // A39 — the movie-truth probe rides the same load: the video TRACK's own duration (not the
                // asset's, which includes the audio tail) plus its nominal fps give the frame-count estimate
                // the marker mapping needs on a legacy clip.
                let videoRange = try await track.load(.timeRange)
                let nominalRate = try await track.load(.nominalFrameRate)
                // AN4 Part 2 — the audio-track probe rides the SAME async load as the duration and the video
                // track, and lands in the SAME `MainActor.run` block below, so the sound control resolves in
                // one beat with the rest of the transport rather than flickering through a second state.
                let audioTracks = try await item.asset.loadTracks(withMediaType: .audio)
                await MainActor.run { [weak self] in
                    guard let self, generation == self.loadGeneration else { return }
                    self.durationSeconds = seconds
                    self.nativeVideoSize = native
                    self.preferredTransform = transform
                    self.hasAudioTrack = !audioTracks.isEmpty
                    self.movieTiming = VideoTrackTimeline.MovieTiming(
                        videoTrackDurationSeconds: CMTimeGetSeconds(videoRange.duration),
                        nominalFrameRate: nominalRate)
                    self.seek(to: min(self.pendingRestoreSeconds, seconds), exact: true)
                }
            } catch {
                await MainActor.run { [weak self] in
                    // A superseded or cancelled load must never disable the transport that replaced it.
                    guard let self, generation == self.loadGeneration else { return }
                    self.markLoadFailed()
                }
            }
        }

        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard !self.isScrubbing, !self.isSeeking else { return }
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
                // A92 RESET 3 of 4 — THE LOOP RESTART, and the one that needs saying out loud because it
                // needs no user at all. This arm wraps the playhead itself and seeks the PLAYER directly
                // rather than going through `seek(to:)`, so it does not inherit that method's reset. Left
                // out, every clip whose subject ends somewhere other than where they started would smear
                // its markers across the wrap on its own, once per loop, forever.
                self.markerSmoother.reset()
            }
        }
        // Paint a frame immediately. The precise restored position follows once duration
        // finishes loading above; never clamp it against the provisional 1-second value.
        p.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setScrubbing(_ active: Bool) {
        isScrubbing = active
        if active, isPlaying {
            player?.pause()
            isPlaying = false
        }
    }

    func seek(to seconds: Double, exact: Bool = true) {
        // A92 RESET 2 of 4 — EVERY SEEK AND EVERY SCRUB. Deliberately ABOVE the player guard, so the reset
        // is unconditional: it is the honest behaviour with no player (there is no continuous playhead to
        // smooth across either way) and it is what makes the reset provable in a unit test, which cannot
        // build an AVPlayer.
        //
        // A DRAG-SCRUB THEREFORE RE-SEEDS ON EVERY TICK, and that is the intended feel rather than a cost.
        // Under a finger the marker should sit exactly on its box with no lag at all; there is also no
        // 30 Hz shimmer to remove, because the frames are not advancing at 30 Hz — they are advancing at
        // whatever rate the finger dictates, and `setScrubbing` has paused playback.
        markerSmoother.reset()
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

    func play() {
        guard let player, isReady else { return }
        // Restart from start if we finished at the end.
        if currentSeconds >= durationSeconds - 0.05 {
            seek(to: 0, exact: true)
        }
        player.play()
        isPlaying = true
    }

    func togglePlayPause() {
        guard isReady else { return }
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    /// Apply the Light Table's sound preference to this player (AN4 Part 2). Called by the host right after
    /// every `load`, and again whenever the user taps the sound glyph.
    ///
    /// ORDER IS LOAD-BEARING, and it is the same order `CameraSession.setMicrophoneEnabled` documents for the
    /// microphone: raise the audio-session demand FIRST, then unmute the player. The demand is what switches
    /// the process's shared session from the polite mixing `.ambient` default to `.playback` — and `.ambient`
    /// is silenced by the hardware silent switch, so unmuting first would produce a player that is unmuted and
    /// inaudible on a silenced phone, with nothing on screen to explain it (AN4 decision 3). On the way DOWN
    /// the order is naturally the reverse: mute the player, then hand the channel back.
    func setSoundOn(_ on: Bool) {
        soundOn = on
        if on {
            AppAudioSession.shared.raise(.playback, owner: self)
            player?.isMuted = false
        } else {
            player?.isMuted = true
            AppAudioSession.shared.drop(.playback, owner: self)
        }
    }

    func tearDown(deleteTemp: Bool = true) {
        // Invalidate any in-flight validation. `cancel()` alone is not enough — `AVAsset.load` does not reliably
        // honour cancellation, so the generation bump is what makes a superseded result inert deterministically.
        loadGeneration &+= 1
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
        isScrubbing = false
        isSeeking = false
        currentSeconds = 0
        durationSeconds = 1
        nativeVideoSize = .zero
        preferredTransform = .identity
        hasAudioTrack = nil
        movieTiming = nil
        // A92 RESET 1 and 4 of 4 — SURFACE TEARDOWN, and (because `load` tears down first) EVERY NEW ASSET.
        //
        // The load case is not covered by the track ids happening to change, which is the tempting reason to
        // skip it. `load` also lands on a RE-RENDER of the same frame (a Retry, a loupe Show-anyway, the A19
        // revision bump), and that asset carries the SAME sealed timeline and therefore the SAME track ids at
        // a playhead that has just jumped back to zero — every id would resume its filter from wherever the
        // superseded movie had walked it to.
        markerSmoother.reset()
        // Hand the audio channel back WITH the player (AN4 Part 2). A torn-down surface that still held a
        // `.playback` demand would pin an interrupting session with nothing playing — the user's music would
        // simply stay dead. `soundOn` returns to the muted default too; the app-wide preference itself lives on
        // `PlaybackSoundPreference` (reached here through `LightTableSession.playbackSoundOn`) and the host
        // re-applies it on the next `load`, so nothing is forgotten.
        soundOn = false
        AppAudioSession.shared.drop(.playback, owner: self)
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

    /// Only ever called for the LIVE load (the caller checks the generation first) — a genuinely unreadable
    /// asset, not a superseded one.
    private func markLoadFailed() {
        // The old item was already torn down before this replacement started. Leaving the bad
        // replacement attached would render black and make it look like the old correction won.
        tearDown(deleteTemp: true)
        loadFailure = "The corrected video couldn't be opened."
    }
}

private enum MovieLoadError: Error {
    case unreadable
}

// MARK: - In-aperture play / pause chrome (X8)

/// Placement + hit-test laws for the in-aperture play/pause control.
///
/// The film-strip plate is lifted by `centreOffset` (band layout); a screen-centred overlay
/// therefore misses the aperture (device Fail on build 1593). Loupe taps must also be excluded
/// from `LoupeTapCatcher` so play/pause does not place a mask or dismiss.
enum EmbeddedVideoPlayPauseChrome {
    enum Surface: String {
        case strip = "lighttable.video"
        case loupe = "loupe.video"
    }

    /// Minimum comfortable hit target (pt). Larger than the glyph so a finger reliably claims it.
    static let minimumHitSize: CGFloat = 56

    static func accessibilityIdentifier(surface: Surface, isPlaying: Bool) -> String {
        "\(surface.rawValue).\(isPlaying ? "pause" : "play")"
    }

    /// Strip control centre in the same space as the GeometryReader overlay — must match the
    /// lifted plate (`offset(y: centreOffset)`), not raw screen centre.
    static func stripControlOffsetY(plateCentreOffsetY: CGFloat) -> CGFloat {
        plateCentreOffsetY
    }

    /// Loupe play/pause centre in true-glass / tap-catcher space (NOT phantom nested-geo width).
    static func loupeControlCenter(screen: CGSize) -> CGPoint {
        CGPoint(x: screen.width / 2, y: screen.height / 2)
    }

    /// Whether the strip play/pause overlay should mount (mirrors LightTableView gate).
    static func stripOverlayVisible(roomLit: Bool,
                                    inspecting: Bool,
                                    hasPlayableVideo: Bool,
                                    surfaceReady: Bool) -> Bool {
        roomLit && !inspecting && hasPlayableVideo && surfaceReady
    }

    /// Whether the loupe play/pause overlay should mount (mirrors LightTableInspectEditor gate).
    static func loupeOverlayVisible(isEmbeddedVideo: Bool, surfaceReady: Bool) -> Bool {
        isEmbeddedVideo && surfaceReady
    }

    static func hitTarget(center: CGPoint, minimumSize: CGFloat = minimumHitSize) -> CGRect {
        let half = minimumSize / 2
        return CGRect(x: center.x - half, y: center.y - half,
                      width: minimumSize, height: minimumSize)
    }

    /// Whether a tap at `point` should be swallowed by the play/pause control (no loupe/page/gesture).
    static func shouldSwallowTap(_ point: CGPoint,
                                 controlCenter: CGPoint,
                                 minimumSize: CGFloat = minimumHitSize) -> Bool {
        hitTarget(center: controlCenter, minimumSize: minimumSize).contains(point)
    }
}

/// Visible play/pause affordance for strip + loupe.
///
/// Pure SwiftUI (not UIViewRepresentable): build 1594's UIButton representable received zero
/// layout from the overlay on device and painted nothing, while simulator unit tests only
/// exercised the raw UIButton factory. SwiftUI `Button` + SF Symbol matches the pre-1594 path
/// that Carl could see; outer overlay placement + `LoupeTapCatcher.shouldSwallowTap` keep taps
/// from opening loupe / paging the strip.
struct EmbeddedVideoPlayPauseControl: View {
    var isPlaying: Bool
    var surface: EmbeddedVideoPlayPauseChrome.Surface
    var onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                .font(.system(size: isPlaying ? 44 : 54))
                .foregroundStyle(.white.opacity(isPlaying ? 0.55 : 0.9))
                .shadow(color: .black.opacity(0.55), radius: 6)
                .frame(width: EmbeddedVideoPlayPauseChrome.minimumHitSize,
                       height: EmbeddedVideoPlayPauseChrome.minimumHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(
            EmbeddedVideoPlayPauseChrome.accessibilityIdentifier(surface: surface, isPlaying: isPlaying))
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}

/// Chrome-free video surface — AVPlayerLayer only, no AVKit controls.
///
/// FIX 2 — `player` is OPTIONAL so this representable can stay PERMANENTLY MOUNTED with a nil player when its host
/// cell holds no autoplay slot. A nil-player `AVPlayerLayer` draws nothing (the layer is `.clear`-backed), so a
/// poster behind it shows straight through. This lets the grid's motion cell mount the layer ONCE at cell config
/// (never as a late `if let player { … }` branch, which did NOT realize on device — the #591/#592, build
/// 1181-1186 non-realizing-representable class) and simply swap the player in via `updateUIView` when the slot
/// attaches, toggling the layer's opacity to reveal it. Non-nil callers (the one-up / Light Table surfaces) are
/// unchanged — Swift auto-promotes their `AVPlayer` to `AVPlayer?`.
struct EmbeddedRenderMovieLayer: UIViewRepresentable {
    let player: AVPlayer?
    var videoGravity: AVLayerVideoGravity = .resizeAspect

    /// DIAG-ONLY per-photo correlation for the autoplay reveal+render trace (`ap_layer`). The Stream grid cell
    /// passes its blob id + media kind; the Light Table / one-up callers leave them nil (logged as `-` / `?`).
    /// Carried unconditionally (a `UUID?` copy + an optional literal — no allocation) so the grid call site needs no
    /// `#if`; only their CONSUMPTION (the `#if DEBUG || MYCLICK_DEVELOPER` layer log) is dev-gated. MYCLICK_DEVELOPER
    /// ships in Release (ADR-0047), so that log is present in the public build but only ever emitted under the
    /// runtime-hidden Developer surface — not compiled out.
    var diagBlobID: BlobID? = nil
    var diagKind: String? = nil

    func makeUIView(context: Context) -> EmbeddedRenderMovieUIView {
        let view = EmbeddedRenderMovieUIView()
        view.playerLayer.player = player               // nil ⇒ a transparent layer; the poster shows through
        view.playerLayer.videoGravity = videoGravity
        view.isUserInteractionEnabled = false
        view.clipsToBounds = true
        view.backgroundColor = .clear
        #if DEBUG || MYCLICK_DEVELOPER
        view.diagBlobID = diagBlobID
        view.diagKind = diagKind ?? "?"
        view.diagLogLayerState("make")
        #endif
        return view
    }

    func updateUIView(_ uiView: EmbeddedRenderMovieUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player          // attach on slot-in, detach (nil) on slot-out
        }
        uiView.playerLayer.videoGravity = videoGravity
        uiView.clipsToBounds = true
        #if DEBUG || MYCLICK_DEVELOPER
        uiView.diagBlobID = diagBlobID
        uiView.diagKind = diagKind ?? "?"
        uiView.diagLogLayerState("update")
        #endif
    }

    static func dismantleUIView(_ uiView: EmbeddedRenderMovieUIView, coordinator: ()) {
        uiView.playerLayer.player = nil
    }
}

final class EmbeddedRenderMovieUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    #if DEBUG || MYCLICK_DEVELOPER
    /// DIAG-ONLY correlation, pushed from the representable. Never present in a release build.
    var diagBlobID: BlobID?
    var diagKind: String = "?"
    private var diagLastLayerSig: String?
    /// Emit `ap_layer` — the CRUCIAL render-level truth the controller/view levels can't see: is the AVPlayerLayer
    /// actually ATTACHED to a player, LAID OUT (non-zero bounds), and is that player RUNNING (rate /
    /// timeControlStatus) with a VIDEO TRACK. Deduped by a signature so a transition is never missed and steady
    /// state never spams. `hasVideoTrack` is best-effort — `currentItem.tracks` may be empty until the asset loads,
    /// which is itself diagnostic (a laid-out, attached, but track-less layer paints nothing).
    func diagLogLayerState(_ src: String) {
        let p = playerLayer.player
        let attached = (p != nil)
        let w = Int(bounds.width.rounded())
        let h = Int(bounds.height.rounded())
        let rate = p?.rate ?? 0
        let tc = p?.timeControlStatus.rawValue ?? -1
        let hasVideo: Bool = {
            guard let item = p?.currentItem else { return false }
            return item.tracks.contains { $0.assetTrack?.mediaType == .video }
        }()
        let sig = "\(attached)|\(w)x\(h)|\(rate)|\(tc)|\(hasVideo)"
        guard sig != diagLastLayerSig else { return }
        diagLastLayerSig = sig
        let pfx = diagBlobID.map { String($0.uuidString.prefix(8)) } ?? "-"
        StreamAutoplayDiagnostic.event("ap_layer",
            ["id=\(pfx)", "kind=\(diagKind)", "src=\(src)", "attached=\(attached)",
             "bounds=\(w)x\(h)", "rate=\(rate)", "tc=\(tc)", "hasVideoTrack=\(hasVideo)"])
    }
    #endif

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
        #if DEBUG || MYCLICK_DEVELOPER
        // Bounds just settled — the level where a never-laid-out (zero-bounds) layer reveals itself even though the
        // controller "revealed" the slot. Deduped, so a stable-bounds relayout during scroll emits nothing.
        diagLogLayerState("layout")
        #endif
    }
}
