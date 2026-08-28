import CoreGraphics
import Foundation

/// PURE LAYOUT MATH for the Light Table — the sim-testable seams of the darkroom surface, lifted OUT of the
/// SwiftUI view bodies into stateless namespaces so a future wave regression-checks the geometry for free.
///
/// Every function here is byte-identical to the expression the view used to inline; the views now delegate to
/// these (a one-line forward each), so nothing user-visible moves. The split is purely so the law of the strip,
/// the laser feed, the fit-to-width line, the loupe clamps, and the take-back lift can be exercised without a
/// running view — the same discipline as `ScrollTransform` / `ScrubberLayout` elsewhere in the review surface.
///
/// These mirror the constants and arithmetic in `LightTableView` and `LightTableInspectEditor` and
/// `DryingLine`; the constants live with the views (where Carl tunes them) and are PASSED IN, so this file
/// holds no tunables of its own — it is the math, not the feel.

// MARK: - the law of the strip (heal geometry + rest position)

/// The position-driven strip's geometry: where each negative rests, and the DIRECTION-AWARE one-sided heal that
/// closes the gap behind a leaving frame. Extracted from `LightTableView.restX` / `healShift` (issue #18 — the
/// permanent gate for the build-358 one-sided-heal fix).
enum StripGeometry {
    /// The resting (no-drag) x-offset of the frame at absolute `index`: its slot distance from centre times the
    /// page step, plus the live horizontal strip translation. Mirrors `LightTableView.restX`. Negative indices
    /// (frames left of centre) and a non-zero `stripOffsetX` (paging) flow through the same expression.
    static func restX(index: Int, currentIndex: Int, pageStep: CGFloat, stripOffsetX: CGFloat) -> CGFloat {
        CGFloat(index - currentIndex) * pageStep + stripOffsetX
    }

    /// The DRAG-TIME HEAL shift for the frame at absolute `index` — direction-aware and ONE-SIDED (the build-358
    /// fix). Mirrors `LightTableView.healShift`. The successor side (the right tail, unless the LAST negative is
    /// leaving — then the left tail) advances a FULL `pageStep` at `heal == 1`; the non-successor side never
    /// moves; the centre (`delta == 0`) never moves; and the whole tail on the moving side shifts identically
    /// (rigidity). `frameCount` is `session.negativeFrames.count` (so "is the leaver the last negative?" is
    /// `currentIndex == frameCount - 1`); `heal` is the effective heal (live heal OR the release-leg boost).
    static func healShift(index: Int, currentIndex: Int, frameCount: Int, pageStep: CGFloat, heal: Double) -> CGFloat {
        guard heal > 0 else { return 0 }
        let delta = index - currentIndex
        guard delta != 0 else { return 0 }
        let successorIsRight = currentIndex < frameCount - 1
        if successorIsRight {
            guard delta > 0 else { return 0 }            // the left side holds still — already at rest
            return -CGFloat(heal) * pageStep              // the right tail advances together, a full step
        } else {
            guard delta < 0 else { return 0 }            // last negative leaving: the LEFT tail steps in
            return CGFloat(heal) * pageStep
        }
    }
}

// MARK: - room staging (the switch-on park / throw-in offset)

/// The ROOM OPEN/CLOSE staging geometry — where the whole rigid reel sits as one body during the warm-up
/// (parked off-screen, the film ABSENT) versus at rest (thrown in, dead-centre). Extracted from
/// `LightTableView.rollInOffsetX` (issue #153 item 18 — the strip must be COMPLETELY ABSENT through the
/// warm-up, including the outer cross-dissolve). The view delegates to this so the park distance is pinned:
/// a future wave can prove the strip clears the glass without a running view.
enum RoomStaging {
    /// The roll-in x-offset of the WHOLE reel container. At rest (`filmIn`) the reel sits dead-centre (0); during
    /// the warm-up (`!filmIn`) it parks fully off-screen right at `screenWidth + pageStep` — a full screen-width
    /// past dead-centre PLUS one page step, so even the LEFT-spilling neighbour (centre at `-pageStep`) clears
    /// the right edge of the glass. Mirrors `LightTableView.rollInOffsetX`.
    static func rollInOffsetX(filmIn: Bool, screenWidth: CGFloat, pageStep: CGFloat) -> CGFloat {
        filmIn ? 0 : screenWidth + pageStep
    }

    /// Is the parked reel COMPLETELY off the right edge of the glass (issue #153 item 18)? The reel is a band of
    /// plates centred at `screenWidth/2`, offset by the park; the LEFT-MOST visible content during the park is
    /// the left-spilling neighbour, whose centre sits one `pageStep` left of the reel centre and whose own left
    /// edge is a further `plateWidth/2` left. The reel is absent iff that left-spilling neighbour's LEFT edge is
    /// at or past the screen's right edge. With the park at `screenWidth + pageStep` this holds for any
    /// `plateWidth <= screenWidth + pageStep` (always true — `pageStep == plateWidth + filmGap >= plateWidth`),
    /// so the warm-up provably shows no film on any device. Pure predicate over the staged geometry.
    ///
    /// BOUNDARY NOTE (issue #153 item 18): the supported fleet clears with MARGIN, not merely flush. Production
    /// `plateWidth` is 320 and the min supported screen width is 375 (iPhone 12+), so the left neighbour's left
    /// edge sits a comfortable `screenWidth - plateWidth` past the right edge. Only at `screenWidth == plateWidth`
    /// (the untargeted 320pt case) does the predicate sit exactly on its `>=` boundary — flush, zero margin. A
    /// future plate-width bump that pushed `plateWidth` past the min supported screen width would cross that
    /// boundary and silently re-expose the reel during warm-up; keep `plateWidth <= 375`.
    static func isReelFullyOffScreen(screenWidth: CGFloat, pageStep: CGFloat, plateWidth: CGFloat) -> Bool {
        let park = rollInOffsetX(filmIn: false, screenWidth: screenWidth, pageStep: pageStep)
        let reelCentreX = screenWidth / 2 + park
        let leftNeighbourLeftEdge = reelCentreX - pageStep - plateWidth / 2
        return leftNeighbourLeftEdge >= screenWidth
    }

    /// Is the "shredded — undo" capsule shown (issue #153 item 21)? It shows ONLY when a shred is pending AND the
    /// loupe is closed. The `inspecting == nil` half is the load-bearing fence: the capsule's top-level overlay
    /// renders ABOVE the inspect surface, so an ungated capsule would float over the loupe (breaking "the loupe
    /// stands alone") and, tapped, would `cancelShred` a frame back into the reel the live loupe reads from. The
    /// view's overlay condition forwards to this so the gate is one regression-checkable predicate, not a body
    /// detail. Mirrors `LightTableView`'s `if inspecting == nil, let id = pendingUndo` overlay.
    static func undoCapsuleVisible(hasPendingUndo: Bool, inspecting: Bool) -> Bool {
        hasPendingUndo && !inspecting
    }

    /// THE TAKE-BACK WINDOW'S REMAINING FRACTION (issue #153 item 32 — the undo moves to a top-right disc whose
    /// DRAINING RING reads the window closing). Carl moved the undo out of the thumb's shred lane to a round icon
    /// top-right, paired with the power switch top-left; the 4-second take-back window now renders as a circular
    /// progress stroke that EMPTIES as the window runs out — shape and motion carry the meaning, one quiet colour,
    /// no colour-coding. This is the pure law of that stroke: given `elapsed` seconds since the shred was armed and
    /// the total `window` length, it returns the fraction of ring that should still be drawn — 1.0 the instant the
    /// shred is armed (full ring, the whole window ahead), draining LINEARLY to 0.0 exactly as the window closes and
    /// the shred auto-confirms. Clamped to 0…1 so a late tick (or a degenerate non-positive `window`) can never draw
    /// a ring longer than full or shorter than empty. The view animates a trim from 1 → 0 with a linear curve of the
    /// SAME `window` duration the auto-confirm task waits, so the ring reaching empty and the window elapsing are the
    /// same instant; this function pins that mapping so the stroke and the timer can never drift apart.
    static func undoWindowRemaining(elapsed: Double, window: Double) -> Double {
        guard window > 0 else { return 0 }
        let remaining = (window - elapsed) / window
        return min(max(remaining, 0), 1)
    }
}

// MARK: - Mode B attended import grid

/// Pure state law for ADR-0026's attended Mode B filling grid. The view owns the pictures and animation; this
/// namespace owns the testable mapping from importer ticks + sealed frames to cell states and edge progress.
enum ModeBImportGrid {
    enum CellState: Equatable {
        case ready
        case active
        case queued
        case failed
    }

    /// Build exactly one cell per picked item. Sealed frames occupy the front of the grid as real pictures;
    /// attempted-but-unsealed items become visible failures; the next unattempted item is the active work area.
    static func cellStates(total: Int, done: Int, failed: Int, sealedCount: Int) -> [CellState] {
        let total = max(0, total)
        guard total > 0 else { return [] }
        let done = min(max(0, done), total)
        let sealed = min(max(0, sealedCount), done)
        let failed = min(max(0, failed), max(0, done - sealed))
        return (0..<total).map { index in
            if index < sealed { return .ready }
            if index < sealed + failed { return .failed }
            if index == done, done < total { return .active }
            return .queued
        }
    }

    /// The cell a long attended import should keep visible: the current active item, or the last item once done.
    static func activeCellIndex(total: Int, done: Int) -> Int? {
        guard total > 0 else { return nil }
        return min(max(0, done), total - 1)
    }

    /// Split a 0...1 progress value into the four clockwise edge segments used by the import cells.
    static func edgeFractions(progress: Double) -> (top: Double, right: Double, bottom: Double, left: Double) {
        let p = min(max(progress, 0), 1)
        return (
            top: min(p, 0.25) / 0.25,
            right: min(max(p - 0.25, 0), 0.25) / 0.25,
            bottom: min(max(p - 0.5, 0), 0.25) / 0.25,
            left: min(max(p - 0.75, 0), 0.25) / 0.25
        )
    }
}

// MARK: - the laser feed (geographic cut progress)

/// The laser-curtain cut's GEOGRAPHY — how much of the plate has fed up past the beam, clamped 0…1. Extracted
/// from `LightTableView.feedFraction` so the geographic-cut clamp is pinned (issue #18 — laser-curtain item 4).
enum LaserFeed {
    /// The plate's TOP-edge y in the strip's local frame for a centre that follows the finger by `dragY`
    /// (negative when up): `dragY - plateHeight/2`. Mirrors `LightTableView.plateTopLocal`.
    static func plateTopLocal(dragY: CGFloat, plateHeight: CGFloat) -> CGFloat {
        dragY - plateHeight / 2
    }

    /// The FED-THROUGH fraction — cut progress BY GEOGRAPHY, no mapping constant: `(beamY - plateTopY) /
    /// plateHeight`, clamped 0…1. 0 while the plate top is still below the beam; 1 once the whole plate has fed
    /// up past it. Mirrors `LightTableView.feedFraction`.
    static func feedFraction(dragY: CGFloat, beamYLocal: CGFloat, plateHeight: CGFloat) -> Double {
        let top = plateTopLocal(dragY: dragY, plateHeight: plateHeight)
        let f = (beamYLocal - top) / plateHeight
        return min(max(Double(f), 0), 1)
    }

    /// The APERTURE-PASSED CUTOFF (issue #153 item 2 — the empty-band fix). The plate is a film frame: a black
    /// rebate band of height `rebate` top AND bottom, with the PICTURE aperture between them. As the plate feeds
    /// up through the beam, the picture passes first; below the beam the remainder shrinks to JUST the bottom
    /// rebate band — a pictureless black sprocket sliver that the cut composition keeps drawing for the rest of
    /// the release leg (the rig's "empty film band" parked at strip height for ~0.7s).
    ///
    /// This returns the feed fraction at which the picture aperture's BOTTOM edge has fully crossed up past the
    /// beam, so past it the below-beam render is pure rebate and must clear. Geometry: with the plate centre at
    /// `beam + height/2 - progress*height`, the plate bottom edge is `progress*height` below that-plus-half, and
    /// the aperture bottom sits `rebate` above the plate bottom. Setting the aperture bottom == beam gives
    /// `progress == (height - rebate) / height == 1 - rebate/height`. Independent of the beam y (it cancels), so
    /// it is a pure function of the plate geometry. Clamped to [0,1] for degenerate insets.
    static func aperturePassedFraction(plateHeight: CGFloat, rebate: CGFloat) -> Double {
        guard plateHeight > 0 else { return 1 }
        let f = (plateHeight - rebate) / plateHeight
        return min(max(Double(f), 0), 1)
    }
}

// MARK: - laser curtain placement (DI-anchored beam in the strip's centred frame)

/// Pure placement for the shred-laser row. The curtain view is framed to the FULL glass and then offset by the
/// same `centreOffset` as the filmstrip; `beamYLocal` therefore subtracts that offset so the dots sit at a fixed
/// screen-y just below the Dynamic Island. Render and gesture paths must feed the SAME live `(glassHeight,
/// centreOffset)` pair — a deferred snapshot of `geo.size` paired with a newer strip lift is what parked the
/// idle lasers on the sprocket row (build 2070 filmstrip regression).
enum LaserCurtainGeometry {
    /// Pre-measure fallback: a fixed gap above the resting plate top, so a cut that fires before first layout
    /// still has a real beam.
    static func fallbackBeamYLocal(plateHeight: CGFloat) -> CGFloat {
        -plateHeight / 2 - 90
    }

    /// Dynamic Island bottom in full-glass screen-y, floored at 5.5% of the glass when the top inset is missing.
    static func dynamicIslandBottomY(glassHeight: CGFloat, safeTop: CGFloat, beamBelow: CGFloat) -> CGFloat {
        max(safeTop, glassHeight * 0.055) + beamBelow
    }

    /// Beam y in the strip's LOCAL (centred) frame. `glassHeight` and `centreOffset` must be the same values the
    /// `LaserCurtain` frame / `.offset(y:)` use on that body pass.
    static func beamYLocal(glassHeight: CGFloat,
                           centreOffset: CGFloat,
                           safeTop: CGFloat,
                           beamBelow: CGFloat,
                           plateHeight: CGFloat) -> CGFloat {
        guard glassHeight > 0 else { return fallbackBeamYLocal(plateHeight: plateHeight) }
        let diBottom = dynamicIslandBottomY(glassHeight: glassHeight, safeTop: safeTop, beamBelow: beamBelow)
        return diBottom - glassHeight / 2 - centreOffset
    }

    /// Where the beam lands on the glass after the curtain's centreOffset is applied. When `glassHeight` /
    /// `centreOffset` match the curtain's frame + offset, this equals the DI bottom (the idle laser table).
    static func beamScreenY(glassHeight: CGFloat,
                            centreOffset: CGFloat,
                            safeTop: CGFloat,
                            beamBelow: CGFloat,
                            plateHeight: CGFloat) -> CGFloat {
        let local = beamYLocal(glassHeight: glassHeight, centreOffset: centreOffset, safeTop: safeTop,
                               beamBelow: beamBelow, plateHeight: plateHeight)
        return glassHeight / 2 + centreOffset + local
    }
}

// MARK: - the laser kerf (12 edge-inset beams cut 13 narrower shreds; issue #153 item 24)

/// THE LASER KERF GEOMETRY (issue #153 item 24, Carl 2026-06-11 — supersedes the old fixed 16-column split).
/// The trimmer no longer cuts the plate into 16 flush columns; it fires a row of `beamCount` laser beams that
/// each VAPORISE a channel the width of the beam, leaving the shreds between them PHYSICALLY NARROWER than a
/// clean geometric split. Carl's three physics, honoured exactly:
///   (a) DOUBLE the beams — `beamCount == 12` (the view passes its `laserDotCount`), so the comb reads as a
///       real trimmer's beam row, not a sparse handful.
///   (b) EDGE-INSET — the far-left and far-right beams are inset from the plate edges by `edgeInset`, never on
///       the very edge ("then it means it's sort of trimming the edge, which is not natural"). So the 12 beams
///       cut 12 channels STRICTLY INSIDE the plate → 13 shreds, and the two outermost shreds keep their
///       UNCUT outer edges (plate edge … first/last beam's outer kerf wall).
///   (c) KERF — each beam removes a channel `kerfWidth` wide (tied to the beam/dot diameter), so above the beam
///       the slices are separated by kerf-wide GAPS (the vaporised channel) and each shred is narrower than a
///       clean split by the kerf it lost on each cut side. Conservation: the 13 shreds + 12 channels tile the
///       plate exactly (`sum(shreds) + sum(channels) == plateWidth`), so nothing is invented and nothing lost.
///
/// All geometry is in PLATE-POINT space (origin top-left of the plate, x in `0…plateWidth`); the renderer maps
/// these to image pixels for the crop and to on-screen offsets for the lift. Pure so the suite pins the count
/// (13 shreds / 12 channels), the kerf-width conservation, the edge insets, and the symmetry without a view.
enum Kerf {
    /// The x-centres of the `beamCount` beams across the plate, edge-inset on both sides: the first beam sits at
    /// `edgeInset`, the last at `plateWidth - edgeInset`, the rest spread evenly between (issue #153 item 24a/b).
    /// A single beam degenerately sits dead-centre; zero beams returns empty. The dots, the channels, and the
    /// shred walls all derive from THIS, so the comb, the cut, and the crop can never drift apart.
    static func beamCentresX(plateWidth: CGFloat, beamCount: Int, edgeInset: CGFloat) -> [CGFloat] {
        guard beamCount > 0 else { return [] }
        guard beamCount > 1 else { return [plateWidth / 2] }
        let span = plateWidth - 2 * edgeInset            // first-centre … last-centre distance
        let step = span / CGFloat(beamCount - 1)
        return (0..<beamCount).map { edgeInset + CGFloat($0) * step }
    }

    /// The `beamCount` CHANNEL rects — the vaporised gaps, one per beam, each `kerfWidth` wide and centred on its
    /// beam, full plate height (issue #153 item 24c). These are the kerf the laser removes; above the beam the
    /// shreds are separated by exactly these. Returned in left-to-right order.
    static func channelRects(plateWidth: CGFloat, plateHeight: CGFloat,
                             beamCount: Int, edgeInset: CGFloat, kerfWidth: CGFloat) -> [CGRect] {
        let half = kerfWidth / 2
        return beamCentresX(plateWidth: plateWidth, beamCount: beamCount, edgeInset: edgeInset).map { cx in
            CGRect(x: cx - half, y: 0, width: kerfWidth, height: plateHeight)
        }
    }

