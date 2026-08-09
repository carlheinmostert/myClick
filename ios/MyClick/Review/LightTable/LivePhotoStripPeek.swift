// MyClick/Review/LightTable/LivePhotoStripPeek.swift
//
// X5 — standard in-aperture Live Photo playback. The strip and loupe share the
// same PHLivePhotoView surface: a stationary hold starts motion, and release,
// drag-cancel, centre change, or teardown stops it and removes protected temps.

import Photos
import PhotosUI
import SwiftUI
import UIKit

/// Small observable-behaviour seam for the Live Photo press lifecycle. The view
/// translates these commands into native playback, preparation, and cleanup.
struct LivePhotoPreviewLifecycle {
    enum Command: Equatable {
        case prepare
        case startPlayback
        case stopPlayback
        case cleanup
    }

    private var active = false
    private var ready = false
    private var pressed = false
    private var playing = false

    /// Preparing the native asset is allowed on centre, but playback never starts
    /// automatically. This remains true with and without Reduce Motion.
    mutating func activate() -> [Command] {
        active = true
        return ready ? [] : [.prepare]
    }

    mutating func prepared() -> [Command] {
        guard active else { return [.cleanup] }
        ready = true
        guard pressed, !playing else { return [] }
        playing = true
        return [.startPlayback]
    }

    mutating func pressChanged(_ isPressed: Bool) -> [Command] {
        pressed = isPressed
        if isPressed {
            guard active else { return [] }
            guard ready else { return [.prepare] }
            guard !playing else { return [] }
            playing = true
            return [.startPlayback]
        }

        let commands = stopAndCleanupCommands()
        playing = false
        ready = false
        return commands
    }

    mutating func playbackEnded() -> [Command] {
        guard playing else { return [] }
        playing = false
        pressed = false
        ready = false
        return [.cleanup]
    }

    mutating func deactivate() -> [Command] {
        let commands = stopAndCleanupCommands()
        active = false
        pressed = false
        playing = false
        ready = false
        return commands
    }

    mutating func tearDown() -> [Command] {
        deactivate()
    }

    private func stopAndCleanupCommands() -> [Command] {
        var commands: [Command] = []
        if playing { commands.append(.stopPlayback) }
        if ready || active { commands.append(.cleanup) }
        return commands
    }
}

enum LivePhotoPreviewContentMode {
    case fit
    case fill

    var photoContentMode: PHImageContentMode {
        switch self {
        case .fit: .aspectFit
        case .fill: .aspectFill
        }
    }

    var uiViewContentMode: UIView.ContentMode {
        switch self {
        case .fit: .scaleAspectFit
        case .fill: .scaleAspectFill
        }
    }
}

/// Builds a `PHLivePhoto` from a protected temporary pair and owns that pair for
/// exactly as long as the centred preview needs it.
@MainActor
final class LivePhotoPreviewLoader: ObservableObject {
    @Published private(set) var livePhoto: PHLivePhoto?
    @Published private(set) var isReady = false

    private var material: LivePhotoPreviewMaterial?
    private var requestID = PHLivePhotoRequestIDInvalid
    private var prepareTask: Task<Void, Never>?
    private var generation = 0

    func prepare(frameID: UUID, session: LightTableSession, targetSize: CGSize,
                 contentMode: PHImageContentMode, onFailure: @escaping () -> Void) {
        guard livePhoto == nil, prepareTask == nil,
              requestID == PHLivePhotoRequestIDInvalid else { return }

        generation += 1
        let token = generation
        prepareTask = Task { [weak self] in
            guard let self else { return }
            do {
                let source = try session.livePhotoPreviewSource(for: frameID)
                let material = try await Task.detached(priority: .userInitiated) {
                    try LivePhotoPreviewMaterial.make(
                        obscuredStill: source.obscuredStill,
                        obscuredMovie: source.obscuredMovie,
                        keyPhotoTimeSeconds: source.keyPhotoTimeSeconds
                    )
                }.value
                guard !Task.isCancelled, token == self.generation else {
                    material.cleanup()
                    return
                }

                self.prepareTask = nil
                self.material = material
                let requestID = PHLivePhoto.request(
                    withResourceFileURLs: material.resourceURLs,
                    placeholderImage: nil,
                    targetSize: targetSize,
                    contentMode: contentMode
                ) { [weak self] photo, info in
                    guard let self, token == self.generation else { return }
                    if info[PHLivePhotoInfoCancelledKey] as? Bool == true { return }
                    if info[PHLivePhotoInfoErrorKey] != nil {
                        self.fail(token: token, onFailure: onFailure)
                        return
                    }
                    guard let photo else { return }
                    let degraded = info[PHLivePhotoInfoIsDegradedKey] as? Bool == true
                    self.livePhoto = photo
                    if !degraded {
                        self.requestID = PHLivePhotoRequestIDInvalid
                        self.isReady = true
                    }
                }
                self.requestID = requestID
            } catch is CancellationError {
                // A centre change or teardown owns cleanup.
            } catch {
                guard token == self.generation else { return }
                self.prepareTask = nil
                self.fail(token: token, onFailure: onFailure)
            }
        }
    }

