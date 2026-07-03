import SwiftUI
import UIKit

// MARK: - FocusModeView — the full-screen single-photo viewer that lives OVER the Stream
//
// You fall INTO Focus from the Feed (the finest zoom rung): double-tap a photo, or keep spreading your fingers
// once the Stream is already at Feed (the continuous handoff — buckets → Feed → into the photo). Inside it is a
// full-bleed single photo with pinch-to-zoom + pan. While the photo is SNAPPED to Level 1 (fit), a vertical
// swipe BROWSES the stream to the previous/next photo (each new photo opens snapped, so you can keep swiping);
// once zoomed IN, the same vertical swipe PANS the photo. A continuous pinch-IN at fit hands back to the Feed
// (exit); a swipe-down-to-dismiss also exits. (There is no close-cross — exit is gesture-only.)
//
// GESTURE OWNERSHIP: this overlay sits ABOVE the Stream's ScrollView, so its gestures are not starved by it.
// Pinch + drag are combined with `.simultaneousGesture` so neither eats the other (the codebase's repeated
// drag-starved-by-pinch gotcha). The double-tap entry lives on the FEED rows (StreamView), not here.
//
// All the MATH (zoom state machine, browse-vs-pan gate, next/prev over `visible`) lives in `FocusModeLogic`
// and is unit-tested; this view is the thin SwiftUI shell that drives it from real gestures. The gesture FEEL
// is device-only.

struct FocusModeView: View {
    @ObservedObject var model: StreamViewModel

    /// The focused photo's id. Writing it (browse) swaps the displayed photo IN PLACE — the overlay stays up,
    /// the new photo opens snapped to fit. `nil` is never passed here (the parent only mounts us with a value);
    /// closing is the `onClose` callback so the parent owns the overlay's presence.
    @Binding var focusedID: BlobID

    /// Dismiss Focus back to the Feed (continuous pinch-in or swipe-down — there is no close-cross).
    let onClose: () -> Void

    /// Drives the Matrix rain behind the full-screen photo — tied to the SAME on-screen/scene-active liveness
    /// gate the feed's backdrop uses (Focus can only exist while the Stream is on-screen), so the rain pauses
    /// the instant the Stream leaves the screen or the app backgrounds. Defaults false so a static frame
    /// renders if a caller forgets to wire it.
    var active: Bool = false

    // MARK: Live zoom / pan state

    /// The pure zoom state machine (fit ⇄ zoomed). The single source of truth for the browse-vs-pan gate.
    @State private var zoomState = FocusZoomState()

    /// The committed pan offset (points, aperture-space), clamped to keep the zoomed photo docked.
    @State private var pan: CGSize = .zero
    /// The pan at the start of the current drag (so the live drag adds onto it).
    @State private var panAtDragStart: CGSize = .zero

    /// The previous cumulative `MagnificationGesture` value, so we feed the INCREMENTAL factor (value /
    /// lastMagnification) to the state machine each tick — the same pattern the Stream pinch uses.
    @State private var lastMagnification: CGFloat = 1

    /// THE GUARDED GATE (exit side, symmetric with the Stream's entry side). Which world the CURRENT pinch
    /// started in — sampled ONCE on the first `.onChanged` tick and held for the gesture's life. A gesture that
    /// began ZOOMED is confined to focus: a pinch-in clamps AT fit and cannot drop back to the Feed; only a
    /// gesture that began AT fit crosses back out. See `FocusHandoff.exitStartZone`.
    @State private var pinchStartZone: FocusHandoff.GestureStartZone?

    /// Latches that this gesture already fired the heavy boundary haptic at the clamp, so a confined pinch-in
    /// held against fit buzzes ONCE, not every tick. Reset on gesture end.
    @State private var firedBoundaryHaptic = false

    /// The swipe-down-to-dismiss progress (0…1). A downward drag while SNAPPED both browses (on a flick) and,
    /// on a slower sustained pull, fades + shrinks the overlay toward dismiss. We keep these separate from pan
    /// (pan only exists when zoomed).
    @State private var dismissDrag: CGFloat = 0

    /// Horizontal one-up triage drag. While snapped to fit, dragging right wakes Love; dragging left wakes Hide.
    /// The committed action exits the card horizontally, applies the existing model verb, then advances vertically.
    @State private var horizontalDrag: CGFloat = 0
    @State private var triageThresholdCrossed = false

    /// Guards the one-shot per-drag browse so a single long swipe doesn't page multiple photos.
    @State private var browsedThisDrag = false

