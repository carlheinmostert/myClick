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
        // Sort by area desc, then a stable geometric tiebreaker (minX, then minY). Two passes can
        // emit byte-for-byte identical rects with no inherent order; without the tiebreaker their
        // relative order — and thus which becomes the kept box and which the suppressed donor — was
        // input-order/timing dependent, making the whole merge nondeterministic run to run. The
        // tiebreaker makes identical inputs always merge identically.
        let sorted = boxes.sorted { a, b in
            let areaA = a.rect.width * a.rect.height
            let areaB = b.rect.width * b.rect.height
            if areaA != areaB { return areaA > areaB }
            if a.rect.minX != b.rect.minX { return a.rect.minX < b.rect.minX }
            return a.rect.minY < b.rect.minY
        }
        var kept: [FaceBox] = []
        for box in sorted {
            if let idx = kept.firstIndex(where: { kb in
                iou(kb.rect, box.rect) > iouThreshold || ioMin(kb.rect, box.rect) > containmentThreshold
            }) {
                // `box` is suppressed by the larger kept[idx]. The recall passes (tiled/rotation/
                // secondary) rebuild boxes WITHOUT eye landmarks, so the kept (largest) box can lack
                // the eyes that an overlapping full-image detection carries. FaceAlignment aligns by the
                // eye points only (independent of the rect), so salvage them onto the kept box —
                // otherwise the still path falls back to an unaligned crop and the match craters (#98).
                //
                // CRITICAL: pair eyes to the box by IDENTITY (geometry), never overlap-first-match.
                // With two faces of similar size, BOTH faces' eyeless recall candidates overlap each
                // kept box (IoU ~0.98), so the FIRST overlapping eye-donor can be the OTHER face —
                // grafting its eyes here, and since alignment follows the eyes, flipping the identity
                // on the box (the name crosses to the wrong person). Only adopt a donor whose eyes fall
                // INSIDE the kept box's rect; if none qualifies, skip salvage and let FaceAlignment use
                // the square-margin crop (fail-closed toward "stranger", the safe direction).
                let k = kept[idx]
                if k.leftEye == nil, k.rightEye == nil,
                   let donor = bestEyeDonor(for: k, among: sorted) {
                    kept[idx] = FaceBox(rect: k.rect,
                                        yaw: k.yaw ?? donor.yaw,
                                        pitch: k.pitch ?? donor.pitch,
                                        roll: k.roll ?? donor.roll,
                                        leftEye: donor.leftEye,
                                        rightEye: donor.rightEye,
                                        smile: k.smile ?? donor.smile)
                }
            } else {
                kept.append(box)
            }
        }
        return kept
    }

    /// Pick the eye-landmark donor that belongs to `kept`'s OWN face. A candidate qualifies only when
    /// every eye point it carries falls inside `kept.rect` (so the eyes are this face's, not a
    /// similarly-sized neighbour's whose box merely overlaps). Among qualifying donors, prefer the one
    /// whose eye-midpoint is closest to `kept`'s rect centre — the tightest geometric fit. Returns nil
    /// when no overlapping eye-carrier has its eyes inside the rect: the caller then SKIPS salvage
    /// rather than attaching another face's eyes.
    static func bestEyeDonor(for kept: FaceBox, among candidates: [FaceBox]) -> FaceBox? {
        let center = CGPoint(x: kept.rect.midX, y: kept.rect.midY)
        var best: FaceBox?
        var bestDistance = Double.greatestFiniteMagnitude
        for c in candidates {
            guard c.leftEye != nil || c.rightEye != nil else { continue }
            // Every eye point present must lie inside the kept rect — a donor with even one eye
            // outside this face's box is not this face's donor.
            if let le = c.leftEye, !kept.rect.contains(le) { continue }
            if let re = c.rightEye, !kept.rect.contains(re) { continue }
            let mid = eyeMidpoint(c) ?? center
            let dx = Double(mid.x - center.x)
            let dy = Double(mid.y - center.y)
            let distance = dx * dx + dy * dy
            if distance < bestDistance {
                bestDistance = distance
                best = c
            }
        }
        return best
    }

    /// Midpoint of whichever eye points the box carries (both, or the single one present); nil if
    /// neither. Used to rank eye donors by closeness to a box centre.
    private static func eyeMidpoint(_ box: FaceBox) -> CGPoint? {
        switch (box.leftEye, box.rightEye) {
        case let (l?, r?): return CGPoint(x: (l.x + r.x) / 2, y: (l.y + r.y) / 2)
        case let (l?, nil): return l
        case let (nil, r?): return r
        case (nil, nil): return nil
        }
    }
}
