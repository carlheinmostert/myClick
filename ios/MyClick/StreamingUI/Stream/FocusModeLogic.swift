import Foundation
import CoreGraphics

// MARK: - FocusModeLogic — the PURE state + gating maths behind Focus Mode (the full-screen single-photo viewer)
//
// Focus Mode is a full-screen single-photo viewer that lives OVER the Stream. You fall INTO it from the Feed
// (the finest zoom rung) — either by double-tapping a photo or by continuing to spread your fingers once the
// Stream is already at Feed (the continuous handoff: buckets → Feed → into the photo). Inside, pinch zooms the
// photo's pixels; a vertical swipe BROWSES to the prev/next photo while the photo is fit-to-screen, and PANS
// the photo once it is zoomed in. This file is the SwiftUI-free heart of all of that so the zoom-level state
// machine, the browse-vs-pan gate, and the next/prev index logic over the visible feed are unit-testable.
//
// PRIVACY: pure geometry + index math. No store, no image bytes, no server seam, no clock.

// MARK: - The single continuous zoom axis (Stream scale ⇄ Focus photo zoom)
//
// There is ONE consistent zoom axis across the whole Stream-to-photo journey, and it is INVERTED from a naive
// photo viewer because the Stream owns the wide end:
//
//   coarse buckets (1wk … 1m)  ←——  Feed (per-photo)  ——→  INTO the photo (pixels)
//        Stream zoomScale ⇡ grows                          Focus photoZoom ⇡ grows
//        (pinch IN / fingers together)        (pinch OUT / fingers spread)
//
// At the Feed floor (`StreamZoomScale.minScale`, scale == 1.0) the Stream can go no finer — the next increment
// of "closer" is to fall INTO the focused photo. So:
//   - SPREAD (MagnificationGesture factor > 1) while the Stream is at Feed ⇒ ENTER Focus.
//   - Inside Focus, SPREAD ⇒ zoom the photo's pixels (fit → maxZoom).
//   - Inside Focus, PINCH (factor < 1) while the photo is at fit ⇒ EXIT Focus back to Feed (the continuous
//     pinch-in), from which a further pinch coarsens the buckets again.
// One axis, no discontinuity at the Feed↔Focus seam.

/// The pure handoff decision at the Feed↔Focus seam. Given the Stream's current continuous scale and whether
/// it is already at the Feed floor, decide what a live pinch `factor` should do. Factored out so the seam — the
/// trickiest gesture-arbitration point — is unit-tested without a running gesture.
//
// THE GUARDED GATE (the detent at the Feed↔Focus boundary).
//
// The Feed↔Focus seam is the one place where two SEPARATE pinch worlds meet: the BROWSE zone (coarse buckets ↔
// Feed) and the FOCUS zone (fit ↔ pixels). Without a guard a single continuous spread runs straight through the
// seam — browse the stream, slip into one photo — which is too easy to do by accident. Founder choice (a): a
// HARD STOP that requires a re-pinch.
//
//   - A pinch CONFINED to its start zone clamps at the boundary and never crosses it on that gesture.
//   - Only a NEW pinch that BEGINS at the boundary may cross it (browse → focus on a spread, focus → browse on a
//     pinch-in). After it crosses, that gesture is free to keep going continuously in the zone it entered.
//
// `gestureStartZone` captures which world the finger-down landed in (or that it landed exactly ON the boundary).
// It is sampled ONCE per gesture (on `.onChanged`'s first tick) and held for the gesture's life, so a gesture
// can't change its own permission mid-flight. Within a zone the pinch is unchanged — fully continuous.
enum FocusHandoff {

    /// Which world a pinch gesture STARTED in. Sampled once at finger-down and held for the gesture's life.
    /// Determines whether this gesture is allowed to cross the Feed↔Focus boundary.
    enum GestureStartZone: Equatable {
        /// Started up in the BROWSE world (buckets, or Feed but not yet sitting on the floor). Confined to
        /// browse — a spread clamps AT the Feed floor and cannot enter Focus on this gesture.
        case browse
        /// Started inside the FOCUS world (zoomed past fit). Confined to focus — a pinch-in clamps AT fit and
        /// cannot drop back to the Feed on this gesture.
        case focus
        /// Started EXACTLY on the boundary (Stream sitting on the Feed floor, or Focus snapped to fit). This is
        /// the only zone permitted to CROSS — a spread enters Focus, a pinch-in exits to the Feed.
        case boundary
    }

