// MyClick/Review/LightTable/LivePhotoAperturePlayback.swift
//
// X5 — Apple-style Live Photo long-press preview in the Light Table aperture
// (film strip + loupe). Builds a PHLivePhoto from OBSCURED still + paired movie
// temps (same LivePhotoPairing spine as develop), plays via PHLivePhotoView
// in-aperture, and crypto-shreds the temps on stop / leave centre / dismiss.
//
// STRIP (AN12 / AN-T6 redesign, Carl 2026-07-22): long-press starts a play-through-
// once, then returns to the key photo. Finger lift does NOT stop playback and does
// NOT commit a key photo. Loupe keeps press-and-hold via `setPressing`.
//
// NEVER SwiftUI VideoPlayer / AVPlayerViewController — same lesson as X8 video
// and LivePhotoStripPeek (ORTU 1542 / 1565). NEVER the sealed original.

import Combine
import Photos
import PhotosUI
import SwiftUI
import UIKit

// MARK: - Chrome / gesture laws

/// Placement + readiness laws for in-aperture Live long-press (mirrors X8 video chrome).
enum LivePhotoApertureChrome {
    enum Surface: String {
        case strip = "lighttable.live"
        case loupe = "loupe.live"
    }

    static let minimumPressDuration: TimeInterval = 0.35
    static let maximumMovement: CGFloat = 14

    /// Idle muted strip auto-peek / auto-loop. OFF — long-press (X5) is the only play affordance (X37).
    static let autoPeekEnabled = false

    static func accessibilityIdentifier(surface: Surface, isPlaying: Bool) -> String {
        "\(surface.rawValue).\(isPlaying ? "playing" : "ready")"
    }

    /// Strip long-press overlay mounts only for a centred, rendered Live item (not plain video).
    static func stripPressEnabled(roomLit: Bool,
                                  inspecting: Bool,
                                  isLivePhoto: Bool,
                                  isRendering: Bool) -> Bool {
        roomLit && !inspecting && isLivePhoto && !isRendering
    }

    /// Loupe long-press mounts only for a Live item that is not mid-render.
    static func loupePressEnabled(isLivePhoto: Bool, isRendering: Bool) -> Bool {
        isLivePhoto && !isRendering
    }
}

// MARK: - Controller

/// Owns paired HEIC+MOV temps + a requested `PHLivePhoto` for in-aperture playback.
/// Prefetch while centred.
/// - Strip: `playThroughOnce()` — plays full motion once, returns to key photo; never commits key.
/// - Loupe: `setPressing(true/false)` — classic press-and-hold continuous preview.
@MainActor
final class LivePhotoApertureController: ObservableObject {
    @Published private(set) var livePhoto: PHLivePhoto?
    @Published private(set) var isReady = false
    @Published private(set) var isPlaying = false
    @Published private(set) var isPressing = false
    @Published private(set) var loadedFrameID: UUID?
    /// Key-photo time the current paired still was built for (nil = shutter). Part of prepare identity so
    /// Make Key Photo re-pairs the aperture instead of early-returning on the same frame id (AN-T4 B).
    private var preparedKeyPhotoTimeSeconds: Double?
    /// Render revision the current pairing was built from (AN4 A19). The third axis of the prepare identity,
    /// added for the same reason `preparedKeyPhotoTimeSeconds` was: the frame id alone does not identify the
    /// bytes. This controller pairs the obscured still + the obscured RENDER MOVIE, so a Retry or a Show-anyway
    /// re-render replaces both under an unchanged id — and the id-only early-return below would then keep
    /// showing the superseded pairing for the rest of the session.
    private var preparedRenderRevision: Int = 0
    @Published private(set) var loadFailure: String?

