import CoreGraphics
import RecognitionKit

/// Frame quality scoring: the cheap, per-frame composite-quality computation the harvest loop uses to rank
/// candidate frames inside an open best-of-window. It folds the pose-quality (how close to the slot's target
/// angles), the image-quality (sharpness / luminance / face-size, via the shared RecognitionKit
/// `CaptureQualityScorer`), and the smile factor into one 0...1 score. This is the CHEAP signal — it computes
/// no embedding — so it can run every frame; the expensive matcher-crop + embed only runs once per committed
/// window winner. These live on the model (reading its `scorer` collaborator) but carry no lock-guarded state.
extension EnrolmentModel {

    /// The composite capture-quality score (RecognitionKit's `CaptureQualityScorer`) for a frame/face against
    /// a slot's target angles, in the transformed space `matches()` uses: `poseQuality * imageQuality`, with
    /// the smile factor folded in for the smile slot only (mirrors the recognition-side capture path). This is
    /// the CHEAP per-frame number — it computes no embedding — and is the only signal that ranks frames inside
    /// a window.
    func compositeScore(frame: CGImage, face: FaceBox, slot: EnrolmentPose,
                        yaw: Double, pitch: Double, cameraIsFront: Bool) -> Double {
        let goal = Self.target(for: slot)
        let transformedY = cameraIsFront ? yaw : -yaw
        let transformedP = -pitch
        let poseQ = scorer.poseQuality(yaw: transformedY, pitch: transformedP,
                                       targetYaw: goal.y, targetPitch: goal.p)
        let faceFraction = Double(face.rect.width) / Double(max(frame.width, 1))
        let imageQ = scorer.imageQuality(sharpness: scorer.sharpness(frame),
                                         luminance: scorer.meanLuminance(frame),
                                         faceFraction: faceFraction)
        let smileFactor = (slot == .smile) ? (face.smile ?? 0) : 1.0
        return poseQ * imageQ * smileFactor
    }

    /// Whether the detected face is a usable fraction of the frame. The composite score already folds the
    /// face fraction into `imageQuality`, so the explicit threshold gate (`score >= captureThreshold`) is the
    /// real size floor; this guard is a cheap sanity check that the box has positive extent before scoring a
    /// candidate inside an open window.
    func faceIsLargeEnough(_ face: FaceBox, in frame: CGImage) -> Bool {
        face.rect.width > 0 && face.rect.height > 0
    }
}