    /// The `beamCount + 1` SHRED rects — the slices LEFT BEHIND between (and outside) the channels, each narrower
    /// than a clean geometric split by the kerf it lost on its cut side(s) (issue #153 item 24c). Shred 0 runs
    /// from the plate's left edge to the first beam's left kerf wall (its outer edge UNCUT, item 24b); shred k
    /// (1…beamCount-1) runs between beam k-1's right wall and beam k's left wall; the last shred runs from the
    /// final beam's right wall to the plate's right edge (outer edge UNCUT). With the 12 beams edge-inset there
    /// are 13 shreds. Conservation holds by construction: the shreds and channels alternate and tile `0…plateWidth`.
    /// Clamped to non-negative widths so a pathological kerf wider than the channel spacing can't invert a rect.
    static func shredRects(plateWidth: CGFloat, plateHeight: CGFloat,
                           beamCount: Int, edgeInset: CGFloat, kerfWidth: CGFloat) -> [CGRect] {
        let centres = beamCentresX(plateWidth: plateWidth, beamCount: beamCount, edgeInset: edgeInset)
        guard !centres.isEmpty else {
            return [CGRect(x: 0, y: 0, width: max(0, plateWidth), height: plateHeight)]
        }
        let half = kerfWidth / 2
        var rects: [CGRect] = []
        rects.reserveCapacity(centres.count + 1)
        // Each shred's LEFT wall is the previous channel's right edge (or the plate's left edge for shred 0);
        // its RIGHT wall is the next channel's left edge (or the plate's right edge for the last shred).
        var leftWall: CGFloat = 0
        for cx in centres {
            let rightWall = cx - half
            rects.append(CGRect(x: leftWall, y: 0, width: max(0, rightWall - leftWall), height: plateHeight))
            leftWall = cx + half                         // next shred starts past this beam's right kerf wall
        }
        rects.append(CGRect(x: leftWall, y: 0, width: max(0, plateWidth - leftWall), height: plateHeight))
        return rects
    }
}

// MARK: - the shred pass-through formation (item 26 — straight-through, no wave stagger)

/// THE SHRED FEED FORMATION (issue #153 item 26, Carl 2026-06-11). Once the kerf (`Kerf`, item 24) has decided
/// WHERE the 13 shreds are, this decides HOW they leave — and the answer is: in rigid formation, all together.
///
/// Carl, verbatim: "when the shredder hits, currently there's a wave distribution of the shreds through the
/// lasers, which is not actually aligned to physics. If this was a real-world example, the shreds would move to
/// the other side at the same height, literally across the screen, not in this wave pattern."
///
/// WHAT WAS WRONG. The cut used to apply a PER-SHRED stagger: each shred's effective progress was the global
/// progress MINUS a per-index delay (`delay(i) == i * staggerStep`), so shred 0 led, shred 12 trailed, and the
/// extra lift `staggered(i) * extraLift` differed across the comb — the shreds fanned up in a diagonal WAVE,
/// higher on one side than the other at the same instant. That is not how a strip of film fed straight up
/// through a horizontal laser row behaves: the whole strip is rigid, so every shred crosses the beam line at
/// the same moment and rises by the same amount. The stagger was a borrowed paper-shredder flourish, not the
/// physics of this room.
///
/// WHAT IT IS NOW. There is NO per-shred phase. Every shred shares the SAME global feed progress, so they all
/// lift by the SAME amount and emerge on the far side AT THE SAME HEIGHT — a rigid comb that translates straight
/// up, separated only by the kerf channels (`Kerf`, item 24, unchanged: same channels, widths, sparks). The
/// only horizontal structure is the kerf; the vertical motion is uniform. This namespace is the (tiny but
/// load-bearing) law that the lift is a pure function of the GLOBAL progress and is INDEPENDENT of the shred
/// index — pinned so a future wave can never silently reintroduce a per-index phase.
///
/// THE KNIT IS PRESERVED BY CONSTRUCTION. At `progress == 0` the extra lift is `0` for every shred (it always
/// was — `0 * extraLift == 0`), so the rest comb is pixel-identical to before; the parent's pull-back heal still
/// closes the strip whole. Retiring the stagger only changes the IN-FLIGHT distribution, never the rest state.
enum ShredFormation {
    /// The EXTRA upward lift (past the feed itself) of EVERY shred at the given global feed `progress` — a single
    /// value for the whole comb, INDEPENDENT of the shred index (item 26: rigid formation, same height). Linear in
    /// progress and floored at 0 (a degenerate negative progress can't push the comb downward). `progress` is the
    /// fed-through fraction (0 at first beam contact, 1 once the whole plate has passed); `extraLift` is the past-
    /// the-beam over-travel that carries the shreds off the screen top. Because there is no `i`, two shreds at the
    /// same progress lift identically — the regression the test pins against the old per-index `staggeredProgress`.
    static func extraLift(progress: Double, extraLift: CGFloat) -> CGFloat {
        max(0, CGFloat(progress)) * extraLift
    }

    /// The shred FADE at the given global feed `progress` — `1 - progress`, clamped to [0, 1], the SAME for every
    /// shred (item 26: the comb fades as one body, not in a per-index wave). At `progress == 0` the comb is fully
    /// opaque (the knit/rest state); at `progress == 1` it has faded out as it clears the screen top.
    static func opacity(progress: Double) -> Double {
        min(max(1 - progress, 0), 1)
    }
}

// MARK: - the fit-to-width drying line (the scrubber)

/// The drying line's FIT-TO-WIDTH scrubber layout — the compressed centre-to-centre pitch, the centred run, and
/// the x->index focus mapping. Extracted from `DryingLine.compressedPitch` / `centreX` / `index` (issue #18 —
/// item 3). Reimplemented INLINE in `DryingLine` for the fixed-thumb peg look, so it is NOT `ScrubberLayout`
/// (which subtracts the thumb width and clamps differently); this namespace holds exactly the line's own math.
enum DryingLineLayout {
    /// The compressed centre-to-centre pitch: the even-span division (first-centre … last-centre divided by the
    /// gaps), capped at `restingPitch` so a few prints don't fan to the edges. Below the thumb width it overlaps.
    /// `count <= 1` returns `restingPitch` (no div-by-zero). Mirrors `DryingLine.compressedPitch`.
    static func compressedPitch(count: Int, width: CGFloat, edgeInset: CGFloat, restingPitch: CGFloat) -> CGFloat {
        guard count > 1 else { return restingPitch }
        let span = width - 2 * edgeInset                 // first-centre … last-centre distance
        let even = max(0, span) / CGFloat(count - 1)
        return min(restingPitch, even)
    }

    /// The x of the CENTRE of print `i`. The run is CENTRED: total run width is `(count-1)*pitch`, the first
    /// centre at `(width - run)/2`, each subsequent centre stepping by `pitch`. Mirrors `DryingLine.centreX`.
    static func centreX(_ i: Int, count: Int, pitch: CGFloat, width: CGFloat) -> CGFloat {
        let run = CGFloat(max(0, count - 1)) * pitch
        let first = (width - run) / 2
        return first + pitch * CGFloat(i)
    }

    /// Map a horizontal touch x to the nearest print index by rounding to the nearest centre with the SAME pitch
    /// the layout uses. Clamped to `[0, count-1]`; `count == 0` or `pitch <= 0` returns 0. Mirrors
    /// `DryingLine.index(forX:…)`.
    static func index(forX x: CGFloat, count: Int, pitch: CGFloat, width: CGFloat) -> Int {
        guard count > 0 else { return 0 }
        guard pitch > 0 else { return 0 }
        let run = CGFloat(max(0, count - 1)) * pitch
        let first = (width - run) / 2
        let i = Int(((x - first) / pitch).rounded())
        return min(max(0, i), count - 1)
    }
}

// MARK: - the loupe (inspect zoom / dismiss / pan clamps)

/// The full-screen loupe's PURE clamps — the photo-zoom clamp (fit…max), the below-fit dismiss mapping, the
/// release-threshold verdict, and the pan clamp at a given zoom. Extracted from `LightTableInspectEditor`'s
/// gesture handlers (issue #18 — loupe rebuild). The handlers mutate `@State`; these are the math underneath,
/// so the clamps are exercised without a running pinch.
enum InspectClamp {
    /// Clamp a raw photo zoom (committed × gesture magnification) to `[fit, maxZoom]`. Mirrors the
    /// `zoom = min(maxPhotoZoom, raw)` / `animateToZoom`'s `min(maxPhotoZoom, max(fitZoom, target))` clamp.
    static func clampedZoom(_ raw: CGFloat, fitZoom: CGFloat, maxZoom: CGFloat) -> CGFloat {
        min(maxZoom, max(fitZoom, raw))
    }

    /// BELOW FIT the whole frame dismisses: map the residual pinch (`raw < fit`) onto the frame scale, floored
    /// so the frame can't vanish under the finger and capped at the full-frame fit. Mirrors the
    /// `frameScale = max(frameDismissFloor, min(frameFitScale, raw))` mapping. (Only meaningful for `raw < fit`;
    /// at/above fit the photo zooms instead and the frame stays at fit.)
    static func dismissFrameScale(_ raw: CGFloat, floor: CGFloat, fitScale: CGFloat) -> CGFloat {
        max(floor, min(fitScale, raw))
    }

    /// The release verdict for a below-fit dismiss: released BELOW `releaseThreshold` exits to the table; at/above
    /// it springs back to the full frame. Mirrors the `raw < frameDismissReleaseThreshold` branch.
    static func dismissShouldExit(_ raw: CGFloat, releaseThreshold: CGFloat) -> Bool {
        raw < releaseThreshold
    }

    /// Clamp the pan so the zoomed photo stays DOCKED — its visible edges can never retreat INSIDE the aperture
    /// on either axis (issue #153 item 34, Carl: "the top edge is not docked or stuck to the edge of the film…
    /// up and down I can do, which is disconcerting"). At fit (or below) the pan is zero. Returned rather than
    /// mutated in place (the view writes the result into its `pan` state), so the clamp is pure.
    ///
    /// THE EXTENT MUST BE THE PHOTO'S, NOT THE APERTURE'S (the item-34 root cause). The photo is drawn at the
    /// aspect-fit rect `fitContent` (centred in the aperture, LETTERBOXED on its short axis — `fitContent.width <
    /// aperture.width` for a tall fit, or `fitContent.height < aperture.height` for a wide one), THEN magnified by
    /// `.scaleEffect(zoom)`. So the photo's real on-screen extent is `fitContent.dimension * zoom`, NOT
    /// `aperture.dimension * zoom`. The previous clamp used the APERTURE as the content extent, which on the
    /// letterboxed axis OVERSTATED the photo's height/width: at a zoom where the photo had not yet outgrown the
    /// aperture on that axis (`fitContent.dim * zoom <= aperture.dim`) the formula still reported a positive
    /// overflow and ALLOWED a pan, so the photo's letterboxed edge drifted in off the aperture wall — Carl's
    /// "vertical peel" (the photo was width-fit, so the vertical was the letterboxed axis; the horizontal docked
    /// fine because there `fitContent.width == aperture.width` and the old aperture-extent happened to be right).
    ///
    /// THE DOCK LAW. The visible window is the aperture; the content is centred (`pan == 0`) at `fitContent`. The
    /// overflow each axis is HALF the amount the zoomed content extends past the aperture — `max(0, (fitContent.dim
    /// * zoom - aperture.dim) / 2)` — and the pan is clamped to `±overflow`. When the zoomed content does NOT
    /// exceed the aperture on an axis the overflow is 0, so the pan on that axis is pinned to 0 and the content
    /// stays centred/docked (the floor); once it exceeds, the pan can travel exactly until the content edge meets
    /// the aperture edge and no further. Both axes obey the same law, so a letterboxed photo docks on the
    /// letterboxed axis exactly as it already did on the filled one.
    static func clampedPan(_ pan: CGSize, fitContent: CGSize, aperture: CGSize, zoom: CGFloat, fitZoom: CGFloat) -> CGSize {
        guard zoom > fitZoom + 0.001 else { return .zero }
        let overflowX = max(0, (fitContent.width * zoom - aperture.width) / 2)
        let overflowY = max(0, (fitContent.height * zoom - aperture.height) / 2)
        return CGSize(width: min(overflowX, max(-overflowX, pan.width)),
                      height: min(overflowY, max(-overflowY, pan.height)))
    }

    /// BACK-COMPAT FORWARD for the aperture-as-content callers (the photo exactly fills the aperture, no
    /// letterbox) — forwards with `fitContent == aperture`, byte-identical to the historical formula. The live
    /// loupe now passes the real `fitContent` (the aspect-fit rect size) so the letterboxed axis docks; this
    /// overload survives only for the no-letterbox regression baseline the suite already pins.
    static func clampedPan(_ pan: CGSize, aperture: CGSize, zoom: CGFloat, fitZoom: CGFloat) -> CGSize {
        clampedPan(pan, fitContent: aperture, aperture: aperture, zoom: zoom, fitZoom: fitZoom)
    }
}

// MARK: - the loupe film-frame region (the overscan fix, issue #153 item 13)

/// The full-screen loupe's FILM-FRAME REGION — the screen-shaped negative laid out INSIDE the safe area so BOTH
/// perforation rows are fully visible, pinned just inside the top/bottom safe edges. Extracted from
/// `LightTableInspectEditor.frameRegion` (wave-4 item 13 / Carl test item 11 — the bottom-perforation overscan).
///
/// THE BUG THIS PINS. The loupe is mounted as `LightTableView`'s `inspectOverlay`, one level below the top-level
/// surface inside the table's ZStack. A GeometryReader nested THERE reports `safeAreaInsets == .zero` (the parent
/// already consumed the safe area), so the old `frameRegion` — which read the loupe's OWN nested GeometryReader —
/// inset by only `safeEdgeMargin`, filled almost the whole screen, and clipped the BOTTOM sprocket-hole row at the
/// glass edge. The fix threads `LightTableView`'s MEASURED insets (top 101 / bottom 34 on the rig sim) down into
/// the editor and feeds them here, so the region clears the real insets on every device. Pure so the suite proves
/// the full rebate band (and its hole row) stays strictly inside the screen with real insets, without a view.
enum LoupeFrame {
    /// The film-frame region on screen: full screen WIDTH (the 35mm strip runs edge to edge; the rebate's holes
    /// tile across the width), inset vertically by the REAL safe insets plus a small `safeEdgeMargin` so the
    /// perforation rows clear the Dynamic Island / home indicator rather than tucking under them. Returned as a
    /// rect (origin + size) so the reel is positioned at its centre. Mirrors `LightTableInspectEditor.frameRegion`.
    static func region(screen: CGSize, safeTop: CGFloat, safeBottom: CGFloat, edgeMargin: CGFloat) -> CGRect {
        let top = safeTop + edgeMargin
        let bottom = safeBottom + edgeMargin
        let height = max(0, screen.height - top - bottom)
        return CGRect(x: 0, y: top, width: screen.width, height: height)
    }

    /// THE SAFE-AREA PREFERENCE for the loupe (issue #153 items 12 + 14 — the device-only invisible-chrome /
    /// collapsed-region bug). The loupe is mounted inside a safe-area-RESPECTING `.overlay`; the table's own body
    /// GeometryReader (and the loupe one level below it) reports `top == 0` ON DEVICE (the parent consumed the
    /// safe area), while the SIMULATOR reports the real insets — the divergence that hid the bug. The host
    /// captures the DEVICE-TRUE insets at the viewfinder root and threads them in; this picks the host value
    /// whenever it carries a real top inset (any notch/Island device has `hostTop > 0`), else falls back to the
    /// nested reader (the sim path, and any non-host caller that passed nothing). Pure tuple-in/tuple-out so the
    /// preference order is regression-checkable without a running view; the view forwards to it one-line.
    /// Returns the chosen (top, bottom) pair.
    static func loupeSafeArea(hostTop: CGFloat, hostBottom: CGFloat,
                              nestedTop: CGFloat, nestedBottom: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
        hostTop > 0 ? (hostTop, hostBottom) : (nestedTop, nestedBottom)
    }

    /// THE TRUE-SCREEN-SIZE PREFERENCE for the loupe (issue #153 item 22 — the horizontal-overflow root cause,
    /// build-394 device truth). The companion to `loupeSafeArea`: the loupe must lay out against the REAL glass
    /// size, not the size its OWN nested GeometryReader reports. The `-LoupeDiagnostic` dump caught the device
    /// lie cold — on Carl's iPhone 17 Pro the nested reader reported the screen as `583.5 x 892` where the real
    /// glass is `~402 x 874`: the WIDTH was inflated ~45% (height near-honest), so the film region, the aperture,
    /// the aspect-fit, AND the chrome all computed against a phantom width. Measured consequence: the photo's midX
    /// sat ~43pt left of the aperture centre (the "overflow"), and the top-right exit disc ran off past the 402pt
    /// edge (x 562…608). The host captures the device-TRUE size at the viewfinder root (the same root that
    /// captures `deviceSafeArea`, where the size is still real) and threads it in; this picks the HOST size
    /// whenever it is a real positive size that DISAGREES with the nested reader (the device path), else falls
    /// back to the nested reader (the sim path, where the nested size IS the real glass, and any non-host caller
    /// that passed `.zero`). Pure size-in/size-out so the preference order is regression-checkable without a
    /// running view; the view forwards to it one-line.
    ///
    /// "DISAGREES" is a tolerance, not exact equality: a sub-point float difference between two readers of the
    /// same real glass must NOT trip the host path (that would make the sim, where host is `.zero`, prefer the
    /// zero and collapse). The host is only chosen when it is positively sized AND differs from the nested width
    /// or height by more than `agreeTolerance` — the 181.5pt device divergence clears it by a mile; a rounding
    /// wobble does not. When the host is `.zero` (non-host caller / preview) it is never positively sized, so the
    /// nested reader always wins there.
    static func loupeScreenSize(hostSize: CGSize, nestedSize: CGSize,
                                agreeTolerance: CGFloat = 1) -> CGSize {
        guard hostSize.width > 0, hostSize.height > 0 else { return nestedSize }
        let disagrees = abs(hostSize.width - nestedSize.width) > agreeTolerance
            || abs(hostSize.height - nestedSize.height) > agreeTolerance
        return disagrees ? hostSize : nestedSize
    }

    /// The INTER-FRAME BLACK BAND's vertical inset from a frame's top/bottom edge (issue #153 item 13 — the
    /// divider-to-the-perforations fix). The perforation row is centred in the `rebate` band, so its INNER edge
    /// (nearest the picture) sits `(rebate + holeHeight) / 2` from the frame's outer edge. The loupe's
    /// inter-frame black ribbon insets by THIS, not by the full `rebate`, so the black between photos reaches
    /// all the way up to the sprocket holes — matching the external strip — while stopping flush against them
    /// (never behind, so the holes still reveal the backdrop). Pure so the band's reach is regression-checkable:
    /// it must clear the picture band (>= rebate) AND stop at/above the hole row's inner edge (never deeper).
    static func interFrameBandInset(rebate: CGFloat, holeHeight: CGFloat) -> CGFloat {
        (rebate + holeHeight) / 2
    }
}

