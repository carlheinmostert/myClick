// MyClick/Camera/HeadFallback.swift
import CoreGraphics
import RecognitionKit

/// Person-segmentation head fallback geometry (spec section 4 item 5, section 5 "Segmentation
/// fallback"). Pure functions over rects — no Vision, no I/O — so they are fully unit-tested.
///
/// The principle is fail-closed: when we detect a person BODY but no confirmed face inside the head
/// region, we obscure where the face must be ("we see a person, we couldn't lock the face, so we
/// hide where the face has to be"). These boxes are blur-only — never embedded, never matched.
enum HeadFallback {
    /// Fraction of the body box's HEIGHT, measured from its top, that the head occupies.
    /// A standing person's head is roughly the top quarter-to-third of the body box; 0.28 is a
    /// deliberately generous middle. Tunable on device.
    static let headHeightFraction: CGFloat = 0.28
    /// Fraction of the body box's WIDTH the head occupies, horizontally centred. A head is narrower
    /// than the shoulders/torso, so the head box is inset from the body's sides.
    static let headWidthFraction: CGFloat = 0.60

    /// The head region for a person whose full-body box is `bodyRect` (top-left origin, pixel coords).
    /// Top-anchored (a head sits at the top of the body), horizontally centred, and narrower than the
    /// body. Returns a rect fully inside `bodyRect`.
    static func headRegion(forBody bodyRect: CGRect) -> CGRect {
        let headW = bodyRect.width * headWidthFraction
        let headH = bodyRect.height * headHeightFraction
        let x = bodyRect.minX + (bodyRect.width - headW) / 2   // horizontally centred
        let y = bodyRect.minY                                  // anchored to the body's top
        return CGRect(x: x, y: y, width: headW, height: headH)
    }

    /// Given detected body rects and the face rects already found/decided by the recall stack,
    /// return the EXTRA head boxes to blur: one per body whose head region does NOT overlap any
    /// already-detected face (so a body whose face was found is not redundantly blurred).
    ///
    /// Overlap uses IoU and IoMin (a small face fully inside a large head region is still "the same"
    /// face) against `overlapThreshold`. The result is in the same top-left pixel coordinate space as
    /// the inputs; callers append these as hidden, blur-only review faces.
    static func headFallbackBoxes(bodyRects: [CGRect],
                                  faceRects: [CGRect],
                                  overlapThreshold: Double = 0.2) -> [CGRect] {
        bodyRects.compactMap { body in
            let head = headRegion(forBody: body)
            guard head.width > 0, head.height > 0 else { return nil }
            let covered = faceRects.contains { face in
                BoxMerging.iou(head, face) > overlapThreshold
                    || BoxMerging.ioMin(head, face) > overlapThreshold
            }
            return covered ? nil : head
        }
    }
}
