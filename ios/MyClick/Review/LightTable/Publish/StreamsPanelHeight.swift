import CoreGraphics

// MARK: - StreamsPanelHeight — the ONE height model for the Light Table's STREAMS panel
//
// Spec: docs/design/light-table-streams-panel-fit-to-content-spec.md (founder-approved).
//
// The panel used to have ONE height — the filmstrip's rendered bottom plus the 2% b1 gap, filled to the true
// glass bottom, roughly a third of the glass — and it held that height whether it had two chips in it or twenty.
// It now FITS ITS CONTENT at a SMALL stop and opens to the full roster at an EXPANDED stop, and this type is the
// single place the two stops are resolved. Everything here is PURE arithmetic over measured inputs, deliberately:
// the panel's height is on the leak-boundary path (see `armedChipExtent` below), and a leak-boundary rule that
// only exists inside a SwiftUI `body` cannot be tested.
//
// THE COMPOSITION (spec, "The height model"). Two independent things make the panel taller — the chip rows and
// the publish lanes — and they are two TERMS IN ONE SUM resolved once here, never two subsystems each adjusting
// the panel:
//
//     panel(small) = handle + header + note + lanes + chips + bottomInset
//
//   * handle — the one affordance, on the panel's TOP edge (the moving edge; the panel is anchored at the glass
//     bottom). Fixed point height.
//   * header — the STREAMS label row. FIXED POINTS, not the old `headerShare` 16% of the band: a proportional
//     header on a variable panel shrinks the label exactly when the panel is small.
//   * note   — the empty-state row (nothing-live / zero-Click), 0 when neither is showing.
//   * lanes  — the publish lane block, 0 when no publish is in flight.
//   * chips  — the MEASURED intrinsic height of the rendered chip wrap, including its own vertical padding.
//   * bottomInset — the home-indicator clearance. The panel's GROUND still reaches the true glass bottom, but its
//     content stops short of it. This term did not exist before fit-to-content and is not cosmetic: the old panel
//     was ~290pt with its chips packed at the TOP, so the inset was absorbed by empty band. A content-sized panel
//     pinned to the glass bottom puts the LAST CHIP ROW straight into the home indicator (measured on an
//     iPhone 17 Pro: a 34pt inset, chip bottom 6pt off the glass edge).
//
// THE CEILING. The small stop never exceeds the expanded stop. A school group photo can legitimately produce a
// large candidate set, and an uncapped fit-to-content rule would make the panel BIGGER than it is today in
// exactly the situation where the photo most deserves the glass. Past the ceiling the chip area scrolls
// internally — the behaviour the panel already had with a long roster.
//
// NO FLOOR. There is no minimum beyond the content. The panel breathing as the photographer pages is the SIGNAL
// that the options changed for this picture; a floor suppresses precisely the change that carries information.
// Jitter is not a risk: every chip is a fixed 44pt, so the chip block quantises to whole rows for free.
//
// THE FREEZE (`frozenPanelHeight`). The panel must not resize while a publish drag is in flight (the drag target
// would move under the finger) or while stream lanes are active (two things moving the same edge for two
// different reasons). While frozen the model HOLDS the last height it resolved before the freeze and does not
// replay the changes it missed; on release it resolves once, to the current content.
//
// LANES SQUEEZE, THEY DO NOT GROW (founder decision, 2026-07-26, overriding this spec's own "grow"
// recommendation in its open questions). When lanes animate in, the panel HOLDS its height and lets the lanes
// squeeze the chip area — with ONE guard, below.
//
// THE GUARD IS A LEAK-BOUNDARY RULE, NOT A LAYOUT PREFERENCE. Flick-to-publish sends the photo into the ARMED
// streams, and Develop is the leak boundary: a photo that reaches Apple Photos or a Click stream is gone in the
// sense that matters. So no state may hide an armed destination — a photographer must never be able to flick a
// photo into a Click they cannot see. `armedChipExtent` is the measured height through the LAST ARMED chip row
// (armed rows sort first in `validBands`), and it is the FLOOR the chip area may compress to but never below.
// Where "hold the height" and "keep the armed rows visible" disagree, the correctness rule wins and the panel
// takes the minimum extra height that keeps them on screen — still clamped to the ceiling, which is the one case
// this cannot fix (there the chip area scrolls, armed rows first).
enum StreamsPanelMetrics {
    /// The STREAMS header row — the label + caption. A FIXED point height at both stops (spec: the header pins
    /// to a point height). 46pt is what `headerShare` (16%) rendered at on today's ~288pt band on an 874pt
    /// glass, so an untouched full-height panel is pixel-identical to what shipped before this change.
    static let headerHeight: CGFloat = 46
    /// The handle strip on the panel's TOP edge — tap to toggle stops, drag to move the edge and snap. Full
    /// width, so 24pt of height is a comfortable target despite being under the 44pt square minimum; it cannot
    /// grow upward without eating the b1 gap where the filmstrip's own drag gesture lives.
    static let handleHeight: CGFloat = 24
    /// The empty-state note row (nothing-live or zero-Click). One row height for both; only ever one shows.
    static let noteHeight: CGFloat = 30
}

/// The resolved geometry of the STREAMS panel — the panel's own height and the height its chip area gets.
/// Pure; see the type comment on `StreamsPanelMetrics` for the model this implements.
enum StreamsPanelHeight {

