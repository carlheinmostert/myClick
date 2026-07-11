// MyClick/Review/LightTable/LivePhotoAperturePlayback.swift
//
// X5 — Apple-style Live Photo long-press preview in the Light Table aperture
// (film strip + loupe). Builds a PHLivePhoto from OBSCURED still + paired movie
// temps (same LivePhotoPairing spine as develop), plays via PHLivePhotoView
// in-aperture, and crypto-shreds the temps on stop / leave centre / dismiss.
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

/// Owns paired HEIC+MOV temps + a requested `PHLivePhoto` for in-aperture long-press playback.
/// Prefetch while centred; `setPressing(true)` starts `.full` playback; release / tearDown shreds temps.
@MainActor
final class LivePhotoApertureController: ObservableObject {
    @Published private(set) var livePhoto: PHLivePhoto?
    @Published private(set) var isReady = false
    @Published private(set) var isPlaying = false
    @Published private(set) var isPressing = false
    @Published private(set) var loadedFrameID: UUID?
    @Published private(set) var loadFailure: String?

    private var stillURL: URL?
    private var movieURL: URL?
    private var requestID: PHLivePhotoRequestID = PHInvalidImageRequestID
    private var prepareTask: Task<Void, Never>?
    private var placeholder: UIImage?

    /// Prefetch paired resources for `frameID`. No-op if already loaded for that id.
    func prepare(frameID: UUID, session: LightTableSession, placeholderImage: CGImage?) {
        if loadedFrameID == frameID, isReady || prepareTask != nil { return }
        tearDown(deleteTemp: true)
        loadedFrameID = frameID
        loadFailure = nil
        if let placeholderImage {
            placeholder = UIImage(cgImage: placeholderImage)
        }
        prepareTask = Task { [weak self] in
            guard let self else { return }
            do {
                let resources = try session.livePhotoPreviewResourceURLs(for: frameID)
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
            } catch {
                guard self.loadedFrameID == frameID else { return }
                self.loadFailure = "Couldn't open that Live Photo for preview."
                self.isReady = false
                print("[LivePhotoAperture] prepare failed for \(frameID): \(error)")
            }
        }
    }

    /// Finger-down after long-press duration (`true`) / release or cancel (`false`).
    func setPressing(_ pressing: Bool) {
        isPressing = pressing
        if pressing {
            guard isReady, livePhoto != nil else { return }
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
        isPlaying = false
        isPressing = false
        isReady = false
        livePhoto = nil
        loadedFrameID = nil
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
                let cancelled = (info?[PHLivePhotoInfoCancelledKey] as? NSNumber)?.boolValue ?? false
                if cancelled { return }
                if let error = info?[PHLivePhotoInfoErrorKey] as? Error {
                    self.loadFailure = "Couldn't open that Live Photo for preview."
                    self.isReady = false
                    print("[LivePhotoAperture] PHLivePhoto.request error for \(frameID): \(error)")
                    return
                }
                guard let livePhoto else { return }
                self.livePhoto = livePhoto
                let degraded = (info?[PHLivePhotoInfoIsDegradedKey] as? NSNumber)?.boolValue ?? false
                if !degraded {
                    self.isReady = true
                    // If the finger is already held, start as soon as the full Live is ready.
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

    func makeUIView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = videoGravityFill ? .scaleAspectFill : .scaleAspectFit
        view.clipsToBounds = true
        view.backgroundColor = .clear
        view.isMuted = false
        view.isUserInteractionEnabled = false
        view.playbackGestureRecognizer.isEnabled = false
        view.accessibilityIdentifier = LivePhotoApertureChrome.accessibilityIdentifier(
            surface: surface, isPlaying: false)
        return view
    }

    func updateUIView(_ uiView: PHLivePhotoView, context: Context) {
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
        uiView.livePhoto = nil
        coordinator.wasPlaying = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var wasPlaying = false
    }
}

// MARK: - Long-press host

/// Visual overlay for in-aperture Live playback. Hit-testing is OFF — the strip's simultaneous
/// long-press and the loupe's `LoupeTapCatcher` long-press drive `controller.setPressing`. A hit-testable
/// host here would starve strip page-drag / loupe pan (same class of bug as the old loupe tap overlay).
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
                                      videoGravityFill: videoGravityFill)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .accessibilityIdentifier(
            LivePhotoApertureChrome.accessibilityIdentifier(
                surface: surface, isPlaying: controller.isPlaying))
        .onDisappear {
            controller.setPressing(false)
        }
    }
}
