// MyClick/Review/MarkerAnnotationView.swift
import UIKit
import CoreGraphics

/// A render of one face marker the annotation layer draws. A flat value the SwiftUI side hands down
/// (from `ReviewFace`), decoupled from the SwiftUI model type so the UIKit layer owns nothing but
/// geometry + identity. `imageRect` is in IMAGE pixel coordinates (top-left origin); the annotation
/// view projects it into its own CONTAINER space with a single scale.
struct MarkerSpec: Equatable {
    let id: UUID
    let imageRect: CGRect       // image pixel coords, top-left origin
    let isManual: Bool          // manual ellipse (interactive) vs detected outline (display-only)
    let isHidden: Bool          // detected: obscured (white) vs kept (green); manual is always hidden
    /// The caption to draw under this face (issue #3). NON-EMPTY only for a RECOGNISED person (a kept,
    /// detected face with a matched name). Strangers / obscured faces / manual blurs pass "" and get NO
    /// caption — a caption is a positive signal of a known person, never a label on an obscured face.
    /// Mirrors the live viewfinder caption so the two surfaces read as one experience.
    let caption: String
}

/// What the annotation layer reports back to SwiftUI (which owns the `ReviewQueue` model). The UIKit
/// layer raises ONLY the interactions that originate ON a marker — selecting a manual ellipse and
/// moving/resizing/deleting it — since those hit-test on the marker shapes themselves. Empty-image taps
/// (add), deselect, and detected-marker toggles fall THROUGH the annotation view to the scroll view's
/// own single-tap recogniser (routed in `ZoomableImageView.Coordinator.handleSingleTap`), so they are
/// not part of this protocol. The SwiftUI side drives `ReviewQueue.select` / `updateManualFace` /
/// `removeFace`, then passes the refreshed faces + selection back IN, and the annotation view re-renders.
protocol MarkerAnnotationDelegate: AnyObject {
    /// A tap landed on a MANUAL ellipse -> select it (reveal its handle toolbar).
    func annotationDidTapManual(id: UUID)
    /// A manual ellipse was moved/resized (live, on drag end) -> write the new IMAGE-pixel rect back.
    func annotationDidUpdateManual(id: UUID, imageRect: CGRect)
    /// The selected manual ellipse's delete handle was tapped -> remove it.
    func annotationDidRemoveManual(id: UUID)
}

/// The UIKit annotation layer (build 45). It lives INSIDE the scroll view's zooming CONTAINER (a
/// sibling of the `UIImageView`, same bounds), so when the scroll view zooms the container the markers
/// scale WITH the photo natively — the whole class of overlay-sync bugs (markers lagging the zoom,
/// taps landing offset, a created blur appearing up-and-right of the finger, handles ballooning at 3x)
/// is gone because there is no SwiftUI overlay chasing a UIKit transform any more.
///
/// COORDINATE SPACE. The view's bounds ARE the drawn image at zoom 1 (the aspect-fit size). A face's
/// image-pixel rect maps in with a single scale via `containerRect(fromImageRect:)`; a tap inside the
/// view maps back via `imagePoint(fromContainerPoint:)`. Zoom/pan never enter these — the scroll view
/// scales the container.
///
/// COUNTER-SCALING. Marker POSITIONS scale with the image (correct — a marker must track its face). But
/// the dashed-ellipse STROKE WIDTH and the interactive HANDLE buttons must stay a CONSTANT SCREEN size.
/// `applyZoom(_:)` (called from `scrollViewDidZoom`) divides the stroke width and each handle's
/// `transform` by the live zoom, so they hold their on-screen size at any zoom while their positions
/// still ride the photo.
final class MarkerAnnotationView: UIView {

    weak var delegate: MarkerAnnotationDelegate?

    /// The scroll view's own pan recogniser, handed in by the representable. Now that handles stay live
    /// while zoomed (issue #70, symptom 1), a handle MOVE/RESIZE drag would otherwise race the scroll
    /// view's pan (which is enabled past fit). We make the scroll pan `require(toFail:)` each handle pan,
    /// so a drag that starts on a handle reliably edits the ellipse instead of panning the photo; a drag
    /// that starts anywhere else still pans normally. (At fit the scroll pan is disabled, so this only
    /// matters while zoomed.)
    weak var scrollPanToYield: UIPanGestureRecognizer?

