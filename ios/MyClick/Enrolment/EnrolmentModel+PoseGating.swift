import CoreGraphics
import RecognitionKit

/// Pose-gating: the pure, stateless head-pose math that decides whether a live frame satisfies a target
/// enrolment look (the ARKit/Vision pose → per-axis tolerance decision). These are `static` because they
/// read no instance state — they are driven directly by `EnrolmentModelTests` and by the harvest loop, and
/// share the exact same transformed-space sign conventions (front-camera yaw negated, pitch negated).
extension EnrolmentModel {

    static func isComplete(filledCount: Int) -> Bool { filledCount >= allPoses.count }

    /// The target yaw/pitch for each pose, in the SAME transformed space `matches()` compares against
    /// (front-camera yaw negated, pitch negated). These drive `poseQuality`. straight/smile centre at
    /// (0,0); left/right turn the yaw; up/down nod the pitch; the four diagonals are a COMBINED yaw+pitch
    /// target (`diagonalYawTarget` x `diagonalPitchTarget` with the appropriate signs). Sign convention in
    /// this transformed space (see `matches()`): yaw < 0 is a LEFT turn, yaw > 0 is RIGHT; pitch > 0 is an
    /// UP look, pitch < 0 is DOWN.
    static func target(for pose: EnrolmentPose) -> (y: Double, p: Double) {
        let yt = diagonalYawTarget
        let pt = diagonalPitchTarget
        switch pose {
        case .straight:  return (0, 0)
        case .smile:     return (0, 0)
        case .left:      return (-0.40, 0)
        case .right:     return (0.40, 0)
        case .up:        return (0, 0.30)
        case .down:      return (0, -0.30)
        case .upLeft:    return (-yt, pt)
        case .upRight:   return (yt, pt)
        case .downLeft:  return (-yt, -pt)
        case .downRight: return (yt, -pt)
        }
    }

    /// Whether the live head pose satisfies a target pose. The front camera is mirrored, which flips
    /// apparent left/right, so we negate yaw for the front camera. Signs/thresholds are tuned on device.
    ///
    /// The diagonals test BOTH axes (combined turn-and-nod): each requires a clear turn on yaw AND a clear
    /// nod on pitch, with the matching signs, so a level profile (no pitch) or a pure nod (no yaw) never
    /// satisfies a diagonal — they bank as the cardinal cell instead. Diagonal gates are a notch below the
    /// cardinal thresholds (`diagonalYawGate` / `diagonalPitchGate`) because a comfortable diagonal turns
    /// less far on each axis than a full cardinal profile.
    static func matches(_ pose: EnrolmentPose, yaw: Double, pitch: Double, cameraIsFront: Bool,
                        center: Double = 0.12, turn: Double = turnThreshold, nod: Double = 0.16,
                        smileCenter: Double = 0.30,
                        diagTurn: Double = diagonalYawGate, diagNod: Double = diagonalPitchGate) -> Bool {
        // Tuned on device: front (mirrored) and rear cameras are mirror-opposite in yaw, and the
        // reported pitch reads inverted, so negate it for both.
        let y = cameraIsFront ? yaw : -yaw
        let p = -pitch
        switch pose {
        case .straight: return abs(y) < center && abs(p) < center
        // The smile slot's POSE gate is frontal (like straight) but a touch more lenient because a broad
        // smile naturally shifts the head. The actual smile is verified separately by `smileSatisfied` —
        // this predicate is pose-only, so the harvest loop must AND it with the smile check for `.smile`.
        case .smile:    return abs(y) < smileCenter && abs(p) < smileCenter
        case .left:  return y < -turn
        case .right: return y >  turn
        case .up:    return p >  nod
        case .down:  return p < -nod
        // Diagonals: a genuine combined turn (yaw) AND nod (pitch), correctly signed on both axes.
        case .upLeft:    return y < -diagTurn && p >  diagNod
        case .upRight:   return y >  diagTurn && p >  diagNod
        case .downLeft:  return y < -diagTurn && p < -diagNod
        case .downRight: return y >  diagTurn && p < -diagNod
        }
    }

    // MARK: - Re-centre gate (the per-pose "snap -> confirm -> re-centre -> next" cadence)

    /// Whether the live head pose reads as FRONTAL — looking straight at the camera — for the re-centre beat
    /// between directed poses. After a pose banks, the subject is asked to "Look straight at the camera"; this
    /// is the pure decision for whether they have. It uses the SAME transformed-space sign conventions as
    /// `matches()` (front-camera yaw negated, pitch negated), and a SINGLE symmetric tolerance on both axes —
    /// the re-centre target is always dead-centre (yaw 0, pitch 0), so there is no per-pose target here.
    ///
    /// The tolerance (`tolerance`, default `recentreTolerance`) is deliberately a touch wider than the
    /// `.straight` capture gate's `center` (0.12): re-centring is a transient "pass through frontal" beat, not
    /// a capture, so it should accept a relaxed return to centre without demanding the subject hold a precise
    /// straight pose. Tuned on device.
    static func isFrontal(yaw: Double, pitch: Double, cameraIsFront: Bool,
                          tolerance: Double = recentreTolerance) -> Bool {
        let y = cameraIsFront ? yaw : -yaw
        let p = -pitch
        return abs(y) < tolerance && abs(p) < tolerance
    }

    /// Whether a detected face carries a verified smile strong enough for the `.smile` slot. The mouth-derived
    /// `FaceBox.smile` signal (corner-lift / mouth-aspect from the `outerLips` landmarks, computed in
    /// `FaceDetector`) must clear `smileThreshold`. Returns `false` when `smile` is nil — i.e. the landmarks
    /// pass produced no mouth region for this frame — so a clearly-neutral (or unmeasurable) face is NOT
    /// accepted as a smile. This is fail-closed by design: a nil-smile frame simply doesn't qualify and the
    /// harvest loop keeps hunting (it does not hard-block enrolment — every other slot fills normally, and a
    /// later frame with populated landmarks will qualify). On device the Rev3 landmarks pass reliably
    /// populates `outerLips`, so nil is the rare degenerate case, not the norm.
    static func smileSatisfied(_ face: FaceBox, threshold: Double = smileThreshold) -> Bool {
        guard let smile = face.smile else { return false }
        return smile >= threshold
    }

    /// The full per-slot acceptance gate the harvest loop applies to a candidate frame: the head-pose match
    /// for `pose`, ANDed with the verified-smile check for the `.smile` slot only. Every other pose is
    /// pose-only (unchanged). Centralising this here keeps the window-open path (STEP 3) and the
    /// window-continuation path (STEP 2) in lockstep so a smile slot can neither open nor extend a window on a
    /// neutral face.
    static func slotAccepts(_ pose: EnrolmentPose, face: FaceBox, yaw: Double, pitch: Double,
                            cameraIsFront: Bool) -> Bool {
        guard matches(pose, yaw: yaw, pitch: pitch, cameraIsFront: cameraIsFront) else { return false }
        if pose == .smile { return smileSatisfied(face) }
        return true
    }
}
