import CoreGraphics
import CoreVideo
import Vision
import os

/// The WHOLE-BODY silhouette of one removable stranger (remove-person v2, Obscure Styles design spec section
/// 4.2). It is the person-INSTANCE mask — the full body, not the face/head box — reduced to a coarse boolean
/// occupancy grid over its bounding box, which serves TWO jobs at once:
///
///   1. HIT-TESTING. `contains(_:)` tests an image-pixel point against the grid, so the ENTIRE body is the
///      tappable target (tap anywhere on the silhouette selects that person) — a big, forgiving target that
///      works at ANY zoom because the test lives in image space, downstream of the loupe's zoom/pan
///      un-projection (v2 change g: the face-circle hit-target is gone).
///   2. OUTLINE DRAWING. `boundarySegments()` returns the silhouette's boundary as image-pixel line segments,
///      which the loupe traces as the removable-stranger highlight (v2 change g: whole-body outline, not a
///      face circle).
///
/// PURE + TESTABLE: `contains`, `boundarySegments`, and `fromLabelMap` (over a synthetic `CVPixelBuffer` label
/// map) have no SwiftUI, no live Vision — the association that FEEDS them (`RemovableBodySilhouetter`) is the
/// device-truth seam, but the geometry the app draws + hit-tests is unit-checked.
struct BodySilhouette: Equatable {
    /// The silhouette's bounding box in FULL-RES image pixels, TOP-LEFT origin (the `FaceRecord.rect`
    /// convention every loupe seam already uses).
    let bbox: CGRect
    /// The coarse occupancy grid over `bbox` at the instance label-map's resolution: `cells[row * cols + col]`
    /// is true where the person's body covers that cell. Row-major, TOP-LEFT origin (the same row order the
    /// Vision `instanceMask` buffer uses), so no y-flip is needed anywhere.
    let cols: Int
    let rows: Int
    let cells: [Bool]

    /// Whether an image-pixel point falls on the body. Maps the point into the grid's unit space and samples the
    /// cell — the whole-body point-in-mask test the loupe's removable-stranger hit-test runs (v2 change g).
    func contains(_ imagePoint: CGPoint) -> Bool {
        guard cols > 0, rows > 0, bbox.width > 0, bbox.height > 0 else { return false }
        let u = (imagePoint.x - bbox.minX) / bbox.width
        let v = (imagePoint.y - bbox.minY) / bbox.height
        guard u >= 0, u < 1, v >= 0, v < 1 else { return false }
        let col = min(cols - 1, max(0, Int(u * CGFloat(cols))))
        let row = min(rows - 1, max(0, Int(v * CGFloat(rows))))
        return cells[row * cols + col]
    }

    /// A line segment on the silhouette's boundary, in FULL-RES image pixels — the loupe maps these into the
    /// photo's display space to trace the outline.
    struct Segment: Equatable { let a: CGPoint; let b: CGPoint }

    /// The boundary of the silhouette as image-pixel line segments: every edge of an ON cell whose neighbour is
    /// OFF (or outside the grid) is emitted, so the union of segments is the outline the loupe strokes. Pure over
    /// the grid — no rendering — so the outline geometry is unit-testable.
    func boundarySegments() -> [Segment] {
        guard cols > 0, rows > 0, bbox.width > 0, bbox.height > 0 else { return [] }
        let cw = bbox.width / CGFloat(cols)
        let ch = bbox.height / CGFloat(rows)
        func on(_ c: Int, _ r: Int) -> Bool {
            guard c >= 0, c < cols, r >= 0, r < rows else { return false }
            return cells[r * cols + c]
        }
        func corner(_ c: Int, _ r: Int) -> CGPoint {
            CGPoint(x: bbox.minX + CGFloat(c) * cw, y: bbox.minY + CGFloat(r) * ch)
        }
        var out: [Segment] = []
        for r in 0..<rows {
            for c in 0..<cols where cells[r * cols + c] {
                if !on(c, r - 1) { out.append(Segment(a: corner(c, r), b: corner(c + 1, r))) }        // top
                if !on(c, r + 1) { out.append(Segment(a: corner(c, r + 1), b: corner(c + 1, r + 1))) } // bottom
                if !on(c - 1, r) { out.append(Segment(a: corner(c, r), b: corner(c, r + 1))) }         // left
                if !on(c + 1, r) { out.append(Segment(a: corner(c + 1, r), b: corner(c + 1, r + 1))) } // right
            }
        }
        return out
    }

    /// The silhouette's filled interior as horizontal run rectangles in FULL-RES image pixels — one rect per
    /// contiguous ON span per row, so the fill is a few hundred rects (bounded by rows), not one per cell. The
    /// loupe fills these at low opacity behind the outline so the whole body reads as one tappable target.
    func fillRuns() -> [CGRect] {
        guard cols > 0, rows > 0, bbox.width > 0, bbox.height > 0 else { return [] }
        let cw = bbox.width / CGFloat(cols)
        let ch = bbox.height / CGFloat(rows)
        var out: [CGRect] = []
        for r in 0..<rows {
            var c = 0
            while c < cols {
                if cells[r * cols + c] {
                    let start = c
                    while c < cols, cells[r * cols + c] { c += 1 }
                    out.append(CGRect(x: bbox.minX + CGFloat(start) * cw, y: bbox.minY + CGFloat(r) * ch,
                                      width: CGFloat(c - start) * cw, height: ch))
                } else {
                    c += 1
                }
            }
        }
        return out
    }

