// MyClick/Camera/HumanBodyDetector.swift
import Vision
import CoreGraphics
import RecognitionKit

/// Detects whole-person bounding boxes in a still frame. Behind a protocol so tests inject a fake;
/// the real impl runs one Vision `VNDetectHumanRectanglesRequest` pass on the upright full-res image.
///
/// This feeds the capture path's head fallback (spec section 4 item 5): for any person body without a
/// confirmed face we obscure the head region. Detection failure returns `[]` (never throws), so a
/// failed body pass degrades to "faces only" rather than crashing the capture — fail-soft on the
/// extra recall lever, while the face passes keep their own fail-closed contract.
protocol HumanBodyDetecting {
    /// Whole-person bounding rects in `image`'s PIXEL coordinates with a TOP-LEFT origin
    /// (matching `FaceBox`/`ReviewFace`). Empty on no people or on any failure.
    func detectBodies(in image: CGImage) -> [CGRect]
}

/// Real Vision implementation: a single `VNDetectHumanRectanglesRequest` with `upperBodyOnly = false`
/// so we get the full-body box (the head region is derived from its top).
struct HumanBodyDetector: HumanBodyDetecting {
    func detectBodies(in image: CGImage) -> [CGRect] {
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false

        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []   // fail-soft: body pass is an extra recall lever, never crash the capture
        }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        return (request.results ?? []).compactMap { obs in
            HumanBodyDetector.pixelRect(fromNormalized: obs.boundingBox, imageWidth: w, imageHeight: h)
                .integral.intersection(bounds).nonEmptyOrNil
        }
    }

    /// Convert a Vision normalised bounding box (origin BOTTOM-LEFT, [0,1]) to a pixel rect with a
    /// TOP-LEFT origin. This y-flip is the likely bug source, so it stays a static, unit-tested entry
    /// point — but the transform itself now lives once in `VisionGeometry.pixelRect` (Refs #349), shared
    /// with `FaceDetector` so the face and body passes can never compute it differently. This thin
    /// forwarder keeps the existing call site and tests unchanged.
    static func pixelRect(fromNormalized bb: CGRect, imageWidth w: CGFloat, imageHeight h: CGFloat) -> CGRect {
        VisionGeometry.pixelRect(fromNormalized: bb, imageWidth: w, imageHeight: h)
    }
}

private extension CGRect {
    /// `nil` if empty/null, else self — lets `compactMap` drop degenerate intersections.
    var nonEmptyOrNil: CGRect? { (isEmpty || isNull) ? nil : self }
}
