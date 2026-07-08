import SwiftUI

/// Maps view-space touch points to NORMALISED image space for the reusable person-brush gesture. The
/// displayed photo is aspect-FIT inside its container (letter-/pillar-boxed), so a raw view point must
/// be projected through the fitted image frame before it means anything in image coordinates. PURE
/// (no SwiftUI state) so the projection math is unit-tested — the visual feel of the brush is judged on
/// device, but "does a corner touch map to the right normalised point" is proven off-device.
struct PersonBrushCoordinateMap: Equatable {
    /// The photo's fitted frame inside the container (origin + size in view points).
    let imageFrameInView: CGRect

    /// The aspect-FIT frame of `imageSize` centred inside `bounds` — the same projection the loupe /
    /// centre plate use to letterbox a photo. Returns `.null` for a degenerate image or bounds.
    static func aspectFitFrame(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return .null
        }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        let x = bounds.minX + (bounds.width - w) / 2
        let y = bounds.minY + (bounds.height - h) / 2
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Project a view point to a normalised [0,1] top-left image point. nil when the point is outside
    /// the fitted image frame (a touch on the letterbox bars paints nothing). Points on the exact edge
    /// map to 0 or 1.
    func normalizedPoint(fromView p: CGPoint) -> CGPoint? {
        let f = imageFrameInView
        guard f.width > 0, f.height > 0,
              p.x >= f.minX, p.x <= f.maxX, p.y >= f.minY, p.y <= f.maxY else { return nil }
        return CGPoint(x: (p.x - f.minX) / f.width, y: (p.y - f.minY) / f.height)
    }
}

/// The REUSABLE "brush to indicate people" overlay — a translucent drag surface that paints a
/// `PersonBrushMask` over the displayed photo (Obscure Styles design spec section 4.1 DoF refine; the
/// removal tool reuses the same family). Its first consumer is depth-of-field: dragging over a person
/// marks them "keep sharp"; everything unbrushed melts (fail-closed), and a stroke over a stranger is
/// refused by the resolver (never kept). This view only CAPTURES strokes and draws them; the keep/reject
/// decision and re-render live in `PersonBrushResolver` / `LightTableSession`, so the gesture stays
/// generic.
///
/// DEVICE-TRUTH: the on-photo feel (stroke thickness, latency, how the mask reads over a real face) is
/// judged on the iPhone; the simulator can't segment a synthetic image. The projection math it relies on
/// (`PersonBrushCoordinateMap`) is unit-tested.
struct PersonBrushOverlay: View {
    /// The photo's pixel size — strokes are normalised against the fitted frame of this size.
    let imageSize: CGSize
    /// The brush radius as a fraction of the image's longest side (matches `PersonBrushMask.Stroke`).
    var radiusFraction: CGFloat = 0.06
    /// The current mask (seeded with the auto-kept dabs), painted as it grows. The parent owns it.
    @Binding var mask: PersonBrushMask
    /// Fired when a stroke finishes, so the host can resolve + re-render on stroke-end (not per sample).
    var onStrokeEnded: (PersonBrushMask) -> Void = { _ in }

    var body: some View {
        GeometryReader { geo in
            let map = PersonBrushCoordinateMap(
                imageFrameInView: PersonBrushCoordinateMap.aspectFitFrame(
                    imageSize: imageSize, in: CGRect(origin: .zero, size: geo.size)))
            ZStack {
                // The painted strokes, drawn as capsule chains over the photo. A soft blue tint reads as
                // "kept sharp" without obscuring the face beneath (this overlay never reveals or hides a
                // face — it only annotates the keep decision).
                Canvas { ctx, size in
                    guard let frame = map.imageFrameInView == .null ? nil : Optional(map.imageFrameInView)
                    else { return }
                    for stroke in mask.strokes where !stroke.points.isEmpty {
                        var path = Path()
                        let viewPoints = stroke.points.map { np in
                            CGPoint(x: frame.minX + np.x * frame.width,
                                    y: frame.minY + np.y * frame.height)
                        }
                        path.addLines(viewPoints)
                        let width = stroke.radius * max(frame.width, frame.height) * 2
                        ctx.stroke(path, with: .color(.accentColor.opacity(0.35)),
                                   style: StrokeStyle(lineWidth: max(width, 8), lineCap: .round, lineJoin: .round))
                        // A dab (single point) draws as a filled disc so a seed / tap is visible too.
                        if viewPoints.count == 1, let c = viewPoints.first {
                            let r = max(width, 8) / 2
                            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                                     with: .color(.accentColor.opacity(0.35)))
                        }
                    }
                }
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard let np = map.normalizedPoint(fromView: value.location) else { return }
                        // Start a fresh stroke on the first sample of a drag (the predicted start), then
                        // extend it. `startLocation` seeds the first point so a tap still paints a dab.
                        if !inStroke {
                            inStroke = true
                            mask.beginStroke(radius: radiusFraction)
                            if let sp = map.normalizedPoint(fromView: value.startLocation) {
                                mask.extend(to: sp, radius: radiusFraction)
                            }
                        }
                        mask.extend(to: np, radius: radiusFraction)
                    }
                    .onEnded { _ in
                        inStroke = false
                        onStrokeEnded(mask)
                    }
            )
        }
    }

    @State private var inStroke = false
}