    /// A80 — whether the PAIRED MOVIE carries an audio track. `nil` until the probe resolves (or when nothing
    /// is prepared), exactly the three-state shape `EmbeddedRenderMovieController.hasAudioTrack` uses and for
    /// the same reason: "no sound" is a positive claim, and guessing it during the probe window is how a clip
    /// gets published in silence about its own audio. A Live Photo's paired clip can carry sound like any
    /// other, so the publish-time honesty line needs an answer for Live as well as for plain video.
    ///
    /// The aperture's own long-press peek stays unconditionally muted — this reports what the movie HAS, not
    /// what this surface plays.
    @Published private(set) var hasAudioTrack: Bool?

    private var stillURL: URL?
    private var movieURL: URL?
    private var requestID: PHLivePhotoRequestID = PHInvalidImageRequestID
    private var prepareTask: Task<Void, Never>?
    private var placeholder: UIImage?
    /// Strip play-once: keep `isPlaying` true until `PHLivePhotoView` reports end (or tearDown).
    private var playOncePendingEnd = false

    /// Prefetch paired resources for `frameID`. No-op if the SAME pairing is already loaded — same frame id,
    /// same key-photo time, and same render revision (`LightTableSession.renderRevision(of:)`).
    func prepare(frameID: UUID, session: LightTableSession, placeholderImage: CGImage?,
                 keyPhotoTimeSeconds: Double? = nil, renderRevision: Int = 0) {
        if loadedFrameID == frameID,
           preparedKeyPhotoTimeSeconds == keyPhotoTimeSeconds,
           preparedRenderRevision == renderRevision,
           isReady || prepareTask != nil { return }
        tearDown(deleteTemp: true)
        loadedFrameID = frameID
        preparedKeyPhotoTimeSeconds = keyPhotoTimeSeconds
        preparedRenderRevision = renderRevision
        loadFailure = nil
        if let placeholderImage {
            placeholder = UIImage(cgImage: placeholderImage)
        }
        // X38 — pairing decrypts + remuxes with DispatchSemaphore waits. A MainActor-inherited
        // Task deadlocks (sem.wait blocks the actor; loadTracks Task can't run). Off-main only.
        prepareTask = Task { [weak self] in
            guard let self else { return }
            do {
                let resources = try await session.livePhotoPreviewResourceURLsOffMain(for: frameID)
                guard !Task.isCancelled, self.loadedFrameID == frameID else {
                    try? FileManager.default.removeItem(at: resources.still)
                    try? FileManager.default.removeItem(at: resources.movie)
                    return
                }
                self.stillURL = resources.still
                self.movieURL = resources.movie
                self.requestLivePhoto(frameID: frameID,
                                      still: resources.still,
                                      movie: resources.movie,
                                      placeholder: self.placeholder)
                await self.probeAudioTrack(frameID: frameID, movie: resources.movie)
            } catch {
                guard self.loadedFrameID == frameID else { return }
                self.loadFailure = "Couldn't open that Live Photo for preview."
                self.isReady = false
                print("[LivePhotoAperture] prepare failed for \(frameID): \(error)")
            }
        }
    }

    /// A80 — is `frameID` at `revision` the pairing this controller currently holds? The SAME currency test
    /// `EmbeddedRenderMovieController.isCurrent` answers, and it exists for the same reason: a surface still
    /// holding the previous clip's pairing knows THAT clip's audio, not this one's.
    func isCurrent(frameID: UUID, revision: Int) -> Bool {
        loadedFrameID == frameID && preparedRenderRevision == revision
    }

    /// Resolve the paired movie's audio-track presence off the main actor. Folded into the existing prepare so
    /// it costs no extra decrypt — the movie is already on disk by the time this runs. Discarded if the pairing
    /// moved on while it ran, so a late answer can never be attributed to another clip.
    private func probeAudioTrack(frameID: UUID, movie: URL) async {
        let tracks = try? await AVURLAsset(url: movie).loadTracks(withMediaType: .audio)
        guard !Task.isCancelled, loadedFrameID == frameID else { return }
        // A failed load leaves this `nil` — unknown, which says nothing — rather than asserting "no sound"
        // about a clip we could not read.
        hasAudioTrack = tracks.map { !$0.isEmpty }
    }