    /// The outcome of a pinch arriving at the Stream while NO focus overlay is open.
    enum StreamPinchOutcome: Equatable {
        /// Keep driving the Stream's bucket zoom (not yet at the Feed floor, or the pinch is coarsening).
        case stream
        /// A spread reached the Feed floor but this gesture STARTED up-stream, so it is confined to browse: hold
        /// at the floor and fire the boundary haptic ONCE. The user must lift and re-pinch to enter Focus.
        case clampAtFeedFloor
        /// Fall INTO the focused photo — open Focus Mode. Only a gesture that BEGAN on the Feed floor crosses.
        case enterFocus
    }

    /// The outcome of a pinch arriving at the Focus overlay (exit side — symmetric with the entry side).
    enum FocusPinchOutcome: Equatable {
        /// Keep zooming the photo's pixels (the normal in-zone pinch — spread in, or pinch toward fit).
        case zoomPhoto
        /// A pinch-in reached fit but this gesture STARTED zoomed, so it is confined to focus: hold AT fit and
        /// fire the boundary haptic ONCE. The user must lift and re-pinch to drop back to the Feed.
        case clampAtFit
        /// Hand back OUT to the Feed (exit Focus). Only a gesture that BEGAN at fit crosses.
        case exitToFeed
    }

    /// Classify which zone a pinch gesture is starting in, on the ENTRY (Stream) side. Sampled once at
    /// finger-down. At the Feed floor the gesture sits ON the boundary (may cross); above the floor it is a
    /// browse gesture (confined).
    static func entryStartZone(isAtFeedFloor: Bool) -> GestureStartZone {
        isAtFeedFloor ? .boundary : .browse
    }

    /// Classify which zone a pinch gesture is starting in, on the EXIT (Focus) side. Sampled once at finger-down.
    /// Snapped to fit ⇒ ON the boundary (may cross back out); zoomed ⇒ a focus gesture (confined).
    static func exitStartZone(isSnapped: Bool) -> GestureStartZone {
        isSnapped ? .boundary : .focus
    }

    /// ENTRY-side gate. A live pinch on the Stream (no focus open), given the zone the gesture STARTED in and
    /// whether the scale is NOW at the Feed floor.
    ///
    /// - A coarsening pinch (`factor < 1`) is always a plain stream pinch (it walks away from the boundary).
    /// - A spread that has NOT yet reached the floor is a plain stream pinch (still collapsing buckets).
    /// - A spread that HAS reached the floor either CROSSES (gesture began on the boundary) or CLAMPS at the
    ///   floor and asks for the boundary haptic (gesture began up in browse — the hard stop).
    static func streamPinch(factor: CGFloat, isAtFeedFloor: Bool,
                            startZone: GestureStartZone) -> StreamPinchOutcome {
        // Apple's MagnificationGesture: factor > 1 ⇒ fingers spreading (zoom IN / closer).
        guard factor > 1.0, isAtFeedFloor else { return .stream }
        // A spread that has reached the floor. Cross only if this gesture began on the boundary; else hard-stop.
        return startZone == .boundary ? .enterFocus : .clampAtFeedFloor
    }

    /// EXIT-side gate (symmetric with `streamPinch`). A live pinch inside Focus, given the zone the gesture
    /// STARTED in and whether the photo zoom is NOW snapped to fit.
    ///
    /// - A spread (`factor > 1`) always zooms the photo (it walks away from the fit boundary).
    /// - A pinch-in while NOT yet at fit always zooms toward fit (still in the focus zone).
    /// - A pinch-in that HAS reached fit either CROSSES out to the Feed (gesture began at fit) or CLAMPS at fit
    ///   and asks for the boundary haptic (gesture began zoomed — the hard stop).
    static func focusPinch(factor: CGFloat, isSnapped: Bool,
                          startZone: GestureStartZone) -> FocusPinchOutcome {
        guard factor < 1.0, isSnapped else { return .zoomPhoto }
        // A pinch-in that has reached fit. Cross only if this gesture began at fit; else hard-stop.
        return startZone == .boundary ? .exitToFeed : .clampAtFit
    }
}

