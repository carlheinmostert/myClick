import CoreGraphics

/// Merges overlapping detections from multiple passes/tiles into one box each.
public enum BoxMerging {
    /// Intersection-over-union of two rects (0 if they don't overlap).
    public static func iou(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return 0 }
        let interArea = Double(inter.width * inter.height)
        let union = Double(a.width * a.height + b.width * b.height) - interArea
        return union > 0 ? interArea / union : 0
    }

    /// Intersection over the smaller box's area (0 if they don't overlap). Near 1 when one box is
    /// mostly contained within the other — e.g. a tile that detected just the eyes of a face whose
    /// full box is also present. IoU misses this (small-inside-big has low IoU); IoMin catches it.
    public static func ioMin(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return 0 }
        let interArea = Double(inter.width * inter.height)
        let minArea = Double(min(a.width * a.height, b.width * b.height))
        return minArea > 0 ? interArea / minArea : 0
    }

    /// Non-max suppression: keep larger boxes; drop a box if it overlaps a kept (larger) box beyond
    /// the IoU threshold OR is mostly contained within it (IoMin). The containment test collapses a
    /// sub-region of a face (a tile that found only the eyes/glasses) into the full-face box, so the
    /// face is judged once (and stays sharp if recognised) instead of a stray inner box being blurred.
    public static func nonMaxSuppress(_ boxes: [FaceBox],
                                      iouThreshold: Double = RecognitionKitConstants.defaultIoUMergeThreshold,
                                      containmentThreshold: Double = 0.6) -> [FaceBox] {
        let sorted = boxes.sorted { ($0.rect.width * $0.rect.height) > ($1.rect.width * $1.rect.height) }
        var kept: [FaceBox] = []
        for box in sorted {
            if let idx = kept.firstIndex(where: { kb in
                iou(kb.rect, box.rect) > iouThreshold || ioMin(kb.rect, box.rect) > containmentThreshold
            }) {
                // `box` is the same face as the larger kept[idx], suppressed by it. The recall passes
                // (tiled/rotation) rebuild boxes WITHOUT eye landmarks, so the kept (largest) box can lack
                // the eyes that an overlapping full-image detection carries. FaceAlignment aligns by the eye
                // points only (independent of the rect), so salvage them onto the kept box — otherwise the
                // still path falls back to an unaligned crop and the match score craters (Refs #98).
                let k = kept[idx]
                if k.leftEye == nil, k.rightEye == nil, (box.leftEye != nil || box.rightEye != nil) {
                    kept[idx] = FaceBox(rect: k.rect,
                                        yaw: k.yaw ?? box.yaw,
                                        pitch: k.pitch ?? box.pitch,
                                        roll: k.roll ?? box.roll,
                                        leftEye: box.leftEye,
                                        rightEye: box.rightEye,
                                        smile: k.smile ?? box.smile)
                }
            } else {
                kept.append(box)
            }
        }
        return kept
    }
}