    /// Which way the last browse moved, so the slide picks its edges (item 4): browsing to the OLDER photo sends
    /// the current one out the TOP and brings the next in from the BOTTOM; browsing NEWER reverses it. Set on each
    /// browse BEFORE the id swap so the keyed transition reads the right direction.
    @State private var lastBrowse: FocusBrowse.BrowseDirection = .older

    /// Below this downward pull (points) a release dismisses Focus entirely (swipe-down-to-dismiss).
    private static let dismissReleaseDistance: CGFloat = 140

    var body: some View {
        GeometryReader { geo in
            let aperture = geo.size
            ZStack {
                // A near-opaque scrim so the focused photo reads against whatever Stream sits beneath. Fades
                // with the swipe-down dismiss so the underlying Feed shows through as you pull it away.
                Color.black
                    .opacity(1.0 - dismissDrag * 0.6)
                    .ignoresSafeArea()

                // THE LIVE MATRIX RAIN behind the full-screen photo — the SAME component and LIGHT ink the grid
                // backdrop uses (white head, grey tail), so Focus reads as the same live surface, just one rung
                // deeper. It falls against the black scrim and shows in the letterbox margins around the photo;
                // the photo sits ABOVE it and covers its own rect. It pauses with `active` (the Stream's
                // on-screen/scene-active gate) so it never animates off-screen — no fork, no leaked clock.
                MatrixBackdrop(active: active, ink: .light)
                    .opacity(1.0 - dismissDrag)

                fivePhotoWheel(aperture: aperture)
                    .opacity((zoomState.isSnapped ? 1.0 : 0.0) * (1.0 - dismissDrag))

                photoLayer(aperture: aperture)
                    .scaleEffect(1.0 - dismissDrag * 0.12)
                    .opacity(1.0 - dismissDrag * 0.35)
                    .offset(x: displayedHorizontalDrag)
                    .rotationEffect(.degrees(Double(displayedHorizontalDrag / max(aperture.width, 1)) * 4))
                    .id(focusedID)
                    .transition(slide)

                StreamHeartHUD(filled: model.effectiveHearted(focusedID),
                               fillFraction: model.heartFillFraction(focusedID),
                               isAccumulating: model.isAutoLoveAccumulating(focusedID),
                               activationProgress: loveDropTargetProgress,
                               placement: .screenTrailingCenter(trailingInset: 14),
                               onTap: { model.toggleFavourite(focusedID) })
                    .id(focusedID)
                    .opacity(1.0 - dismissDrag)
                    .accessibilityIdentifier("focus-heart")

                StreamHideHUD(hidden: model.isPhotoHidden(focusedID),
                              placement: .screenLeadingCenter(leadingInset: 14),
                              activationProgress: hideDropTargetProgress) {
                    if model.isPhotoHidden(focusedID) {
                        model.unhidePhoto(focusedID)
                    } else {
                        model.hidePhoto(focusedID)
                        onClose()
                    }
                }
                .opacity(1.0 - dismissDrag)
                .accessibilityIdentifier("focus-hide")
            }
            .contentShape(Rectangle())
            // PINCH owns the continuous zoom axis. `.simultaneousGesture` so the drag (pan/browse/dismiss)
            // runs alongside it and neither starves the other.
            .simultaneousGesture(pinch(aperture: aperture))
            // DRAG: branches on the zoom gate — snapped ⇒ browse / dismiss; zoomed ⇒ pan.
            .simultaneousGesture(drag(aperture: aperture))
            // DOUBLE-TAP toggles fit ⇄ zoom (and re-clamps pan). High priority so a double-tap is recognised
            // cleanly and never split into two single taps by another gesture.
            .highPriorityGesture(doubleTap(aperture: aperture))
        }
        .accessibilityIdentifier("focus-mode")
        .onChange(of: focusedID) { _, _ in
            // A browse swapped the photo: open the new one SNAPPED to fit, centred — so you can keep swiping.
            zoomState.snapToFit()
            pan = .zero
            dismissDrag = 0
            horizontalDrag = 0
            triageThresholdCrossed = false
            model.ensureDecryptedForDisplay(focusedID)
            warmWheelNeighbours()
        }
        .onAppear {
            model.ensureDecryptedForDisplay(focusedID)
            warmWheelNeighbours()
        }
    }

    // MARK: - The photo