    /// Strip (AN-T6): long-press recognized → play the full Live motion once, then idle on the key photo.
    /// Does not commit a key photo. No-op while already playing or not ready.
    func playThroughOnce() {
        guard isReady, livePhoto != nil, !isPlaying else { return }
        playOncePendingEnd = true
        isPressing = false
        isPlaying = true
    }

    /// Called when `PHLivePhotoView` finishes a play-once (or any playback end while play-once is pending).
    func playbackDidEnd() {
        guard playOncePendingEnd || isPlaying else { return }
        playOncePendingEnd = false
        isPlaying = false
        isPressing = false
    }

    #if DEBUG
    /// Unit-test seam: enter strip play-once without a real `PHLivePhoto` asset.
    func debugBeginPlayOncePending() {
        playOncePendingEnd = true
        isPlaying = true
        isPressing = false
    }
    #endif

    /// Finger-down after long-press duration (`true`) / release or cancel (`false`).
    /// Loupe press-and-hold only — strip uses `playThroughOnce()`.
    func setPressing(_ pressing: Bool) {
        // X38 — ignore a redundant release when already fully idle (defense-in-depth against the
        // @Published false->false republish storm). Never short-circuits a real press or a release
        // that still needs to stop playback.
        if !pressing && !isPressing && !isPlaying { return }
        // Strip play-once owns `isPlaying` until natural end — a late setPressing(false) must not cut it.
        if !pressing && playOncePendingEnd { return }
        isPressing = pressing
        if pressing {
            guard isReady, livePhoto != nil else { return }
            playOncePendingEnd = false
            isPlaying = true
        } else {
            isPlaying = false
        }
    }

    func tearDown(deleteTemp: Bool = true) {
        prepareTask?.cancel()
        prepareTask = nil
        if requestID != PHInvalidImageRequestID {
            PHLivePhoto.cancelRequest(withRequestID: requestID)
            requestID = PHInvalidImageRequestID
        }
        playOncePendingEnd = false
        isPlaying = false
        isPressing = false
        isReady = false
        livePhoto = nil
        loadedFrameID = nil
        preparedKeyPhotoTimeSeconds = nil
        preparedRenderRevision = 0
        // A80 — back to "unknown", never a stale "no sound" carried onto whatever is prepared next.
        hasAudioTrack = nil
        loadFailure = nil
        placeholder = nil
        if deleteTemp {
            if let stillURL {
                try? FileManager.default.removeItem(at: stillURL)
                self.stillURL = nil
            }
            if let movieURL {
                try? FileManager.default.removeItem(at: movieURL)
                self.movieURL = nil
            }
        }
    }

    deinit {
        if let stillURL { try? FileManager.default.removeItem(at: stillURL) }
        if let movieURL { try? FileManager.default.removeItem(at: movieURL) }
    }

    private func requestLivePhoto(frameID: UUID, still: URL, movie: URL, placeholder: UIImage?) {
        if requestID != PHInvalidImageRequestID {
            PHLivePhoto.cancelRequest(withRequestID: requestID)
        }
        requestID = PHLivePhoto.request(
            withResourceFileURLs: [still, movie],
            placeholderImage: placeholder,
            targetSize: .zero,
            contentMode: .aspectFit
        ) { [weak self] livePhoto, info in
            Task { @MainActor [weak self] in
                guard let self, self.loadedFrameID == frameID else { return }
                let cancelled = (info[PHLivePhotoInfoCancelledKey] as? NSNumber)?.boolValue ?? false
                if cancelled { return }
                if let error = info[PHLivePhotoInfoErrorKey] as? Error {
                    self.loadFailure = "Couldn't open that Live Photo for preview."
                    self.isReady = false
                    print("[LivePhotoAperture] PHLivePhoto.request error for \(frameID): \(error)")
                    return
                }
                guard let livePhoto else { return }
                self.livePhoto = livePhoto
                let degraded = (info[PHLivePhotoInfoIsDegradedKey] as? NSNumber)?.boolValue ?? false
                if !degraded {
                    self.isReady = true
                    // If the finger is already held (loupe), start as soon as the full Live is ready.
                    if self.isPressing { self.isPlaying = true }
                }
            }
        }
    }
}