    func cleanup() {
        generation += 1
        prepareTask?.cancel()
        prepareTask = nil
        if requestID != PHLivePhotoRequestIDInvalid {
            PHLivePhoto.cancelRequest(withRequestID: requestID)
            requestID = PHLivePhotoRequestIDInvalid
        }
        livePhoto = nil
        isReady = false
        material?.cleanup()
        material = nil
    }

    deinit {
        material?.cleanup()
    }

    private func fail(token: Int, onFailure: () -> Void) {
        guard token == generation else { return }
        if requestID != PHLivePhotoRequestIDInvalid {
            PHLivePhoto.cancelRequest(withRequestID: requestID)
            requestID = PHLivePhotoRequestIDInvalid
        }
        livePhoto = nil
        isReady = false
        material?.cleanup()
        material = nil
        onFailure()
    }
}

/// Shared strip/loupe surface. `PHLivePhotoView` remains clipped to this view's
/// bounds, so playback cannot create a sheet or escape the negative aperture.
struct LivePhotoLongPressPreview: View {
    let frameID: UUID
    let poster: CGImage
    let session: LightTableSession
    let isActive: Bool
    let contentMode: LivePhotoPreviewContentMode

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var loader = LivePhotoPreviewLoader()
    @State private var lifecycle = LivePhotoPreviewLifecycle()
    @State private var shouldPlay = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                posterImage

                NativeLivePhotoView(
                    livePhoto: loader.livePhoto,
                    shouldPlay: shouldPlay,
                    isActive: isActive,
                    contentMode: contentMode.uiViewContentMode,
                    onPressChanged: { pressing in
                        run(lifecycle.pressChanged(pressing), size: geometry.size)
                    },
                    onPlaybackEnded: {
                        run(lifecycle.playbackEnded(), size: geometry.size)
                    }
                )
                .allowsHitTesting(isActive)

                Image(uiImage: PHLivePhotoView.livePhotoBadgeImage(options: .overContent))
                    .padding(6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .onAppear {
                if isActive {
                    run(lifecycle.activate(), size: geometry.size)
                }
            }
            .onChange(of: isActive) { _, active in
                run(active ? lifecycle.activate() : lifecycle.deactivate(), size: geometry.size)
            }
            .onChange(of: frameID) { _, _ in
                run(lifecycle.deactivate(), size: geometry.size)
                if isActive {
                    run(lifecycle.activate(), size: geometry.size)
                }
            }
            .onChange(of: loader.isReady) { _, ready in
                if ready {
                    run(lifecycle.prepared(), size: geometry.size)
                }
            }
            .onDisappear {
                run(lifecycle.tearDown(), size: geometry.size)
            }
            // A manual hold remains available under Reduce Motion; there is no
            // automatic play or loop to suppress. Referencing the environment here
            // also makes that policy explicit to accessibility inspection.
            .accessibilityValue(reduceMotion ? "Motion plays only when held" : "Motion plays when held")
        }
        .clipped()
    }

    @ViewBuilder
    private var posterImage: some View {
        switch contentMode {
        case .fit:
            Image(decorative: poster, scale: 1, orientation: .up)
                .resizable()
                .scaledToFit()
        case .fill:
            Image(decorative: poster, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
        }
    }

    private func run(_ commands: [LivePhotoPreviewLifecycle.Command], size: CGSize) {
        for command in commands {
            switch command {
            case .prepare:
                guard isActive else { continue }
                let scale = max(displayScale, 1)
                let targetSize = CGSize(
                    width: max(size.width * scale, 1),
                    height: max(size.height * scale, 1)
                )
                loader.prepare(
                    frameID: frameID,
                    session: session,
                    targetSize: targetSize,
                    contentMode: contentMode.photoContentMode
                ) {
                    session.lastError = "Couldn't open that Live Photo preview."
                }
            case .startPlayback:
                shouldPlay = true
            case .stopPlayback:
                shouldPlay = false
            case .cleanup:
                shouldPlay = false
                loader.cleanup()
            }
        }
    }
}

/// Strip adapter preserving the existing fit-or-fill projection and call site.
struct LivePhotoStripPeek: View {
    let frameID: UUID
    let poster: CGImage
    let session: LightTableSession
    let isActive: Bool

