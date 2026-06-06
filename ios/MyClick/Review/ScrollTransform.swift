// MyClick/Review/ScrollTransform.swift
import CoreGraphics

/// The live geometry the `ZoomableImageView` (UIScrollView-backed) publishes back to SwiftUI so the
/// marker/handle overlay can stay glued to the photo at any zoom/pan (build 42).
///
/// The scroll view hosts a `UIImageView` whose `image` is the obscured card render. At
/// `zoomScale == 1` the image view aspect-fits the card; as the user pinches/pans, the scroll view
/// moves and scales it. We don't try to reconstruct that transform from scale + offset + insets in
/// SwiftUI — instead the coordinator converts the image view's `frame` into the CARD's coordinate
/// space and hands it over as `imageFrameInCard`, already folding in zoom, content offset, and the
/// centring insets. The overlay then maps image-pixel coordinates linearly into that frame.
///
/// `imageSize` is the obscured image's intrinsic PIXEL size (top-left origin). A pure, tested mapping
/// turns image-px points/rects into card-space points/rects and back, so the reverse-detect tap and
/// the manual-ellipse handles land on the correct pixel at any zoom/pan without a running view.
struct ScrollTransform: Equatable {
    /// The image view's frame in the CARD's coordinate space. Origin is the drawn image's top-left;
    /// width/height are the drawn (zoomed) image size. At fit it is the aspect-fit letterbox rect.
    var imageFrameInCard: CGRect
    /// The image's intrinsic pixel size (top-left origin), i.e. `item.original` dimensions.
    var imageSize: CGSize
    /// The scroll view's current zoom scale (1 == fit). Drives zoom-mode UI and counter-scaling.
    var zoomScale: CGFloat

    /// An identity transform for a card of `display` size showing an `imageSize` image at fit, used
    /// before the scroll view has reported (first frame). Aspect-fits the image, centred — exactly
    /// what the scroll view will publish at `zoomScale == 1`.
    static func fitted(imageSize: CGSize, in display: CGSize) -> ScrollTransform {
        ScrollTransform(imageFrameInCard: aspectFitRect(imageSize: imageSize, in: display),
                        imageSize: imageSize, zoomScale: 1)
    }
}

/// The aspect-fit rect of `imageSize` centred inside `display` (top-left origin). The drawn image at
/// fit; the scroll view reproduces this at `zoomScale == 1`.
func aspectFitRect(imageSize: CGSize, in display: CGSize) -> CGRect {
    guard imageSize.width > 0, imageSize.height > 0, display.width > 0, display.height > 0 else { return .zero }
    let scale = min(display.width / imageSize.width, display.height / imageSize.height)
    let w = imageSize.width * scale, h = imageSize.height * scale
    return CGRect(x: (display.width - w) / 2, y: (display.height - h) / 2, width: w, height: h)
}

/// Map a rect in IMAGE pixel coordinates (top-left origin) to a rect in CARD coordinates through the
/// published scroll transform. Linear: image-px (0,0)...(imageSize) maps onto `imageFrameInCard`.
/// Used to place every marker (detected outline, recognised ring, manual ellipse) and the handle row
/// over the photo at any zoom/pan. Pure + unit-tested.
func cardRect(fromImageRect r: CGRect, transform t: ScrollTransform) -> CGRect {
    guard t.imageSize.width > 0, t.imageSize.height > 0 else { return .zero }
    let sx = t.imageFrameInCard.width / t.imageSize.width
    let sy = t.imageFrameInCard.height / t.imageSize.height
    return CGRect(x: t.imageFrameInCard.minX + r.minX * sx,
                  y: t.imageFrameInCard.minY + r.minY * sy,
                  width: r.width * sx, height: r.height * sy)
}

// MARK: container-space mapping (build 45)
//
// The marker/handle layer now lives INSIDE the scroll view's zooming content (build 45): an
// annotation `UIView` is a sibling of the `UIImageView` inside one CONTAINER view, and the scroll view
// zooms the container. Because the container is what scales, markers drawn in CONTAINER coordinates
// scale WITH the photo natively — no transform-sync. The container is sized to the drawn-image rect at
// zoom 1 (the aspect-fit size), so a face's image-pixel rect maps into container coords with a SINGLE
// scale `containerSize / imagePixelSize` (no letterbox offset — the container IS the drawn image, with
// its own origin). These two pure helpers are the only coordinate maths the annotation layer needs;
// zoom/pan are handled by the scroll view scaling the container, not by these functions.

