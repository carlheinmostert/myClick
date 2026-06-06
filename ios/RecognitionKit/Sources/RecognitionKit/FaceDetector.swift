import Vision
import CoreGraphics

/// Injection seam for an independent face detector (spec section 4 item 6, "dual engine").
/// `FaceDetector` (Vision) is the only conformer today; a future CoreML detector
/// (YuNet / SCRFD / RetinaFace) adopts this so its boxes can be unioned with Vision's.
/// Conformers return [] for a genuine no-face image and throw only on a real failure.
public protocol FaceDetecting {
    func detectFaces(in image: CGImage) throws -> [FaceBox]
}

public struct FaceDetector: FaceDetecting {
    public init() {}

    // Smile-metric tuning (Refs #42). FIRST-GUESS values — calibrate against the gated debug readout, which
    // shows the raw `smile` number during real enrolments. The smile signal is corner LIFT (how far the mouth
    // corners sit above the lip centre) normalised by mouth width, optionally widened by the mouth aspect
    // ratio. Tune, don't trust blindly.
    /// Corner-lift / mouth-width ratio that maps to a full smile (1.0). A relaxed mouth sits near 0; a broad
    /// smile lifts the corners well above centre. Calibrate against the debug readout.
    static let smileLiftRef: Double = 0.10
    /// Mouth aspect ratio (width / height) that reads as a full smile for the secondary term. A neutral mouth
    /// is narrower/taller; a smile stretches wide. Calibrate against the debug readout.
    static let smileAspectRef: Double = 3.4
    /// Weight of the aspect-ratio term in the blended smile score (0 = lift only). Secondary by design.
    static let smileAspectWeight: Double = 0.35

    /// Throws if Vision fails. Callers treat a throw as "cannot decide" and fail closed;
    /// a genuine no-face image returns an empty array (not a throw).
    ///
    /// Runs TWO Vision passes on the same frame: `VNDetectFaceRectanglesRequest` for pose
    /// (yaw/pitch/roll — the head angle enrolment's pose gate needs) and
    /// `VNDetectFaceLandmarksRequest` over those same faces for the eye-centre landmarks
    /// `FaceAlignment` uses to rotate/scale the face to a canonical pose before embedding.
    /// The landmarks request is NOT a pose superset — it returns eye/nose/mouth regions but
    /// leaves yaw/pitch nil on device, which silently broke enrolment when #44 collapsed both
    /// passes into the landmarks request alone. Splitting them restores pose AND keeps the
    /// alignment landmarks. When landmarks are absent for a face the eye points come back nil
    /// and alignment degrades to a standardised square-margin crop.
    public func detectFaces(in image: CGImage) throws -> [FaceBox] {
        // Two Vision passes on the same frame:
        //  Stage 1 — VNDetectFaceRectanglesRequest: populates yaw/pitch/roll (the head angle enrolment's
        //            pose check needs). The landmarks request does NOT populate pose — #44 wrongly assumed
        //            it was a superset, which silently broke enrolment (yaw/pitch came back nil on device).
        //  Stage 2 — VNDetectFaceLandmarksRequest over the SAME faces (inputFaceObservations), for the
        //            eye-centre landmarks FaceAlignment uses. Order matches stage 1.
        // Rev3 on device (Neural Engine); Rev2 only when the engine is absent (Simulator, Vision error
        // code 9) so unit tests still run. Rev2 yields no pitch — acceptable; enrolment is device-only
        // and never runs on the Simulator.
        //
        // Neural-Engine availability is fixed for the life of the process, so the Rev3-vs-Rev2 decision is
        // probed exactly ONCE per launch (Self.supportsRevision3, a lazy static) and reused. A single
        // VNImageRequestHandler is built per call — no more constructing a Rev3 handler, running it to
        // failure, then constructing a SECOND handler for the Rev2 fallback every call (Refs #82). The
        // chosen revision is identical to the old code's outcome (Rev3 on device, Rev2 on Simulator), so
        // detection output is byte-for-byte unchanged on both.
        let rev3 = Self.supportsRevision3
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        let rects = VNDetectFaceRectanglesRequest()
        rects.revision = rev3 ? VNDetectFaceRectanglesRequestRevision3 : VNDetectFaceRectanglesRequestRevision2
        try handler.perform([rects])
        let poseFaces = rects.results ?? []
        guard !poseFaces.isEmpty else { return [] }
        let lm = VNDetectFaceLandmarksRequest()
        lm.revision = rev3 ? VNDetectFaceLandmarksRequestRevision3 : VNDetectFaceLandmarksRequestRevision2
        lm.inputFaceObservations = poseFaces
        try handler.perform([lm])
        return Self.boxes(pose: poseFaces, landmarks: lm.results ?? [], image: image)
    }