// MARK: - PHLivePhotoView aperture

/// Chrome-free `PHLivePhotoView` clipped to the caller's frame. Interaction disabled —
/// SwiftUI / UIKit long-press hosts drive `startPlayback` / `stopPlayback`.
struct LivePhotoApertureView: UIViewRepresentable {
    let livePhoto: PHLivePhoto?
    var isPlaying: Bool
    var surface: LivePhotoApertureChrome.Surface = .strip
    var videoGravityFill: Bool = true
    var onPlaybackEnded: (() -> Void)?

    func makeUIView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = videoGravityFill ? .scaleAspectFill : .scaleAspectFit
        view.clipsToBounds = true
        view.backgroundColor = .clear
        // MUTED — and this is a CHANGE from the hardcoded `false` that stood here until AN4 Part 2.
        //
        // This one `PHLivePhotoView` serves BOTH the film strip's long-press peek and the loupe's long-press
        // aperture loop, and Carl scoped that press-and-hold motion preview OUT of the three-state sound
        // control (AN4 decision 1) — so it gets no glyph here. But an unconditional `isMuted = false` was only
        // harmless while no clip myClick recorded had an audio track: the moment AN4 Part 1 lands, a long-press
        // would blast a mic-on Live's sound in two places with no way to silence it.
        //
        // Defaulting to muted is therefore the strictly NON-REGRESSIVE choice: no existing clip has audio, so
        // this plays exactly as silently as it does today, and it does not ship a new noise source ahead of the
        // control that would govern it. THE CONTROL IS STILL OWED for this surface — a user-controllable sound
        // toggle on the long-press loop is out of scope for this workline, not resolved by it.
        view.isMuted = true
        view.isUserInteractionEnabled = false
        view.playbackGestureRecognizer.isEnabled = false
        view.delegate = context.coordinator
        view.accessibilityIdentifier = LivePhotoApertureChrome.accessibilityIdentifier(
            surface: surface, isPlaying: false)
        return view
    }

    func updateUIView(_ uiView: PHLivePhotoView, context: Context) {
        context.coordinator.onPlaybackEnded = onPlaybackEnded
        uiView.delegate = context.coordinator
        uiView.contentMode = videoGravityFill ? .scaleAspectFill : .scaleAspectFit
        uiView.clipsToBounds = true
        if uiView.livePhoto !== livePhoto {
            uiView.livePhoto = livePhoto
        }
        if isPlaying {
            if !context.coordinator.wasPlaying {
                uiView.startPlayback(with: .full)
            }
        } else if context.coordinator.wasPlaying {
            uiView.stopPlayback()
        }
        context.coordinator.wasPlaying = isPlaying
        uiView.accessibilityIdentifier = LivePhotoApertureChrome.accessibilityIdentifier(
            surface: surface, isPlaying: isPlaying)
    }

    static func dismantleUIView(_ uiView: PHLivePhotoView, coordinator: Coordinator) {
        uiView.stopPlayback()
        uiView.delegate = nil
        uiView.livePhoto = nil
        coordinator.wasPlaying = false
        coordinator.onPlaybackEnded = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, PHLivePhotoViewDelegate {
        var wasPlaying = false
        var onPlaybackEnded: (() -> Void)?

        func livePhotoView(_ livePhotoView: PHLivePhotoView,
                           didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            onPlaybackEnded?()
        }
    }
}

// MARK: - Long-press host