    /// Everything the height model needs. All lengths in points; the two MEASURED ones (`chipContent`,
    /// `armedChipExtent`) come from the rendered chip wrap rather than being re-derived from chip widths, so
    /// this model can never disagree with what `ExposurePillWrap` actually packed.
    struct Input: Equatable {
        /// The EXPANDED stop, and the small stop's ceiling: today's rack height, computed in
        /// `PublishBandRackMount` as `refH - (boxMinY + streamsTopLocal)`.
        var ceiling: CGFloat
        var handle: CGFloat = StreamsPanelMetrics.handleHeight
        var header: CGFloat = StreamsPanelMetrics.headerHeight
        /// The empty-state note row, or 0 when neither empty state is showing.
        var note: CGFloat = 0
        /// The publish lane block INCLUDING its own top/bottom padding; 0 when no publish is in flight.
        var lanes: CGFloat = 0
        /// MEASURED — the chip wrap's intrinsic height including its own vertical padding.
        var chipContent: CGFloat = 0
        /// MEASURED — the height through the LAST ARMED chip's row, including the wrap's vertical padding. The
        /// leak-boundary floor for the chip area. 0 when nothing is armed.
        var armedChipExtent: CGFloat = 0
        /// MEASURED — the bottom safe-area (home indicator) inset the panel's content must clear. The panel's
        /// ground still draws through it to the glass edge; only the chips stop short.
        var bottomInset: CGFloat = 0
        /// Which stop is active. `true` = the full roster at the ceiling.
        var expanded: Bool = false
        /// Non-nil while the resize is FROZEN: the panel height held from before the freeze began. Deliberately
        /// excludes the lane term, so a lane block animating in cannot corrupt the value being held.
        var frozenPanelHeight: CGFloat?
    }

    struct Resolved: Equatable {
        /// The panel's rendered height — what the rack frames itself to.
        var panel: CGFloat
        /// What is left for the chip wrap once the handle, the header, the note, the lanes and the
        /// home-indicator clearance have taken theirs.
        var chipArea: CGFloat
    }

    /// Resolve the panel's height and its chip area. See the model description on `StreamsPanelMetrics`.
    static func resolve(_ input: Input) -> Resolved {
        let ceiling = max(0, input.ceiling)
        // Everything the chips do NOT get. `lanes` is in here rather than added to the chip block because the
        // lanes push the chip block DOWN inside the panel — they never draw over it; `bottomInset` is here
        // because the home indicator takes its clearance out of the chips, not out of the ground.
        let chrome = max(0, input.handle) + max(0, input.header) + max(0, input.note)
            + max(0, input.lanes) + max(0, input.bottomInset)

        if input.expanded {
            return Resolved(panel: ceiling, chipArea: max(0, ceiling - chrome))
        }

        // What the content asks for right now, and what the freeze is holding instead (if anything).
        let composed = chrome + max(0, input.chipContent)
        let held = input.frozenPanelHeight.map { max(0, $0) } ?? composed
        // THE LEAK-BOUNDARY FLOOR — the chip area may compress under an arriving lane block, but never below the
        // armed rows. This is the only term allowed to push a frozen panel taller.
        let armedFloor = chrome + max(0, input.armedChipExtent)

        let panel = min(ceiling, max(held, armedFloor))
        return Resolved(panel: panel, chipArea: max(0, panel - chrome))
    }

    /// The SMALL stop's height for a given input — the height a released handle drag snaps back down to, and the
    /// lower of the two stops the drag is clamped between. Resolves the same input with the expansion off and no
    /// freeze, because a drag is the user resizing on purpose: neither of those may bias where the drag can go.
    static func smallStop(_ input: Input) -> CGFloat {
        var probe = input
        probe.expanded = false
        probe.frozenPanelHeight = nil
        return resolve(probe).panel
    }

    /// Where a released handle drag lands. TWO STOPS ONLY — the edge never rests between them, so this returns
    /// which stop won rather than a height. Ties go to SMALL: the whole change is a distraction-reduction
    /// change, so an ambiguous release resolves toward less glass.
    static func snapsToExpanded(liveHeight: CGFloat, smallStop: CGFloat, expandedStop: CGFloat) -> Bool {
        guard expandedStop > smallStop else { return false }
        return abs(liveHeight - expandedStop) < abs(liveHeight - smallStop)
    }

    /// The panel height while a handle drag is live. The handle rides the panel's TOP edge, so dragging UP
    /// (a NEGATIVE translation) makes the panel taller. Clamped to the two stops — the edge follows the finger
    /// between them and refuses to go past either.
    static func draggedHeight(base: CGFloat, translation: CGFloat,
                              smallStop: CGFloat, expandedStop: CGFloat) -> CGFloat {
        let low = min(smallStop, expandedStop)
        let high = max(smallStop, expandedStop)
        return min(max(base - translation, low), high)
    }

    /// The publish lane block's rendered height — `n` lane rows, the spacing between them, and the block's own
    /// top/bottom padding. Lives here rather than in the panel view because it is a TERM IN THE SUM above: the
    /// rack and the lane renderer have to agree on it exactly, and the old code did not (the panel subtracted
    /// the lanes plus a bare `- 6` while the block actually rendered 6 above and 4 below, so the chip scroll
    /// view overflowed its parent by 4pt and was saved only by a `.clipped()`).
    static func laneBlockHeight(laneCount: Int, laneHeight: CGFloat, laneSpacing: CGFloat,
                                padTop: CGFloat, padBottom: CGFloat) -> CGFloat {
        guard laneCount > 0 else { return 0 }
        return CGFloat(laneCount) * laneHeight
            + CGFloat(laneCount - 1) * laneSpacing
            + padTop + padBottom
    }
}