/// THE LOUPE'S BOTTOM CHROME STACK — the ONE anchor both bottom rows read.
///
/// THE BUG THIS PINS. The loupe grew its two bottom bands at different times and they ended up anchored to
/// DIFFERENT things. `ef2f9d7d` (AF4) seated the Lens/Provenance band's bottom edge on the photo's aspect-fit
/// bottom so it would stop floating far below a letterboxed picture — but the play/scrub transport stayed pinned
/// to the SCREEN bottom by `max(safeBottom, 12) + 64`. That `+ 64` had been the BAND's clearance back when the
/// band was screen-pinned too; once AF4 moved the band onto the picture edge the number meant nothing. Measured
/// consequence on a 402x874 glass (safe 59 / 34) with a 16:9 landscape video: the band landed at 528.6…562.6 and
/// the transport at 711…776 — the band 148pt ABOVE the transport, i.e. the two rows rendered in the WRONG ORDER,
/// with the transport hanging off the screen bottom while the band hung off the photo. ONE anchor for both rows
/// fixed that and still does; which anchor it is has changed twice since (AF4's picture bottom, then the screen
/// bottom below), and the ordering guarantee has survived both because the rows are placed from one line.
///
/// AF4's OTHER MOVE — the band's bottom ON the picture's bottom edge, so the band lay over the photo — was read
/// as a second defect at the time and "fixed" by reserving space for it; C3 restored it deliberately, because
/// reserving for the band is what made the photo pulse. In the LOUPE that anchor is gone again (below): the
/// band's bottom is the screen's floor. On the FILMSTRIP it stands — the strip band still seats on the centred
/// plate's picture-aperture bottom, device-tested and passed, and nothing here touches it.
///
/// THE MODEL, AS OF THE SCREEN-BOTTOM STACK (Carl 2026-07-27). BOTH ROWS ARE OVERLAYS ANCHORED TO THE BOTTOM OF
/// THE SCREEN, STACKED, AND THE PICTURE RESERVES NOTHING FOR EITHER. In his words: "in the Loupe, could we not
/// show the Lens bar and the Play Controls for videos and simply align them with the bottom of the screen,
/// stacked on each other. They will be an overlay so if the photo/video needs to go underneath them it can. That
/// way we will not have any movement or resizing."
///
///   - the Lens/Provenance BAND's bottom edge sits on `region.maxY` — the film region's floor, which is the
///     glass bottom already inset by the real safe-area inset plus `safeEdgeMargin`, so it clears the home
///     indicator. It is the row NEAREST the screen edge.
///   - the play/scrub TRANSPORT is stacked directly ABOVE it: its bottom edge is the band's TOP edge. Same
///     order the two rows have always drawn in; only the anchor changed.
///
/// BOTH Ys ARE CONSTANTS FOR A GIVEN REGION. They do not read the picture, the media type, the clip's
/// readiness, the zoom, or each other's mounted-ness. A still shows the band alone at the screen bottom and
/// nothing shifts; pinching past fit hides the band and the transport does NOT slide down into its place. That
/// is the "no movement" half of the instruction, and it is why `placement` has no `hasTransport` / `hasBand`
/// argument to gate on.
///
/// WHY C3's LOUPE HALF WAS REPLACED. C3 (2026-07-26 — "I want no photo resize") stopped the resizing by making
/// the transport's reserve UNCONDITIONAL: the aperture surrendered `transportHeight` whether or not a transport
/// was mounted. It did hold the photo still, and its FILMSTRIP half was device-tested and PASSED (and is
/// untouched — see `LightTableControlBandLayout`). But on device the loupe half cost every STILL a permanent
/// 65pt to an empty strip, and the founder rejected it as annoying. The reserve is now ZERO in every state, so
/// the photo uses the FULL region: still or video, transport mounted or not, clip loading or ready, at fit or
/// zoomed, portrait or landscape. That is the whole point of this change — the picture's size cannot depend on
/// what chrome is showing.
///
/// THIS IS NOT A REVERSAL OF AN-T4 / OCD46 — READ THIS BEFORE "RESTORING" THE RESERVE. Carl DID reject the
/// play/scrub capsule overlaying the picture on device: it cut across a subject's hoodie. That rejection was
/// about the capsule seated against the PICTURE's bottom edge, which on a letterboxed photo rides UP into the
/// image — the capsule landed inside the frame with photo above AND below it. Anchoring to the SCREEN's bottom
/// is a different placement: the loupe aspect-FITS, so on almost every photo the stack lands in the letterbox
/// region BELOW the picture and touches no pixels at all. For the shapes where the picture does reach that far
/// down (a photo taller than the region's own aspect) the founder explicitly accepted the overlap in the same
/// sentence — "if the photo/video needs to go underneath them it can". So AN-T4 is honoured, not overturned; do
/// not re-derive a reserve from the AN-T4 note alone.
///
/// Pinch anchor, pan clamp and marker projection all read the SAME (now full-region) aperture, so they stay
/// coherent, and the tap un-projection reads the same rect the picture is drawn at.
///
/// THE SCRIM STILL ONLY DARKENS THE PICTURE. `7a888a36` constrained the band's gradient to the fitted picture's
/// WIDTH so it stopped painting black onto the `FrostedViewfinderBackdrop` (~163pt each side of a 16:9 photo in
/// landscape). Moving the row to the screen bottom opened the same hole VERTICALLY — the row now commonly sits
/// BELOW the picture — so `Placement` also returns how much of the scrim may paint (`bandScrim`). Where the row
/// is over the backdrop there is no scrim; the frosted backdrop plus the band's own text shadow carry the
/// labels. See `LightTableBandScrimExtent`.
///
/// THE TRANSPORT ROW'S COMPOSITION — the arithmetic behind `LoupeChromeStack.transportHeight`.
///
/// The loupe mounts exactly two rows into the transport slot, and they are the SAME capsule: a play/scrub line
/// over a caption line (`EmbeddedVideoPlaybackControls` for a plain video, `LivePhotoKeyPhotoScrub` for a Live
/// Photo). Spelling the terms out here — rather than writing `65` and describing it in prose — is what lets a
/// test prove the composed height still matches the thing being composed, and what makes a future change to the
/// slider height or padding move `transportHeight` WITH it instead of silently overflowing the seat and the Live
/// key-photo prompt's hang.
///
/// `captionRowHeight` is the one term no `.frame` imposes: it is the measured line height of the `.caption2`
/// monospaced-digit caption. It is stated as a constant and pinned by test rather than left implicit.
enum LoupeTransportRow {
    /// The scrub slider's explicit frame height, in both rows. The play/pause button beside it is 34pt, so the
    /// slider is what sets the line's height.
    static let sliderHeight: CGFloat = 36
    /// The capsule's internal `VStack` spacing between the scrub line and the caption line.
    static let rowSpacing: CGFloat = 4
    /// The `.caption2` monospaced-digit caption line's height. The line actually RENDERS at 13.33 at default
    /// Dynamic Type, so the real row measures 65.33 against a composed 65. The constant stays 13 deliberately: a
    /// third of a point is not a layout defect, and 65 is the figure every loupe chrome row has always been
    /// seated against — chasing the rounding would buy nothing visible.
    /// `LoupeKeyPhotoPromptTests` measures the real row and records both numbers.
    static let captionRowHeight: CGFloat = 13
    /// The row's `.padding(.vertical, _)`, applied top and bottom.
    static let verticalPadding: CGFloat = 6
    /// The row's own `.padding(.horizontal, _)` — the gap between the row's seat and its first/last glyph.
    ///
    /// NAMED SINCE A63 because something now has to reason about it. The row is seated at the PICTURE's edges
    /// (it used to be seated screen-wide and padded in by 22), and the band below it insets its text by
    /// `LoupeChromeStack.contentInset` from those same edges. For the sound glyph to sit over the Lens label
    /// rather than 12pt inboard of it, the row's OUTER pad has to be the difference — see
    /// `LoupeChromeStack.transportOuterInset`. A literal here made that arithmetic unstatable.
    static let horizontalPadding: CGFloat = 12

    /// The row's total height. Must equal `LoupeChromeStack.transportHeight` — that is the invariant.
    static var height: CGFloat {
        sliderHeight + rowSpacing + captionRowHeight + verticalPadding * 2
    }

    /// The height the row WOULD render at if it stacked extra children beneath the capsule, the way the Live
    /// scrubber's retired "Use shutter still" button did.
    ///
    /// Exists so the defect is expressible as a test rather than only as prose: with an empty list this is
    /// `height`, and any non-empty list exceeds the composed floor. Production passes nothing — there is no
    /// call site that stacks a child, and there must not be one.
    static func height(extraStackedChildren: [CGFloat], stackSpacing: CGFloat = 6) -> CGFloat {
        height + extraStackedChildren.reduce(0) { $0 + stackSpacing + $1 }
    }
}

/// Pure so the ANCHOR, the ORDER, the ZERO RESERVE and the SCRIM's extent are all regression-checkable without
/// a device — the geometry needs no view.
enum LoupeChromeStack {
    /// The play/scrub transport row's COMPOSED floor — derived from `LoupeTransportRow`, not a magic number.
    ///
    /// IT IS NOT A RESERVE ANY MORE (the SCREEN-BOTTOM STACK). C3 briefly made it the constant strip the photo
    /// aperture gave up below the picture; the founder rejected that on device because a still surrendered 65pt
    /// to an empty strip. The aperture reserves nothing now (`apertureReserve`), and this is simply how tall the
    /// transport row is — the SEAT it is drawn into, and the amount the Live key-photo prompt hangs above.
    ///
    /// WHY THE HEIGHT OF THE MOUNTED ROW STILL MATTERS. Carl rejected an overflowing row on device (2026-07-21):
    /// a stacked "Use shutter still" button (~19pt) pushed the row to ~84pt; later (2026-07-22) Dynamic Type grew
    /// the caption alone to ~20.33pt and the row measured 72.33 against this 65 floor. The row is seated by its
    /// BOTTOM edge on the band's top edge, so a surplus now grows UPWARD over the picture — which is an overlay
    /// doing what an overlay does, not a layout defect, but it still eats picture the founder did not ask it to.
    ///
    /// SO: do not stack children into the transport row (the Live key-photo prompt is a positioned SIBLING).
    /// AND: when the mounted row measures above this floor, `effectiveTransportHeight(measured:)` widens the
    /// SEAT and the prompt hang. Prefer measuring over guessing a bigger caption constant for every Dynamic Type
    /// size.
    static let transportHeight: CGFloat = LoupeTransportRow.height
    /// The Lens/Provenance band's height — exactly the control band's base row, which since C5 is the whole
    /// band on every surface. This is NOT a reserve (C3): it is how deep the band draws, and it is also the
    /// exact distance the transport row is stacked above the screen floor. The strip's band draws at the same
    /// height, which is what keeps the two review surfaces reading as one band even though they now hang off
    /// different anchors.
    static let bandHeight: CGFloat = LightTableControlBandLayout.baseRowHeight

    /// How far the loupe's bottom chrome holds its CONTENT off the picture's edges. The band takes this as its
    /// `contentInset` (its own width is the picture's — C3), and since A63 the transport row lines its glyphs up
    /// on the same line. The strip is narrower (10, the band's own default) because a plate is narrower than the
    /// glass; this is the loupe's, and it is one number so the two rows cannot drift apart.
    static let contentInset: CGFloat = 22

    /// What the transport row is padded by OUTSIDE its seat, so its first glyph lands at `contentInset` from the
    /// picture edge. The row already pads itself by `LoupeTransportRow.horizontalPadding`; this is the remainder.
    /// Floored at zero so a future inner pad wider than the inset cannot produce a negative padding.
    static var transportOuterInset: CGFloat {
        max(0, contentInset - LoupeTransportRow.horizontalPadding)
    }

    /// THE LOUPE'S SCRIM RAMP (A63) — taller than the strip's, and only the loupe's.
    ///
    /// The shared `LightTableControlBandLayout.scrimHeight` is 72: the band's own 34pt row plus 38pt of fade
    /// above it. That is the whole story on the FILMSTRIP, where nothing is stacked above the band. In the loupe
    /// the transport row now sits directly on the band's top edge, so a 72pt ramp died 38pt above the band and
    /// left the transport on undarkened picture — which is what made a capsule feel necessary there. Extending
    /// the ramp by exactly the transport's height keeps the SAME 38pt of fade above the topmost thing the chrome
    /// draws, which is the legibility judgement the stops were tuned to. (There is no gap term: the placement
    /// seats `transportBottomY == bandTop`, so the two rows touch.)
    ///
    /// NEVER RAISE THE SHARED CONSTANT TO GET THIS. The filmstrip reads it too, and a 137pt ramp there would wash
    /// 65 more points of every centred photo to protect a row that surface does not have.
    static var scrimRampHeight: CGFloat {
        LightTableControlBandLayout.scrimHeight + LoupeTransportRow.height
    }

    /// Seat height for the transport slot: the composed floor, or the mounted row's measured height when it is
    /// taller. Never shrinks below the floor (a missing/zero measure must not collapse the seat).
    ///
    /// THIS CANNOT MOVE THE PHOTO OR EITHER ROW'S SEAT. It never could touch the aperture (C3 took that away
    /// because the measurement arrives when the row mounts, so the picture shrank a third of a point at default
    /// Dynamic Type and up to 7.33pt at large type, every time a clip finished loading); and since the
    /// screen-bottom stack it does not move a row's bottom edge either — both Ys are fixed off `region.maxY`.
    /// A taller-than-composed row simply reaches further UP over the picture from the same bottom edge.
    static func effectiveTransportHeight(measured: CGFloat?) -> CGFloat {
        guard let measured, measured.isFinite, measured > 0 else { return transportHeight }
        return max(transportHeight, measured)
    }

    /// What the loupe photo aperture reserves for bottom chrome (`LightTableInspectEditor.apertureSize` /
    /// `centreFrame`): NOTHING. Zero, in every state.
    ///
    /// THIS IS THE LAW THE WHOLE CHANGE IS ABOUT, so it is a named, tested function rather than a deleted line
    /// of arithmetic. The picture uses the FULL region — still or video, transport mounted or not, clip loading
    /// or ready, at fit or zoomed, portrait or landscape — because a photo whose size depends on what chrome is
    /// showing is exactly what the founder rejected twice.
    ///
    /// EVERY PARAMETER IS DELIBERATELY IGNORED, and they stay on the signature so the contract is stated in the
    /// type and provable in a test: the editor passes its LIVE gates and the live measured height in, and zero
    /// comes back regardless. The history is worth keeping straight, because both previous shapes were rejected
    /// on device:
    ///   - before C3: `(hasTransport ? transportHeight : 0) + gap + (hasBand ? bandHeight : 0)` — three separate
    ///     resizes (paging still→video, a clip finishing its load, a pinch past fit), which Carl filmed;
    ///   - C3: `transportHeight`, unconditional — no resize, but a permanent 65pt tax on every still, which Carl
    ///     called annoying on device.
    /// If a reserve ever looks necessary again, the answer is an overlay, not a reserve.
    static func apertureReserve(hasTransport: Bool,
                                hasBand: Bool,
                                transportHeight: CGFloat = LoupeChromeStack.transportHeight) -> CGFloat {
        0
    }

    /// Where each bottom-chrome row sits, in true-glass screen space: both rows' BOTTOM edge, the band's
    /// horizontal extent (the transport's is the screen — it is padded chrome inside its own capsule, not a
    /// thing laid on the photo), how much picture each row covers, and how much of the band's scrim may paint.
    struct Placement: Equatable {
        /// Bottom edge of the play/scrub transport row — the band's TOP edge, i.e. one `bandHeight` above the
        /// screen floor. Constant for a given region: it does not move when the band hides at zoom, and a
        /// transport that measures taller grows UPWARD from here rather than shifting this line.
        let transportBottomY: CGFloat
        /// Bottom edge of the Lens/Provenance band — `region.maxY`, the film region's floor, which is the glass
        /// bottom already inset by the real safe-area inset plus `safeEdgeMargin`. It is the row nearest the
        /// screen edge, and it is NOT the picture's bottom edge any more (that anchor is the filmstrip's, and
        /// the filmstrip keeps it).
        let bandBottomY: CGFloat
        /// LEFT edge of the Lens/Provenance band: the fitted picture's own left edge, not the screen's.
        let bandMinX: CGFloat
        /// WIDTH of the Lens/Provenance band: the FITTED PICTURE's width.
        ///
        /// THE DEFECT THIS FIXES (shipped with C3, caught 2026-07-26). The band's scrim is only invisible if its
        /// vertical edges land ON the photo's edges; C3 stated that as a contract ("the band's width is the
        /// picture's width on both surfaces") but the loupe's seat used `screen.width` regardless, and the loupe
        /// aspect-FITS the picture. On every height-limited fit the scrim therefore painted black onto the
        /// `FrostedViewfinderBackdrop` either side of the photo — which is documented as never opaque black.
        /// Measured: portrait 402pt glass with a 9:16 photo, band 402 vs picture 398.25 (~2pt each side); a
        /// LANDSCAPE 874x402 glass with a 16:9 photo, band 874 vs picture 547.6 — ~163pt of black scrim EACH
        /// SIDE, and ~350pt each side for a portrait photo held landscape. Seating by the picture survives the
        /// move to the screen bottom: the row's Y changed, its horizontal extent did not.
        let bandWidth: CGFloat
        /// How much of the picture the BAND row covers, in points of height. Zero on any photo whose bottom edge
        /// sits above the band — which, because the loupe aspect-FITS into a region-shaped aperture, is most of
        /// them. Reported, not prevented: the founder accepted the overlap ("if the photo/video needs to go
        /// underneath them it can").
        let bandPictureOverlap: CGFloat
        /// How much of the picture the TRANSPORT row covers, same units. This is the number AN-T4 cared about,
        /// so it is recorded rather than assumed zero — but it is no longer a defect when non-zero. See the type
        /// comment above for why screen-bottom overlap is not the placement AN-T4 rejected.
        let transportPictureOverlap: CGFloat
        /// How much of the band's gradient may PAINT, and where it must stop. Zero height whenever the row does
        /// not touch the picture at all, so the frosted backdrop never gets a black wash.
        let bandScrim: LightTableBandScrimExtent
    }