/// Visual overlay for in-aperture Live playback. Hit-testing is OFF — the strip's
/// `StripLivePressCatcher` and the loupe's `LoupeTapCatcher` long-press drive the controller.
/// A hit-testable host here would starve strip page-drag / loupe pan
/// (same class of bug as the old loupe tap overlay).
struct LivePhotoAperturePressHost: View {
    @ObservedObject var controller: LivePhotoApertureController
    let surface: LivePhotoApertureChrome.Surface
    var videoGravityFill: Bool = true

    var body: some View {
        Group {
            if controller.isPlaying, let live = controller.livePhoto {
                LivePhotoApertureView(livePhoto: live,
                                      isPlaying: true,
                                      surface: surface,
                                      videoGravityFill: videoGravityFill,
                                      onPlaybackEnded: { controller.playbackDidEnd() })
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .accessibilityIdentifier(
            LivePhotoApertureChrome.accessibilityIdentifier(
                surface: surface, isPlaying: controller.isPlaying))
        .onDisappear {
            if surface == .loupe {
                controller.setPressing(false)
            } else if controller.isPlaying {
                // Strip host unmounted mid play-once (page away) — clear flags; dismantle stops the view.
                controller.playbackDidEnd()
            }
        }
    }
}

// MARK: - Strip long-press catcher (UIKit, pass-through)

/// X37 / AN-T6 — film-strip Live long-press that does NOT starve horizontal page-drag.
///
/// On recognition (`.began`) fires `onPlayOnce` once — play-through-once, not press-and-hold.
/// Finger lift does not stop playback. Drag past `allowableMovement` cancels recognition so
/// paging is never starved (Apple Photos style).
///
/// SwiftUI `LongPressGesture.sequenced(before: DragGesture(minimumDistance: 0))` as a
/// `.simultaneousGesture` on the strip claimed the touch and blocked paging (build 1616).
struct StripLivePressCatcher: UIViewRepresentable {
    var enabled: Bool
    var onPlayOnce: () -> Void

    func makeUIView(context: Context) -> PassThroughView {
        let view = PassThroughView()
        context.coordinator.trackedView = view
        view.onMoveToWindow = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateUIView(_ uiView: PassThroughView, context: Context) {
        context.coordinator.enabled = enabled
        context.coordinator.onPlayOnce = onPlayOnce
        context.coordinator.longPress?.isEnabled = enabled
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(enabled: enabled, onPlayOnce: onPlayOnce)
    }

    final class PassThroughView: UIView {
        var onMoveToWindow: ((UIWindow?) -> Void)?
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onMoveToWindow?(window)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled: Bool
        var onPlayOnce: () -> Void
        weak var trackedView: PassThroughView?
        private weak var attachedWindow: UIWindow?
        var longPress: UILongPressGestureRecognizer?

        init(enabled: Bool, onPlayOnce: @escaping () -> Void) {
            self.enabled = enabled
            self.onPlayOnce = onPlayOnce
        }

        func attach(to window: UIWindow?) {
            if attachedWindow === window { return }
            if let old = attachedWindow, let lp = longPress {
                old.removeGestureRecognizer(lp)
            }
            longPress = nil
            attachedWindow = window
            guard let window else { return }

            let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            lp.minimumPressDuration = LivePhotoApertureChrome.minimumPressDuration
            lp.allowableMovement = LivePhotoApertureChrome.maximumMovement
            lp.cancelsTouchesInView = false
            lp.delegate = self
            lp.isEnabled = enabled
            window.addGestureRecognizer(lp)
            longPress = lp
        }

        @objc private func handleLongPress(_ gr: UILongPressGestureRecognizer) {
            guard enabled else { return }
            // Play-once: only `.began` matters. Lift / cancel must not stop the in-flight play.
            if gr.state == .began {
                onPlayOnce()
            }
        }

        func gestureRecognizerShouldBegin(_ gr: UIGestureRecognizer) -> Bool {
            guard enabled, let v = trackedView, let window = v.window else { return false }
            if LightTableOverlayHitGate.windowHasPresentedModal(window) { return false }
            let p = gr.location(in: v)
            return v.bounds.contains(p)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
