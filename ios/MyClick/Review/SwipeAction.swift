// MyClick/Review/SwipeAction.swift
import CoreGraphics

enum SwipeAction: Equatable { case save, discard, skip, undo, none }

/// Map a drag translation to a committed action once it passes `threshold`. The dominant axis
/// decides: horizontal (left or right) = browse (non-destructive, handled separately by the
/// carousel), vertical up past threshold = discard, vertical down past threshold = save.
func swipeAction(translation t: CGSize, threshold: CGFloat) -> SwipeAction {
    if abs(t.width) >= abs(t.height) {
        // Horizontal dominant -> browsing; handled by the onBrowse callbacks, not a triage action.
        return .none
    } else {
        if t.height <= -threshold { return .discard }   // swipe UP = trash
        if t.height >= threshold  { return .save }      // swipe DOWN = keep
    }
    return .none
}

/// Map an upward drag distance to a 0...1 pixelation amount for the discard preview.
/// The live card progressively pixelates as it is dragged UP (toward discard); it is fully
/// pixelated a bit past the discard threshold (at 1.3x threshold), so the hand-off into the
/// trash pour starts from a fully blocky card. Zero or downward drag -> 0; clamped to 1 above
/// 1.3x threshold upward.
func discardPixelateAmount(dragHeight: CGFloat, threshold: CGFloat) -> CGFloat {
    guard threshold > 0 else { return 0 }
    return min(1, max(0, -dragHeight / (threshold * 1.3)))
}

/// Map a downward drag distance to the LIVE discard SCALE the card shows while being dragged down
/// (FIX 2). The discard's deep shrink barely read on a DRAG because the pour started from the released
/// (already-near-the-trash) offset, so the 1->deep scale span was foreshortened into a short, quick
/// pour; on a TAP the pour ran the full distance from screen centre and the shrink read deep. The fix
/// is the discard mirror of `saveDragFold`: shrink the live card PROGRESSIVELY as it is dragged down,
/// tied to the SAME normalised amount the pixelation uses (`discardPixelateAmount`), so by release the
/// card is already partly shrunk. `DiscardShatter` is then handed this drag-end scale and CONTINUES
/// the shrink from it down to the same deep in-bin scale (no jump back to full size) — so the total
/// shrink reads the same whether tapped (full-from-centre) or dragged (pre-shrunk, then continued).
/// Returns 1 at rest / downward drag; reaches `1 - maxShrink` at full pixelation (a bit past threshold).
/// `maxShrink` is device-tunable: how much of the shrink happens DURING the drag before the pour
/// continues the rest.
func discardDragShrink(dragHeight: CGFloat, threshold: CGFloat, maxShrink: CGFloat = 0.45) -> CGFloat {
    let amount = discardPixelateAmount(dragHeight: dragHeight, threshold: threshold)
    return 1 - maxShrink * amount
}

/// Map a downward drag distance to a 0...1 SAVE FOLD amount, the save mirror of
/// `discardPixelateAmount`. The card progressively folds as it is dragged DOWN (toward save),
/// driven live by the drag; it is fully folded a bit past the save threshold (at 1.3x threshold), so
/// the hand-off into the folder continues seamlessly from a nearly-folded card. Upward or zero
/// drag -> 0 (no fold); clamped to 1 above 1.3x threshold downward.
///
/// Build 59: the FOLD is no longer used by the save EXIT (the Settle/Frame beats keep the photo
/// sharp and don't fold). `saveDragProgress` now drives the live save drag-shrink (the mirror of
/// `discardPixelateAmount` -> `discardDragShrink`); this fold helper is retained for any caller that
/// still wants the folded preview but is no longer wired into the live down-drag.
func saveDragFold(dragHeight: CGFloat, threshold: CGFloat) -> CGFloat {
    guard threshold > 0 else { return 0 }
    guard dragHeight > 0 else { return 0 }
    return min(1, dragHeight / (threshold * 1.3))
}

/// Map a DOWNWARD drag distance to a 0...1 save progress — the exact save mirror of
/// `discardPixelateAmount` (which maps the UP drag). Zero or upward drag -> 0; clamped to 1 a bit
/// past the save threshold (at 1.3x threshold). Build 59: this is the single normalised amount the
/// live save drag-shrink reads, so the down-drag (save) gets the SAME visible "pull the photo in"
/// shrink the up-drag (discard) already has.
func saveDragProgress(dragHeight: CGFloat, threshold: CGFloat) -> CGFloat {
    guard threshold > 0 else { return 0 }
    return min(1, max(0, dragHeight / (threshold * 1.3)))
}

/// Map a DOWNWARD drag distance to the LIVE save SCALE the card shows while being dragged down
/// (build 59) — the exact mirror of `discardDragShrink` for the up-drag discard. Save previously had
/// NO visible drag-shrink (only the fold), so the down-drag read flat next to the discard's live
/// shrink. This shrinks the live card PROGRESSIVELY as it is dragged down, tied to `saveDragProgress`,
/// so by release the photo is already partly pulled in; the save commit beat (Settle/Frame) then
/// CONTINUES the shrink from this drag-end scale down to its small filed size (no jump back to full).
/// Returns 1 at rest / upward drag; reaches `1 - maxShrink` at full progress. `maxShrink` matches the
/// discard's default so the two drags read symmetrically.
func saveDragShrink(dragHeight: CGFloat, threshold: CGFloat, maxShrink: CGFloat = 0.45) -> CGFloat {
    let amount = saveDragProgress(dragHeight: dragHeight, threshold: threshold)
    return 1 - maxShrink * amount
}