    /// The image's intrinsic pixel size (top-left origin). Set once per card; drives all image<->container
    /// mapping. The view's own `bounds.size` is the container size (the drawn image at zoom 1).
    var imageSize: CGSize = .zero { didSet { setNeedsLayout() } }

    /// The markers to draw, handed down from SwiftUI on every faces/selection change.
    private(set) var markers: [MarkerSpec] = []
    /// The currently selected MANUAL ellipse id (its handle toolbar shows). nil == none selected.
    private(set) var selectedId: UUID?
    /// The live zoom scale, mirrored from the scroll view so stroke + handles counter-scale.
    private var zoomScale: CGFloat = 1

    // Handle sizing / placement — constant SCREEN points at any zoom (counter-scaled in layout).
    static let handleSize: CGFloat = 32
    static let handleRowGap: CGFloat = 10
    static let handleBottomGap: CGFloat = 10
    static let minSide: CGFloat = 24            // floor (image px) so a manual ellipse can't shrink to nothing

    /// Per-marker drawn layers (ellipse stroke for manual, rect stroke for detected), keyed by face id.
    private var markerLayers: [UUID: CAShapeLayer] = [:]
    /// Per-marker caption pills (issue #3), keyed by face id. Present ONLY for a marker whose `caption`
    /// is non-empty (a recognised person). Display-only, never interactive — they sit below the face and
    /// counter-scale like the stroke so they hold a constant screen size at any zoom. Mirrors the live
    /// viewfinder caption (white text on a dark capsule, small semibold; issue #135, no coral).
    private var captionViews: [UUID: CaptionPill] = [:]
    /// The three handle buttons for the selected manual ellipse (move / resize / delete). Recreated when
    /// the selection changes; empty when nothing is selected.
    private var handleViews: [HandleKind: UIView] = [:]

    /// Vertical gap (constant SCREEN points) between a face's bottom edge and its caption pill, matching
    /// the viewfinder's `r.maxY + 12` offset.
    static let captionGap: CGFloat = 12

    private enum HandleKind { case move, resize, delete }