// MARK: - The Focus zoom-level state machine (fit ⇄ zoomed)

/// The Focus viewer's zoom state — the single source of truth for "is this photo snapped to Level 1 (fit) or
/// zoomed IN past it?". Level 1 == fit-to-screen, the snapped floor of the Focus axis (the photo can never be
/// smaller than fit while focused; below fit we EXIT, we don't shrink). The browse-vs-pan gate reads
/// `isSnapped` off this; the exit decision reads `wouldExitOnPinchIn`.
struct FocusZoomState: Equatable {

    /// Fit-to-screen scale — "Level 1". By construction the photo is laid out at its aspect-fit rect and this
    /// is the multiplier ON that rect, so fit is always 1.0. Kept as a stored constant for symmetry with the
    /// Stream's `minScale` and so tests read intent, not a magic number.
    static let fitZoom: CGFloat = 1.0

    /// The deepest pinch-in. Mirrors the Light Table loupe's `maxPhotoZoom` so the two full-screen viewers feel
    /// identical. Tunable here.
    static let maxZoom: CGFloat = 8.0

    /// The double-tap target zoom (fit → this). A second double-tap (when already zoomed) returns to fit.
    static let doubleTapZoom: CGFloat = 2.5

    /// A tiny epsilon so float jitter around fit doesn't flap the snapped/zoomed verdict.
    static let snapEpsilon: CGFloat = 0.001

    /// The current photo zoom multiplier on the aspect-fit rect, clamped to `[fitZoom, maxZoom]`.
    private(set) var zoom: CGFloat = FocusZoomState.fitZoom

    init(zoom: CGFloat = FocusZoomState.fitZoom) {
        self.zoom = FocusZoomState.clamp(zoom)
    }

    /// SNAPPED to Level 1 (fit). This is THE browse-vs-pan gate: snapped ⇒ a vertical swipe BROWSES the stream;
    /// zoomed ⇒ the same swipe PANS the photo.
    var isSnapped: Bool { zoom <= FocusZoomState.fitZoom + FocusZoomState.snapEpsilon }

    /// Zoomed IN past Level 1.
    var isZoomed: Bool { !isSnapped }

    /// Clamp a raw zoom onto the Focus axis `[fit, max]`. Reuses the same min/max law as the loupe
    /// (`InspectClamp.clampedZoom`); kept here too so the state machine is self-contained for tests.
    static func clamp(_ raw: CGFloat) -> CGFloat { min(maxZoom, max(fitZoom, raw)) }

    /// Apply a live pinch `factor` (cumulative-derived incremental magnification, >1 spread / <1 pinch) to the
    /// committed zoom, clamping onto the axis. The view drives this every gesture tick.
    mutating func applyPinch(factor: CGFloat) {
        guard factor > 0 else { return }
        zoom = FocusZoomState.clamp(zoom * factor)
    }

    /// Set the zoom directly (double-tap spring target, settle), clamped.
    mutating func setZoom(_ value: CGFloat) { zoom = FocusZoomState.clamp(value) }

    /// Snap back to fit (Level 1).
    mutating func snapToFit() { zoom = FocusZoomState.fitZoom }

    /// Double-tap toggles fit ⇄ doubleTapZoom: zoomed ⇒ back to fit; at fit ⇒ to the double-tap zoom.
    mutating func toggleDoubleTap() {
        zoom = isZoomed ? FocusZoomState.fitZoom : FocusZoomState.clamp(FocusZoomState.doubleTapZoom)
    }

    /// Would a further pinch-IN (`factor < 1`) at the CURRENT state pop us out of Focus back to the Feed? Only
    /// when already snapped to fit — a pinch-in while zoomed just zooms toward fit; once AT fit the next pinch-in
    /// is the continuous hand-back to the Stream. The view uses this to decide whether a sub-fit pinch should
    /// dismiss rather than clamp.
    func wouldExitOnPinchIn(factor: CGFloat) -> Bool {
        isSnapped && factor < 1.0
    }
}

// MARK: - The browse-vs-pan gate + the next/prev index logic over the visible feed

