import Combine
import CoreGraphics
import Foundation

/// Tap-to-focus / EV / AE-AF Lock engine (issues #26 / #32).
///
/// Owned by `ViewfinderModel` beside `ZoomController`. Chrome (reticle, pull EV mode, lock chip)
/// observes **this** object so focus ticks do not invalidate the ring shell via the model (AF99c).
///
/// Vertical-drag ownership: when `ownsVerticalDrag` is true the shared gesture overlay routes drag to
/// EV and disables zoom pinch / double-tap for that window.
///
/// Call from the main thread (gesture / SwiftUI). Fade completion hops to the main actor.
final class FocusController: ObservableObject {
    enum Mode: Equatable {
        case idle
        case unlocked
        case locked
    }

    @Published private(set) var mode: Mode = .idle
    /// Reticle centre in the gesture / preview display coordinate space.
    @Published private(set) var reticleDisplayPoint: CGPoint?
    @Published private(set) var exposureBias: Float = 0
    /// True while an EV vertical drag is armed.
    @Published private(set) var isEVGestureActive: Bool = false

    /// Focus chrome is up (unlocked reticle or AE/AF Lock).
    var isChromeVisible: Bool { mode != .idle }
    /// Spec: vertical drag owns EV (not zoom) while chrome is up.
    var ownsVerticalDrag: Bool { mode != .idle }

    /// Hardware sinks — `ViewfinderModel` binds these to `CameraSession`.
    var applyPointOfInterest: ((CGPoint) -> Void)?
    var applyExposureBias: ((Float) -> Void)?
    var applyLock: (() -> Void)?
    var applyUnlockContinuous: (() -> Void)?
    /// Low-frequency chrome up/down — ring peanuts hide while true. Not per-frame.
    var onChromeVisibilityChanged: ((Bool) -> Void)?

    private var fadeTask: Task<Void, Never>?
    private var dragOriginY: CGFloat = 0
    private var dragOriginBias: Float = 0
    private var faceWinnerKey: String?
    private var lastFaceFollowAt: TimeInterval = 0

    // MARK: - User gestures

    /// Short tap on the live image — set AF/AE POI, show unlocked reticle, switch drag to EV.
    /// `presentedImageRect` is the Format presentation rect (export-crop → active); `.zero` = scaledToFit.
    func handleTap(at displayPoint: CGPoint,
                   imageSize: CGSize,
                   displaySize: CGSize,
                   isFrontCamera: Bool,
                   presentedImageRect: CGRect = .zero) {
        guard let devicePoint = FocusMath.devicePointOfInterest(
            fromDisplay: displayPoint,
            imageSize: imageSize,
            displaySize: displaySize,
            isFrontCamera: isFrontCamera,
            presentedImageRect: presentedImageRect) else { return }

        // Tap while locked: retarget + stay unlocked chrome (short tap unlocks / retargets).
        cancelFade()
        reticleDisplayPoint = displayPoint
        setMode(.unlocked)
        applyPointOfInterest?(devicePoint)
        // Fresh tap does not keep a prior EV bias from a previous chrome session unless locked
        // path left it — short tap retarget clears intentional lock exposure; reset to neutral.
        setBias(0, publishHardware: true)
        scheduleFade()
    }

    /// Long-press (~0.45s) — AE/AF Lock at that point; persistent chrome, no fade.
    func handleLongPress(at displayPoint: CGPoint,
                         imageSize: CGSize,
                         displaySize: CGSize,
                         isFrontCamera: Bool,
                         presentedImageRect: CGRect = .zero) {
        guard let devicePoint = FocusMath.devicePointOfInterest(
            fromDisplay: displayPoint,
            imageSize: imageSize,
            displaySize: displaySize,
            isFrontCamera: isFrontCamera,
            presentedImageRect: presentedImageRect) else { return }

        cancelFade()
        reticleDisplayPoint = displayPoint
        setMode(.locked)
        applyPointOfInterest?(devicePoint)
        applyLock?()
    }

    // MARK: - EV drag

    func beginEVDrag(atY y: CGFloat) {
        guard ownsVerticalDrag else { return }
        isEVGestureActive = true
        dragOriginY = y
        dragOriginBias = exposureBias
        if mode == .unlocked { scheduleFade() }
    }

    func updateEVDrag(atY y: CGFloat) {
        guard isEVGestureActive else { return }
        let dist = dragOriginY - y
        let next = FocusMath.biasFromDrag(originBias: dragOriginBias, dist: dist)
        setBias(next, publishHardware: true)
        if mode == .unlocked { scheduleFade() }
    }

    func endEVDrag() {
        isEVGestureActive = false
        if mode == .unlocked { scheduleFade() }
    }

    // MARK: - Flip / clear

    /// Camera flip clears tap, lock, EV bias, and resumes idle zoom + face-follow.
    func clearForFlip() {
        enterIdle(resetHardware: true)
    }

    /// Explicit unlock without retarget (e.g. tests).
    func clearChrome() {
        enterIdle(resetHardware: true)
    }

    // MARK: - Silent face-follow

    /// Call on recognition frames while idle. No yellow reticle. Throttled POI updates.
    func tickFaceFollow(faces: [RecognisedFace],
                        imageSize: CGSize,
                        isFrontCamera: Bool,
                        now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard mode == .idle else { return }
        guard let winner = FocusMath.pickFaceFollowWinner(
            faces: faces,
            imageSize: imageSize,
            previousKey: faceWinnerKey) else {
            faceWinnerKey = nil
            return
        }
        faceWinnerKey = winner.key
        guard now - lastFaceFollowAt >= FocusMath.faceFollowMinInterval else { return }
        lastFaceFollowAt = now
        let point = FocusMath.devicePoint(
            forFaceCentre: winner.face.rect,
            imageSize: imageSize,
            isFrontCamera: isFrontCamera)
        applyPointOfInterest?(point)
    }

    // MARK: - Internals

    private func setBias(_ bias: Float, publishHardware: Bool) {
        let next = FocusMath.clampBias(bias)
        if abs(exposureBias - next) > 0.001 {
            exposureBias = next
        }
        if publishHardware {
            applyExposureBias?(next)
        }
    }

    private func scheduleFade() {
        cancelFade()
        guard mode == .unlocked else { return }
        fadeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(FocusMath.unlockedFadeSeconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            guard self.mode == .unlocked else { return }
            self.enterIdle(resetHardware: true)
        }
    }

    private func cancelFade() {
        fadeTask?.cancel()
        fadeTask = nil
    }

    private func enterIdle(resetHardware: Bool) {
        cancelFade()
        let wasActive = mode != .idle || abs(exposureBias) > 0.001 || isEVGestureActive
        setMode(.idle)
        reticleDisplayPoint = nil
        isEVGestureActive = false
        setBias(0, publishHardware: resetHardware && wasActive)
        if resetHardware && wasActive {
            applyUnlockContinuous?()
        }
        // Face-follow resumes on the next recognition tick when faces are present.
    }

    private func setMode(_ next: Mode) {
        guard mode != next else { return }
        mode = next
        onChromeVisibilityChanged?(next != .idle)
    }
}