    /// Place the bottom chrome at the screen's floor and report what it covers.
    ///
    /// - Parameters:
    ///   - pictureRect: the photo's aspect-FIT rect in true-glass screen space — the same rect the marker layer
    ///     and the pan clamp read. Its `minX` / `width` seat the band; its vertical extent decides the overlaps
    ///     and the scrim. It no longer seats either row's Y: that is the change.
    ///   - region: the loupe's film-frame region (`LoupeFrame.region`). Its `maxY` IS the anchor — the safe
    ///     floor the film region itself already respects — so the chrome clears the home indicator by
    ///     construction rather than by a clamp.
    ///   - transportHeight: the SEAT height for the transport row — `effectiveTransportHeight`, which may exceed
    ///     the composed floor under large Dynamic Type. It is read ONLY to report `transportPictureOverlap`;
    ///     neither row's seat depends on it, which is what stops a late measurement from moving chrome.
    ///   - bandHeight: how tall the band row draws, and therefore how far above the floor the transport stacks.
    ///   - scrimHeight: the band scrim's designed ramp height, for the painted-extent calculation.
    ///
    /// FAIL-SAFE: a degenerate `pictureRect` (mid-render, when `displayedImageSize` is still zero) falls back to
    /// the REGION, so the band spans the region rather than collapsing to a zero-width sliver and the scrim
    /// behaves as it would over a full-bleed photo. That fallback lives here rather than at the call site so the
    /// loupe and the diagnostic dump cannot disagree about it.
    ///
    /// THERE IS NO CLAMP, and none is needed: the anchor is the region's own floor and the stack grows upward
    /// from it, so nothing can run past the glass edge. (A region shorter than `bandHeight + transportHeight`
    /// would push the transport off the region's top; the loupe region is the screen minus its insets — ~373pt
    /// in landscape on the smallest supported glass against a 99pt stack — so that is not a reachable state, and
    /// inventing a clamp for it would be untestable dead code.)
    static func placement(pictureRect: CGRect,
                          region: CGRect,
                          transportHeight: CGFloat = LoupeChromeStack.transportHeight,
                          bandHeight: CGFloat = LoupeChromeStack.bandHeight,
                          scrimHeight: CGFloat = LightTableControlBandLayout.scrimHeight) -> Placement {
        let picture = (pictureRect.width > 0 && pictureRect.height > 0) ? pictureRect : region
        let band = max(0, bandHeight)
        let seat = max(0, transportHeight)
        // THE ONE ANCHOR: the region floor. Band on it, transport stacked directly above.
        let bandBottom = region.maxY
        let bandTop = bandBottom - band
        let transportBottom = bandTop

        return Placement(transportBottomY: transportBottom,
                         bandBottomY: bandBottom,
                         bandMinX: picture.minX,
                         bandWidth: picture.width,
                         bandPictureOverlap: rowPictureOverlap(rowTop: bandTop, rowBottom: bandBottom,
                                                               picture: picture),
                         transportPictureOverlap: rowPictureOverlap(rowTop: transportBottom - seat,
                                                                    rowBottom: transportBottom,
                                                                    picture: picture),
                         bandScrim: scrimExtent(bandBottomY: bandBottom, picture: picture,
                                                scrimHeight: max(0, scrimHeight)))
    }

    /// How many points of `picture` a row spanning `rowTop…rowBottom` actually covers — the vertical
    /// intersection, floored at zero. Horizontal containment is the seat's job (the band is seated at the
    /// picture's `minX` / `width`), so this is a one-axis question.
    private static func rowPictureOverlap(rowTop: CGFloat, rowBottom: CGFloat, picture: CGRect) -> CGFloat {
        max(0, min(rowBottom, picture.maxY) - max(rowTop, picture.minY))
    }

    /// The band scrim's PAINTED extent: the part of the designed ramp that lands on the photo.
    ///
    /// The ramp reaches `scrimHeight` UP from the band's bottom edge. The picture's bottom edge is at or above
    /// that bottom edge (the picture is fitted inside the region, and the band sits on the region's floor), so
    /// the trim is always taken off the ramp's BOTTOM: the scrim stops where the photo stops, and the strip of
    /// row below the picture stays clean. When the picture ends more than a full ramp above the floor there is
    /// nothing left to paint and the extent is zero.
    ///
    /// A picture SHORTER than the remaining ramp would also need trimming at the top; `min(_, picture.height)`
    /// covers it arithmetically. It is not a reachable state — the picture is centred in the aperture, so a
    /// photo short enough to matter (under 72pt tall) has its bottom edge hundreds of points above the floor and
    /// scores zero on the first term anyway.
    private static func scrimExtent(bandBottomY: CGFloat, picture: CGRect,
                                    scrimHeight: CGFloat) -> LightTableBandScrimExtent {
        let bottomInset = min(scrimHeight, max(0, bandBottomY - picture.maxY))
        let painted = max(0, min(scrimHeight - bottomInset, picture.height))
        guard painted > 0 else { return .unpainted }
        return LightTableBandScrimExtent(height: painted, bottomInset: bottomInset)
    }
}

// MARK: - the Live key-photo prompt (the transient offer that replaced a permanent button)

/// THE LIVE KEY-PHOTO PROMPT — scrub to look, tap to commit.
///
/// WHAT THIS REPLACED, AND WHY. The Live scrubber used to COMMIT on every scrub-end (`setKeyPhoto` fired the
/// moment the finger lifted) and carried a permanent "Use shutter still" button to undo that. Two problems, one
/// cause. The commit was silent and automatic, so merely LOOKING through the movie rewrote the stored key photo;
/// and because `setKeyPhoto` persists `keyPhotoIsFullResShutter`, one scrub turned that button on permanently —
/// growing the transport row past its composed height and producing the layout defect
/// `LoupeChromeStack.transportHeight` now documents.
///
/// THE MODEL Carl settled on (2026-07-21). Scrubbing is LOOKING; committing is a separate deliberate act. A
/// scrub-end raises a transient two-option prompt above the slider — "Make Key Photo" commits the frame under
/// the play-head, "Reset" goes back to the full-res shutter still (the only route back, now that the permanent
/// button is gone). A tap anywhere else dismisses the prompt AND LEAVES THE PICTURE ON THE SCRUBBED FRAME.
///
/// THAT LAST RULE IS THE EASY ONE TO GET BACKWARDS, so it is stated plainly: dismissing is not cancelling. The
/// displayed frame and the STORED key photo are allowed to diverge, deliberately — you can scrub away, look, and
/// walk off without changing what is saved. `dismissKeepingFrame` is the case that encodes it, and it carries no
/// session call at all.
///
/// Pure, and lifted out of the view body for the same reason `TrackMarkerTapRouter` is: the surface it governs is
/// a real Live Photo scrub, which a simulator cannot produce. Everything decidable is decided here so it can be
/// proven off-device; the view is left holding wiring.
enum LoupeKeyPhotoPrompt {
    /// A live offer to commit the frame the user scrubbed to. `nil` (no offer) is the resting state.
    struct Offer: Equatable {
        /// Movie-timeline seconds under the play-head at scrub-end — what `Choice.makeKeyPhoto` would commit.
        let seconds: Double
    }

    /// The two options, side by side. Neither is destructive: `reset` restores a default, it does not delete.
    /// (House rule — red means delete and green means verified; neither belongs on this prompt.)
    enum Choice: Equatable { case makeKeyPhoto, reset }

    /// What the caller must DO. The view performs these; this enum decides them.
    enum Effect: Equatable {
        /// `session.setKeyPhoto(id:timeSeconds:)` with these seconds, then dismiss. Persisting + its own
        /// fail-loud copy already live in the session — this only says WHEN.
        case commitKeyPhoto(Double)
        /// `session.setKeyPhoto(id:timeSeconds: nil)` — back to the full-res shutter still — then dismiss.
        case restoreShutterStill
        /// Dismiss and change NOTHING. The picture stays where the user scrubbed it.
        case dismissKeepingFrame
        /// No offer was up; the event is not ours.
        case none
    }

    /// How a loupe tap resolves while the prompt is up. Returned to `LightTableInspectEditor.handleCatcherTap`,
    /// which is the loupe's SOLE tap authority — face markers, mask handles and place/select all route through
    /// it, so this decision has to be made there rather than by a new hit-testing layer.
    enum TapRoute: Equatable {
        /// No prompt — the loupe's normal tap routing runs, untouched. This is the case that keeps the change
        /// from swallowing the loupe's existing gestures: with no offer up, nothing about tap handling changes.
        case passThrough
        /// The tap landed on the prompt. The loupe must IGNORE it and let the prompt's own SwiftUI buttons take
        /// it — deciding "inside" here (instead of dismissing on any tap) is what stops the window-level
        /// recogniser from tearing the prompt down in the same beat a button was pressed, which would eat the
        /// commit silently.
        case insidePrompt
        /// The tap landed outside the prompt: dismiss it, keep the displayed frame, and SWALLOW the tap so it
        /// does not also place a mask / open an identity menu / deselect underneath.
        case dismiss
    }

    /// The prompt's fixed size. Fixed, like `RemovalFlowController.confirmFrame`'s card, so the rect used to
    /// POSITION it and the rect used to HIT-TEST it come from one exact number instead of a measured label
    /// width that hit-testing would have to chase.
    static let size = CGSize(width: 248, height: 44)

    /// Clearance between the prompt's bottom edge and the transport capsule's top edge.
    static let gapAboveTransport: CGFloat = 8

    /// A scrub ended: offer the frame under the play-head. Negative input clamps to 0 — the caller's slider is
    /// already range-bound, so a negative here would be a bug, and starting the offer below the movie's origin
    /// would commit a time that cannot be seeked back to.
    static func offer(scrubEndedAt seconds: Double) -> Offer {
        Offer(seconds: max(0, seconds))
    }

    /// What one of the two buttons does. `nil` offer -> `.none`: a button that is not on screen cannot be
    /// pressed, and returning an effect for one would let a stale tap commit.
    static func effect(of choice: Choice, offer: Offer?) -> Effect {
        guard let offer else { return .none }
        switch choice {
        case .makeKeyPhoto: return .commitKeyPhoto(offer.seconds)
        case .reset: return .restoreShutterStill
        }
    }

    /// Route a loupe tap. `promptRect` is the rect `frame(transportBottomY:screenWidth:)` returned for the
    /// currently-shown prompt, or `nil` when the prompt is showing but has not been placed yet.
    ///
    /// UNPLACED IS TREATED AS INSIDE, deliberately. The two ways to be wrong are not symmetric: guessing
    /// "outside" during that sub-frame window could dismiss the prompt out from under a press on "Make Key
    /// Photo" and lose the commit with no sign it happened, whereas guessing "inside" merely means one tap does
    /// nothing and the user taps again. Silent loss is the worse failure, so we take the benign one.
    static func route(tapAt point: CGPoint, offer: Offer?, promptRect: CGRect?) -> TapRoute {
        guard offer != nil else { return .passThrough }
        guard let rect = promptRect, !rect.isNull, rect.width > 0, rect.height > 0 else { return .insidePrompt }
        return rect.contains(point) ? .insidePrompt : .dismiss
    }

    /// Where the prompt sits, in the same true-glass screen space `LoupeChromeStack` places the chrome rows in:
    /// horizontally centred, its BOTTOM edge `gapAboveTransport` above the transport capsule's TOP edge.
    ///
    /// It is positioned from `transportBottomY` — the transport row's own seat — but mounted as a SIBLING of
    /// that row, never as a child of it. That is the whole point: the prompt sits over the picture, above the
    /// slider, WITHOUT adding height to the row and re-creating the overflow it exists to replace.
    /// - Parameter transportHeight: the seated transport row's height (composed floor, or measured when taller).
    ///   Must match the height the transport row was SEATED at — otherwise the prompt overlaps the capsule by
    ///   the surplus. Since the screen-bottom stack the row is bottom-pinned and grows upward, so a taller row
    ///   pushes the prompt up with it; that is exactly what passing the measured height here achieves.
    static func frame(transportBottomY: CGFloat,
                      screenWidth: CGFloat,
                      transportHeight: CGFloat = LoupeTransportRow.height) -> CGRect {
        let bottom = transportBottomY - transportHeight - gapAboveTransport
        return CGRect(x: (screenWidth - size.width) / 2,
                      y: bottom - size.height,
                      width: size.width,
                      height: size.height)
    }
}

// MARK: - loupe display sync after Make Key Photo / Reset (AN-T4 B)

/// THE INVARIANT AFTER A KEY-PHOTO PROMPT CHOICE. Marker pixel space MUST equal the still the loupe draws.
///
/// Make Key Photo extracts a movie-res key still into `frame.render` and track-projects faces into that
/// still's size. If the loupe then re-obscures the FULL-RES shutter into `display` (which wins over
/// `frame.render` in `displayedImage`), markers stay in movie-res coords on a full-res plate — they pile
/// into the top-left and the name label clips ("rl (0.40) · likely", build 2074). The picture also snaps
/// off the committed frame ("the screen reset"). Reset is the inverse: sealed poster faces + full-res
/// re-obscure.
enum LoupeKeyPhotoDisplaySync {
    enum Plan: Equatable {
        /// Draw the committed movie-res key still; `editFaces` live in `pixelSize`.
        case drawKeyStill(pixelSize: CGSize)
        /// Draw the full-res shutter path (re-obscure from `original`); `editFaces` = sealed poster faces.
        case drawShutterPoster
    }

    static func plan(keyPhotoTimeSeconds: Double?, keyStillPixelSize: CGSize?) -> Plan {
        if keyPhotoTimeSeconds != nil,
           let size = keyStillPixelSize,
           size.width > 0, size.height > 0 {
            return .drawKeyStill(pixelSize: size)
        }
        return .drawShutterPoster
    }

    /// Resting loupe / strip still after a committed movie-res key: prefer `frame.render` (the extracted
    /// key still) over any re-obscured shutter cache. Device 2082: transport knew the key index, but
    /// `displayedImage` kept reading a shutter `display` / pocket poster until the scrub layer was poked.
    static func preferCommittedKeyStill(keyPhotoTimeSeconds: Double?) -> Bool {
        keyPhotoTimeSeconds != nil
    }

    /// Hydrate adoption after an async pocket/key-still load (AN-T4 B filmstrip). A stale shutter hydrate
    /// that started before Make Key Photo must never clobber the committed key still; a hydrate that raced
    /// a key change is dropped; when a key is committed and memory already holds a still (setKeyPhoto),
    /// keep it.
    static func shouldInstallHydratedRender(hydratedForKeySeconds: Double?,
                                            currentKeySeconds: Double?,
                                            hasInMemoryRender: Bool) -> Bool {
        guard hydratedForKeySeconds == currentKeySeconds else { return false }
        if currentKeySeconds != nil, hasInMemoryRender { return false }
        return true
    }
}

// MARK: - the loupe projection chain (face-fix coordinates under zoom, issue #153 item 17)

/// The loupe's FORWARD + INVERSE projection between IMAGE pixels and the on-screen APERTURE point, threaded
/// through the EXACT live zoom/pan transform the picture is drawn with. This is the product's core-promise
/// surface: a tap on a blur region while zoomed must un-project back to the same image pixel the region was
/// projected from, or the face-fix tools miss (issue #153 item 17 — tapping a blur while zoomed wrongly added
/// a new region on top and the three control buttons ignored touches). The view drew the photo with
/// `aspectFit` inside the aperture, then `.scaleEffect(zoom, anchor:)`, then `.offset(pan)`; hit-testing has
/// to invert that whole chain, not just the fit rect. Lifting it here gives a round-trip the suite pins at
/// several zoom/pan/anchor combinations, so the projection can never silently drift off the faces again.
///
/// The transform the view applies to the aperture content (all in APERTURE-LOCAL points, origin top-left of
/// the picture window):
///   1. fit-space point `q` — image pixels mapped linearly into the aspect-fit rect `fit` (centred in the
///      aperture). `q = fit.origin + (imgPt / imageSize) * fit.size`.
///   2. displayed point `p` — `q` scaled about the pinch anchor `anchorPt` (= anchor·aperture) by `zoom`, then
///      panned: `p = anchorPt + (q - anchorPt) * zoom + pan`.
/// The inverse un-projects a displayed aperture point back to image pixels by reversing 2 then 1.
enum LoupeProjection {
    /// FORWARD: an image-pixel point -> the displayed APERTURE-local point, through the fit rect and the live
    /// zoom/pan (anchored at `anchorPt`, in aperture points). Used to place markers/handles exactly where a tap
    /// would land, so projection and un-projection share ONE transform (no drift).
    static func displayPoint(fromImage imgPt: CGPoint, imageSize: CGSize, fit: CGRect,
                             zoom: CGFloat, pan: CGSize, anchorPt: CGPoint) -> CGPoint {
        guard imageSize.width > 0, imageSize.height > 0 else { return anchorPt }
        // 1. image pixels -> fit-space aperture point.
        let q = CGPoint(x: fit.minX + imgPt.x / imageSize.width * fit.width,
                        y: fit.minY + imgPt.y / imageSize.height * fit.height)
        // 2. fit-space -> displayed point (scale about anchor, then pan).
        return CGPoint(x: anchorPt.x + (q.x - anchorPt.x) * zoom + pan.width,
                       y: anchorPt.y + (q.y - anchorPt.y) * zoom + pan.height)
    }

    /// INVERSE: a displayed APERTURE-local point (a tap) -> the FIT-SPACE aperture point, reversing the live
    /// zoom/pan (anchored at `anchorPt`). This is the un-projection the tap router runs before the fit rect maps
    /// the point to image pixels. `zoom` is floored away from 0 so a degenerate zoom can't divide-by-zero.
    static func fitPoint(fromDisplay p: CGPoint, zoom: CGFloat, pan: CGSize, anchorPt: CGPoint) -> CGPoint {
        let z = max(zoom, 0.0001)
        return CGPoint(x: anchorPt.x + (p.x - anchorPt.x - pan.width) / z,
                       y: anchorPt.y + (p.y - anchorPt.y - pan.height) / z)
    }

    /// A fit-space aperture point -> IMAGE pixels through the aspect-fit rect (the second half of the inverse).
    /// Returns nil if the point falls outside the picture (the letterbox margin), so the tap router can deselect
    /// rather than add a face off the photo. Separated from `fitPoint` so the caller can decide on a miss.
    /// The containment test is INCLUSIVE of the far (max) edges — `CGRect.contains` is half-open and would drop a
    /// tap on the picture's right/bottom edge (e.g. a face touching the photo border maps to exactly `fit.maxX`/
    /// `fit.maxY`), which is on the picture, not in the letterbox. The letterbox margin still misses.
    static func imagePoint(fromFit q: CGPoint, fit: CGRect, imageSize: CGSize) -> CGPoint? {
        guard fit.width > 0, fit.height > 0,
              q.x >= fit.minX, q.x <= fit.maxX, q.y >= fit.minY, q.y <= fit.maxY else { return nil }
        return CGPoint(x: (q.x - fit.minX) / fit.width * imageSize.width,
                       y: (q.y - fit.minY) / fit.height * imageSize.height)
    }

    /// The full INVERSE in one call: a displayed aperture tap -> image pixels (or nil if it missed the picture).
    /// The tap router uses this; it is exactly `imagePoint(fromFit: fitPoint(...))`, so the round-trip with
    /// `displayPoint` is total over the picture region.
    static func imagePoint(fromDisplay p: CGPoint, fit: CGRect, imageSize: CGSize,
                           zoom: CGFloat, pan: CGSize, anchorPt: CGPoint) -> CGPoint? {
        let q = fitPoint(fromDisplay: p, zoom: zoom, pan: pan, anchorPt: anchorPt)
        return imagePoint(fromFit: q, fit: fit, imageSize: imageSize)
    }
}

// MARK: - the photo tap router (item 33 — a tap on an EXISTING region acts on it, never adds on top)