    /// Build the silhouette for one instance LABEL from Vision's low-res `instanceMask` label map (UInt8, pixel
    /// value = instance label, 0 = background; TOP-LEFT rows). Scans the label's extent, records its occupancy
    /// grid, and scales the bounding box up to full-res `imageSize` pixels. Returns nil when the label covers no
    /// pixel (the caller then skips that stranger — never a zero-size target). Pure over the buffer, so a
    /// synthetic label map drives the test with no Vision.
    static func fromLabelMap(instanceLabel: Int, labelMap: CVPixelBuffer, imageSize: CGSize) -> BodySilhouette? {
        let mw = CVPixelBufferGetWidth(labelMap)
        let mh = CVPixelBufferGetHeight(labelMap)
        guard mw > 0, mh > 0, imageSize.width > 0, imageSize.height > 0 else { return nil }
        CVPixelBufferLockBaseAddress(labelMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labelMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(labelMap) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(labelMap)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let target = UInt8(clamping: instanceLabel)

        var minC = mw, maxC = -1, minR = mh, maxR = -1
        for r in 0..<mh {
            let row = ptr + r * stride
            for c in 0..<mw where row[c] == target {
                if c < minC { minC = c }; if c > maxC { maxC = c }
                if r < minR { minR = r }; if r > maxR { maxR = r }
            }
        }
        guard maxC >= minC, maxR >= minR else { return nil }

        let cols = maxC - minC + 1
        let rows = maxR - minR + 1
        var cells = [Bool](repeating: false, count: cols * rows)
        for r in minR...maxR {
            let row = ptr + r * stride
            for c in minC...maxC where row[c] == target {
                cells[(r - minR) * cols + (c - minC)] = true
            }
        }

        // Map the label-map bounding box (map pixels) up to full-res image pixels — a plain proportional scale
        // (both spaces are top-left, so no y-flip). The +1 spans the inclusive last cell.
        let sx = imageSize.width / CGFloat(mw)
        let sy = imageSize.height / CGFloat(mh)
        let bbox = CGRect(x: CGFloat(minC) * sx, y: CGFloat(minR) * sy,
                          width: CGFloat(cols) * sx, height: CGFloat(rows) * sy)
        return BodySilhouette(bbox: bbox, cols: cols, rows: rows, cells: cells)
    }
}

/// Traces the WHOLE-BODY silhouettes of the removable strangers in a still (remove-person v2, spec section 4.2)
/// so the loupe can outline them and hit-test the whole body. Reuses the removal pipeline's own
/// person-instance segmentation seam (`VNGeneratePersonInstanceMaskRequest` + `PersonInstanceMasker.bestInstance`)
/// so the silhouette a user SEES is the SAME instance the erase removes — what you outline is what you erase. The
/// protocol lets the loupe inject a fake in tests / previews; the real implementation runs Vision synchronously
/// (one-shot still path only — never per live frame).
protocol RemovableBodySilhouetting {
    /// - `image`: the full-res upright base.
    /// - `faces`: the removable strangers to trace (id + face box, full-res pixels, top-left origin).
    /// Returns a silhouette per face that resolved to a person instance; a face that matched none is simply
    /// absent (the caller falls back to the face box as the target — never a leak, never a crash).
    func silhouettes(in image: CGImage, faces: [(id: UUID, rect: CGRect)]) -> [UUID: BodySilhouette]
}

struct RemovableBodySilhouetter: RemovableBodySilhouetting {
    private static let log = Logger(subsystem: "camera.myclick", category: "RemovableBodySilhouetter")

    func silhouettes(in image: CGImage, faces: [(id: UUID, rect: CGRect)]) -> [UUID: BodySilhouette] {
        guard !faces.isEmpty, image.width > 0, image.height > 0 else { return [:] }
        let imageSize = CGSize(width: image.width, height: image.height)

        let request = VNGeneratePersonInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            // Fail-soft: the outline is simply unavailable this pass; the loupe falls back to the face box as the
            // target (still tappable, still removable). Log loud so a Vision failure is visible in Console.app.
            Self.log.error("Body-silhouette segmentation failed: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
        guard let observation = request.results?.first else { return [:] }
        let instances = observation.allInstances
        guard !instances.isEmpty else { return [:] }

        var out: [UUID: BodySilhouette] = [:]
        for face in faces {
            let (best, coverage) = PersonInstanceMasker.bestInstance(
                forFaceRect: face.rect, imageSize: imageSize,
                labelMap: observation.instanceMask, instances: instances)
            guard let best, coverage >= PersonInstanceMasker.minFaceCoverage else { continue }
            if let silhouette = BodySilhouette.fromLabelMap(instanceLabel: best,
                                                            labelMap: observation.instanceMask,
                                                            imageSize: imageSize) {
                out[face.id] = silhouette
            }
        }
        return out
    }
}

/// The whole-body hit-test for the loupe's removal mode (remove-person v2, spec section 4.2) — a pure decision
/// so the "tap anywhere on the body selects that person" behaviour is unit-checked. A candidate hits when the
/// tap falls inside its silhouette (point-in-mask), or — when no silhouette resolved yet — inside its face box
/// grown by `slop`. Candidates are tested in the caller's order (topmost first); the first hit wins.
enum RemovableBodyHitTest {
    struct Candidate { let id: UUID; let silhouette: BodySilhouette?; let faceRect: CGRect }

    static func hits(_ imagePoint: CGPoint, silhouette: BodySilhouette?, faceRect: CGRect, slop: CGFloat) -> Bool {
        if let silhouette { return silhouette.contains(imagePoint) }
        return faceRect.insetBy(dx: -slop, dy: -slop).contains(imagePoint)
    }

    static func firstHit(imagePoint: CGPoint?, candidates: [Candidate], slop: CGFloat) -> UUID? {
        guard let imagePoint else { return nil }
        return candidates.first { hits(imagePoint, silhouette: $0.silhouette, faceRect: $0.faceRect, slop: slop) }?.id
    }
}
