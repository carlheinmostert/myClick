import CoreGraphics
import Foundation

/// A REUSABLE "brush to indicate people" mask (Obscure Styles design spec section 4.1 depth-of-field
/// refinement + section 4.2 person removal). The user drags a finger over the photo to paint a mask;
/// this value type captures those strokes in RESOLUTION-INDEPENDENT normalised image space so the same
/// gesture serves BOTH the depth-of-field "keep this person sharp" refine and the removal "erase this
/// person" trace. Its FIRST consumer is depth-of-field (`PersonBrushResolver` + `LightTableSession`);
/// person removal reuses the same family.
///
/// Coordinate convention: every point is normalised to [0,1] with a TOP-LEFT origin — the same
/// convention `ReviewFace.rect` / `FaceRecord.rect` use once divided by the image size. `radius` is a
/// fraction of the image's LONGEST side, so a stroke keeps the same on-screen thickness whatever the
/// photo's resolution. Pure value type: no CoreImage, no Vision, fully unit-testable off-device (the
/// camera-less simulator can't segment synthetic images, but this geometry proves the LOGIC).
struct PersonBrushMask: Equatable, Codable {

    /// One continuous drag — an ordered list of normalised sample points plus the brush radius that
    /// was active while it was drawn. Rendered/hit-tested as the union of discs of `radius` centred on
    /// each point (a "capsule" chain), so a fast flick still reads as a continuous stroke.
    struct Stroke: Equatable, Codable {
        var points: [CGPoint]     // normalised [0,1], top-left origin
        var radius: CGFloat       // normalised fraction of the image's longest side (> 0)

        init(points: [CGPoint] = [], radius: CGFloat) {
            self.points = points
            self.radius = max(radius, 0)
        }

        /// A single circular dab centred on `center` — used to SEED the auto-kept set (a dab over each
        /// recognised face) so brush mode starts as a correction of auto, not a blank slate.
        static func dab(atNormalized center: CGPoint, radius: CGFloat) -> Stroke {
            Stroke(points: [center], radius: radius)
        }
    }

    /// The strokes painted so far, oldest first. Empty = the user has not brushed anything yet.
    var strokes: [Stroke]

    init(strokes: [Stroke] = []) { self.strokes = strokes }

    /// No brushed content — no points on any stroke. The DoF caller treats this as "auto" (nothing
    /// corrected) until the first real dab lands.
    var isEmpty: Bool { strokes.allSatisfy { $0.points.isEmpty } }

    // MARK: Mutation (the gesture appends into this)

    /// Begin a new stroke with `radius`; subsequent `extend` calls append to it.
    mutating func beginStroke(radius: CGFloat) {
        strokes.append(Stroke(points: [], radius: radius))
    }

    /// Append a normalised point to the in-progress (last) stroke, starting one at `radius` if none
    /// is open. Points are clamped into the unit square so an over-drag past the photo edge still
    /// lands on the border rather than off-mask.
    mutating func extend(to point: CGPoint, radius: CGFloat) {
        let clamped = CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
        if strokes.isEmpty { strokes.append(Stroke(points: [], radius: radius)) }
        strokes[strokes.count - 1].points.append(clamped)
    }

    // MARK: Geometry

    /// The brush's bounding box in normalised space, padded outward by each stroke's radius and
    /// clamped to the unit square. nil when empty — the ROI a scoped person-segmentation pass runs on.
    var normalizedROI: CGRect? {
        var box: CGRect?
        for stroke in strokes where !stroke.points.isEmpty {
            let r = stroke.radius
            for p in stroke.points {
                let disc = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
                box = box.map { $0.union(disc) } ?? disc
            }
        }
        guard let box else { return nil }
        return box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// The bounding ROI in PIXELS for an image of `imageSize` — the crop a scoped segmentation runs on.
    func pixelROI(imageSize: CGSize) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0, let n = normalizedROI else { return nil }
        return CGRect(x: n.minX * imageSize.width, y: n.minY * imageSize.height,
                      width: n.width * imageSize.width, height: n.height * imageSize.height)
    }

    /// Whether the brush (any stroke disc) touches `pixelRect` in an image of `imageSize`. This is the
    /// authoritative hit-test the DoF keep-resolver uses against a face's pixel rect. A disc of radius
    /// `r` centred on `c` intersects the rect iff the distance from `c` to the rect's nearest point is
    /// ≤ `r` (the standard circle/rect test).
    func intersects(pixelRect rect: CGRect, imageSize: CGSize) -> Bool {
        guard imageSize.width > 0, imageSize.height > 0 else { return false }
        let longest = max(imageSize.width, imageSize.height)
        for stroke in strokes {
            let rPx = stroke.radius * longest
            for p in stroke.points {
                let cx = p.x * imageSize.width
                let cy = p.y * imageSize.height
                let nx = min(max(cx, rect.minX), rect.maxX)
                let ny = min(max(cy, rect.minY), rect.maxY)
                let dx = cx - nx
                let dy = cy - ny
                if dx * dx + dy * dy <= rPx * rPx { return true }
            }
        }
        return false
    }

    /// Normalised-space convenience hit-test (used by tests / a normalised caller): treats the unit
    /// square as isotropic. Equivalent to `intersects(pixelRect:imageSize:)` on a square image.
    func intersects(normalizedRect rect: CGRect) -> Bool {
        intersects(pixelRect: rect, imageSize: CGSize(width: 1, height: 1))
    }

    // MARK: Render-key fingerprint

    /// A stable fingerprint of the brushed content, folded into the centre-plate / destination-lens
    /// render keys so a brush change invalidates the cached render EXPLICITLY (the same covenant
    /// `dofApplied` follows) — even in the corner where a re-render happened to reuse a source identity.
    func fingerprint(into hasher: inout Hasher) {
        hasher.combine(strokes.count)
        for stroke in strokes {
            hasher.combine(stroke.radius)
            hasher.combine(stroke.points.count)
            for p in stroke.points { hasher.combine(p.x); hasher.combine(p.y) }
        }
    }

    var fingerprint: Int {
        var h = Hasher()
        fingerprint(into: &h)
        return h.finalize()
    }
}