    var body: some View {
        GeometryReader { geometry in
            let imageSize = CGSize(width: poster.width, height: poster.height)
            let fit = StripFaceProjection.usesFit(imageSize: imageSize, picture: geometry.size)
            LivePhotoLongPressPreview(
                frameID: frameID,
                poster: poster,
                session: session,
                isActive: isActive,
                contentMode: fit ? .fit : .fill
            )
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .clipped()
    }
}

/// Native, chrome-free Live Photo surface. Its long-press recognizer recognizes
/// simultaneously with the strip/loupe gestures and cancels after small movement,
/// preserving horizontal paging, vertical decisions, pinch, and double-tap.
final class LongPressLivePhotoUIView: PHLivePhotoView {
    var onMoveToWindow: ((UIWindow?) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        playbackGestureRecognizer.isEnabled = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        playbackGestureRecognizer.isEnabled = false
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onMoveToWindow?(window)
    }
}

struct NativeLivePhotoView: UIViewRepresentable {
    let livePhoto: PHLivePhoto?
    let shouldPlay: Bool
    let isActive: Bool
    let contentMode: UIView.ContentMode
    let onPressChanged: (Bool) -> Void
    let onPlaybackEnded: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPressChanged: onPressChanged, onPlaybackEnded: onPlaybackEnded)
    }

    func makeUIView(context: Context) -> LongPressLivePhotoUIView {
        let view = LongPressLivePhotoUIView()
        view.isMuted = false
        view.delegate = context.coordinator

        context.coordinator.view = view
        view.onMoveToWindow = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        configureAccessibility(view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ view: LongPressLivePhotoUIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onPressChanged = onPressChanged
        coordinator.onPlaybackEnded = onPlaybackEnded
        coordinator.isActive = isActive
        view.isUserInteractionEnabled = isActive
        view.contentMode = contentMode
        view.clipsToBounds = true
        coordinator.longPress?.isEnabled = isActive

        if view.livePhoto !== livePhoto {
            coordinator.stopPlayback()
            view.livePhoto = livePhoto
        }
        coordinator.updatePlayback(shouldPlay && isActive && livePhoto != nil)
        configureAccessibility(view, coordinator: coordinator)
    }

    static func dismantleUIView(_ view: LongPressLivePhotoUIView, coordinator: Coordinator) {
        coordinator.stopPlayback()
        coordinator.attach(to: nil)
        view.onMoveToWindow = nil
        view.delegate = nil
        view.livePhoto = nil
    }

    private func configureAccessibility(_ view: PHLivePhotoView, coordinator: Coordinator) {
        view.isAccessibilityElement = true
        view.accessibilityTraits = .image
        view.accessibilityLabel = "Live Photo"
        view.accessibilityHint = "Touch and hold to play motion. Release to stop."
        view.accessibilityIdentifier = "lighttable.live-photo.preview"
        view.accessibilityCustomActions = [
            UIAccessibilityCustomAction(
                name: "Play Live Photo",
                target: coordinator,
                selector: #selector(Coordinator.playAccessibilityPreview(_:))
            ),
            UIAccessibilityCustomAction(
                name: "Stop Live Photo",
                target: coordinator,
                selector: #selector(Coordinator.stopAccessibilityPreview(_:))
            )
        ]
    }

    final class Coordinator: NSObject, PHLivePhotoViewDelegate, UIGestureRecognizerDelegate {
        weak var view: PHLivePhotoView?
        private(set) var longPress: UILongPressGestureRecognizer?
        private weak var attachedWindow: UIWindow?
        var onPressChanged: (Bool) -> Void
        var onPlaybackEnded: () -> Void
        var isActive = false
        private var playing = false

        init(onPressChanged: @escaping (Bool) -> Void,
             onPlaybackEnded: @escaping () -> Void) {
            self.onPressChanged = onPressChanged
            self.onPlaybackEnded = onPlaybackEnded
        }

        func attach(to window: UIWindow?) {
            if attachedWindow === window { return }
            if let oldWindow = attachedWindow, let longPress {
                oldWindow.removeGestureRecognizer(longPress)
            }
            longPress = nil
            attachedWindow = window
            guard let window else { return }

            let recognizer = UILongPressGestureRecognizer(
                target: self,
                action: #selector(handleLongPress(_:))
            )
            recognizer.minimumPressDuration = 0.35
            recognizer.allowableMovement = 14
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delegate = self
            recognizer.isEnabled = isActive
            window.addGestureRecognizer(recognizer)
            longPress = recognizer
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard isActive else { return }
            switch recognizer.state {
            case .began:
                onPressChanged(true)
                startPlaybackIfPossible()
            case .ended, .cancelled, .failed:
                stopPlayback()
                onPressChanged(false)
            default:
                break
            }
        }

        func updatePlayback(_ shouldPlay: Bool) {
            if shouldPlay {
                startPlaybackIfPossible()
            } else {
                stopPlayback()
            }
        }

        func startPlaybackIfPossible() {
            guard !playing, isActive, view?.livePhoto != nil else { return }
            playing = true
            view?.startPlayback(with: .full)
        }

        func stopPlayback() {
            guard playing else { return }
            playing = false
            view?.stopPlayback()
        }

        @objc func playAccessibilityPreview(_ action: UIAccessibilityCustomAction) -> Bool {
            guard isActive else { return false }
            onPressChanged(true)
            startPlaybackIfPossible()
            return true
        }

        @objc func stopAccessibilityPreview(_ action: UIAccessibilityCustomAction) -> Bool {
            stopPlayback()
            onPressChanged(false)
            return true
        }

        func livePhotoView(_ livePhotoView: PHLivePhotoView,
                           didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            guard playing else { return }
            playing = false
            onPlaybackEnded()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isActive, let view, view.window != nil else { return false }
            return view.bounds.contains(gestureRecognizer.location(in: view))
        }
    }
}
