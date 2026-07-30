import SwiftUI

/// Maps view-space touch points to NORMALISED image space for the reusable person-brush gesture, FOLDING
/// IN THE LOUPE'S LIVE ZOOM + PAN so a stroke lands on the correct pixels even when the user has zoomed in
/// to brush one specific person. The photo is aspect-FIT inside the aperture at fit (letter-/pillar-boxed),
/// then transformed by `scaleEffect(zoom, anchor:).offset(pan)` — exactly the transform the loupe applies to
/// the picture (`LightTableInspectEditor.centreFrame`). A raw aperture-local touch is therefore inverted
/// through pan, then the anchored zoom, then the fit frame, before it means anything in image coordinates.
/// PURE (no SwiftUI state) so the projection math is unit-tested at zoom=1 AND at a zoomed+panned transform —
/// the visual feel of the brush is judged on device, but "does a touch map to the right normalised point
/// under zoom/pan" is proven off-device.
struct PersonBrushCoordinateMap: Equatable {
    /// The photo's aspect-FIT frame inside the aperture AT FIT (zoom 1, pan 0), in aperture-local view points.
    let fitFrame: CGRect
    /// The aperture the photo zooms within, in view points (the loupe's picture window). The zoom anchor is a
    /// unit fraction of THIS box, matching `scaleEffect(zoom, anchor:)` on the aperture-sized content.
    let aperture: CGSize
    /// The live photo zoom (1 == fit). A pinch drives it; strokes scale with it.
    let zoom: CGFloat
    /// The pan translation applied AFTER the zoom, in aperture points (zero at fit).
    let pan: CGSize
    /// The pinch anchor the zoom scales around, as a unit point (0...1) of the aperture — the SAME
    /// `pinchAnchor` the loupe feeds `scaleEffect(anchor:)`.
    let anchor: CGPoint

    /// Fit-only convenience (zoom 1, no pan, centre anchor) — the aperture equals the fit frame's box, so a
    /// touch maps straight through the fit frame. Keeps the pure-fit call sites + tests terse.
    init(fitFrame: CGRect, aperture: CGSize? = nil, zoom: CGFloat = 1,
         pan: CGSize = .zero, anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        self.fitFrame = fitFrame
        self.aperture = aperture ?? fitFrame.size
        self.zoom = zoom
        self.pan = pan
        self.anchor = anchor
    }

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

    /// The pinch anchor as an aperture-local POINT (unit fraction × aperture size).
    private var anchorPoint: CGPoint {
        CGPoint(x: anchor.x * aperture.width, y: anchor.y * aperture.height)
    }

    /// Project an aperture-local view point to a normalised [0,1] top-left image point, INVERTING the live
    /// transform: undo the pan, undo the anchored zoom, then read it against the fit frame. nil when the point
    /// falls outside the (zoomed/panned) photo — a touch on the letterbox bars paints nothing. Points on the
    /// exact edge map to 0 or 1.
    func normalizedPoint(fromView p: CGPoint) -> CGPoint? {
        let f = fitFrame
        guard f.width > 0, f.height > 0 else { return nil }
        let a = anchorPoint
        let z = max(zoom, 0.0001)
        // Undo the offset, then the scaleEffect around the anchor, landing back in fit-frame (aperture) space.
        let unpanned = CGPoint(x: p.x - pan.width, y: p.y - pan.height)
        let q = CGPoint(x: a.x + (unpanned.x - a.x) / z, y: a.y + (unpanned.y - a.y) / z)
        guard q.x >= f.minX, q.x <= f.maxX, q.y >= f.minY, q.y <= f.maxY else { return nil }
        return CGPoint(x: (q.x - f.minX) / f.width, y: (q.y - f.minY) / f.height)
    }

