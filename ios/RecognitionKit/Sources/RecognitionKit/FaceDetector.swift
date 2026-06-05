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
    /// Uses `VNDetectFaceLandmarksRequest` rather than the bare rectangles request: the
    /// landmarks request is a superset — it returns the same bounding box AND pose AND the
    /// 2D landmark regions (eyes/nose/mouth). The eye-centre landmarks are what
    /// `FaceAlignment` uses to rotate/scale the face to a canonical pose before embedding
    /// (the pose normalisation MobileFaceNet's threshold assumes). When landmarks are absent
    /// (Simulator Revision2 fallback below) the eye points come back nil and alignment
    /// degrades to a standardised square-margin crop.
    public func detectFaces(in image: CGImage) throws -> [FaceBox] {
        // Revision3 provides yaw/pitch/roll + landmarks via the Neural Engine. Fall back to
        // Revision2 when the engine is absent at runtime — e.g. in the iOS Simulator (Code=9
        // "Could not create inference context") — so unit tests can run without device
        // hardware. Revision2 returns nil yaw/pitch/roll and coarser landmarks; callers handle
        // a nil eye pair by falling back to the square-margin crop.
        do {
            let probe = VNDetectFaceLandmarksRequest()
            probe.revision = VNDetectFaceLandmarksRequestRevision3
            try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([probe])
            return Self.boxes(from: probe, image: image)
        } catch let e as NSError where e.domain == "com.apple.Vision" && e.code == 9 {
            // Revision3 unavailable (no Neural Engine); retry with Revision2.
            let request = VNDetectFaceLandmarksRequest()
            request.revision = VNDetectFaceLandmarksRequestRevision2
            let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
            try handler.perform([request])
            return Self.boxes(from: request, image: image)
        }
    }

    private static func boxes(from request: VNDetectFaceLandmarksRequest, image: CGImage) -> [FaceBox] {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        return (request.results ?? []).map { obs in
            // Vision boundingBox is normalised [0,1] with a bottom-left origin;
            // FaceBox uses image-pixel coordinates with a top-left origin.
            let bb = obs.boundingBox
            let rect = CGRect(x: bb.minX * w,
                              y: (1 - bb.maxY) * h,
                              width: bb.width * w,
                              height: bb.height * h)
            let (leftEye, rightEye) = eyeCentres(obs, boundingBox: bb, imageW: w, imageH: h)
            return FaceBox(rect: rect.integral.intersection(bounds),
                           yaw: obs.yaw?.doubleValue,
                           pitch: obs.pitch?.doubleValue,
                           roll: obs.roll?.doubleValue,
                           leftEye: leftEye,
                           rightEye: rightEye)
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
