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
        // Rev3 on device (Neural Engine); fall back to Rev2 only when the engine is absent (Simulator,
        // Vision error code 9) so unit tests still run. Rev2 yields no pitch — acceptable; enrolment is
        // device-only and never runs on the Simulator.
        func detect(rev3: Bool) throws -> [FaceBox] {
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
        do { return try detect(rev3: true) }
        catch let e as NSError where e.domain == "com.apple.Vision" && e.code == 9 {
            return try detect(rev3: false)
        }
    }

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
            return FaceBox(rect: rect.integral.intersection(bounds),
                           yaw: obs.yaw?.doubleValue,
                           pitch: obs.pitch?.doubleValue,
                           roll: obs.roll?.doubleValue,
                           leftEye: eyes.0,
                           rightEye: eyes.1)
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
}