/// THE LOUPE PHOTO-TAP DECISION (issue #153 item 33, Carl: "if I am in zoomed-in mode and I'm on a photo where
/// a face was obscured because it was unknown, I cannot select it. Normally I can select it or tap it to show
/// the face"). Once `handlePhotoTap` has un-projected the tap to an image-pixel point (through the live zoom/pan
/// — `LoupeProjection`), THIS decides what the tap does. Lifting the decision out of the view body makes the
/// DETECTED branch a regression-checkable seam: the suite pins that a tap inside a detected region routes to
/// `.toggleDetected`, so the dead-toggle Carl found can never silently return.
///
/// THE PRIORITY, byte-for-byte the view's old inline order (manual SELECT is unchanged):
///   1. A tap that MISSED the picture (un-projection returned nil — the letterbox margin): if something is
///      selected, `.deselect`; else `.none`. (The view passes `imagePoint == nil` for this.)
///   2. A tap INSIDE an existing region (topmost wins — `editFaces` reversed, so a later-added manual ellipse
///      over an older detected box takes the tap): a `.manual` region routes to `.selectManual(id)` (its handle
///      row appears); a `.detected` region routes to `.toggleDetected(id)` (reveal/re-obscure). This is the
///      branch that was effectively dead on device when the un-projection drifted under zoom — the tap missed
///      the region and fell through to the add path; with the projection fixed AND the decision pinned here, a
///      detected hit always toggles.
///   3. No region hit but something IS selected: `.deselect` (swallow the add — a tap off any region clears the
///      selection first).
///   4. Genuinely empty picture tap, nothing selected: `.addManual` (the caller reverse-detects a new blur).
///
/// Pure over the geometry: it takes the already-un-projected image point and the faces' (id, rect, source), so
/// it has no view/zoom dependency — the zoom lives entirely in the un-projection the caller ran first.
enum PhotoTapRouter {
    /// One face as the router sees it — just the fields the decision needs (id, image-space rect, source).
    /// `isRemoved` faces are GONE (inpainted holes): they stay in the persisted face list for re-render, but
    /// must never win a tap (no "Who is this?", no select) — build 1616 feedback.
    struct Region {
        let id: UUID
        let rect: CGRect
        let isManual: Bool
        let isRemoved: Bool

        init(id: UUID, rect: CGRect, isManual: Bool, isRemoved: Bool = false) {
            self.id = id
            self.rect = rect
            self.isManual = isManual
            self.isRemoved = isRemoved
        }
    }

    /// The action a photo tap resolves to. The view maps each onto its existing handler (`toggleDetected` /
    /// `select` / clear-selection / `addManualFace`), so the routing is the ONLY thing this seam owns.
    enum Action: Equatable {
        case toggleDetected(UUID)
        case selectManual(UUID)
        case deselect
        case addManual
        case none
    }

    /// Resolve the tap. `imagePoint` is the un-projected tap in image pixels, or nil if it fell off the picture
    /// (the letterbox margin). `regions` is `editFaces` IN ORDER (oldest first); the router walks them topmost-
    /// first so a later manual ellipse wins an overlap. `hasSelection` is whether a face is currently selected.
    static func route(imagePoint: CGPoint?, regions: [Region], hasSelection: Bool) -> Action {
        route(imagePoint: imagePoint, regions: regions, hasSelection: hasSelection, hitSlop: 0)
    }

    /// K16 — the same routing with a per-region HIT SLOP (image pixels): each region's rect is grown by `hitSlop`
    /// before the containment test, so a tap that lands just OUTSIDE a small on-screen mask still selects it rather
    /// than dropping a stray new mask. The caller derives the slop from a fixed ON-SCREEN tolerance divided by the
    /// live display scale — so at fit (level-1), where the photo is small and taps are coarse, the image-space slop
    /// is generous, and zoomed-in (where the mask is already a big target) it shrinks to near nothing. This is why
    /// selecting an existing mask "works when zoomed in" but missed at fit; the slop closes that gap.
    static func route(imagePoint: CGPoint?, regions: [Region], hasSelection: Bool, hitSlop: CGFloat) -> Action {
        guard let p = imagePoint else { return hasSelection ? .deselect : .none }
        // Topmost existing region wins (reversed == last-added first), any source; grown by the hit slop.
        // Skip erased faces — their rects still mark the hole but must not open identity / select chrome.
        if let hit = regions.reversed().first(where: {
            !$0.isRemoved && $0.rect.insetBy(dx: -hitSlop, dy: -hitSlop).contains(p)
        }) {
            return hit.isManual ? .selectManual(hit.id) : .toggleDetected(hit.id)
        }
        // No region under the finger: a present selection clears first (swallow the add), else add a new blur.
        return hasSelection ? .deselect : .addManual
    }
}

// MARK: - the track-marker tap (the mid-scrub identity fix)

/// WHAT A TAP ON A FACE MARKER MEANS WHILE A RENDER MOVIE IS DRIVING THE PICTURE — a Live Photo being scrubbed
/// or played, or an embedded video. Pure, and deliberately so: a simulator cannot produce a real Live Photo, so
/// this seam is the ONLY place the decision can be proven at all. Everything geometric (which marker is under
/// the finger) is resolved by the caller's `onScreenHit` first; this owns only the routing law.
///
/// THE STRAY-MASK BUG THIS REPLACES. Mid-scrub the markers on screen are `displayFaces` — CURRENT-FRAME track
/// boxes scaled into poster space. The still router hit-tests `editFaces`, which is the POSTER's set
/// (`VideoTrackTimeline.posterFaces` — the first observed frame, unmoved, in movie space). Those two agree only
/// while nobody has moved. Once a subject walks more than its own box half-width from where it stood on the
/// poster frame, a tap on the marker the user can SEE misses every poster box, falls through to
/// `PhotoTapRouter`, and — with Blur mode ON — silently drops a stray manual mask onto the photo. Hit-testing
/// what is DRAWN and routing it here closes that path structurally: no action in this enum can place a mask.
///
/// THE IDS ARE SHARED, WHICH IS THE WHOLE TRICK. `posterFaces` is literally `faces(onFrame: firstObserved)`,
/// and BOTH mint `FaceRecord(id: track.id)`. So the box tapped at second 2 carries the SAME id as its poster
/// entry in `editFaces` — which is what lets `.identify` hand the still surface a genuine working-copy entry to
/// teach against, rather than a rect that was only ever true for one frame.
///
/// THE MID-CLIP ARRIVAL IS NO LONGER A GAP (G1/A96). A track FIRST OBSERVED MID-CLIP — someone who walks in
/// AFTER the shutter fired — exists in the movie and has no `editFaces` entry at all, because the kept photo
/// never saw them. This router used to route them to `.select` on the grounds that the menu "teaches against a
/// still entry"; that premise expired with A31/A64, exactly as `editable` did: a CLIP's menu acts on the
/// TIMELINE, whole-track, by track id (`setVideoTrackHidden` resolves by id alone and fails loud), and needs
/// no still entry whatsoever. So a hit that is a live timeline track id routes to `.identify` too — the
/// `trackIDs` term — and the menu it opens is worded from the track's whole-clip state (the shared
/// `StripFaceMenuState` seam). Device symptom this closes: on a two-person clip, the person who walks in
/// mid-clip had a marker that tapped to NOTHING (the highlight is invisible on a detected face).
///
/// A LEGACY SIDECAR IS INVERTED BY THE SAME TERM, deliberately. An old frame's `editFaces` ids are freshly
/// minted (nil persisted ids), so its still set can never match — but its TRACK ids are real, so the
/// `trackIDs` term now opens a WORKING whole-track menu where the old routing left a dead highlight. There was
/// never a discriminator at this router between "legacy sidecar" and "mid-clip arrival" anyway; gaining a
/// working menu on both is the better outcome, not a regression.
///
/// WHAT THE PREDICATE ASKS CHANGED IN A64, AND THE OLD ANSWER WAS THE DEFECT. This router used to take
/// `canIdentify` — "is a still editing source in hand, so a face can be cropped and taught?" — and the caller
/// passed the loupe's `editable`. On an embedded video that is always false, so every tap on a clip's face
/// marker fell past `.identify` to select-only. That would have been a defensible half-measure if selecting
/// showed something; it does not. `MarkerShape` ignores `selected` entirely for a DETECTED face — the stroke is
/// 2pt either way and its colour keys only off `isHidden` — so the tap resolved to an invisible selection.
/// Carl's device report (A-T73) was exact: "nothing happens when I tap the face". Nothing was refused, nothing
/// was logged as refused, and nothing was drawn.
///
/// The question is now `canOpenFaceMenu` — "is there anything behind the menu for this media?" — answered by
/// `StripFaceMenuOffer.offersAnyAction` off the frame's real kind. A clip's menu never needed a crop: since A31
/// it offers a whole-track editorial reveal (`showAnywayTrack`), which is a session edit against the timeline
/// and wants no still original at all. Teaching still cannot happen on a clip, and the OFFER is what withholds
/// the roster names — not this router, and not a decrypt that happened to fail.
enum TrackMarkerTapRouter {
    /// The action a track-marker tap resolves to. Note what is ABSENT: there is no "add a mask" case, and no
    /// fall-through — every tap on this surface ends inside this enum.
    enum Action: Equatable {
        /// The tapped track HAS something the menu can act on — a live still-set entry, OR a live timeline
        /// track (G1/A96). The caller PAUSES the surface first (parking a Live Photo's scrub surface so the
        /// picture holds), then opens "Who is this?" — what you see must be what you act on, so the picture
        /// cannot move on underneath you between the tap and the choice.
        case identify(UUID)
        /// Highlight the tapped face; open nothing. Reached when the media has no menu worth opening at all
        /// (`canOpenFaceMenu == false` — the legacy `.clipWithoutTracks` case), or when the hit id is in
        /// NEITHER the still set nor the timeline (an erased still entry during the `editFaces`-fallback
        /// ticks, or a stale id — nothing a menu could act on).
        ///
        /// "AN EMBEDDED VIDEO IS ALWAYS SELECT-ONLY, BECAUSE ITS ORIGINAL NEVER DECRYPTS TO A STILL" USED TO BE
        /// WRITTEN HERE, AND IT WAS THE BUG (A64). A clip's menu does not want a still: it offers a whole-track
        /// reveal against the timeline. "A MID-CLIP ARRIVAL IS SELECT-ONLY" was written here after that, and it
        /// was the SECOND half of the same bug (G1/A96): the whole-track reveal resolves by TRACK id and needs
        /// no still entry, so withholding the menu from a track absent from the poster withheld a working
        /// action. What is left here is the genuinely empty case — and it is worth remembering that this
        /// highlight is nearly invisible on a DETECTED face (`MarkerShape` draws it the same either way), so
        /// landing here when a menu was possible reads to the user as a dead tap, not as a narrower offer.
        case select(UUID)
        /// Clear the selection: a tap on empty picture, or a second tap on the already-selected face.
        case deselect
        /// A tap on empty picture with nothing selected — nothing to do.
        case none
    }

    /// - Parameters:
    ///   - hitTrackID: the id of the DRAWN face under the finger (`displayFaces`), or nil for empty picture.
    ///   - identifiableStillFaceIDs: ids of the still working copy's LIVE entries. Erased faces are excluded by
    ///     the caller — their rect still marks an inpainted hole, so a tap must not open an identity menu that
    ///     `tapDetected` would then silently drop on its own `isRemoved` guard. That exclusion governs THIS set
    ///     only: a hit the `trackIDs` term admits opens the whole-track menu regardless, because a video track
    ///     has no `isRemoved` concept (person removal is stills-only) and the timeline is what the menu acts on.
    ///   - selectedID: what is selected right now (a track id, stable across frames).
    ///   - canOpenFaceMenu: whether this frame's media has a face menu with anything in it
    ///     (`StripFaceMenuOffer.offersAnyAction`). NOT "can we teach an identity" — see the type comment.
    ///   - trackIDs: the ids of the frame's live timeline tracks (G1/A96) — the second way a hit can carry a
    ///     menu. A mid-clip arrival (and a legacy sidecar's track) is in here and NOT in the still set; the
    ///     whole-track reveal it opens resolves by this id alone. Defaulted empty so a caller (or pin) that is
    ///     only exercising the still term reads exactly as before.
    static func route(hitTrackID: UUID?,
                      identifiableStillFaceIDs: Set<UUID>,
                      selectedID: UUID?,
                      canOpenFaceMenu: Bool,
                      trackIDs: Set<UUID> = []) -> Action {
        guard let hit = hitTrackID else { return selectedID != nil ? .deselect : .none }
        // TWO GATES IN SERIES, and both must open (the G1 device symptom was the second staying shut): the
        // media must have a menu at all, and the hit must be something that menu can act on — a still entry
        // OR a timeline track. Either term suffices; the track term is what gives a mid-clip arrival a menu.
        if canOpenFaceMenu, identifiableStillFaceIDs.contains(hit) || trackIDs.contains(hit) {
            return .identify(hit)
        }
        // Select-only. Tapping the selected face again clears it, matching the still router's manual-select.
        return hit == selectedID ? .deselect : .select(hit)
    }
}

/// WHICH COPY OF THE TAPPED FACE THE LOUPE'S "Who is this?" MENU READS (A64).
///
/// THE MENU'S WORDING IS A READ, AND IT WAS READING A SNAPSHOT. The loupe seeds `editFaces` ONCE, in `seed()`,
/// and re-seeds only on a page or an undo pop. That is right for a STILL, whose edits the loupe itself owns and
/// persists on close. It is wrong for a CLIP, whose reveal is a SESSION edit: `showAnywayTrack` rewrites
/// `frames[i].faces` and re-enqueues the render, and `.onChange(of: frameRenderRevision)` reloads the movie
/// surfaces but deliberately does not touch the working copy. So within ONE loupe session — reveal a person, tap
/// the same face again — the toggle still read `isHidden == true` off the seeded copy and offered "Show them in
/// this clip" about someone already showing.
///
/// The law is simply LIVE BEFORE SEEDED, and it is pure here because the alternative is unpinnable: the ladder
/// lived inline in a SwiftUI computed property, where a revert to `editFaces.first` compiles, runs, and only
/// shows up as a wrong word on a device.
///
/// THE ORDER IS live -> drawn -> working (G1/A96 reordered it; drawn used to outrank live). The menu is a
/// WHOLE-PERSON question and the strip already answers it from the poster entry — the session's live set,
/// restated by `refreshedPosterFaces` on every reveal — so the loupe reads the SAME answer first. The drawn
/// per-frame track box is where the finger POINTED, not what the menu is ABOUT: its `isHidden` carries the
/// per-frame `associationAmbiguous` term, so on an unsure frame an already-revealed person reads hidden and
/// the verb inverts — exactly the defect `StripFaceMenuState` records for the strip. When the drawn rung IS
/// consulted (the id has no live entry — a mid-clip arrival), it does not answer either: it DELEGATES to the
/// shared seam's whole-track mint (`StripFaceMenuState.wholeTrackTarget`), so both surfaces word a no-poster
/// track from the one law in the one place, and only falls back to the drawn record itself when the timeline
/// cannot resolve the id.
///
/// `drawn` stays OPTIONAL, and the guidance stands: `displayFaces` falls back to `editFaces` on its own, so a
/// caller that passed it unconditionally would hand the working copy in on the wrong rung. Pass `drawn` only
/// while a render movie genuinely drives the picture, and `live` only for media whose faces the session edits
/// behind the loupe's back. For a STILL both are nil, so only the working rung applies — the loupe owns a
/// still's edits and `toggleDetected` mutates that copy in memory, and nothing here may outrank it.
enum LoupeFaceMenuTarget {
    /// - Parameters:
    ///   - id: the face the menu is open over, or nil when it is closed.
    ///   - drawn: the DRAWN track boxes, or nil when no render movie is driving the picture.
    ///   - live: the session's own current face set for this frame, or nil when nothing edits it externally.
    ///   - working: the loupe's seeded working copy — the right answer for a still, the last resort otherwise.
    ///   - timeline: the frame's sealed track timeline, for the no-poster whole-track mint. Nil for a still
    ///     (or a legacy clip), which leaves the drawn rung answering for itself as before.
    static func resolve(id: UUID?, drawn: [ReviewFace]?, live: [ReviewFace]?,
                        working: [ReviewFace], timeline: VideoTrackTimeline? = nil) -> ReviewFace? {
        guard let id else { return nil }
        if let live, let hit = live.first(where: { $0.id == id }) { return hit }
        if let drawn, let hit = drawn.first(where: { $0.id == id }) {
            // The no-poster case (a track first observed mid-clip): the live set missed, so the whole-person
            // answer is minted from the track's whole-clip state — by the SHARED seam, never by a private
            // lookalike of its predicate. The drawn rect travels (it is where the finger pointed; the video
            // action path resolves by id alone and never reads it).
            if let minted = StripFaceMenuState.wholeTrackTarget(trackID: id, rect: hit.rect,
                                                                timeline: timeline) {
                return FaceBridge.face(from: minted)
            }
            return hit
        }
        return working.first(where: { $0.id == id })
    }
}

/// AN14 fail-safe — the privacy guard on the loupe tap router's ONE unhandled seam. `handlePhotoTap`'s
/// track-marker branch requires a `videoTracks` timeline (`frame.videoTracks != nil`). If a render-movie
/// surface is DRIVING or PARKED on the aperture picture but the frame carries NO timeline, that branch cannot
/// run and the tap falls through to the STILL router, which un-projects it against the POSTER's pixels while the
/// user is looking at a MOVIE frame — a coordinate mismatch that could drop a manual privacy mask in the wrong
/// place and hold it there for the whole (indefinite) parked dwell.
///
/// UNREACHABLE IN PRODUCTION, AND MEANT TO STAY THAT WAY. A Live Photo is only scrubbable/parkable once its
/// obscured render movie exists (`loadLiveScrubSurface` decrypts `renderMovieTempFileURLOffMain`; parking needs
/// the controller READY on a valid movie). The ONLY writer of that render movie blob,
/// `EncryptedPocketStore.setVideoRender`, is called solely by `VideoRenderWorker.renderOne`, which seals the
/// `videoTracks` timeline in the SAME call — and no path clears the timeline while keeping the movie
/// (`applyVideoRender`/`setVideoRender` only set it when non-nil; `showAnywayTrack` refuses a timeline-less clip
/// outright). So a movie-driven surface always carries a non-nil timeline. This predicate makes that invariant
/// LOAD-BEARING: if a future change (or a corrupt sidecar) ever produced a movie-driven surface with no
/// timeline, the caller REFUSES the tap rather than mis-place a mask. Fail safe, one direction only.
///
/// Lifted out of the SwiftUI body for the same reason `TrackMarkerTapRouter` is: the surface it governs is a
/// real render movie a simulator cannot produce, so the decision is only provable off-device here.
enum LoupeTapSafety {
    /// True when a mask-placing tap MUST be refused: a render-movie surface is driving/parked on the picture
    /// (`hasTrackingSurface`) yet the frame carries no track timeline (`hasTimeline == false`). Only that exact
    /// combination refuses — a still with no surface, or any surface WITH a timeline, is handled normally.
    static func refusesMaskPlacement(hasTrackingSurface: Bool, hasTimeline: Bool) -> Bool {
        hasTrackingSurface && !hasTimeline
    }
}

// MARK: - the FILM STRIP's playing-frame face markers