/// The pure browse/pan routing for a vertical swipe inside Focus, plus the next/prev navigation over the
/// Stream's visible photo order. Factored out so the KEY gate (snapped ⇒ browse, zoomed ⇒ pan) and the
/// index arithmetic are unit-tested with no SwiftUI, no gesture, and no model.
enum FocusBrowse {

    /// What a vertical swipe should do inside Focus.
    enum SwipeAction: Equatable {
        /// Browse the stream to another photo (the photo is fit/snapped).
        case browse(BrowseDirection)
        /// Pan the focused photo (it is zoomed in).
        case pan
        /// Nothing actionable (e.g. a swipe at the very edge with no neighbour) — caller does nothing.
        case none
    }

    /// Which way a browse moves through the feed. The feed is NEWEST-FIRST (`StreamViewModel.visible` sorts
    /// `uploadedAt` descending), so index 0 is the newest. "Toward older" walks the index UP (toward the end);
    /// "toward newer" walks it DOWN (toward 0). The gesture maps: swipe finger UP (content scrolls up, you go
    /// to OLDER) ⇒ `.older`; swipe finger DOWN ⇒ `.newer`. Direction follows the feed (CLAUDE/brief: "swipe
    /// toward older = down, newer = up" describes the on-screen travel of the photos, i.e. a finger-up swipe).
    enum BrowseDirection: Equatable {
        case older   // next photo down the feed (higher index)
        case newer   // previous photo up the feed (lower index)

        /// The index delta this direction applies over the newest-first `visible` array.
        var indexDelta: Int { self == .older ? 1 : -1 }
    }

    /// THE GATE. Snapped (fit) ⇒ a vertical swipe BROWSES; zoomed ⇒ it PANS. `verticalTranslation` is the
    /// drag's total dy in points (SwiftUI: NEGATIVE = finger moved UP). A browse only fires past a small
    /// threshold so a tiny jitter doesn't flip photos.
    ///
    /// - Parameters:
    ///   - isSnapped: `FocusZoomState.isSnapped` — the zoom gate.
    ///   - verticalTranslation: the swipe's dy in points (negative = up).
    ///   - threshold: minimum |dy| to count as a browse swipe (default 44pt — a comfortable flick).
    static func action(isSnapped: Bool, verticalTranslation: CGFloat, threshold: CGFloat = 44) -> SwipeAction {
        guard isSnapped else { return .pan }
        guard abs(verticalTranslation) >= threshold else { return .none }
        // Finger UP (dy < 0) ⇒ photos scroll up ⇒ reveal the OLDER photo below. Finger DOWN ⇒ NEWER above.
        return .browse(verticalTranslation < 0 ? .older : .newer)
    }

    /// The next index to focus when browsing `direction` from `current`, over a feed of `count` photos
    /// (newest-first). Returns `nil` when there is no neighbour in that direction (the caller leaves the
    /// current photo in place — no wrap-around, browsing stops at the ends). `current` out of range ⇒ nil.
    static func nextIndex(from current: Int, direction: BrowseDirection, count: Int) -> Int? {
        guard count > 0, current >= 0, current < count else { return nil }
        let target = current + direction.indexDelta
        guard target >= 0, target < count else { return nil }
        return target
    }

    /// Convenience over an explicit ordered id list: the neighbour's id when browsing `direction` from `id`,
    /// or `nil` at an end / when `id` isn't in the order. Mirrors how the view holds `visible` ids.
    static func neighbour<ID: Equatable>(of id: ID, in order: [ID], direction: BrowseDirection) -> ID? {
        guard let i = order.firstIndex(of: id) else { return nil }
        guard let j = nextIndex(from: i, direction: direction, count: order.count) else { return nil }
        return order[j]
    }
}

// MARK: - Focus geometry

enum FocusGeometry {
    /// The aspect-fit size of `imageSize` inside `bounds` (letterboxed on the short axis). The pan clamp needs
    /// this real content extent, not the aperture, so a tall/wide photo docks on its letterboxed axis.
    static func aspectFitSize(imageSize: CGSize, in bounds: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }
}

// MARK: - Stream peek geometry (true-aspect feed-scale centre frame)