/// Map a rect in IMAGE pixel coordinates (top-left origin) to CONTAINER coordinates — the annotation
/// layer's own space, which is the drawn image at zoom 1. Linear single-scale: image-px
/// (0,0)...(imageSize) maps onto (0,0)...(containerSize). No letterbox offset because the container's
/// origin IS the image's top-left. The scroll view then scales the container by the live zoom, so the
/// rendered marker tracks the photo for free. Pure + unit-tested.
func containerRect(fromImageRect r: CGRect, imageSize: CGSize, containerSize: CGSize) -> CGRect {
    guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
    let sx = containerSize.width / imageSize.width
    let sy = containerSize.height / imageSize.height
    return CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy)
}

/// Map a point in CONTAINER coordinates (a tap hit-tested inside the annotation layer / image view)
/// back to IMAGE pixel coordinates — the inverse of `containerRect`. Used by tap-to-add
/// (reverse-detect) and the handle drags to find the pixel under the finger at any zoom/pan (the scroll
/// view already converts the screen touch into container space before this runs). Not clamped: a tap in
/// the letterbox margin yields an out-of-bounds image point the caller validates. Pure + unit-tested.
func imagePoint(fromContainerPoint p: CGPoint, imageSize: CGSize, containerSize: CGSize) -> CGPoint {
    guard containerSize.width > 0, containerSize.height > 0 else { return .zero }
    return CGPoint(x: p.x / containerSize.width * imageSize.width,
                   y: p.y / containerSize.height * imageSize.height)
}

/// True when `point` lies inside the OVAL inscribed in `rect` — the dashed manual-blur ellipse the user
/// actually sees, not its bounding box. The manual-blur hit test (select-tap claim, and the scroll
/// view's single-tap bail) must agree on the SAME shape, or a tap near the ellipse's curved corner can
/// be "on the ellipse" for one recogniser and "empty space" for the other — which is the select-then-
/// deselect flicker (issue #70, symptom 4). Standard normalised ellipse test:
/// `((x-cx)/rx)^2 + ((y-cy)/ry)^2 <= 1`. A degenerate (zero-extent) rect is never hit. Space-agnostic —
/// works in container OR image coordinates as long as `point` and `rect` share a space. Pure + testable.
func ellipseContains(_ point: CGPoint, in rect: CGRect) -> Bool {
    let rx = rect.width / 2, ry = rect.height / 2
    guard rx > 0, ry > 0 else { return false }
    let dx = (point.x - rect.midX) / rx
    let dy = (point.y - rect.midY) / ry
    return dx * dx + dy * dy <= 1
}

/// Map a rect in CONTAINER coordinates back to IMAGE pixel coordinates — the inverse of
/// `containerRect`. Used when a manual ellipse is dragged/resized in container space and its new
/// image-space rect is written back through `queue.updateManualFace`. Not clamped. Pure + unit-tested.
func imageRect(fromContainerRect r: CGRect, imageSize: CGSize, containerSize: CGSize) -> CGRect {
    guard containerSize.width > 0, containerSize.height > 0 else { return .zero }
    let sx = imageSize.width / containerSize.width
    let sy = imageSize.height / containerSize.height
    return CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy)
}

/// Map a point in CARD coordinates (a tap on the overlay) back to IMAGE pixel coordinates through the
/// published scroll transform — the inverse of `cardRect`. Used by tap-to-add (reverse-detect) to find
/// the pixel under the finger at any zoom/pan. Not clamped: a tap in the letterbox margin yields an
/// out-of-bounds image point the caller validates. Pure + unit-tested.
func imagePoint(fromCardPoint p: CGPoint, transform t: ScrollTransform) -> CGPoint {
    let f = t.imageFrameInCard
    guard f.width > 0, f.height > 0 else { return .zero }
    let nx = (p.x - f.minX) / f.width
    let ny = (p.y - f.minY) / f.height
    return CGPoint(x: nx * t.imageSize.width, y: ny * t.imageSize.height)
}

/// Map a rect in CARD coordinates back to IMAGE pixel coordinates — the inverse of `cardRect`. Used
/// when a manual ellipse is dragged/resized in card space and its new image-space rect is written
/// back through `queue.updateManualFace`. Not clamped to image bounds. Pure + unit-tested.
func imageRect(fromCardRect r: CGRect, transform t: ScrollTransform) -> CGRect {
    let f = t.imageFrameInCard
    guard f.width > 0, f.height > 0 else { return .zero }
    let sx = t.imageSize.width / f.width
    let sy = t.imageSize.height / f.height
    return CGRect(x: (r.minX - f.minX) * sx, y: (r.minY - f.minY) * sy,
                  width: r.width * sx, height: r.height * sy)
}