    /// Process-wide cached answer to "can this device run Vision's Revision3 face requests?".
    /// Neural-Engine availability never changes at runtime, so we probe ONCE per launch — the first
    /// time any `FaceDetector` calls `detectFaces(in:)` — and reuse the result for every later call.
    /// The probe runs a Rev3 `VNDetectFaceRectanglesRequest` over a 1x1 throwaway image: on device it
    /// succeeds (true); on the Simulator it throws Vision error code 9 (false). Lazy `static let` gives us
    /// the once-per-process, thread-safe initialisation for free. This preserves the exact revision the
    /// old per-call try/catch would have selected, so detection output is byte-for-byte identical.
    static let supportsRevision3: Bool = {
        var pixel: [UInt8] = [0]
        guard let ctx = CGContext(data: &pixel,
                                  width: 1, height: 1,
                                  bitsPerComponent: 8, bytesPerRow: 1,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let probeImage = ctx.makeImage() else {
            // Cannot build the probe image — assume the engine is absent and use the Rev2 path.
            return false
        }
        let probe = VNDetectFaceRectanglesRequest()
        probe.revision = VNDetectFaceRectanglesRequestRevision3
        let handler = VNImageRequestHandler(cgImage: probeImage, orientation: .up, options: [:])
        do {
            try handler.perform([probe])
            return true
        } catch let e as NSError where e.domain == "com.apple.Vision" && e.code == 9 {
            return false
        } catch {
            // Any other probe failure: the Rev3 engine is not usable here. Fail to the Rev2 path
            // rather than letting a probe-only error block real detection.
            return false
        }
    }()

    // Pose (yaw/pitch/roll) + rect from the rectangles observation (reliably populated); eye centres from
    // the matched landmarks observation (same order via inputFaceObservations). Eyes nil if unmatched ->
    // FaceAlignment falls back to the square-margin crop.
    private static func boxes(pose: [VNFaceObservation], landmarks: [VNFaceObservation], image: CGImage) -> [FaceBox] {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        return pose.enumerated().map { (i, obs) in
            let bb = obs.boundingBox
            let rect = CGRect(x: bb.minX * w, y: (1 - bb.maxY) * h, width: bb.width * w, height: bb.height * h)
            let lmObs: VNFaceObservation? = i < landmarks.count ? landmarks[i] : nil
            let eyes = lmObs.map { eyeCentres($0, boundingBox: $0.boundingBox, imageW: w, imageH: h) } ?? (nil, nil)
            let smile = lmObs.flatMap { smileMetric($0) }
            return FaceBox(rect: rect.integral.intersection(bounds),
                           yaw: obs.yaw?.doubleValue,
                           pitch: obs.pitch?.doubleValue,
                           roll: obs.roll?.doubleValue,
                           leftEye: eyes.0,
                           rightEye: eyes.1,
                           smile: smile)
        }
    }

    /// Eye-centre points in image-pixel coordinates with a top-left origin (the same space as
    /// `FaceBox.rect`). Vision landmark regions are normalised [0,1] RELATIVE TO THE FACE
    /// BOUNDING BOX, bottom-left origin; we map each point through the bounding box and then
    /// flip Y into the top-left pixel space. Returns nil for an eye whose region is empty (the
    /// Revision2 fallback may not populate every region), which makes `FaceAlignment` fall back
    /// to the square-margin crop for that face.
    private static func eyeCentres(_ obs: VNFaceObservation,
                                   boundingBox bb: CGRect,
                                   imageW w: CGFloat,
                                   imageH h: CGFloat) -> (CGPoint?, CGPoint?) {
        guard let landmarks = obs.landmarks else { return (nil, nil) }
        func centre(of region: VNFaceLandmarkRegion2D?) -> CGPoint? {
            guard let region, region.pointCount > 0 else { return nil }
            let pts = region.normalizedPoints
            var sx: CGFloat = 0, sy: CGFloat = 0
            for p in pts { sx += p.x; sy += p.y }
            let n = CGFloat(pts.count)
            // Mean of the region's points = its centre, normalised within the bounding box.
            let nx = sx / n, ny = sy / n
            // Region-normalised -> image-normalised (bottom-left) -> pixel top-left.
            let imgX = (bb.minX + nx * bb.width) * w
            let imgY = (1 - (bb.minY + ny * bb.height)) * h
            return CGPoint(x: imgX, y: imgY)
        }
        return (centre(of: landmarks.leftEye), centre(of: landmarks.rightEye))
    }

    /// A 0..1 smile signal from the mouth's `outerLips` region. Returns nil when `outerLips` is empty (the
    /// Revision2 fallback may not populate it), which makes enrolment treat the smile factor as absent.
    ///
    /// `outerLips.normalizedPoints` are in the FACE BOUNDING-BOX space (bottom-left origin, higher y = higher
    /// on the face), so a real smile lifts the corner points ABOVE the lip centre. We work directly in that
    /// normalised space: lift and width are both box-relative ratios, so no pixel mapping is needed.
    ///   - corners: leftmost and rightmost points by x (the mouth corners).
    ///   - centre:  the mean of all points (the lip centre).
    ///   - lift:    `(meanCornerY - centreY) / mouthWidth` — positive when the corners sit above centre.
    /// A secondary mouth-aspect term (width / height) nudges wide grins up. Both are normalised to 0..1 by
    /// the tunable `smileLiftRef` / `smileAspectRef` and blended by `smileAspectWeight`, then clamped.
    private static func smileMetric(_ obs: VNFaceObservation) -> Double? {
        guard let region = obs.landmarks?.outerLips, region.pointCount > 0 else { return nil }
        let pts = region.normalizedPoints
        guard pts.count >= 3 else { return nil }

        var minX = pts[0].x, maxX = pts[0].x
        var minY = pts[0].y, maxY = pts[0].y
        var leftCorner = pts[0], rightCorner = pts[0]
        var sx: CGFloat = 0, sy: CGFloat = 0
        for p in pts {
            if p.x < minX { minX = p.x; leftCorner = p }
            if p.x > maxX { maxX = p.x; rightCorner = p }
            minY = min(minY, p.y); maxY = max(maxY, p.y)
            sx += p.x; sy += p.y
        }
        let n = CGFloat(pts.count)
        let centreY = sy / n
        let mouthWidth = maxX - minX
        let mouthHeight = maxY - minY
        let eps: CGFloat = 1e-4
        guard mouthWidth > eps else { return nil }

        let cornerYAvg = (leftCorner.y + rightCorner.y) / 2
        // SIGN NOTE: normalizedPoints use a bottom-left origin (higher y = higher on the face), so a smile
        // should make `lift` POSITIVE (corners above centre). This is a FIRST GUESS confirmable only on
        // device — if smile reads LOW for an obvious grin, flip the sign on THIS one line (like matches()).
        let lift = Double((cornerYAvg - centreY) / max(mouthWidth, eps))

        let liftTerm = max(0, min(1, lift / smileLiftRef))
        // Secondary: a wide grin stretches the mouth (high width/height). Normalised against a neutral-ish ref.
        let aspect = Double(mouthWidth / max(mouthHeight, eps))
        let aspectTerm = max(0, min(1, aspect / smileAspectRef))

        let blended = (1 - smileAspectWeight) * liftTerm + smileAspectWeight * aspectTerm
        return max(0, min(1, blended))
    }
}
