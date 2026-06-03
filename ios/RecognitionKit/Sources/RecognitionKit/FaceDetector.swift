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
    public func detectFaces(in image: CGImage) throws -> [FaceBox] {
        // Revision3 provides yaw/pitch/roll via the Neural Engine (required for enrolment pose
        // detection). Fall back to Revision2 when the engine is absent at runtime — e.g. in the
        // iOS Simulator (Code=9 "Could not create inference context") — so unit tests can run
        // without device hardware. Revision2 returns nil yaw/pitch/roll; callers handle that.
        let revision: Int
        do {
            let probe = VNDetectFaceRectanglesRequest()
            probe.revision = VNDetectFaceRectanglesRequestRevision3
            try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([probe])
            return Self.boxes(from: probe, image: image)
        } catch let e as NSError where e.domain == "com.apple.Vision" && e.code == 9 {
            revision = VNDetectFaceRectanglesRequestRevision2
        }
        // Revision3 unavailable (no Neural Engine); retry with Revision2.
        let request = VNDetectFaceRectanglesRequest()
        request.revision = revision
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([request])
        return Self.boxes(from: request, image: image)
    }

    private static func boxes(from request: VNDetectFaceRectanglesRequest, image: CGImage) -> [FaceBox] {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        return (request.results ?? []).map { obs in
            // Vision boundingBox is normalised [0,1] with a bottom-left origin;
            // FaceBox uses image-pixel coordinates with a top-left origin.
            let bb = obs.boundingBox
            let rect = CGRect(x: bb.minX * w,
                              y: (1 - bb.maxY) * h,
                              width: bb.width * w,
                              height: bb.height * h)
            return FaceBox(rect: rect.integral.intersection(CGRect(x: 0, y: 0, width: w, height: h)),
                           yaw: obs.yaw?.doubleValue,
                           pitch: obs.pitch?.doubleValue,
                           roll: obs.roll?.doubleValue)
        }
    }
}
