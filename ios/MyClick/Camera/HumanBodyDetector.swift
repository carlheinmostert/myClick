// MyClick/Camera/HumanBodyDetector.swift
import Vision
import CoreGraphics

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
    /// TOP-LEFT origin. This y-flip is the likely bug source, so it is a static, unit-tested function:
    /// the top-left y is `(1 - maxY) * height` (Vision's maxY is the box's TOP edge from the bottom).
    static func pixelRect(fromNormalized bb: CGRect, imageWidth w: CGFloat, imageHeight h: CGFloat) -> CGRect {
        CGRect(x: bb.minX * w,
               y: (1 - bb.maxY) * h,
               width: bb.width * w,
               height: bb.height * h)
    }
}

private extension CGRect {
    /// `nil` if empty/null, else self — lets `compactMap` drop degenerate intersections.
    var nonEmptyOrNil: CGRect? { (isEmpty || isNull) ? nil : self }
}