/// THE FACES THE FILM STRIP PLATE DRAWS — per-frame track boxes while a render movie drives the plate picture,
/// the static poster set at every other moment. The strip's counterpart to the loupe's `displayFaces`, and the
/// fix for the device report "they don't track on the filmstrip level, but if I zoom in to the loupe level,
/// they do track": the loupe was wired to the playing clock and the strip never was, so a strip marker sat
/// frozen at its poster position while the baked-in blur moved underneath it.
///
/// WHY THIS IS A NAMESPACE AND NOT A VIEW METHOD. It is the same reason `TrackMarkerTapRouter` exists: the
/// surface this governs is a REAL Live Photo / render movie playing on a plate, which a simulator cannot
/// produce. Lifting the decision out of the SwiftUI body is what makes it provable at all off-device.
///
/// THE RESIDUAL VIEW WIRING IS ONE CALL SITE NOW, and that is A36's doing. It used to be several — each picture
/// branch picked its own surface, and the plate's TAP handler picked `frame.faces` instead — so the drawn set
/// and the hit-tested set could be, and were, edited apart. `LightTableView.plateFaces` is the sole caller;
/// `StripPlateTapTarget` states the branch law it uses, and `StripPlateTapTargetTests` pins the call sites
/// structurally, because a SwiftUI body cannot be invoked from a unit test.
///
/// TWO PIXEL SPACES, MEASURED — NEVER ASSUMED EQUAL. This is the whole subtlety, and getting it wrong LOOKS
/// fixed on a plain video. `timeline.faces(onFrame:)` returns boxes in the MOVIE's upright extent
/// (`VideoTrackTimeline.displaySize`), while `StripMarkerLayer` projects against the POSTER's pixels — the
/// `displayRender` the plate actually draws. For a plain video the two coincide, because the poster is
/// generated from the render movie with `appliesPreferredTrackTransform`. For a LIVE PHOTO they genuinely do
/// not: `VideoRenderWorker.renderMovie` seals the full-res obscured shutter still as the poster while the
/// timeline it seals alongside stays in movie space. Treating them as one space shrinks every Live Photo's
/// markers by the still/movie ratio and piles them into the top-left corner. So both extents are read from
/// their own authority and the boxes are scaled between them.
///
/// WE SCALE INTO POSTER SPACE rather than re-pointing the marker layer at movie space (the alternative shape
/// this could take). `StripPicture` derives ONE `imageSize` from the image it draws and shares it between the
/// fit-or-fill choice, the marker projection, and the lens sheen — its own comment calls that out as "ONE
/// decision, shared with the marker projection". Handing the marker layer a different extent would split that
/// decision in two and let the projection disagree with the drawn picture. Scaling into poster space also
/// leaves the whole result in a SINGLE space, which is what makes the `extras` below safe to concatenate.
///
/// VANISH, NOT FREEZE. `faces(onFrame:)` is empty for a frame no track was observed on, so a marker disappears
/// when its subject is occluded and returns when the tracker re-acquires it. Nothing here invents a box for a
/// frame that has none — the smoothing below moves an EXISTING box, it never manufactures one, so an occluded
/// subject still has no marker rather than a stale one drifting where they used to be.
///
/// SMOOTHED, SINCE A92 (device build 2410, Carl: the markers sit on the faces now but are "still very
/// jittery"). The sealed per-frame boxes shimmer — measured across the whole device dump, the raw centre
/// reverses direction by 0.05 face widths between consecutive frames, and the raw WIDTH breathes by 0.027
/// on top of that — so the drawn rect goes through `TrackMarkerSmoother` before it is scaled into poster space.
/// The smoother is the caller's, one per playhead; `TrackMarkerSmoothing` carries the measurements and the
/// reasoning, and the filter itself is the viewfinder's `RectOneEuro` rather than a second one. Passing nil
/// is the honest "this surface has no continuous playhead" and draws the sealed boxes verbatim.
///
/// DISPLAY ONLY. A track face is a per-frame PROJECTION of the sealed Pass-1 timeline, recomputed every tick;
/// the strip markers are `.allowsHitTesting(false)` and nothing here is ever written back to the persisted
/// face set. Mutating the working copy with a rect that was only true for one frame would corrupt it.
enum StripTrackMarkers {

    /// The movie-clock + geometry state the resolver reads, lifted off `EmbeddedRenderMovieController` so the
    /// decision is provable without an AVPlayer. The controller assigns duration, native size, transform and
    /// the measured movie truth in ONE main-actor hop, which is why the zero-extent guard below also covers
    /// the clock: a valid `nativeVideoSize` proves `durationSeconds` is the movie's real duration and not the
    /// 1-second placeholder the time -> frame mapping would otherwise divide by.
    ///
    /// `movieTiming` is the controller's A39 measured movie truth (video-track duration + estimated frame
    /// count) — what keeps a LEGACY clip's markers on its faces instead of trailing by the observed/movie
    /// frame-count compression. Required, not defaulted: every construction site must say what it measured
    /// (nil is the honest "not resolved / not measurable", which maps by the documented fallback).
    struct Surface: Equatable {
        var nativeVideoSize: CGSize
        var preferredTransform: CGAffineTransform
        var currentSeconds: Double
        var durationSeconds: Double
        var movieTiming: VideoTrackTimeline.MovieTiming?

        init(nativeVideoSize: CGSize, preferredTransform: CGAffineTransform,
             currentSeconds: Double, durationSeconds: Double,
             movieTiming: VideoTrackTimeline.MovieTiming?) {
            self.nativeVideoSize = nativeVideoSize
            self.preferredTransform = preferredTransform
            self.currentSeconds = currentSeconds
            self.durationSeconds = durationSeconds
            self.movieTiming = movieTiming
        }
    }

    /// - Parameters:
    ///   - posterFaces: the frame's persisted face set (`frame.faces`) — poster pixel space.
    ///   - timeline: the sealed Pass-1 track timeline, nil for a still or a legacy clip sealed before it existed.
    ///   - surface: the render-movie surface DRIVING this plate's picture, or nil when the static poster is what
    ///     is drawn. The caller mirrors the loupe's `trackingSurface` ladder to pick it.
    ///   - posterPixelSize: the pixel size of the image the plate draws (`frame.displayRender`) — the space
    ///     `StripMarkerLayer` projects against.
    ///   - smoother: this surface's A92 display-side box filter (`EmbeddedRenderMovieController.markerSmoother`),
    ///     or nil to draw the sealed boxes verbatim. Never share one between surfaces: it carries per-track
    ///     state keyed to ONE playhead.
    /// - Returns: the faces to draw, ALL in poster pixel space.
    @MainActor
    static func faces(posterFaces: [FaceRecord],
                      timeline: VideoTrackTimeline?,
                      surface: Surface?,
                      posterPixelSize: CGSize,
                      smoother: TrackMarkerSmoother?) -> [FaceRecord] {
        // FALLS BACK TO THE POSTER SET, NEVER TO A GUESS, in the honest gaps: a still or a legacy clip sealed
        // before the timeline existed, the static-poster moments, and the handful of ticks before the
        // controller's async track load lands (`nativeVideoSize` still zero). All draw today's poster markers
        // rather than invent geometry, and the last resolves itself within a frame or two of going ready.
        guard let timeline, let surface else { return posterFaces }
        let movieExtent = VideoTrackTimeline.displaySize(nativeSize: surface.nativeVideoSize,
                                                        transform: surface.preferredTransform)
        guard movieExtent.width > 0, movieExtent.height > 0,
              posterPixelSize.width > 0, posterPixelSize.height > 0 else { return posterFaces }
        // Time -> frame against the movie truth (A39): the timeline's own sealed frame count when it carries
        // one, else the surface's measured video-track truth, else the documented proportional fallback —
        // the one law `VideoTrackTimeline.nearestFrameIndex` states and the loupe's `displayFaces` shares.
        // nil means the timeline holds no observations at all, in which case `tracked` would be empty and
        // `extras` would be the whole poster set anyway.
        guard let frameIndex = timeline.nearestFrameIndex(timeSeconds: surface.currentSeconds,
                                                          durationSeconds: surface.durationSeconds,
                                                          movie: surface.movieTiming)
        else { return posterFaces }
        let sx = posterPixelSize.width / movieExtent.width
        let sy = posterPixelSize.height / movieExtent.height
        let raw = timeline.faces(onFrame: frameIndex,
                                 nativeSize: surface.nativeVideoSize,
                                 transform: surface.preferredTransform)
        // A92 — smooth in MOVIE space, BEFORE the poster scale, so the loupe and this surface share one set
        // of filter constants instead of each inheriting its own extent's units. Driven by the playhead in
        // SECONDS, not by `frameIndex`: the filter adapts per second and a frame index cannot express the
        // interval between two ticks on a clip that is not 30 fps.
        let tracked = (smoother?.smoothed(raw, seconds: surface.currentSeconds) ?? raw)
            .map { record -> FaceRecord in
                var face = record
                // `record.rect` is already upright MOVIE space; carry it the rest of the way into POSTER space.
                face.rect = CGRect(x: record.rect.minX * sx, y: record.rect.minY * sy,
                                   width: record.rect.width * sx, height: record.rect.height * sy)
                return face
            }
        // KEEP THE NON-TRACK FACES. A manual mask is a static box the user placed, burned into every frame of
        // the render at a fixed position — dropping it during playback would make a user's own mask blink out
        // of existence while the movie runs. Poster-space already, so it is concatenated UNSCALED; that is only
        // sound because `tracked` was scaled into the same space above.
        let trackIDs = Set(timeline.tracks.map(\.id))
        let extras = posterFaces.filter { $0.id.map { !trackIDs.contains($0) } ?? true }
        return tracked + extras
    }
}

// MARK: - the FILM STRIP plate's tap: hit-test THE SET THE PLATE DREW (A36)

/// WHAT A TAP ON A FILM-STRIP PLATE LANDS ON — and the whole point is the SET it is resolved against.
///
/// THE DEFECT THIS CLOSES, device build 2259: "tapping a face on the film strip starts the clip playing instead
/// of opening the menu". The strip DREW one face set and HIT-TESTED a different one. `plate` drew
/// `stripFaces(drivenBy: stripVideoSurface)` — the CURRENT playback frame's track boxes, rescaled into poster
/// space — while the tap handler searched `frame.faces`, the STATIC poster set (`VideoTrackTimeline.posterFaces`
/// is `faces(onFrame: firstObserved)`). The two agree exactly while the clip is PAUSED ON ITS POSTER FRAME, and
/// diverge the moment the subject moves; AN35 autoplays a focused clip, so the movie had already drifted before
/// a finger could land. A tap on the marker you could SEE therefore matched nothing, fell past the score-caption
/// band, and reached `StripVideoFocusPlayback.shouldToggleOnPlateTap` — which is the play/pause the user got.
///
/// THE GEOMETRY WAS NEVER THE BUG. `StripFaceProjection.imagePoint` is an exact inverse of `projectedRect`
/// against the same image size and the same aperture; only the face SET was wrong. So this namespace does not
/// touch the projection — it names the SET as the parameter, and the parameter is called `drawnFaces` because
/// that is the only thing it may ever be handed.
///
/// WHY A NAMESPACE AND NOT TWO INLINE `first(where:)` CALLS. The inline spelling is precisely what drifted: a
/// July commit repointed the DRAWING at the tracking set and left both hit-tests reading `frame.faces`, and the
/// comment above them went on claiming the two matched "exactly what the `StripMarkerLayer` drew" for weeks.
/// Lifted here the choice is one call each, on a signature that cannot accept a set without saying it is the
/// drawn one — and `StripPlateTapWiringTests` pins the call sites, which is the half a unit test could not
/// otherwise reach in a SwiftUI body.
enum StripPlateTapTarget {

    /// Is the EMBEDDED RENDER MOVIE painting this plate's picture right now (as opposed to the static poster)?
    ///
    /// THE ONE ANSWER BOTH HALVES CONSULT. `plate` picks its picture branch from these same three terms, and
    /// `LightTableView.plateFaces` picks the face set from this call — so the drawn set and the hit-tested set
    /// are chosen by one condition rather than by two that can be edited apart.
    static func isMovieDriven(showsStripVideo: Bool, motionPlaybackAllowed: Bool, hasPlayer: Bool) -> Bool {
        showsStripVideo && motionPlaybackAllowed && hasPlayer
    }

    /// The DETECTED face under a FULL-RES IMAGE-SPACE tap, or nil for a miss.
    ///
    /// - Parameters:
    ///   - point: the tap, un-projected into the drawn image's pixel space by `StripFaceProjection.imagePoint`.
    ///   - drawnFaces: `LightTableView.plateFaces` — THE SET THE PLATE DREW. Never `frame.faces` on its own;
    ///     that is the divergence this type exists to prevent.
    ///   - showMarkers: X44 — a HIDDEN marker is a NON-INTERACTIVE one. The strip draws no marker layer with the
    ///     Face Markers toggle off, so a tap where a face happens to sit must not hit an invisible box.
    ///
    /// Erased faces are skipped: their rect still marks an inpainted hole, but it must not offer "Who is this?"
    /// (device build 1616). Manual masks are skipped too — this is the DETECTED-face menu; a manual mask on the
    /// strip is not a person to name.
    static func detectedFace(atImagePoint point: CGPoint,
                             among drawnFaces: [FaceRecord],
                             showMarkers: Bool) -> FaceRecord? {
        guard showMarkers else { return nil }
        return drawnFaces.first {
            $0.source == "detected" && $0.isRemoved != true && $0.rect.contains(point)
        }
    }

    /// The RECOGNISED face whose SCORE-CAPTION band contains a PICTURE-SPACE tap (AI4), or nil for a miss.
    ///
    /// Runs after `detectedFace` at the call site, so identifying a person is never intercepted by the pill
    /// underneath the box. Same `drawnFaces` rule, for the same reason: the caption is drawn by
    /// `StripMarkerLayer` off the drawn set, offset under the drawn box, so its hit band must be measured
    /// against the drawn rect or it sits where the face USED to be.
    static func scoredFace(atPicturePoint point: CGPoint,
                           among drawnFaces: [FaceRecord],
                           imageSize: CGSize,
                           picture: CGSize,
                           showMarkers: Bool) -> FaceRecord? {
        guard showMarkers else { return nil }
        return drawnFaces.first { face in
            guard face.source == "detected", face.isRemoved != true,
                  face.isMatch, !(face.name ?? "").isEmpty, face.similarity != nil else { return false }
            return StripScoreCaptionBand.band(forFace: face.rect, imageSize: imageSize,
                                              picture: picture).contains(point)
        }
    }
}

/// WHICH COPY OF THE TAPPED FACE THE STRIP'S "Who is this?" MENU IS DESCRIBED BY (A36).
///
/// The strip now HIT-TESTS the drawn set, which mid-clip is a per-frame projection of the sealed Pass-1
/// timeline. That is the right thing to point a finger at and the WRONG thing to word a menu from, and the
/// difference is not cosmetic: `VideoTrackTimeline.faces(onFrame:)` computes `isHidden` as
/// `!((verdict == .keep || editorialReveal) && !shouldObscure(onFrame:))`, and `shouldObscure(onFrame:)`
/// carries the per-frame `associationAmbiguous` term. So on a single frame where the tracker was unsure, an
/// ALREADY-REVEALED person reports `isHidden == true` — and the menu would offer to "show them in this clip"
/// about someone who is already showing. That is exactly the defect `LoupeFaceMenuTarget` was written for on the
/// loupe, arriving on the strip by a different road.
///
/// The POSTER entry is the whole-track answer: `LightTableSession.refreshedPosterFaces` restates it on every
/// reveal / re-blur against the poster frame, so it is both LIVE and frame-independent — which is what a
/// whole-track menu should be worded from. The ids line up for free: `posterFaces` and `faces(onFrame:)` both
/// mint `FaceRecord(id: track.id)`.
///
/// THE RECT TRAVELS WITH THE STATE, deliberately. `LightTableSession.setDetectedFaceHidden` routes a VIDEO by
/// `faceID` alone and a STILL by rect equality; on a still the drawn set IS the poster set (a nil surface makes
/// `StripTrackMarkers.faces` return `posterFaces` verbatim), so the resolved rect is the poster rect either way.
///
/// THE NO-POSTER TRACK IS ANSWERED HERE TOO (G1/A96), and by BOTH surfaces. A track first observed MID-CLIP has
/// no poster entry at all, so "fall back to the hit" used to word its menu from the DRAWN per-frame box — the
/// thing this whole seam exists to not word a menu from. Now, when the poster misses but the TIMELINE contains
/// the track, the menu target is MINTED from the track's whole-clip state (`wholeTrackTarget` below). The strip
/// reaches it through this `resolve`; the loupe delegates its no-poster rung to the same mint — ONE law in ONE
/// seam, because the panel-refuted alternative (a private lookalike of this predicate inside
/// `LoupeFaceMenuTarget`) is a second source of truth that drifts.
enum StripFaceMenuState {
    /// - Parameters:
    ///   - hit: the DRAWN face the finger landed on.
    ///   - posterFaces: `frame.faces`, the session's live whole-track answer.
    ///   - timeline: the frame's sealed track timeline, for the no-poster whole-track mint. Defaulted nil,
    ///     which keeps a poster-only caller (and the existing pins) reading exactly as before.
    /// - Returns: the poster entry sharing the hit's id; else the whole-track mint when the timeline resolves
    ///   the id; else the hit itself.
    ///
    /// FALLS BACK TO THE HIT, NEVER TO A GUESS, in the honest gaps that remain: a legacy nil-id face (an id of
    /// nil must never match another nil id — they are unrelated faces, not the same one), a track id the
    /// timeline cannot resolve, and a poster entry that has been ERASED. That last one is unreachable today —
    /// person removal is stills-only, and on a still the two sets are the same values — but a menu described by
    /// an inpainted hole is the one outcome worth refusing outright rather than discovering later.
    ///
    /// HONEST RESIDUAL, poster-present arm: the poster entry is `faces(onFrame: firstObserved)`, so a KEPT
    /// track whose poster-frame observation is floor-demoted or association-ambiguous reads `isHidden == true`
    /// there and the verb inverts — the menu offers to show someone already showing. Shared verbatim with the
    /// strip, pre-existing, and out of scope here; the mint below does not (and must not) paper over it,
    /// because "fixing" it privately would fork the two surfaces' wording again.
    static func resolve(hit: FaceRecord, posterFaces: [FaceRecord],
                        timeline: VideoTrackTimeline? = nil) -> FaceRecord {
        guard let id = hit.id else { return hit }
        if let poster = posterFaces.first(where: { $0.id == id }) {
            return poster.isRemoved != true ? poster : hit
        }
        return wholeTrackTarget(trackID: id, rect: hit.rect, timeline: timeline) ?? hit
    }