    @ViewBuilder
    private func photoLayer(aperture: CGSize) -> some View {
        if let img = model.decryptedImage(focusedID) {
            // The aspect-fit rect of THIS image inside the aperture — the Level-1 (fit) presentation. The pan
            // clamp needs this real fit size (letterbox-aware), not the aperture, so a tall/wide photo docks on
            // its letterboxed axis (reuses InspectClamp's dock law).
            let fit = Self.aspectFitSize(imageSize: img.size, in: aperture)
            Image(uiImage: img)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: aperture.width, height: aperture.height)
                .scaleEffect(zoomState.zoom)
                .offset(pan)
                .accessibilityIdentifier("focus-photo")
                .onAppear { _ = fit }   // keep `fit` referenced; clamps read it live in the gesture handlers
        } else {
            // Not yet decoded — show the encrypted placeholder full-bleed while the high-res decode lands.
            EncryptedScenePlaceholder(big: true, loading: model.displayDecrypting.contains(focusedID))
                .frame(width: aperture.width, height: aperture.height)
        }
    }

    /// The approved true 1-up wheel: two newer cards above, the active full-size card in front, and two older
    /// cards below. These are undercards only; the foreground photo keeps its existing size and layout.
    private func fivePhotoWheel(aperture: CGSize) -> some View {
        ZStack {
            ForEach(wheelCards()) { card in
                adjacentCard(id: card.id, slot: card.slot, aperture: aperture)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.22), value: focusedID)
    }

    private func adjacentCard(id: BlobID, slot: Int, aperture: CGSize) -> some View {
        let layout = StreamTriageCarousel.layout(for: slot, apertureHeight: aperture.height)
        let treatment = StreamTriageCarousel.sidecarTreatment(for: slot)
        return Group {
            if let img = model.decryptedImage(id) {
                Image(uiImage: img).resizable().scaledToFill()
            } else if model.bytesEncrypted {
                EncryptedScenePlaceholder(big: true, loading: model.displayDecrypting.contains(id))
            } else if let entry = model.visible.first(where: { $0.id == id }) {
                ScenePlaceholder(seed: entry.renderSeed, faceCount: entry.faceCount, big: true)
            } else {
                EncryptedScenePlaceholder(big: true, loading: model.displayDecrypting.contains(id))
            }
        }
        .frame(width: aperture.width * 0.86, height: min(190, aperture.height * 0.22))
        .background(Color.black)
        .saturation(treatment.saturation)
        .brightness(treatment.brightness)
        .clipped()
        .overlay(Rectangle()
            .fill(Color.black.opacity(treatment.tintOpacity)))
        .overlay(Rectangle()
            .strokeBorder(StreamingTheme.Palette.hairline2, lineWidth: 1))
        .scaleEffect(layout.scale)
        .offset(y: layout.yOffset)
        .zIndex(layout.zIndex)
    }

    private func wheelCards() -> [StreamTriageCarousel.Card] {
        StreamTriageCarousel.cards(focusedID: focusedID, in: model.visible.map(\.id))
    }

    private func warmWheelNeighbours() {
        for card in wheelCards() {
            model.ensureDecryptedForDisplay(card.id, priority: .utility)
        }
    }

    // MARK: - Gestures

    /// PINCH — drives the continuous Focus zoom axis.
    /// Feed is GUARDED (founder choice (a)): a single continuous pinch-in can NOT drop out of Focus. A pinch-in
    /// that REACHES fit while the gesture STARTED zoomed clamps AT fit (with a heavy boundary haptic, once); only
    /// a NEW pinch-in that began AT fit crosses back out to the Feed. The zone the gesture started in is sampled
    /// once on the first tick (`pinchStartZone`) and held for the gesture's life. Routing is the pure
    /// `FocusHandoff.focusPinch`. Mirrors the Stream's incremental-factor pattern.
    private func pinch(aperture: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let factor = lastMagnification > 0 ? value / lastMagnification : 1
                lastMagnification = value

                // Sample the start zone ONCE on the first tick — held for the gesture's life so the gesture
                // can't grant itself crossing permission after it has already begun against the boundary.
                let zone = pinchStartZone ?? {
                    let z = FocusHandoff.exitStartZone(isSnapped: zoomState.isSnapped)
                    pinchStartZone = z
                    return z
                }()

                switch FocusHandoff.focusPinch(factor: factor, isSnapped: zoomState.isSnapped, startZone: zone) {
                case .exitToFeed:
                    Haptics.boundaryGate()   // the gate CROSSING — heavy, distinct from the browse/rung tick
                    dismiss()
                    return
                case .clampAtFit:
                    // Hard stop: confined to focus, hold AT fit. Buzz the boundary ONCE. `applyPinch` already
                    // clamps to fitZoom, so a pinch-in here just stays pinned at fit — no exit.
                    if !firedBoundaryHaptic {
                        firedBoundaryHaptic = true
                        Haptics.boundaryGate()
                    }
                    zoomState.applyPinch(factor: factor)   // stays clamped at fit
                    reclampPan(aperture: aperture)
                case .zoomPhoto:
                    let reachedFit = zoomState.applyPinch(factor: factor)
                    if reachedFit && zone == .focus && !firedBoundaryHaptic {
                        firedBoundaryHaptic = true
                        Haptics.boundaryGate()
                    }
                    reclampPan(aperture: aperture)
                }
            }
            .onEnded { _ in
                lastMagnification = 1
                pinchStartZone = nil
                firedBoundaryHaptic = false
                // If a pinch-in left us essentially at fit, snap clean so the gate is unambiguous.
                if zoomState.isSnapped { withAnimation(.easeOut(duration: 0.15)) { snapClean(aperture: aperture) } }
            }
    }

    /// DRAG — the key gate. SNAPPED ⇒ a vertical flick BROWSES (and a sustained downward pull DISMISSES);
    /// ZOOMED ⇒ it PANS the photo. Routed through the pure `FocusBrowse.action` so the rule is testable.
    private func drag(aperture: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if zoomState.isZoomed {
                    // PAN: add the live translation onto the committed pan, clamped to keep the photo docked.
                    let raw = CGSize(width: panAtDragStart.width + value.translation.width,
                                     height: panAtDragStart.height + value.translation.height)
                    pan = clampPan(raw, aperture: aperture)
                } else {
                    if abs(value.translation.width) > abs(value.translation.height) {
                        handleTriageDrag(value.translation.width)
                        return
                    }
                    // SNAPPED: a downward sustained pull tracks the dismiss; a sharp vertical flick browses.
                    let dy = value.translation.height
                    if dy > 0 { dismissDrag = min(1, dy / Self.dismissReleaseDistance) }

                    if !browsedThisDrag {
                        switch FocusBrowse.action(isSnapped: true, verticalTranslation: dy) {
                        case .browse(let dir):
                            // Only treat as a BROWSE flick (not a dismiss pull) when it isn't a slow downward
                            // drag past the dismiss zone — a quick flick has small |dy| at fire time.
                            if browse(direction: dir) {
                                browsedThisDrag = true
                                dismissDrag = 0
                            }
                        case .pan, .none:
                            break
                        }
                    }
                }
            }
            .onEnded { _ in
                panAtDragStart = pan
                if zoomState.isSnapped {
                    if abs(horizontalDrag) > 0 {
                        finishTriageDrag(aperture: aperture)
                    } else if dismissDrag * Self.dismissReleaseDistance >= Self.dismissReleaseDistance * 0.85 {
                        dismiss()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { dismissDrag = 0 }
                    }
                }
                browsedThisDrag = false
            }
    }

    /// DOUBLE-TAP — fit ⇄ doubleTapZoom, re-clamping pan and snapping clean at fit.
    private func doubleTap(aperture: CGSize) -> some Gesture {
        TapGesture(count: 2)
            .onEnded {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    zoomState.toggleDoubleTap()
                    if zoomState.isSnapped { snapClean(aperture: aperture) }
                    else { reclampPan(aperture: aperture) }
                }
                Haptics.tap()
            }
    }

    // MARK: - Browse / dismiss helpers

    /// Browse to the neighbour in `direction` over the live visible order. Returns true if it moved (there was
    /// a neighbour). `onChange(of: focusedID)` then re-snaps + re-decodes the new photo.
    @discardableResult
    private func browse(direction: FocusBrowse.BrowseDirection) -> Bool {
        let order = model.visible.map(\.id)
        guard let next = FocusBrowse.neighbour(of: focusedID, in: order, direction: direction) else { return false }
        Haptics.selectionTick()
        // Record the direction BEFORE the id swap so the keyed `.transition(slide)` reads the right edges, then
        // animate the swap so the current photo slides out and the next slides in (item 4).
        lastBrowse = direction
        withAnimation(.easeInOut(duration: 0.22)) {
            focusedID = next
        }
        model.select(next)   // keep the Stream's selection + seen state in step with what you're viewing
        return true
    }

    private var loveDropTargetProgress: CGFloat {
        horizontalDrag > 0 ? FocusTriage.progress(horizontalTranslation: horizontalDrag) : 0
    }

    private var hideDropTargetProgress: CGFloat {
        horizontalDrag < 0 ? FocusTriage.progress(horizontalTranslation: horizontalDrag) : 0
    }

    private var displayedHorizontalDrag: CGFloat {
        FocusTriage.cardOffset(horizontalTranslation: horizontalDrag)
    }

    private func handleTriageDrag(_ dx: CGFloat) {
        dismissDrag = 0
        horizontalDrag = dx
        let crossed = FocusTriage.action(horizontalTranslation: dx) != nil
        if crossed && !triageThresholdCrossed { Haptics.selectionTick() }
        triageThresholdCrossed = crossed
    }

    private func finishTriageDrag(aperture: CGSize) {
        guard let action = FocusTriage.action(horizontalTranslation: horizontalDrag) else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { horizontalDrag = 0 }
            triageThresholdCrossed = false
            return
        }
        let current = focusedID
        let next = nextTriageTarget()
        withAnimation(.easeIn(duration: 0.16)) {
            horizontalDrag = action.sign * (aperture.width + 140)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            applyTriage(action, to: current)
            triageThresholdCrossed = false
            horizontalDrag = 0
            guard let next else {
                dismiss()
                return
            }
            lastBrowse = browseDirection(from: current, to: next) ?? .older
            withAnimation(.easeInOut(duration: 0.22)) {
                focusedID = next
            }
            model.select(next)
        }
    }

    private func applyTriage(_ action: FocusTriage.Action, to id: BlobID) {
        switch action {
        case .hide:
            model.hidePhoto(id)
        case .love:
            model.lovePhoto(id)
        }
    }

    private func adjacentID(_ direction: FocusBrowse.BrowseDirection) -> BlobID? {
        FocusBrowse.neighbour(of: focusedID, in: model.visible.map(\.id), direction: direction)
    }

    private func nextTriageTarget() -> BlobID? {
        adjacentID(.older) ?? adjacentID(.newer)
    }

    private func browseDirection(from current: BlobID, to target: BlobID) -> FocusBrowse.BrowseDirection? {
        let order = model.visible.map(\.id)
        guard let currentIndex = order.firstIndex(of: current),
              let targetIndex = order.firstIndex(of: target) else { return nil }
        return targetIndex > currentIndex ? .older : .newer
    }

    private func dismiss() {
        Haptics.navTap()
        onClose()
    }

    // MARK: - Pan clamping (reuses InspectClamp's dock law)

    private func clampPan(_ raw: CGSize, aperture: CGSize) -> CGSize {
        guard let img = model.decryptedImage(focusedID) else { return .zero }
        let fit = Self.aspectFitSize(imageSize: img.size, in: aperture)
        return InspectClamp.clampedPan(raw, fitContent: fit, aperture: aperture,
                                       zoom: zoomState.zoom, fitZoom: FocusZoomState.fitZoom)
    }

    private func reclampPan(aperture: CGSize) {
        pan = clampPan(pan, aperture: aperture)
        panAtDragStart = pan
    }

    /// At/near fit: zero the pan and pin the state exactly to fit so the browse-vs-pan gate is unambiguous.
    private func snapClean(aperture: CGSize) {
        zoomState.snapToFit()
        pan = .zero
        panAtDragStart = .zero
    }

    // MARK: - Browse slide (item 4)

    /// The directional browse slide — mirrors the peek's item-13 asymmetry so the two 1-up surfaces feel
    /// identical. Browsing to the OLDER photo (finger up) sends the current one out the TOP and brings the next
    /// in from the BOTTOM; browsing NEWER reverses it. A standard `.move` insertion/removal pair, nothing fancy.
    private var slide: AnyTransition {
        switch lastBrowse {
        case .older:
            return .asymmetric(insertion: .move(edge: .bottom), removal: .move(edge: .top))
        case .newer:
            return .asymmetric(insertion: .move(edge: .top), removal: .move(edge: .bottom))
        }
    }

    // MARK: - Geometry

    /// The aspect-fit size of `imageSize` inside `bounds` (letterboxed on the short axis). The pan clamp needs
    /// this real content extent, not the aperture, so a tall/wide photo docks on its letterboxed axis.
    static func aspectFitSize(imageSize: CGSize, in bounds: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }
}