    // Live drag deltas applied on TOP of the selected marker's projected rect while a handle is dragged,
    // so the ellipse tracks the finger without re-reading the model mid-gesture. In CONTAINER points.
    private var liveMoveBy: CGSize = .zero
    private var liveResizeBy: CGSize = .zero
    /// True while a handle drag is in flight, so layout reads the live deltas.
    private var dragging = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true
        // The annotation layer must NOT clip its handle toolbar (which can sit just below the ellipse,
        // possibly past the image bottom edge) and must let touches outside the image bounds reach the
        // scroll view. clipsToBounds stays false; hitTest below scopes interaction to the marker shapes.
        clipsToBounds = false
    }

    required init?(coder: NSCoder) { assertionFailure("init(coder:) is not supported"); return nil }

    // MARK: data in (from SwiftUI)

    /// Re-render the markers + selection. Called from the representable's `update` whenever the SwiftUI
    /// faces array or selection changes. Idempotent: a no-op when nothing changed.
    func apply(markers: [MarkerSpec], selectedId: UUID?) {
        let changed = markers != self.markers || selectedId != self.selectedId
        self.markers = markers
        self.selectedId = selectedId
        if changed {
            rebuildLayers()
            setNeedsLayout()
        }
    }

    /// Mirror the scroll view's live zoom so the stroke width + handles counter-scale to a constant
    /// screen size. Called from `scrollViewDidZoom`. Marker POSITIONS scale with the container for free;
    /// only the constant-screen-size overlay bits (stroke, handle glyphs, caption pills) and the
    /// zoom-dependent SPACING of the handle row are recomputed here.
    func applyZoom(_ scale: CGFloat) {
        guard scale != zoomScale else { return }
        zoomScale = max(0.0001, scale)
        applyCounterScale()
        // The caption pill's gap below its face is held in constant SCREEN points (a `* 1/zoom` term in
        // positionCaptions), so its container-space centre depends on the live zoom. Re-position the
        // captions when the zoom changes so that gap stays constant as you pinch.
        if !captionViews.isEmpty { positionCaptions() }
        // The handle-row SPACING is zoom-dependent now (issue #70, symptom 3): its centres are placed
        // with `1/zoom`-divided gaps so the on-screen spacing holds constant as you pinch. Re-run on every
        // zoom change so the toolbar doesn't spread apart at high zoom.
        positionHandles()
    }

    // MARK: rendering

    /// (Re)create the per-marker shape layers and the handle buttons for the current selection. Layout
    /// then positions them. Kept separate from `layoutSubviews` so a pure pan/zoom (no faces/selection
    /// change) only re-positions, never re-allocates.
    private func rebuildLayers() {
        // Drop layers for faces that no longer exist.
        let liveIds = Set(markers.map { $0.id })
        for (id, layer) in markerLayers where !liveIds.contains(id) {
            layer.removeFromSuperlayer()
            markerLayers.removeValue(forKey: id)
        }
        // Ensure a layer per marker.
        for m in markers {
            let layer = markerLayers[m.id] ?? {
                let l = CAShapeLayer()
                l.fillColor = UIColor.clear.cgColor
                l.lineCap = .round
                self.layer.addSublayer(l)
                markerLayers[m.id] = l
                return l
            }()
            // Style per source: manual -> dashed white ellipse; detected -> solid rect (green kept /
            // white obscured). The selected manual ellipse is brighter + slightly heavier.
            if m.isManual {
                let selected = (m.id == selectedId)
                layer.strokeColor = UIColor.white.withAlphaComponent(selected ? 1.0 : 0.85).cgColor
                layer.lineDashPattern = [6, 4]
            } else {
                layer.strokeColor = (m.isHidden ? UIColor.white.withAlphaComponent(0.7) : UIColor.green).cgColor
                layer.lineDashPattern = nil
            }
        }

        // Caption pills (issue #3): a pill exists ONLY for a marker with a non-empty caption (a
        // recognised person). Drop pills whose marker is gone OR no longer captioned; create/refresh the
        // rest. Display-only — added with `isUserInteractionEnabled = false` so they never affect hit-
        // testing (a caption must not swallow a tap meant for the face/letterbox below it).
        let captionedIds = Set(markers.filter { !$0.caption.isEmpty }.map { $0.id })
        for (id, pill) in captionViews where !captionedIds.contains(id) {
            pill.removeFromSuperview()
            captionViews.removeValue(forKey: id)
        }
        for m in markers where !m.caption.isEmpty {
            let pill = captionViews[m.id] ?? {
                let p = CaptionPill()
                addSubview(p)
                captionViews[m.id] = p
                return p
            }()
            pill.setText(m.caption)
        }

        // Handle toolbar: rebuild only when the selected manual face is present.
        rebuildHandles()
    }

    private func rebuildHandles() {
        // Remove existing handle buttons.
        for (_, v) in handleViews { v.removeFromSuperview() }
        handleViews.removeAll()
        guard let sel = selectedId, markers.contains(where: { $0.id == sel && $0.isManual }) else { return }
        handleViews[.move] = makeHandle("arrow.up.and.down.and.arrow.left.and.right")
        handleViews[.resize] = makeHandle("arrow.up.left.and.arrow.down.right")
        handleViews[.delete] = makeHandle("trash")

        // Move handle: pan to reposition.
        let movePan = UIPanGestureRecognizer(target: self, action: #selector(handleMovePan(_:)))
        handleViews[.move]?.addGestureRecognizer(movePan)
        // Resize handle: pan to resize.
        let resizePan = UIPanGestureRecognizer(target: self, action: #selector(handleResizePan(_:)))
        handleViews[.resize]?.addGestureRecognizer(resizePan)
        // Delete handle: tap to remove.
        let deleteTap = UITapGestureRecognizer(target: self, action: #selector(handleDeleteTap(_:)))
        handleViews[.delete]?.addGestureRecognizer(deleteTap)
        // The scroll view's pan must YIELD to a handle drag while zoomed (issue #70, symptom 1) so a
        // move/resize that starts on a handle edits the ellipse rather than panning the photo. Re-applied
        // on every selection rebuild because the handle recognisers are recreated here each time.
        scrollPanToYield?.require(toFail: movePan)
        scrollPanToYield?.require(toFail: resizePan)
    }

    private func makeHandle(_ symbol: String) -> UIView {
        let circle = UIView()
        // No coral anywhere (issue #135): the manual-ellipse handle is a white circle with a black glyph,
        // inverting the old coral-circle / white-glyph treatment so the glyph stays legible on white.
        circle.backgroundColor = .white
        circle.layer.cornerRadius = Self.handleSize / 2
        circle.frame = CGRect(x: 0, y: 0, width: Self.handleSize, height: Self.handleSize)
        circle.isUserInteractionEnabled = true
        let glyph = UIImageView(image: UIImage(systemName: symbol,
                                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)))
        glyph.tintColor = .black
        glyph.contentMode = .center
        glyph.frame = circle.bounds
        glyph.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        circle.addSubview(glyph)
        addSubview(circle)
        return circle
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        positionMarkers()
        applyCounterScale()
    }

    /// The selected manual marker's CONTAINER-space rect, folding in any live drag delta. Other markers
    /// have no drag, so this returns the plain projected rect for them.
    private func projectedRect(for m: MarkerSpec) -> CGRect {
        let base = containerRect(fromImageRect: m.imageRect, imageSize: imageSize, containerSize: bounds.size)
        guard dragging, m.id == selectedId, m.isManual else { return base }
        let minSideC = Self.minSide * (bounds.height > 0 && imageSize.height > 0 ? bounds.height / imageSize.height : 1)
        let w = max(minSideC, base.width + liveResizeBy.width)
        let h = max(minSideC, base.height + liveResizeBy.height)
        return CGRect(x: base.minX + liveMoveBy.width, y: base.minY + liveMoveBy.height, width: w, height: h)
    }

    /// Position every marker's shape layer (CALayer geometry has no implicit animation we want here, so
    /// wrap in a no-action transaction) and lay the handle toolbar below the selected ellipse.
    private func positionMarkers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for m in markers {
            guard let layer = markerLayers[m.id] else { continue }
            let r = projectedRect(for: m)
            layer.frame = r
            let local = CGRect(origin: .zero, size: r.size)
            layer.path = m.isManual
                ? UIBezierPath(ovalIn: local).cgPath
                : UIBezierPath(roundedRect: local, cornerRadius: 6).cgPath
        }
        CATransaction.commit()

        positionCaptions()
        positionHandles()
    }

    /// Lay the three-handle toolbar below the selected ellipse so it holds a CONSTANT ON-SCREEN size AND
    /// spacing at any zoom (issue #70, symptom 3). The glyphs counter-scale (`applyCounterScale`), but
    /// their CENTRES are placed in CONTAINER space and the container is then scaled by the live zoom — so
    /// a centre-to-centre gap laid out as `handleSize + gap` container points appears `(handleSize + gap)
    /// * zoom` on screen and the row SPREADS as you pinch in. To hold the on-screen gap constant we feed
    /// `manualHandleRow` the sizing/spacing/bottom-gap terms DIVIDED by the live zoom, so their
    /// container-space footprint shrinks exactly as much as the container will scale it back up. Run from
    /// `positionMarkers` (layout) AND `applyZoom` (pinch), since the spacing now depends on the zoom.
    ///
    /// NOTE: `viewport` (the on-screen clamp that keeps the row from running off the edge) stays in
    /// container space (`bounds.size`); its near-edge behaviour while zoomed-and-panned is a refinement
    /// that wants device validation, but the dominant defect — the row spreading apart with zoom — is
    /// resolved by the zoom-divided spacing here.
    private func positionHandles() {
        guard let sel = selectedId, let selMarker = markers.first(where: { $0.id == sel && $0.isManual }) else { return }
        let inv = 1 / zoomScale
        let r = projectedRect(for: selMarker)
        let centres = manualHandleRow(rect: r,
                                      handleSize: Self.handleSize * inv,
                                      gap: Self.handleRowGap * inv,
                                      bottomGap: Self.handleBottomGap * inv,
                                      viewport: bounds.size)
        handleViews[.move]?.center = centres.move
        handleViews[.resize]?.center = centres.resize
        handleViews[.delete]?.center = centres.delete
    }

    /// Place each caption pill centred just below its face (issue #3), mirroring the viewfinder's
    /// "name below the box" placement. Each pill is sized to its text in constant SCREEN points and is
    /// counter-scaled about its centre in `applyCounterScale`; the `captionGap` below the face's bottom
    /// edge is therefore divided by the live zoom so the on-screen gap stays constant as you pinch. Run
    /// from both `positionMarkers` (layout) and `applyZoom` (pinch), since the gap term depends on zoom.
    private func positionCaptions() {
        guard !captionViews.isEmpty else { return }
        let inv = 1 / zoomScale
        for m in markers where !m.caption.isEmpty {
            guard let pill = captionViews[m.id] else { continue }
            let r = projectedRect(for: m)
            pill.sizeToFitText()
            // Setting `center` sets the layer position; the counter-scale transform is applied about it,
            // so the pill shrinks/grows toward this point and the gap reads constant on screen.
            pill.center = CGPoint(x: r.midX, y: r.maxY + (Self.captionGap + pill.bounds.height / 2) * inv)
        }
    }

    /// Counter-scale the dashed-ellipse stroke + the handle buttons by `1/zoomScale` so they stay a
    /// constant SCREEN size while their POSITIONS still ride the zoomed photo. The detected rect strokes
    /// are counter-scaled too so they don't fatten at zoom.
    private func applyCounterScale() {
        let inv = 1 / zoomScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, layer) in markerLayers {
            let manual = markers.first(where: { $0.id == id })?.isManual ?? false
            let selected = (id == selectedId)
            let base: CGFloat = manual ? (selected ? 2.5 : 2) : 2
            layer.lineWidth = base * inv
            if manual { layer.lineDashPattern = [NSNumber(value: 6 * Double(inv)), NSNumber(value: 4 * Double(inv))] }
        }
        CATransaction.commit()
        let t = CGAffineTransform(scaleX: inv, y: inv)
        for (_, v) in handleViews { v.transform = t }
        // Caption pills hold a constant SCREEN size too (issue #3) — counter-scale about their centre,
        // which `positionMarkers` already placed accounting for this transform.
        for (_, p) in captionViews { p.transform = t }
    }

    // MARK: hit testing

    /// True when `point` (in THIS view's coordinate space) lands inside one of the selected ellipse's
    /// handle buttons. The scroll view's single-tap uses this as a belt-and-braces guard (issue #70,
    /// symptom 2): even if the interaction flags ever change again, a tap on the delete handle must never
    /// fall through and be read as "add a new blur". A handle's on-screen frame already folds in the
    /// counter-scale `transform`, so `frame.contains` is the correct screen-space test.
    func pointHitsHandle(_ point: CGPoint) -> Bool {
        for (_, v) in handleViews where v.frame.contains(point) { return true }
        return false
    }

    /// Only the marker SHAPES and the selected handles are interactive — everything else falls THROUGH
    /// to the scroll view so an empty-area touch reaches the native pinch/pan. A handle button always
    /// wins; a manual ellipse's drawn OVAL is a target for select; a detected marker is a target for
    /// toggle. The scroll view's own single-tap recogniser handles empty-area + letterbox taps (add /
    /// deselect), so this view returns nil there.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Handles first (only present when something is selected). Their frames are in this view's space.
        for (_, v) in handleViews {
            let p = convert(point, to: v)
            if v.bounds.contains(p) { return v }
        }
        // A manual ellipse's drawn OVAL is interactive (tap-to-select). We test the inscribed ellipse,
        // NOT the bounding rect (issue #70, symptom 4): the scroll view's single-tap bail tests the same
        // oval, so the two recognisers agree on exactly which taps count as "on the ellipse" — a tap near
        // the dashed curve's corner can no longer be a select for one recogniser and empty space for the
        // other, which was the select-then-deselect flicker. Detected markers are NOT hit-tested here so
        // their taps fall through to the scroll view's tap recogniser -> toggle via image-pixel hit-test.
        for m in markers where m.isManual {
            if ellipseContains(point, in: projectedRect(for: m)) {
                // Claim the touch: return self so the dedicated select recogniser on this view
                // (`handleSelectTap`) fires and selects this ellipse. The scroll view's own single-tap
                // also receives the touch (recognisers on a superview get subview touches), but its
                // handler bails when a manual ellipse is under the finger, so only the select runs.
                return self
            }
        }
        return nil   // empty space / detected markers -> fall through to the scroll view
    }

    // MARK: gestures (manual ellipse select + handle drags)

    /// A tap that hit-tested onto this view (a manual ellipse). Resolve which ellipse and select it. A
    /// dedicated recogniser is added by the representable; this is its action.
    @objc func handleSelectTap(_ gr: UITapGestureRecognizer) {
        let p = gr.location(in: self)
        // Topmost manual ellipse whose drawn OVAL is under the tap wins (issue #70, symptom 4): the oval,
        // not the bounding rect, matches what `hitTest` claimed and what the scroll view's single-tap
        // bail tests, so select / bail / deselect can never disagree on a corner tap.
        if let m = markers.reversed().first(where: { $0.isManual && ellipseContains(p, in: projectedRect(for: $0)) }) {
            delegate?.annotationDidTapManual(id: m.id)
        }
    }

    @objc private func handleMovePan(_ gr: UIPanGestureRecognizer) {
        let t = gr.translation(in: self)   // container points (already in zoomed content space)
        switch gr.state {
        case .began, .changed:
            dragging = true
            liveMoveBy = CGSize(width: t.x, height: t.y)
            positionMarkers()
        case .ended:
            commitSelectedManual()
        case .cancelled, .failed:
            dragging = false; liveMoveBy = .zero; liveResizeBy = .zero
            setNeedsLayout()
        default: break
        }
    }

    @objc private func handleResizePan(_ gr: UIPanGestureRecognizer) {
        let t = gr.translation(in: self)
        switch gr.state {
        case .began, .changed:
            dragging = true
            liveResizeBy = CGSize(width: t.x, height: t.y)
            positionMarkers()
        case .ended:
            commitSelectedManual()
        case .cancelled, .failed:
            dragging = false; liveMoveBy = .zero; liveResizeBy = .zero
            setNeedsLayout()
        default: break
        }
    }

    @objc private func handleDeleteTap(_ gr: UITapGestureRecognizer) {
        guard let sel = selectedId else { return }
        delegate?.annotationDidRemoveManual(id: sel)
    }

    /// Convert the live-dragged container rect of the selected manual ellipse back to image pixels and
    /// report it up; then zero the live deltas (the SwiftUI model write flows back in as a fresh marker).
    private func commitSelectedManual() {
        defer { dragging = false; liveMoveBy = .zero; liveResizeBy = .zero }
        guard let sel = selectedId, let m = markers.first(where: { $0.id == sel && $0.isManual }) else { return }
        let cr = projectedRect(for: m)
        let ir = imageRect(fromContainerRect: cr, imageSize: imageSize, containerSize: bounds.size)
        delegate?.annotationDidUpdateManual(id: sel, imageRect: ir)
    }
}

