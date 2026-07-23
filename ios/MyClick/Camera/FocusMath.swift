import CoreGraphics
import Foundation

/// Pure tap-to-focus / EV math — no AVFoundation.
/// Tunables match `docs/engineering/camera-viewfinder-zoom-and-focus.md` + the integrated mockup.
enum FocusMath {
    /// Vertical drag gain for EV: ~46 pt ≈ 1 EV (30% faster than the original ~60 pt mock).
    /// Distance-based; no velocity.
    static let evDragK: CGFloat = 1.0 / 60.0 * 1.3
    /// Unlocked reticle lifetime before fade + EV reset.
    static let unlockedFadeSeconds: TimeInterval = 1.5
    /// Long-press duration for AE/AF Lock.
    static let lockPressDuration: TimeInterval = 0.45
    /// Soft clamp for the pull readout (device may allow a wider hardware range).
    static let uiBiasMin: Float = -2
    static let uiBiasMax: Float = 2
    /// Face-follow winner hysteresis — keep prior winner unless challenger exceeds this ratio.
    static let faceWinnerHysteresis: CGFloat = 1.20
    /// Min interval between silent face-follow POI hardware updates.
    static let faceFollowMinInterval: TimeInterval = 0.25
    /// Reticle size in display points (fixed; not sized to a face).
    static let reticleSide: CGFloat = 72

    static func clampBias(_ bias: Float, min: Float = uiBiasMin, max: Float = uiBiasMax) -> Float {
        Swift.min(max, Swift.max(min, bias))
    }

    /// `dist` = originY − currentY (up positive = brighter).
    static func biasFromDrag(originBias: Float, dist: CGFloat,
                             min: Float = uiBiasMin, max: Float = uiBiasMax) -> Float {
        clampBias(originBias + Float(dist * evDragK), min: min, max: max)
    }

    /// Pull / coach readout — e.g. `EV +0.0`, `EV -1.5`.
    static func formatEV(_ bias: Float) -> String {
        "EV \(formatEVFigure(bias))"
    }

    /// Adjustment-banner figure only — e.g. `+0.0`, `+0.5`, `-1.5` (no “EV” prefix).
    static func formatEVFigure(_ bias: Float) -> String {
        let rounded = (bias * 10).rounded() / 10
        let sign = rounded >= 0 ? "+" : ""
        return "\(sign)\(String(format: "%.1f", rounded))"
    }

    /// Inverse of `faceOverlayRect`: display point → image-pixel point.
    /// - When `presentedImageRect` is non-empty: Format presentation (export-crop → active frame).
    /// - Otherwise: classic `scaledToFit` letterbox / pillarbox.
    /// Returns `nil` when the tap lands outside the live image.
    static func imagePoint(fromDisplay displayPoint: CGPoint,
                           imageSize: CGSize,
                           displaySize: CGSize,
                           presentedImageRect: CGRect = .zero) -> CGPoint? {
        guard imageSize.width > 0, imageSize.height > 0,
              displaySize.width > 0, displaySize.height > 0 else { return nil }
        if presentedImageRect.width > 0, presentedImageRect.height > 0 {
            let localX = displayPoint.x - presentedImageRect.minX
            let localY = displayPoint.y - presentedImageRect.minY
            guard localX >= 0, localY >= 0,
                  localX <= presentedImageRect.width,
                  localY <= presentedImageRect.height else { return nil }
            let scale = presentedImageRect.width / imageSize.width
            guard scale > 0 else { return nil }
            return CGPoint(x: localX / scale, y: localY / scale)
        }
        let scale = min(displaySize.width / imageSize.width, displaySize.height / imageSize.height)
        let drawnW = imageSize.width * scale
        let drawnH = imageSize.height * scale
        let offX = (displaySize.width - drawnW) / 2
        let offY = (displaySize.height - drawnH) / 2
        let localX = displayPoint.x - offX
        let localY = displayPoint.y - offY
        guard localX >= 0, localY >= 0, localX <= drawnW, localY <= drawnH else { return nil }
        return CGPoint(x: localX / scale, y: localY / scale)
    }

    /// Display tap → AVFoundation device POI in `{0…1}×{0…1}` (top-left origin of the upright picture).
    /// Front-camera preview is mirrored for selfie feel — flip X so the device POI matches the sensor.
    static func devicePointOfInterest(fromDisplay displayPoint: CGPoint,
                                      imageSize: CGSize,
                                      displaySize: CGSize,
                                      isFrontCamera: Bool,
                                      presentedImageRect: CGRect = .zero) -> CGPoint? {
        guard let imagePt = imagePoint(fromDisplay: displayPoint,
                                       imageSize: imageSize,
                                       displaySize: displaySize,
                                       presentedImageRect: presentedImageRect) else { return nil }
        var nx = imagePt.x / imageSize.width
        let ny = imagePt.y / imageSize.height
        nx = min(1, max(0, nx))
        let nyClamped = min(1, max(0, ny))
        if isFrontCamera { nx = 1 - nx }
        return CGPoint(x: nx, y: nyClamped)
    }

    /// Score for silent face-follow winner: `area × (1 − normalised distance from frame centre)`.
    static func faceFollowScore(rect: CGRect, imageSize: CGSize) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0 else { return 0 }
        let area = max(rect.width, 0) * max(rect.height, 0)
        let cx = imageSize.width / 2
        let cy = imageSize.height / 2
        let dx = rect.midX - cx
        let dy = rect.midY - cy
        let halfDiag = hypot(imageSize.width, imageSize.height) / 2
        guard halfDiag > 0 else { return area }
        let normDist = min(1, hypot(dx, dy) / halfDiag)
        return area * (1 - normDist)
    }

    /// Pick the recognised-face winner with ~20% hysteresis against `previousKey`.
    /// Key is `name` when non-empty, else a coarse centre bucket.
    static func pickFaceFollowWinner(
        faces: [RecognisedFace],
        imageSize: CGSize,
        previousKey: String?
    ) -> (face: RecognisedFace, key: String, score: CGFloat)? {
        guard !faces.isEmpty else { return nil }
        var best: (RecognisedFace, String, CGFloat)?
        var previous: (RecognisedFace, String, CGFloat)?
        for face in faces {
            let key = faceFollowKey(face)
            let score = faceFollowScore(rect: face.rect, imageSize: imageSize)
            if best == nil || score > best!.2 {
                best = (face, key, score)
            }
            if let previousKey, key == previousKey {
                previous = (face, key, score)
            }
        }
        guard let best else { return nil }
        if let previous, previous.2 * faceWinnerHysteresis >= best.2 {
            return (previous.0, previous.1, previous.2)
        }
        return (best.0, best.1, best.2)
    }

    static func faceFollowKey(_ face: RecognisedFace) -> String {
        if !face.name.isEmpty { return "n:\(face.name)" }
        let bx = Int(face.rect.midX / 24)
        let by = Int(face.rect.midY / 24)
        return "c:\(bx),\(by)"
    }

    /// Device POI for a recognised face centre (image space → 0…1, with front mirror).
    static func devicePoint(forFaceCentre rect: CGRect,
                            imageSize: CGSize,
                            isFrontCamera: Bool) -> CGPoint {
        guard imageSize.width > 0, imageSize.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        var nx = rect.midX / imageSize.width
        let ny = rect.midY / imageSize.height
        nx = min(1, max(0, nx))
        let nyClamped = min(1, max(0, ny))
        if isFrontCamera { nx = 1 - nx }
        return CGPoint(x: nx, y: nyClamped)
    }
}