    /// THE ONE LAW for a no-poster track's menu target: the track's WHOLE-CLIP state, restated as a
    /// `FaceRecord` the menu can word itself from. The state mirrors `VideoTrackTimeline.faces(onFrame:)`
    /// with the per-frame terms removed — which is the point: a whole-track menu must not carry one frame's
    /// `shouldObscure` ambiguity — so `kept` is `verdict == .keep || editorialReveal`, and identity travels
    /// only for a genuine keep verdict (an editorial reveal asserts no identity, same as everywhere else).
    ///
    /// The RECT is the caller's (the drawn box the finger landed on): a whole track has no single rect, the
    /// video action path resolves by id alone and never reads it, and the rect's only remaining job is the
    /// still path's equality match — which a no-poster track can never take. `similarity` stays nil: the score
    /// is a per-observation number and this record is deliberately about no frame in particular.
    ///
    /// Returns nil when the timeline is absent or does not contain the track — the callers' honest fallback
    /// (the hit itself) is theirs to apply, not this mint's to guess at.
    static func wholeTrackTarget(trackID: UUID, rect: CGRect,
                                 timeline: VideoTrackTimeline?) -> FaceRecord? {
        guard let track = timeline?.tracks.first(where: { $0.id == trackID }) else { return nil }
        let editorial = track.editorialReveal == true
        let kept = track.verdict == .keep || editorial
        let identified = track.verdict == .keep && !editorial
        return FaceRecord(id: track.id,
                          rect: rect,
                          isMatch: identified,
                          isHidden: !kept,
                          source: "detected",
                          shape: "rect",
                          name: identified ? track.personName : nil,
                          personID: identified ? track.personID : nil,
                          editorialReveal: editorial ? true : nil,
                          // G10 — the TRACK-LEVEL sub-floor answer, whole-clip like everything else this
                          // mint states: `VideoTrack.belowSizeFloor` is true exactly when NO observation of
                          // the track was at/above the identification floor (the one derivation, shared
                          // with `faces(onFrame:)`, reading only the SEALED per-observation flags). One
                          // scoreable sighting anywhere in the span keeps the menu's wording evidential.
                          belowSizeFloor: track.belowSizeFloor ? true : nil)
    }
}

// MARK: - the LOUPE's markers-off tap set (A65)

/// WHICH LOUPE MARKERS A TAP CAN REACH WHILE FACE MARKERS ARE SWITCHED OFF — pinned to the DRAW rule, so what
/// you see stays what you touch.
///
/// THE DEFECT THIS CLOSES: the loupe's STILL tap path had TWO ungated hit-tests. `onScreenHit(among: editFaces)`
/// (the K16 on-screen pass) and the `editFaces.map(PhotoTapRouter.Region.init)` image-space second pass both ran
/// regardless of `session.showMarkers`, so with markers off a tap where a face sat still opened "Who is this?".
/// Only the score caption gated. The strip has gated since X44 and A64 gated the loupe's TRACK path; the still
/// path was the one left. The help contract A64 shipped already promises the fixed behaviour.
///
/// A BLANKET KILL WOULD HAVE BEEN WRONG, AND WORSE THAN THE BUG. `markerLayer` draws ONE marker while markers
/// are off — the actively-selected manual mask (`session.showMarkers || isActiveManualMask`, item E: the mask
/// you have just placed must be visible so you can grab it), and `MarkerHandles` mounts its move/resize/delete
/// row on that same selection with no `showMarkers` term at all. Killing every hit would leave a visible dashed
/// outline, with visible buttons, that the tap router could not see — and under Blur mode a tap on it would fall
/// through to `PhotoTapRouter` with an EMPTY region set, where K31's `placementClearance` has nothing to defer
/// to, and drop a SECOND mask on top of the first.
///
/// So the rule is the DRAW rule, transcribed: this predicate is literally `markerLayer`'s `isActiveManualMask`,
/// lifted here so the two cannot drift apart. Both loupe hit-tests read it.
enum LoupeMarkerHitSet {
    /// - Parameters:
    ///   - faces: the loupe's working copy (`editFaces`) — the still path's mutation target.
    ///   - showMarkers: the Face Markers toggle.
    ///   - selectedID: `selectedFaceId`, or nil when nothing is selected.
    /// - Returns: `faces` unchanged while markers are ON; while OFF, only the actively-selected manual mask —
    ///   the single marker that is still drawn — which is an empty set whenever nothing manual is selected.
    static func interactive(faces: [ReviewFace], showMarkers: Bool, selectedID: UUID?) -> [ReviewFace] {
        guard !showMarkers else { return faces }
        guard let selectedID else { return [] }
        return faces.filter { $0.source == .manual && $0.id == selectedID }
    }
}

// MARK: - the face-fix marker drag (item 14 — real move/resize handles under live zoom)

/// The manual-blur marker's MOVE + RESIZE drag math (issue #153 item 14 — Carl: "the resize and drag icons are
/// not responsive to my drag and resize efforts"). The handles were tap-nudge buttons that reported one net
/// translation on release AND were starved by the container's `.highPriorityGesture` (the known repo gotcha:
/// a parent high-priority drag swallows a descendant drag). The fix makes the CONTAINER's own drag own the
/// handle interaction — when a drag STARTS inside a selected handle's screen rect it routes its live delta
/// here continuously, instead of into pan/slide. This namespace is the pure law underneath that routing.
///
/// THE ZOOM MAPPING IS DIVIDE-BY-ZOOM, NEVER MULTIPLY. The handles live INSIDE the aperture content, which is
/// drawn with `.scaleEffect(zoom)`. A finger that travels `Δscreen` points across the glass moves the photo's
/// own surface by only `Δscreen / zoom` points (the content is magnified, so a screen step is a smaller step
/// in unzoomed display space). That unzoomed-display delta then maps to image pixels through the fit rect's
/// pixels-per-point. So: image-delta = (screenΔ / zoom) × (imagePixels / fitPoints). At 8x a big finger sweep
/// is a small, precise image nudge — the loupe's whole reason to exist. Multiplying by zoom would do the
/// opposite and fling the region off the photo.
///
/// CONTINUOUS, FROM A COMMITTED ANCHOR. `DragGesture.translation` is cumulative from the drag's start, so move
/// and resize apply the WHOLE translation to the rect captured when the drag began (`anchorRect`), every tick —
/// the region follows the finger continuously, and there is no per-tick compounding (the bug the old `.onEnded`
/// avoided by only firing once; here we get continuity AND no drift by anchoring).
enum MarkerDrag {
    /// Map a cumulative SCREEN-space drag translation to an IMAGE-pixel delta, through the live zoom and the
    /// aspect-fit rect. Divide by `zoom` (the content is magnified on screen), then scale by the fit rect's
    /// image-pixels-per-display-point. `zoom` is floored away from 0 so a degenerate zoom can't divide-by-zero;
    /// a degenerate fit rect yields a zero delta (nothing to map onto).
    static func imageDelta(screenTranslation t: CGSize, zoom: CGFloat, fit: CGRect, imageSize: CGSize) -> CGSize {
        guard fit.width > 0, fit.height > 0 else { return .zero }
        let z = max(zoom, 0.0001)
        let unzoomedX = t.width / z
        let unzoomedY = t.height / z
        return CGSize(width: unzoomedX * imageSize.width / fit.width,
                      height: unzoomedY * imageSize.height / fit.height)
    }

    /// MOVE: translate `anchorRect` (the rect at the drag's START) by the image-space delta, then clamp the
    /// whole region back inside the image bounds (shift-in, size preserved — the same `ManualFaceCapture.clamp`
    /// rule the editor persists with). Pure; the caller writes the result into the working face.
    static func movedRect(anchorRect: CGRect, imageDelta d: CGSize, imageSize: CGSize) -> CGRect {
        var r = anchorRect
        r.origin.x += d.width
        r.origin.y += d.height
        return clampInside(r, imageSize: imageSize)
    }

    /// RESIZE: grow `anchorRect` from its held TOP-LEFT corner by the image-space delta — the origin stays put,
    /// the size changes — with a `minSide` floor on both axes so the region can't collapse under the finger,
    /// then clamp inside the image. Anchoring at the top-left matches the marker's existing resize semantics
    /// (the dashed oval grows toward the bottom-right as the finger drags down/right).
    static func resizedRect(anchorRect: CGRect, imageDelta d: CGSize, minSide: CGFloat, imageSize: CGSize) -> CGRect {
        var r = anchorRect
        r.size.width = max(minSide, anchorRect.width + d.width)
        r.size.height = max(minSide, anchorRect.height + d.height)
        return clampInside(r, imageSize: imageSize)
    }