/// Geometry for the fit-to-width review SCRUBBER (`UpcomingStrip`, CHANGE 1). The strip shows EVERY
/// tray item on screen at once (no ScrollView), so the thumb size SHRINKS as the count grows and the
/// WHOLE row is always bounded to the screen width — that's the fix for the off-screen side-controls
/// bug. The returned values are pure functions of the count + available width so they can be
/// unit-tested and shared by the layout and the x->index mapping.
///
/// Layout model: thumbs are positioned by their CENTRES, evenly distributed across the strip's
/// content span (from the first centre at `edgeInset + thumb/2` to the last at
/// `availableWidth - edgeInset - thumb/2`). The centre-to-centre pitch (`stride`) therefore shrinks
/// as the count grows; at extreme counts it drops below the (clamped) thumb width so neighbouring
/// thumbs OVERLAP slightly rather than overflowing the screen. The thumb itself is clamped to
/// `[minThumb, maxThumb]` so it caps for a few items and never visually vanishes on a long tray.
enum ScrubberLayout {
    /// Edge padding on each side of the strip; the first/last thumb CENTRE is inset by `edgeInset +
    /// thumb/2` from the respective edge.
    static let edgeInset: CGFloat = 16
    /// Resting gap between thumbs used to size the thumb when there's plenty of room. Once the strip
    /// saturates, the centre pitch (`stride`) compresses past this toward overlap.
    static let spacing: CGFloat = 8
    /// Floor so thumbs never visually vanish on a long tray, and ceiling so a few items don't balloon.
    static let minThumb: CGFloat = 22
    static let maxThumb: CGFloat = 56

    /// The rendered side length of each square thumb. Sized so that — at the resting `spacing` — all
    /// `count` thumbs would fit the content width, then clamped to `[minThumb, maxThumb]`. As `count`
    /// grows it shrinks toward `minThumb`; with few items it caps at `maxThumb`.
    static func thumbWidth(forCount count: Int, availableWidth: CGFloat) -> CGFloat {
        guard count > 0 else { return maxThumb }
        let content = availableWidth - 2 * edgeInset - spacing * CGFloat(count - 1)
        let fit = content / CGFloat(count)
        return min(maxThumb, max(minThumb, fit))
    }

    /// The centre-to-centre pitch. The first centre sits at `edgeInset + thumb/2` and the last at
    /// `availableWidth - edgeInset - thumb/2`; the `count - 1` gaps between them divide that span
    /// evenly. This NEVER exceeds the strip, because the span itself is bounded by `availableWidth`.
    /// At saturation the pitch falls below `thumb`, so thumbs overlap a touch (acceptable) instead of
    /// pushing the row — and the Save/Undo controls — off-screen.
    static func stride(forCount count: Int, availableWidth: CGFloat) -> CGFloat {
        guard count > 1 else { return 0 }
        let thumb = thumbWidth(forCount: count, availableWidth: availableWidth)
        let span = availableWidth - 2 * edgeInset - thumb   // first-centre ... last-centre distance
        return max(0, span) / CGFloat(count - 1)
    }

    /// The x of the CENTRE of thumb `i` in the strip's own coordinate space (origin at its left edge).
    static func centreX(_ i: Int, count: Int, availableWidth: CGFloat) -> CGFloat {
        let thumb = thumbWidth(forCount: count, availableWidth: availableWidth)
        let first = edgeInset + thumb / 2
        return first + stride(forCount: count, availableWidth: availableWidth) * CGFloat(i)
    }

    /// Map a horizontal touch position `x` (strip coordinate space) to a clamped item index by
    /// rounding to the nearest thumb CENTRE — using the SAME stride the layout uses, so the focused
    /// item is exactly the one the finger is over, edge to edge, at any count.
    static func index(forX x: CGFloat, count: Int, availableWidth: CGFloat) -> Int {
        guard count > 0 else { return 0 }
        let s = stride(forCount: count, availableWidth: availableWidth)
        guard s > 0 else { return 0 }   // single item (or zero span): always index 0
        let thumb = thumbWidth(forCount: count, availableWidth: availableWidth)
        let first = edgeInset + thumb / 2
        let i = Int(((x - first) / s).rounded())
        return min(max(0, i), count - 1)
    }
}

/// Pick the pre-rendered pixelation level to show during the discard DRAG, and how much to blend
/// toward the next coarser one (CHANGE 2). Given a normalised progress 0...1 across the drag and the
/// number of selectable levels (the fine -> standard window: levels 0...stop), returns the lower
/// index and a 0...1 blend toward index+1. At progress 0 the block size is the FINEST level (index
/// 0); at progress 1 it lands exactly on the standard level (`stop`), where the drag ends and the
/// pour begins. Clamped at both ends so the released drag and the pour start on the same block size.
/// `stop` is the index of the standard level (e.g. 2 = w/24 in a 5-level [w/48, w/34, w/24, w/13,
/// w/7] set); the drag only ever ramps across levels 0...stop.
func discardDragLevel(progress: CGFloat, stop: Int) -> (lower: Int, blend: CGFloat) {
    guard stop > 0 else { return (0, 0) }
    let p = min(1, max(0, progress))
    let scaled = p * CGFloat(stop)         // 0 ... stop
    let lower = min(stop - 1, Int(scaled)) // last index whose window we're in (clamped so blend stays valid at p == 1)
    let blend = min(1, max(0, scaled - CGFloat(lower)))
    return (lower, blend)
}