enum StreamPeekGeometry {
    /// K1 — the centred 1-up photo spans the FULL screen width, edge to edge, no side gutters. (The old 16pt
    /// horizontal inset is gone; the aspect-fit still letterboxes tall photos on the short axis within the height
    /// cap, but a landscape photo now reaches both screen edges.)
    static let horizontalPadding: CGFloat = 0

    /// True-aspect feed-scale frame for the centred 1-up photo — portrait stays tall, landscape stays wide
    /// (matches the grid feed zone; unknown aspect falls back to 1:1 square).
    static func feedFrame(imageSize: CGSize, in aperture: CGSize) -> CGSize {
        let contentWidth = max(0, aperture.width - horizontalPadding * 2)
        let maxHeight = aperture.height * 0.72
        let bounds = CGSize(width: contentWidth, height: maxHeight)
        guard imageSize.width > 0, imageSize.height > 0 else {
            return CGSize(width: contentWidth, height: contentWidth)
        }
        return FocusGeometry.aspectFitSize(imageSize: imageSize, in: bounds)
    }

    /// Sidecar card size for the vertical peek wheel neighbours, by DISTANCE from the centred photo (K3, Carl's
    /// confirmed ratios). The SECOND card (1 away) is 90% of screen width (10% in from the full-bleed centre);
    /// the THIRD (2 away) is 20% narrower than the second — 0.90 * 0.80 = 0.72 of screen width; any deeper rung
    /// holds at 0.72. Both peek cards expose the SAME sliver above/below the main photo — an exposed height of 5%
    /// of screen height. Screen width/height == the overlay aperture (portrait, no horizontal safe-area inset).
    /// These are the FINAL rendered sizes: the card layout no longer re-scales them (`CardLayout.scale == 1`).
    static func sidecarFrame(in aperture: CGSize, slot: Int) -> CGSize {
        let distance = abs(slot)
        let widthFraction: CGFloat = distance <= 1 ? 0.90 : 0.72
        return CGSize(width: aperture.width * widthFraction, height: aperture.height * 0.05)
    }
}

// MARK: - Shared one-up carousel neighbours

/// The shared neighbour model for every one-up surface. Slots are relative to the active photo in the
/// newest-first visible order: two newer cards before it, and two older cards after it.
enum StreamTriageCarousel {
    struct Card: Identifiable, Equatable {
        let id: BlobID
        let slot: Int
    }

    struct CardLayout: Equatable {
        let yOffset: CGFloat
        let scale: CGFloat
        let zIndex: Double
    }

    struct SidecarTreatment: Equatable {
        let saturation: Double
        let brightness: Double
        let tintOpacity: Double
    }

    static let neighbourSlots = [-2, -1, 1, 2]
    private static let nearOffsetRatio: CGFloat = 0.24
    private static let farOffsetRatio: CGFloat = 0.32

    static func cards(focusedID: BlobID, in order: [BlobID]) -> [Card] {
        guard let index = order.firstIndex(of: focusedID) else { return [] }
        return neighbourSlots.compactMap { slot in
            let target = index + slot
            guard order.indices.contains(target) else { return nil }
            return Card(id: order[target], slot: slot)
        }
    }

    static func layout(for slot: Int, apertureHeight: CGFloat) -> CardLayout {
        let distance = abs(slot)
        let direction: CGFloat = slot < 0 ? -1 : 1
        let offsetRatio = distance <= 1 ? nearOffsetRatio : farOffsetRatio
        // K3 — the exact per-distance sizes now live in `StreamPeekGeometry.sidecarFrame(in:slot:)`, so the card
        // is NOT re-scaled here (scale == 1); this layout only positions (yOffset) and stacks (zIndex) it.
        return CardLayout(
            yOffset: direction * apertureHeight * offsetRatio,
            scale: 1.0,
            zIndex: Double(10 - min(distance, 2))
        )
    }

    static func sidecarTreatment(for slot: Int) -> SidecarTreatment {
        abs(slot) <= 1
            ? SidecarTreatment(saturation: 0.30, brightness: -0.06, tintOpacity: 0.25)
            : SidecarTreatment(saturation: 0.08, brightness: -0.10, tintOpacity: 0.36)
    }
}