    /// The FORWARD transform: a normalised [0,1] image point to its aperture-local view point under the live
    /// zoom/pan (fit frame → anchored scale → pan). Used to DRAW the painted strokes so they sit on the zoomed
    /// photo exactly where the finger painted.
    func viewPoint(fromNormalized np: CGPoint) -> CGPoint {
        let f = fitFrame
        let q = CGPoint(x: f.minX + np.x * f.width, y: f.minY + np.y * f.height)
        let a = anchorPoint
        let scaled = CGPoint(x: a.x + (q.x - a.x) * zoom, y: a.y + (q.y - a.y) * zoom)
        return CGPoint(x: scaled.x + pan.width, y: scaled.y + pan.height)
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
    /// The DEFAULT brush radius as a fraction of the image's longest side (item 4). Was 0.06 — far too thick
    /// (~12% of the long edge drawn), so a stroke aimed at one person smeared over neighbours. A finer default
    /// gives control; the user can still widen it with the in-brush size control (`LightTableSession.
    /// brushRadiusFraction`, clamped to `minRadiusFraction…maxRadiusFraction`).
    static let defaultRadiusFraction: CGFloat = 0.025
    static let minRadiusFraction: CGFloat = 0.01
    static let maxRadiusFraction: CGFloat = 0.08
    /// The same two bounds as the `Double` range a size control offers, so the slider in the toolbar's brush
    /// panel and the clamp in `LightTableSession` can never drift apart (a slider whose ends the session
    /// clamped away reads on device as a control that stops responding near its extremes).
    static let radiusFractionBounds: ClosedRange<Double>
        = Double(minRadiusFraction)...Double(maxRadiusFraction)

    /// The photo's pixel size — strokes are normalised against the fitted frame of this size.
    let imageSize: CGSize
    /// The brush radius as a fraction of the image's longest side (matches `PersonBrushMask.Stroke`). Defaults
    /// to the finer `defaultRadiusFraction`; the host passes the user-adjustable size from the session.
    var radiusFraction: CGFloat = PersonBrushOverlay.defaultRadiusFraction
    /// The loupe's live photo zoom (1 == fit). Folded into the coordinate map so a stroke lands on the
    /// right pixels when zoomed in to brush one person; the drawn strokes scale with it.
    var zoom: CGFloat = 1
    /// The loupe's live pan (aperture points, zero at fit) — folded into the map alongside `zoom`.
    var pan: CGSize = .zero
    /// The pinch anchor (unit 0...1 of the aperture) the zoom scales around — the SAME anchor the loupe
    /// feeds `scaleEffect(anchor:)`.
    var anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)
    /// When true, map touches with the strip's fit-or-fill projection (`StripFaceProjection`) instead of the
    /// loupe's always-aspect-fit. Required on the filmstrip centre plate (build 1570 / #676) — portrait photos
    /// are centre-cropped on the strip, so a fit-only map paints in the wrong place.
    var useStripProjection: Bool = false
    /// The current mask (seeded with the auto-kept dabs), painted as it grows. The parent owns it.
    @Binding var mask: PersonBrushMask
    /// Fired when a stroke finishes, so the host can resolve + re-render on stroke-end (not per sample).
    var onStrokeEnded: (PersonBrushMask) -> Void = { _ in }

    var body: some View {
        GeometryReader { geo in
            // The overlay COVERS THE WHOLE APERTURE (geo.size), so a touch lands anywhere the zoomed photo can
            // reach — not only over the fit rect. The map letterboxes (loupe) OR fit-or-fills (strip) `imageSize`
            // inside this aperture, then folds in the live zoom/pan so the projection matches the photo.
            let picture = CGRect(origin: .zero, size: geo.size)
            let fitFrame = useStripProjection
                ? StripFaceProjection.photoFrame(imageSize: imageSize, picture: geo.size)
                : PersonBrushCoordinateMap.aspectFitFrame(imageSize: imageSize, in: picture)
            let map = PersonBrushCoordinateMap(
                fitFrame: fitFrame,
                aperture: geo.size, zoom: zoom, pan: pan, anchor: anchor)
            ZStack {
                // The painted strokes, drawn as capsule chains over the photo. A soft blue tint reads as
                // "kept sharp" without obscuring the face beneath (this overlay never reveals or hides a
                // face — it only annotates the keep decision). Each normalised stroke point is pushed through
                // the FORWARD transform so it draws on the zoomed/panned photo where the finger painted.
                Canvas { ctx, size in
                    guard !map.fitFrame.isNull, map.fitFrame.width > 0, map.fitFrame.height > 0 else { return }
                    for stroke in mask.strokes where !stroke.points.isEmpty {
                        var path = Path()
                        let viewPoints = stroke.points.map { map.viewPoint(fromNormalized: $0) }
                        path.addLines(viewPoints)
                        // The fit-space width, scaled by the live zoom so the stroke tracks the magnified photo.
                        let width = stroke.radius * max(map.fitFrame.width, map.fitFrame.height) * 2 * max(zoom, 0.0001)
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
            // HIGH-PRIORITY so the brush WINS the one-finger drag over the loupe's own pan/slide gesture — the
            // blocking "photo scrolls instead of painting" bug. Belt-and-braces: the loupe ALSO suspends its
            // one-finger drag while a brush is armed (see `LightTableInspectEditor.dragAndPinchGesture`), so the
            // stroke is never starved. Two-finger pinch (a `MagnifyGesture`, not this drag) stays alive.
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard let np = map.normalizedPoint(fromView: value.location) else { return }
                        // Start a fresh stroke on the first sample of a drag (the predicted start), then
                        // extend it. `startLocation` seeds the first point so a tap still paints a dab.
                        if !inStroke {
                            inStroke = true
                            // Build 1568 F6 / 1570 F7: prove the brush overlay claimed this drag
                            // (loupe fit-zoom or filmstrip centre plate).
                            BrushGestureDiag.log(useStripProjection
                                ? "strip-drag.brush claimed=true"
                                : "fit-drag.brush claimed=true")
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
