// MyClick/Review/ManualFaceCapture.swift
import CoreGraphics
import RecognitionKit

/// Reverse-detection for the review screen: the human backstop for a face the capture pipeline
/// missed. Given a tap in IMAGE pixel coordinates and the in-memory original, runs a fail-closed
/// tier chain (design spec section 3) and returns a hidden, blur-only `ReviewFace` to add — a tap
/// ALWAYS results in something obscured.
///
/// Tiers:
///   1. **Detect.** Crop a region around the tap at full resolution and run the injected face
///      detector on the crop; if a face is found near the tap, map its box back to image coords.
///   2. **Segment.** Else run the injected body detector; if a body's head region contains the tap,
///      obscure that head region.
///   3. **Ellipse.** Else drop a default-sized ellipse centred on the tap.
///
/// Privacy: runs on the in-memory original only; NO embeddings are computed for manual faces — they
/// are blur-only (hiding, not recognising). Nothing is written to disk. Purely additive obscuring.
struct ManualFaceCapture {
    private let faceDetector: FaceDetecting
    private let bodyDetector: HumanBodyDetecting

    /// Crop side as a fraction of the image's MIN dimension (tier 1). A locally-large missed face is
    /// frequently detectable in such a crop. Tunable.
    static let defaultCropFraction: CGFloat = 0.25
    /// Default ellipse side as a fraction of the image's MIN dimension (tier 3). Tunable.
    static let defaultEllipseFraction: CGFloat = 0.12

    init(faceDetector: FaceDetecting = FaceDetector(),
         bodyDetector: HumanBodyDetecting = HumanBodyDetector()) {
        self.faceDetector = faceDetector
        self.bodyDetector = bodyDetector
    }

    // MARK: - Pure geometry (unit-tested)

    /// A square crop of side `fraction * min(imageDimension)` centred on `point`, clamped fully inside
    /// the image (shifted in-bounds at edges; side reduced to the image's min dimension if the fraction
    /// is oversize). Image pixel coords, top-left origin.
    static func cropRegion(around point: CGPoint, imageSize: CGSize, fraction: CGFloat) -> CGRect {
        let minDim = min(imageSize.width, imageSize.height)
        let side = min(max(1, minDim * fraction), minDim)
        var originX = point.x - side / 2
        var originY = point.y - side / 2
        // Shift the crop fully in-bounds (size preserved).
        originX = min(max(0, originX), imageSize.width - side)
        originY = min(max(0, originY), imageSize.height - side)
        return CGRect(x: originX, y: originY, width: side, height: side)
    }

    /// Translate a box found in crop-local coordinates back into full-image coordinates by adding the
    /// crop's origin.
    static func mapBoxBack(_ box: CGRect, cropOrigin: CGPoint) -> CGRect {
        box.offsetBy(dx: cropOrigin.x, dy: cropOrigin.y)
    }

    /// Default-sized ellipse rect centred on `point`, clamped fully inside the image.
    static func defaultEllipseRect(at point: CGPoint, imageSize: CGSize) -> CGRect {
        let minDim = min(imageSize.width, imageSize.height)
        let side = max(1, minDim * defaultEllipseFraction)
        let rect = CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
        return clamp(rect, into: imageSize)
    }

    /// Keep a rect fully inside the image bounds (shift in, size preserved when it fits).
    static func clamp(_ rect: CGRect, into imageSize: CGSize) -> CGRect {
        let w = min(rect.width, imageSize.width), h = min(rect.height, imageSize.height)
        let x = min(max(0, rect.minX), imageSize.width - w)
        let y = min(max(0, rect.minY), imageSize.height - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Tier chain

    /// The hidden, blur-only `ReviewFace` to add for a tap at `imagePoint` (image pixel coords).
    /// Fail-closed: always returns a face (tier 3 guarantees it).
    func face(atImagePoint imagePoint: CGPoint, in image: CGImage) -> ReviewFace {
        let imageSize = CGSize(width: image.width, height: image.height)

        // Tier 1 — detect in a full-res crop around the tap.
        if let detected = detectInCrop(at: imagePoint, in: image, imageSize: imageSize) {
            return .manual(rect: detected, shape: .rect)
        }

        // Tier 2 — a body whose head region contains the tap.
        if let head = headRegion(containing: imagePoint, in: image, imageSize: imageSize) {
            return .manual(rect: ManualFaceCapture.clamp(head, into: imageSize), shape: .rect)
        }

        // Tier 3 — default ellipse on the tap (always succeeds).
        return .manual(rect: ManualFaceCapture.defaultEllipseRect(at: imagePoint, imageSize: imageSize),
                       shape: .ellipse)
    }

    /// Tier 1: crop around the tap, detect, and return the image-coord box of the face NEAREST the tap
    /// whose box actually contains/sits near the tap. Nil on throw, no faces, or none near the tap
    /// (fail-closed -> caller falls to the next tier).
    private func detectInCrop(at imagePoint: CGPoint, in image: CGImage, imageSize: CGSize) -> CGRect? {
        let crop = ManualFaceCapture.cropRegion(around: imagePoint, imageSize: imageSize,
                                                fraction: ManualFaceCapture.defaultCropFraction)
        guard let cropped = image.cropping(to: crop.integral) else { return nil }
        let boxes: [FaceBox]
        do { boxes = try faceDetector.detectFaces(in: cropped) } catch { return nil }
        guard !boxes.isEmpty else { return nil }

        // Map every box back to image coords; keep those that contain the tap, else the nearest whose
        // centre is within the box's own radius of the tap. "Near" avoids grabbing a face on the far
        // side of the crop when the user tapped an undetected one beside it.
        let mapped = boxes.map { ManualFaceCapture.mapBoxBack($0.rect, cropOrigin: crop.origin) }
        if let hit = mapped.first(where: { $0.contains(imagePoint) }) {
            return ManualFaceCapture.clamp(hit, into: imageSize)
        }
        let near = mapped
            .map { (rect: $0, d: distance(from: imagePoint, to: CGPoint(x: $0.midX, y: $0.midY))) }
            .filter { $0.d <= max($0.rect.width, $0.rect.height) }   // within a box-size of the tap
            .min(by: { $0.d < $1.d })?.rect
        return near.map { ManualFaceCapture.clamp($0, into: imageSize) }
    }

    /// Tier 2: a detected body whose derived head region contains the tap -> that head region.
    private func headRegion(containing imagePoint: CGPoint, in image: CGImage, imageSize: CGSize) -> CGRect? {
        let bodies = bodyDetector.detectBodies(in: image)
        let heads = bodies.map { HeadFallback.headRegion(forBody: $0) }
        // A head region that contains the tap. No "nearest head" fallback: if no head box contains
        // the tap we fail closed to the next tier (the ellipse), which is the correct conservative
        // behaviour for a missed face.
        if let hit = heads.first(where: { $0.contains(imagePoint) }) { return hit }
        return nil
    }

    private func distance(from a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = a.x - b.x, dy = a.y - b.y
        return (dx * dx + dy * dy).squareRoot()
    }
}