    /// Keep a rect fully inside the image bounds (shift-in, size preserved when it fits) — the byte-identical
    /// rule of `ManualFaceCapture.clamp`, duplicated here so the pure drag math has no view/model dependency and
    /// the move/resize results match what the editor ultimately persists.
    static func clampInside(_ rect: CGRect, imageSize: CGSize) -> CGRect {
        let w = min(rect.width, imageSize.width), h = min(rect.height, imageSize.height)
        let x = min(max(0, rect.minX), imageSize.width - w)
        let y = min(max(0, rect.minY), imageSize.height - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Does a screen-space point fall inside a handle's screen rect (inflated by `slop` so a near-miss on the
    /// small glyph still grabs the handle)? The container drag uses this on its START location to decide whether
    /// the drag owns a handle (move/resize) or falls through to pan/slide. A null/empty rect never matches.
    static func hitsHandle(_ point: CGPoint, handleRect: CGRect, slop: CGFloat) -> Bool {
        guard handleRect.width > 0, handleRect.height > 0 else { return false }
        return handleRect.insetBy(dx: -slop, dy: -slop).contains(point)
    }

    /// Which handle a container drag's START location grabs — the SINGLE-OWNER ROUTING DECISION (item 14). The
    /// container owns the gesture, so a drag that begins inside a visible handle's screen rect is dispatched to
    /// move/resize; a drag that begins anywhere else (`.none`) falls through to the existing pan/slide behaviour
    /// byte-for-byte. This is the whole un-starving fix expressed as one pure predicate: the routing is decided
    /// by GEOMETRY at the drag start, never by gesture priority, so a descendant handle drag can never be starved.
    ///
    /// RESIZE IS CHECKED FIRST. The move and resize glyphs sit side by side in the handle row and their slop-
    /// inflated rects can OVERLAP; in the overlap zone the more specific intent (resize) wins, so a drag that
    /// could be either always grows the region rather than ambiguously moving it. A `.null` rect (no handle
    /// rendered — nothing selected) never matches, so the decision is `.none` and the drag pans/slides as before.
    ///
    /// ZOOM-INDEPENDENT BY CONSTRUCTION. Both the handle rects and the drag-start location are resolved in the
    /// loupe's CONTAINER coordinate space (`frame(in: .named(loupeSpace))` / a `.named(loupeSpace)` drag), which
    /// sits ABOVE the aperture's `scaleEffect(zoom)`/`offset(pan)` — so the same screen point routes the same way
    /// at fit, 2x, or 8x. The decision takes no zoom argument precisely because it must not depend on one; the
    /// pixels-per-point mapping that DOES depend on zoom happens later, in `imageDelta`, once the handle is owned.
    enum HandleTarget: Hashable { case move, resize, none }

    /// Resolve the routing decision for a drag-start `point` against the selected face's MOVE and RESIZE handle
    /// rects (each in container space; `.null` when no handle is rendered). Resize is tested first (see above), so
    /// an overlapping start grabs resize; then move; else `.none` (fall through to pan/slide). Pure over `hitsHandle`.
    static func routedHandle(start point: CGPoint, moveRect: CGRect, resizeRect: CGRect, slop: CGFloat) -> HandleTarget {
        if hitsHandle(point, handleRect: resizeRect, slop: slop) { return .resize }
        if hitsHandle(point, handleRect: moveRect, slop: slop) { return .move }
        return .none
    }

    /// THE DRAG PHASE the container reports each time it applies a handle drag — `.changed` on every continuous
    /// `onChanged` tick, `.end` once on release (`onEnded`). The whole Lane-A memory fix turns on this single
    /// distinction, so it is a named type the policy predicate keys off, not a loose boolean at the call site.
    enum DragPhase: Hashable { case changed, end }

    /// THE RE-OBSCURE DEFERRAL LAW (issue #153 item 14, Lane A — the Jetsam fix). Should the EXPENSIVE re-obscure
    /// render run on this handle-drag tick? It must run EXACTLY ONCE per drag — at the END — and NEVER on a
    /// `.changed` tick.
    ///
    /// WHY THIS IS LOAD-BEARING. The re-obscure (`SegmentationObscurer.obscure`) runs a full-resolution Vision
    /// person-segmentation pass plus a chain of Core Image filters and allocates a fresh full-res CGImage off the
    /// decrypted 3024×4032 original. Run once it is fine; run on EVERY `onChanged` tick of a continuous handle drag
    /// it piles full-res buffers at finger speed while the main runloop never drains — the device-confirmed
    /// JetsamEvent (2026-06-11, MyClick rpages ~1.7GB, killed signal 9). The dashed-ellipse outline, the marker
    /// layer, and the handle row are PURE SwiftUI view transforms over `editFaces[i].rect`, so they track the
    /// finger live with zero image work; only the obscured PIXELS need the heavy pass, and only the final rect's
    /// pixels matter — every intermediate render would be immediately overwritten by the next tick. So the law is:
    /// track the geometry every tick, re-obscure once on release. Pinned as a pure predicate so a future edit can
    /// never silently reintroduce a per-tick re-obscure (the exact regression that crashed the phone).
    static func shouldReObscure(phase: DragPhase) -> Bool {
        phase == .end
    }

    /// THE PER-TICK HANDLE-DRAG STEP — the ONE pure law that both the live editor (`LightTableInspectEditor`'s
    /// private `applyHandleDrag`) and the memory rig (`InspectHandleDragRig`) drive, so the two can never diverge
    /// (issue #153 item 14, Lane A — the Jetsam fix; rig DRAG-MEMORY, wave-7). Given the handle kind, the rect at
    /// the drag's START (`anchorRect`), the cumulative screen translation, the live zoom + aspect-fit rect, and the
    /// image size, it returns the new working rect AND whether THIS tick should run the heavy re-obscure.
    ///
    /// The two outputs map exactly to the editor's two responsibilities on every `onChanged`/`onEnded` tick:
    ///   - `rect`: the geometry the editor writes straight into `editFaces[i].rect` — a pure view transform, so the
    ///     dashed ellipse / marker layer / handle row track the finger with ZERO image work on every tick.
    ///   - `reObscure`: false on `.changed` (track only), true once on `.end` — the deferral that keeps the heavy
    ///     full-res pipeline from piling buffers at finger speed (the bug that killed the phone). The editor calls
    ///     `refreshDisplay()` iff this is true; the rig increments the obscure pipeline likewise, so a single shared
    ///     predicate governs the count both surfaces produce.
    /// MOVE translates the anchor; RESIZE grows from the held top-left, floored at `minSide`; both clamp inside the
    /// image — byte-identical to the editor's `MarkerDrag.movedRect` / `resizedRect` calls (this just packages the
    /// same three calls — `imageDelta` → `moved`/`resized` → `shouldReObscure` — into one law the rig can also run).
    static func handleStep(kind: HandleTarget, anchorRect: CGRect, screenTranslation: CGSize,
                           zoom: CGFloat, fit: CGRect, imageSize: CGSize, minSide: CGFloat,
                           phase: DragPhase) -> (rect: CGRect, reObscure: Bool) {
        let d = imageDelta(screenTranslation: screenTranslation, zoom: zoom, fit: fit, imageSize: imageSize)
        let rect: CGRect
        switch kind {
        case .move:   rect = movedRect(anchorRect: anchorRect, imageDelta: d, imageSize: imageSize)
        case .resize: rect = resizedRect(anchorRect: anchorRect, imageDelta: d, minSide: minSide, imageSize: imageSize)
        case .none:   rect = anchorRect
        }
        return (rect, shouldReObscure(phase: phase))
    }
}

// MARK: - the take-back lift mapping

/// The drying-line take-back's LIFT NORMALISATION — the upward drag mapped to a 0…1 fraction toward the commit
/// threshold (driving the strip's gap-open), and the commit verdict on release. Extracted from `DryingLine`'s
/// `lineDrag` (issue #18 — item 4 continuous take-back).
enum TakeBackLift {
    /// The live lift normalised 0…1 toward the commit threshold. The lift is clamped non-positive in the gesture
    /// (an up-drag, `lift <= 0`), so `-lift` is the upward travel; this divides by the threshold and clamps to 1.
    /// Mirrors `let fraction = min(-takeBackLift / takeBackThreshold, 1)`. Reverses as the finger drops back down.
    static func liftFraction(lift: CGFloat, threshold: CGFloat) -> CGFloat {
        min(-lift / threshold, 1)
    }

    /// The release verdict: a release with upward travel past the threshold COMMITS the take-back (the host
    /// completes the open); short of it the lift springs back and the gap closes. `translationHeight` is the
    /// drag's vertical translation (negative when up). Mirrors `value.translation.height < -takeBackThreshold`.
    static func shouldCommit(translationHeight: CGFloat, threshold: CGFloat) -> Bool {
        translationHeight < -threshold
    }

    /// SPLICE-WHERE-YOU-ARE (issue #153 item 1) — the insertion slot in the PRE-insert `negativeFrames` for a
    /// returning take-back print, steered by the finger's horizontal drift during the lift. The reel never
    /// repositions: the print splices ADJACENT to the current centre and becomes the new centre.
    ///   - straight up, or drift toward the LEFT peeking plate (`driftX <= threshold`): insert BEFORE the
    ///     current centre — slot == `currentIndex` — so the print lands dead-centre and the old centre steps to
    ///     its right.
    ///   - drift RIGHT past the threshold (`driftX > threshold`): insert AFTER the current centre — slot ==
    ///     `currentIndex + 1` — so the print lands to the right of the old centre.
    /// The slot is floored at 0 (the head can't splice below the first negative). The returning print becomes
    /// the new centre by the host setting `currentIndex` to the print's resolved slot after `unkeepSplice`.
    ///
    /// RETAINED AS A REGRESSION BASELINE — no longer wired into the view. Production now resolves the splice slot
    /// through `TakeBackCarry.spliceSlot` (the full hand-carry, item 27); this older single-axis version survives
    /// only so the byte-true guard test can pin the new path's straight-up result against it. Keep it for that
    /// cross-check; do not mistake it for a live code path.
    static func spliceSlot(currentIndex: Int, driftX: CGFloat, threshold: CGFloat) -> Int {
        let slot = driftX > threshold ? currentIndex + 1 : currentIndex
        return max(0, slot)
    }

    /// SCRUB-TO-FETCH PIVOT (issue #153 item 3 — Carl: "when you want to select something from the scrub, there
    /// needs to be an action… swipe up to put it back"). While a scrub's floating preview is up, decide whether
    /// the SAME drag has pivoted into an upward take-back of the previewed print. The hysteresis is deliberate
    /// so wobbly scrubbing never lifts: ALL of —
    ///   - sustained upward travel since the pivot anchor past `travelThreshold` (`upTravel <= -travelThreshold`,
    ///     `upTravel` negative when up),
    ///   - an upward velocity past `upVelocityThreshold` (`upVelocity <= -upVelocityThreshold`),
    ///   - a CALM horizontal velocity below `horizontalCalm` (`abs(horizontalVelocity) < horizontalCalm`),
    /// — must hold. Any one failing leaves the gesture scrubbing.
    static func shouldPivotToTakeBack(upTravel: CGFloat, upVelocity: CGFloat, horizontalVelocity: CGFloat,
                                      travelThreshold: CGFloat, upVelocityThreshold: CGFloat,
                                      horizontalCalm: CGFloat) -> Bool {
        upTravel <= -travelThreshold
            && upVelocity <= -upVelocityThreshold
            && abs(horizontalVelocity) < horizontalCalm
    }
}

// MARK: - the take-back HAND-CARRY (Carl item 27 — carry the print in BOTH axes; the gap opens on the hover side)

/// THE TAKE-BACK HAND-CARRY (issue #153 item 27, Carl: "We need to be able to move it off [the washing line] and
/// move it horizontally, and then that side of the center picture must open up"). Today the lifted print rises
/// STRAIGHT UP into a slot-snapped x and a horizontal drift only flips an invisible binary splice-side toggle —
/// so a left carry never moves the print left (the asymmetry Carl found). This namespace is the pure law of the
/// FULL carry: the print follows the finger in x as well as y, the strip parts LIVE on whichever side of the
/// centre frame the print currently hovers, crossing the centre line mid-carry SWAPS the gap side smoothly, and
/// a straight-up lift (no horizontal drift) stays BYTE-TRUE to today's centre splice.
///
/// COORDINATES. `carryX` is the print's horizontal position relative to dead-centre, in the strip's centred
/// frame (0 == dead-centre, positive == right of centre). The view feeds the finger's horizontal drift during
/// the lift straight in as `carryX` (the print is carried 1:1 with the hand). `pageStep` is the centre-to-centre
/// plate stride; one slot to the right of centre sits at `+pageStep`, one to the left at `-pageStep`.
///
/// THE SIDE. A small `deadband` around dead-centre keeps a near-straight lift reading as `.centre` — and the
/// `.centre` geometry is byte-identical to today (the centre + its right tail part right, vacating the centre
/// slot, the print splices at the current centre). Past the deadband the carry reads `.left` or `.right`, and
/// the gap MIRRORS Carl's law (item 27): a RIGHT carry parts the centre LEFT (its left tail slides left,
/// vacating the slot just right of centre — room opens on the right, where the print is); a LEFT carry parts
/// the centre RIGHT (its right tail slides right, vacating the slot just left of centre — room opens on the
/// left). The two directions are exact reflections about the centre line, and `.left` shares the byte-true
/// `.centre` geometry (both part the right tail right) so a near-straight lift never jolts as it settles.
enum TakeBackCarry {
    /// Which side of the centre frame the carried print is hovering over.
    enum Side: Equatable { case left, centre, right }

    /// The hover side from the carry position, with a `deadband` of stillness around dead-centre so a
    /// near-straight lift reads `.centre` (and so splices byte-true to today). Past `+deadband` it is `.right`;
    /// past `-deadband` it is `.left`. Exactly at the deadband edges it is still `.centre` (inclusive), so the
    /// side only flips once the finger has clearly committed to a direction — no jitter at the boundary.
    static func side(carryX: CGFloat, deadband: CGFloat) -> Side {
        if carryX > deadband { return .right }
        if carryX < -deadband { return .left }
        return .centre
    }

    /// The insertion slot in the PRE-insert `negativeFrames` for the returning print, resolved from the hover
    /// side. `.centre` and `.left` insert BEFORE the current centre (slot == `currentIndex`) — the returning
    /// print becomes the new centre and the old centre steps to its right; `.right` inserts AFTER the current
    /// centre (slot == `currentIndex + 1`) — the print lands one slot right and becomes the new centre, the old
    /// centre to its left. Floored at 0 (the head can't splice below the first negative). This is the SAME slot
    /// semantics the byte-true straight-up path uses today; the difference Lane C adds is that a `.right` carry
    /// now carries the print right (via `overlayX`) and parts the centre LEFT (via `gapOpenShift`), where the
    /// asymmetric old path moved the print a full step but a `.left` carry moved it nowhere — the asymmetry fix.
    static func spliceSlot(currentIndex: Int, carryX: CGFloat, deadband: CGFloat) -> Int {
        let slot = side(carryX: carryX, deadband: deadband) == .right ? currentIndex + 1 : currentIndex
        return max(0, slot)
    }

    /// THE SIGNED GAP-OPEN SHIFT for the frame at absolute `index` (issue #153 item 27). The strip parts to make
    /// room on the HOVER side, proportional to `open` (0…1, the lift fraction), MIRRORED about the centre line:
    ///   - `.centre` / `.left`: the centre + its RIGHT tail slide RIGHT — frames at `index >= currentIndex` move
    ///     `+open * pageStep`, vacating the slot at (and left of) the centre. The print splices at `currentIndex`
    ///     and becomes the new centre. This branch is byte-identical to today's `takeBackOpenShift` (frames
    ///     at/after the centre part right), so a straight-up lift is unchanged and a left carry opens the gap on
    ///     the LEFT exactly as Carl asked ("print left of centre -> parts right").
    ///   - `.right`: the centre + its LEFT tail slide LEFT — frames at `index <= currentIndex` move
    ///     `-open * pageStep`, vacating the slot just right of centre. The print splices at `currentIndex + 1`.
    ///     The exact reflection of the centre case — "print right of centre -> the centre picture parts LEFT".
    /// At `open == 1` the parting tail sits exactly one full step out on its side, pixel-identical to where the
    /// post-`unkeepSplice` `restX` places it once the print becomes the centre (proven in the hand-off tests),
    /// so the release hand-off is a no-op slide. `open <= 0` (closed / lowered back) returns 0 on every frame —
    /// the reversible close that preserves item 9 (lowering without release reverses everything, streamed).
    static func gapOpenShift(index: Int, currentIndex: Int, side: Side,
                             open: CGFloat, pageStep: CGFloat) -> CGFloat {
        guard open > 0 else { return 0 }
        switch side {
        case .centre, .left:
            return index >= currentIndex ? open * pageStep : 0       // centre + right tail part right
        case .right:
            return index <= currentIndex ? -open * pageStep : 0      // centre + left tail part left
        }
    }

    /// THE CONTINUOUS GAP-OPEN SHIFT across the centre line (issue #153 item 27 — "crossing the centre line
    /// mid-carry SWAPS the gap side SMOOTHLY"). The `side:`-keyed `gapOpenShift` above is a hard three-way switch:
    /// crossing the deadband edge flipped a held frame's shift from `+open*pageStep` to `-open*pageStep` in one
    /// tick — a `2 * open * pageStep` TELEPORT of the strip beneath the carried print (the snap the review caught).
    /// This carryX-keyed overload removes that discontinuity by BLENDING the left/centre pattern into the right
    /// pattern across a `transition` band on the right approach, so a single fixed frame's shift moves continuously
    /// as the finger crosses — no jump.
    ///
    /// THE BLEND. Left of (and through) the deadband the shift is byte-identical to the `.centre`/`.left` pattern
    /// (so a straight-up lift and a left carry are unchanged — the byte-true cases Carl PASSED). Once `carryX`
    /// passes `+deadband` it linearly crosses to the pure `.right` pattern over `transition` points, reaching it at
    /// `carryX == deadband + transition`. Per frame, the live shift is `(1 - t)·leftPattern + t·rightPattern` with
    /// `t = clamp((carryX - deadband) / transition, 0, 1)`:
    ///   - `carryX <= deadband` (t == 0): the centre + its right tail part RIGHT — byte-true to `gapOpenShift(.left)`.
    ///   - `carryX >= deadband + transition` (t == 1): the centre + its left tail part LEFT — byte-true to `(.right)`.
    ///   - mid-band, the HELD CENTRE frame passes through 0 at the band midpoint — "0 at the instant it is exactly
    ///     mirrored" — and EVERY frame moves by less than one step between any two carry positions (continuity).
    /// The endpoints are pixel-identical to the `side:` switch, so the seamless full-open hand-off to `restX` and
    /// every byte-true pin still hold; only the live crossing in between is now a continuous slide, not a snap.
    /// `open <= 0` returns 0 everywhere — the reversible close (item 9) is preserved.
    static func gapOpenShift(index: Int, currentIndex: Int, carryX: CGFloat,
                             deadband: CGFloat, transition: CGFloat,
                             open: CGFloat, pageStep: CGFloat) -> CGFloat {
        guard open > 0 else { return 0 }
        let leftPattern = index >= currentIndex ? open * pageStep : 0     // centre + right tail part right
        let rightPattern = index <= currentIndex ? -open * pageStep : 0   // centre + left tail part left
        // Below the deadband edge the carry is still left/centre — byte-true, no blend. The blend only spans the
        // right approach, where the snap lived. `transition <= 0` collapses to the hard switch (t jumps 0->1).
        guard carryX > deadband, transition > 0 else { return leftPattern }
        let t = min(max((carryX - deadband) / transition, 0), 1)
        return (1 - t) * leftPattern + t * rightPattern
    }

    /// THE RISE OVERLAY'S HORIZONTAL OFFSET — the carried print's x in the strip's centred frame, tracking the
    /// finger (`carryX`) so the print follows the hand in x as well as y (issue #153 item 27 — "carried like a
    /// physical print"). Clamped to `±maxStep * pageStep` so a wild horizontal fling can't carry the print past
    /// the slot it would splice into (it can travel up to `maxStep` slots out — one step each way is the normal
    /// reach). At `carryX == 0` this is 0 (dead-centre) — the straight-up rise is byte-true. The vertical half of
    /// the carry stays the lift-driven rise the view already computes; this is purely the horizontal track.
    static func overlayX(carryX: CGFloat, pageStep: CGFloat, maxStep: CGFloat) -> CGFloat {
        let limit = maxStep * pageStep
        return min(limit, max(-limit, carryX))
    }
}

// MARK: - the laser-cut haptic (Carl item 29 — a prolonged buzz while the plate feeds through the beam)

/// THE LASER-CUT HAPTIC DECISION (issue #153 item 29, Carl, verbatim: "when we shred a picture, once it hits
/// the lasers and during my continuous swipe-up, is it possible to give haptic feedback? A kind of buzzing
/// feel that will simulate the idea of lasers cutting paper. It needs to be prolonged. As long as I'm sliding
/// up, it needs to be felt. The moment I leave it, it could be stopped. Meaning I let the piece of paper go.").
///
/// This is the PURE LAW of WHEN the laser-cut buzz plays and HOW HARD — lifted out of the gesture handler into a
/// stateless namespace exactly like the rest of `LightTableLayout`, so the sim (which cannot play haptics) can
/// regression-check the call sequence against a spy. The view tracks the live feed (`feedFraction`, the plate
/// fed up past the beam) and the feed VELOCITY (positive when feeding up) and feeds them here every tick; the
/// returned `Action` is dispatched straight into the `CutHapticsDriving` engine seam. The engine itself (Core
/// Haptics — Apple-only; no third-party SDKs) is untestable on the sim, so the SEAM is the testable surface and
/// this is the math that drives it.
///
/// THE PHYSICS, honoured exactly:
///   - START at first beam contact while feeding up — the buzz begins the instant the plate's leading edge
///     crosses the beam line (`feedFraction > 0`) and the finger is feeding up, not before. Below the beam
///     there is nothing to cut, so there is nothing to feel.
///   - SUSTAIN continuously while the plate stays in the beam and the finger is not pulling it back — Carl's
///     "as long as I'm sliding up, it needs to be felt". A momentary HOLD in contact keeps the buzz (the paper
///     is still in the laser); only leaving the beam or letting go stops it.
///   - VELOCITY BITES — faster feed = the lasers cut harder. The intensity and sharpness ride the up-feed
///     velocity (`intensity`/`sharpness`), so a slow careful feed is a soft hum and a fast rip bites.
///   - SILENT KNIT — pulling the plate back DOWN through the beam (the un-cut, magic-reversible) must NOT feel
///     like cutting. Feeding downward past a small calm band stops the buzz; re-crossing up restarts it.
/// The INSTANT STOP on finger release (commit OR let-go) and on gesture cancellation is owned by the VIEW
/// (it calls the driver's `stop()` directly from `onEnded` / `resetInFlightGestures`), not by this tick math —
/// a per-tick decision only ever runs while the finger is down, so "released" is out of its domain by
/// construction. This namespace decides the WITHIN-DRAG behaviour: contact-start, sustain, velocity, silent knit.
enum CutHaptics {
    /// The per-tick haptic action the feed state implies. `start`/`update` carry the velocity-derived
    /// `intensity` and `sharpness` (both 0…1, Core Haptics' parameter range); `stop` silences a playing buzz;
    /// `none` is the no-op (already silent, nothing to do — so an idle finger below the beam emits nothing).
    enum Action: Equatable {
        case start(intensity: Float, sharpness: Float)
        case update(intensity: Float, sharpness: Float)
        case stop
        case none
    }

    /// The up-feed velocity (pt/s) BELOW which the feed reads as a HOLD rather than a pull-back — the calm band
    /// around stationary. Within `±feedKnitCalm` the plate is effectively held in the beam and the buzz
    /// SUSTAINS (the paper is still in the laser); feeding DOWN past `-feedKnitCalm` is the knit and silences it.
    /// Small so a genuine pull-back stops promptly but a micro-jitter at the top of the feed doesn't flicker the
    /// buzz off. First-pass; Carl tunes on device.
    static let feedKnitCalm: CGFloat = 30

    /// The base buzz intensity at (near) zero up-feed velocity — the floor a just-in-contact, barely-moving feed
    /// still feels, so the laser is felt the instant the paper touches it even before it picks up speed. 0…1.
    /// First-pass; Carl tunes (`cutHapticBaseIntensity`).
    static let cutHapticBaseIntensity: Float = 0.45
    /// The base sharpness at zero velocity — a softer, hummier buzz at a slow feed; it sharpens as the feed
    /// quickens (a slow cut tears softly, a fast cut bites crisply). 0…1. First-pass (`cutHapticBaseSharpness`).
    static let cutHapticBaseSharpness: Float = 0.35
    /// How much velocity adds to intensity/sharpness, per pt/s of up-feed. The mapping is
    /// `base + velocityGain * upVelocity`, clamped to 1, so faster feed = the lasers bite harder (Carl: "faster
    /// feed = the lasers bite harder"). Sized so a brisk feed (~600 pt/s) reaches full bite. First-pass
    /// (`cutHapticVelocityGain`).
    static let cutHapticVelocityGain: Float = 0.001

    /// The velocity-driven intensity for a feed at `upVelocity` (pt/s, positive when feeding up): the base floor
    /// plus the velocity gain, clamped to [base, 1]. A downward (negative) velocity contributes nothing past the
    /// base (the knit is silenced elsewhere, not by a sub-base intensity), so the floor holds. Pure.
    static func intensity(upVelocity: CGFloat,
                          base: Float = cutHapticBaseIntensity,
                          gain: Float = cutHapticVelocityGain) -> Float {
        let added = gain * Float(max(0, upVelocity))
        return min(1, max(base, base + added))
    }

    /// The velocity-driven sharpness for a feed at `upVelocity` — same shape as `intensity` off the sharpness
    /// base/gain, so a quicker feed is both stronger AND crisper (the bite). Clamped to [base, 1]. Pure.
    static func sharpness(upVelocity: CGFloat,
                          base: Float = cutHapticBaseSharpness,
                          gain: Float = cutHapticVelocityGain) -> Float {
        let added = gain * Float(max(0, upVelocity))
        return min(1, max(base, base + added))
    }

    /// THE PER-TICK DECISION (issue #153 item 29). Given the live feed geometry (`feedFraction`, 0 below the
    /// beam … 1 fully fed through), the up-feed `velocity` (pt/s, positive when feeding up), and whether the
    /// buzz is currently `playing`, decide the haptic action for this tick:
    ///   - BELOW THE BEAM (`feedFraction <= 0`): nothing to cut — `stop` if a buzz is playing (the plate just
    ///     dropped back below the beam), else `none`.
    ///   - IN CONTACT, PULLING BACK (`velocity < -knitCalm`): the silent KNIT — `stop` if playing, else `none`.
    ///     The un-cut must not feel like cutting.
    ///   - IN CONTACT, FEEDING UP OR HELD (`velocity >= -knitCalm`): the buzz — `start` if not yet playing (first
    ///     beam contact, or re-crossing up after a knit), else `update` to ride the new velocity. Intensity and
    ///     sharpness come from the velocity mapping above, so the laser bites harder the faster the feed.
    /// Pure: the view holds the `playing` flag (mirroring the engine) and the velocity; this decides the action.
    static func action(feedFraction: Double, velocity: CGFloat, playing: Bool,
                       knitCalm: CGFloat = feedKnitCalm) -> Action {
        guard feedFraction > 0 else { return playing ? .stop : .none }   // below the beam — nothing to cut
        guard velocity >= -knitCalm else { return playing ? .stop : .none }  // pulling back — silent knit
        let i = intensity(upVelocity: velocity)
        let s = sharpness(upVelocity: velocity)
        return playing ? .update(intensity: i, sharpness: s) : .start(intensity: i, sharpness: s)
    }
}

// MARK: - placement clearance (K31 — a near-miss on an existing marker must NEVER place a new one)

extension PhotoTapRouter {
    /// The rect-distance from a point to a region (0 when inside). Pure helper for the clearance rule.
    static func distance(from p: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - p.x, 0, p.x - rect.maxX)
        let dy = max(rect.minY - p.y, 0, p.y - rect.maxY)
        return hypot(dx, dy)
    }

    /// The nearest region to an image point, with its rect-distance (nil when there are no regions).
    /// Erased (`isRemoved`) faces are skipped — a hole must not magnetize placement / identity taps.
    static func nearestRegion(to p: CGPoint, regions: [Region]) -> (region: Region, distance: CGFloat)? {
        var best: (Region, CGFloat)? = nil
        // Topmost-first (reversed) so an exact tie goes to the later-added region, matching `route`'s priority.
        for r in regions.reversed() where !r.isRemoved {
            let d = distance(from: p, to: r.rect)
            if best == nil || d < best!.1 { best = (r, d) }
        }
        return best
    }

    /// K31 — the routing with BOTH the select hit-slop AND a wider PLACEMENT CLEARANCE (all in image pixels).
    /// Priority: hit a control (the caller excludes control taps before routing) > hit an existing region within
    /// `hitSlop` (select / identity-menu) > within `placementClearance` of a region (still select/act on it —
    /// NEVER place a new mask on a near-miss) > genuinely clear space (place / deselect per the base rules).
    /// `placementClearance >= hitSlop`; the band between them is the "meant that one" zone that used to spawn
    /// accidental duplicate masks (K31: missing the delete button placed a NEW element).
    static func route(imagePoint: CGPoint?, regions: [Region], hasSelection: Bool,
                      hitSlop: CGFloat, placementClearance: CGFloat) -> Action {
        let base = route(imagePoint: imagePoint, regions: regions, hasSelection: hasSelection, hitSlop: hitSlop)
        // Only the would-be ADD/DESELECT outcomes are re-examined: a direct hit already acted on its region.
        guard base == .addManual || base == .deselect, let p = imagePoint,
              let nearest = nearestRegion(to: p, regions: regions),
              nearest.distance <= placementClearance else { return base }
        return nearest.region.isManual ? .selectManual(nearest.region.id) : .toggleDetected(nearest.region.id)
    }
}