/// One recognised-person caption pill on the review screen (issue #3): the matched name in the brand
/// accent on a dark capsule, sized to its text. It is the UIKit twin of the viewfinder's SwiftUI
/// caption (`RecognisedFaceOverlay`'s name label) — same accent colour, same small semibold type, same
/// dark capsule backing, same "below the face" placement — so the live preview and the post-shutter
/// review read as one continuous experience. Display-only: `isUserInteractionEnabled` is false so it
/// never intercepts a tap meant for the face or the letterbox below it. It lives inside the scroll
/// view's zooming container (ADR-0001) and so rides zoom/pan natively; `MarkerAnnotationView`
/// counter-scales it so it holds a constant on-screen size.
final class CaptionPill: UIView {
    private let label = UILabel()
    /// Matches the viewfinder caption's `.horizontal, 6` / `.vertical, 2` padding.
    private static let hPad: CGFloat = 6
    private static let vPad: CGFloat = 2

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false        // display-only: never swallow a tap
        backgroundColor = UIColor.black.withAlphaComponent(0.45)   // viewfinder: .black.opacity(0.45)
        label.textColor = .white                                   // viewfinder: white (issue #135, no coral)
        // .caption ~ 12pt; .semibold weight — matches `.font(.caption.weight(.semibold))`.
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.textAlignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) { assertionFailure("init(coder:) is not supported"); return nil }

    func setText(_ text: String) {
        guard label.text != text else { return }
        label.text = text
        sizeToFitText()
    }

    /// Size the pill to its text (constant SCREEN points; the annotation view counter-scales it) and
    /// re-round the capsule to a full pill. Idempotent — safe to call every layout pass.
    func sizeToFitText() {
        let textSize = label.intrinsicContentSize
        let w = ceil(textSize.width) + Self.hPad * 2
        let h = ceil(textSize.height) + Self.vPad * 2
        // Preserve the centre across the resize so re-layout doesn't jump the pill.
        let c = center
        bounds = CGRect(x: 0, y: 0, width: w, height: h)
        center = c
        label.frame = bounds
        layer.cornerRadius = h / 2              // full capsule, like the viewfinder's `in: Capsule()`
        layer.masksToBounds = true
    }
}
