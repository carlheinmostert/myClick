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
enum FocusHandoff {

    /// The outcome of a pinch arriving at the Stream while NO focus overlay is open.
    enum StreamPinchOutcome: Equatable {
        /// Keep driving the Stream's bucket zoom (not yet at the Feed floor, or the pinch is coarsening).
        case stream
        /// Fall INTO the focused photo — open Focus Mode (at Feed floor AND the fingers are spreading).
        case enterFocus
    }

    /// At the Stream level (no focus open): a SPREAD (`factor > 1`) once we are already at the Feed floor falls
    /// into the photo; everything else stays a Stream-bucket pinch. `isAtFeedFloor` is the model's
    /// `isFeedLevel` (visibleRung == 0) AND the continuous scale sitting on the floor, so a spread can't
    /// over-shoot the floor into Focus until the buckets have fully collapsed to per-photo.
    static func streamPinch(factor: CGFloat, isAtFeedFloor: Bool) -> StreamPinchOutcome {
        // Apple's MagnificationGesture: factor > 1 ⇒ fingers spreading (zoom IN / closer).
        if isAtFeedFloor && factor > 1.0 { return .enterFocus }
        return .stream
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
