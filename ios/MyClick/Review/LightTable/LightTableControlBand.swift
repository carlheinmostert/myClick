// MyClick/Review/LightTable/LightTableControlBand.swift
//
// THE LIGHT TABLE CONTROL BAND (feat/lt-overlay-band). Gathers the Light Table's system chrome out of the
// photo's corners into ONE static band on the picture's bottom edge, so the rest of the frame is a clean
// editing canvas carrying only the content-anchored face markers. The band is ONE row for EVERY media type:
// the Lens + Provenance tap-to-popup labels (left) and a merged Status chip (right). Since C3 (below) it lies
// ON the picture under a soft scrim and takes no space from it.
//
// C5 (Carl 2026-07-26, the standing set-vs-photo rule): THE BAND CARRIES NO PLAYBACK TRANSPORT. The FILMSTRIP
// owns the SET of photos (import, shred, publish); the LOUPE owns the PHOTO — every edit and every transport.
// The band used to GROW a second row (play/pause + a full-width scrubber, joined by an internal hairline seam)
// for a plain video; AN12 / AN-T6 had already taken that row away from Live Photos on 2026-07-22, and C5 takes
// it away from plain video too, so the whole two-row mechanism — the playback-kind resolver, the row height and
// the seam — is gone rather than left as one-case scaffolding.
//
// A45 (Carl 2026-08-07, "restore in band row"): IT DOES CARRY THE SOUND GLYPH, and that is not a C5 reversal.
// Sound is not transport — it does not seek, scrub, play or pause. It answers "may this thing make noise at
// me", which belongs to whichever surface is playing, and the STRIP autoplays the centred clip. AN4 Part 2 had
// mounted the glyph inside the row C5 deleted, so the merge of the two worklines silently left a strip that
// autoplays sound-bearing clips with no way to mute them. It is back in the EXISTING base row (`sound`), so no
// height constant, seat or scrim moved; the row that grew the band is still gone.
//
// WHAT PLAYS A STRIP MOVIE NOW, none of it chrome:
//   - plain video: AUTOPLAYS when its plate is centred, and TAPPING THE CENTRED PLATE toggles play/pause
//     (AN35 / AN-T9 — `StripVideoFocusPlayback`, wired in `LightTableView`). The plate tap is the only way to
//     pause a strip video without opening the loupe.
//   - Live Photo: LONG-PRESS plays through once, then returns to the key still (`StripLivePressCatcher` /
//     `LivePhotoAperturePlayback`). Live-only — it is NOT a fallback transport for plain video.
// Scrubbing, seeking and Make Key Photo live in the loupe (`LoupeTransportRow` / `LightTableInspectEditor`).
//
// C3 (Carl 2026-07-26, filmed on device): THE BAND RESERVES NOTHING. IT NEVER RESIZES A PHOTO. Until C3 the
// CENTRED plate reserved the band's height at the bottom of its picture aperture "so the photo lifts to make
// room" — which meant every photo shrank by `bandHeight` the moment it became centred and grew back the moment
// it left, so scrolling the strip made the whole reel pulse. The founder's instruction was literal: "I want no
// photo resize." The band is now a PURE OVERLAY drawn on the picture's bottom edge, on the filmstrip and in the
// loupe alike, and no plate — centred or not — is a different size from any other.
//
// THE TWO SURFACES NO LONGER SHARE AN ANCHOR (the SCREEN-BOTTOM STACK, Carl 2026-07-27). C3's filmstrip half
// was device-tested and PASSED, and the strip is untouched: its band still seats on the CENTRED PLATE's picture
// bottom edge (`bandCentreOffsetY`). The LOUPE's copy moved — it is now anchored to the BOTTOM OF THE SCREEN
// (the safe-inset floor) with the play/scrub transport stacked directly above it, because C3's loupe half made
// the picture surrender a permanent 65pt to an always-reserved transport strip and the founder rejected that on
// device. See `LoupeChromeStack`. What that costs the band here is that it can now sit BELOW the picture's
// bottom edge — over the frosted backdrop rather than over the photo — which is why the scrim's painted extent
// became a parameter (`LightTableBandScrimExtent`) instead of always being the whole ramp.
//
// THAT IS WHY THE BAND IS A SCRIM AND NOT A PLATE. It used to be a solid ~72%-black rounded rectangle with a
// hairline stroke, which cost the photo nothing while it sat in reserved film black. Laid straight over the
// picture, that same plate would be a heavy black bar across the bottom of every frame. It is now a soft
// gradient scrim that fades up into the photo (`LightTableControlBandLayout.scrimStops`) — no plate, no outline
// — dark enough under the text to hold Lens / Provenance / the counter legible over a blown-out sky or sand.
//
// THE MOUNT. The band is drawn as a ROOT overlay (a sibling of the filmstrip, not a plate descendant) so the
// strip's `.highPriorityGesture(drag)` can never starve the taps that open its Lens and Provenance popovers —
// the rule that also put the in-aperture play/pause at the root when the band still had interactive transport
// controls to protect (EmbeddedVideoPlayPauseChrome / build 1594). Its frame comes from
// `LightTableControlBandLayout`, which seats it by its BOTTOM edge on the plate's picture-aperture bottom; the
// scrim reaches UP over the picture from there. In the LOUPE the seat comes from `LoupeChromeStack.placement`,
// which anchors the band's BOTTOM at the screen's safe-inset floor and hands it the FITTED PICTURE's x-origin
// and width — see `contentInset` below for why that width matters.
//
// WHO TAKES A TAP, AND WHO LETS IT THROUGH (the C3 follow-up, device-proven 2026-07-26). Losing the solid plate
// means the band's row is LIVE PHOTO: whatever the band does not claim, the picture underneath gets. Both halves
// of that are deliberate, and they are a pair — change one and the other stops making sense:
//
//   - EVERY DRAWN ELEMENT CLAIMS THE FULL ROW HEIGHT. The Lens label, the Provenance label and the Status chip
//     each carry a `contentShape` padded out to `baseRowHeight` (plus `labelHitSlop` either side of the labels'
//     glyphs). Before that they were bare 11pt `Text` with a glyph-tight shape — a ~14pt target inside a 34pt
//     row — so a tap a few points off "As Taken" fell through and PLACED A MANUAL MASK on the photo behind it.
//     The chip has nothing to open, so its tap is a deliberate no-op SWALLOW: a tap on a thing that draws as a
//     control must never edit the picture. In the LOUPE each of the three also REPORTS its rect
//     (`LightTableBandTargetsKey`), because a `contentShape` alone cannot outrank that surface's window-level
//     tap observer — see `LightTableBandHitGate`.
//   - THE GAPS BETWEEN THEM STAY TRANSPARENT ON PURPOSE. The scrim is `allowsHitTesting(false)` and the band
//     adds no full-width shape, so a face in the bottom 34pt of the picture is still tappable through the empty
//     middle of the band. DO NOT "fix" that by restoring a band-wide swallow: it would take the bottom strip of
//     every photo away from face taps and manual masks, which is the whole reason C3 dropped the solid plate.
//
// A81 (Carl 2026-08-08, on device build 2369) — THE ROW'S WIDTH LAW, and the end of the state dot. Two rulings:
//   - THE LENS AND PROVENANCE LABELS NEVER TRUNCATE. They outrank everything else in the row
//     (`LightTableControlBandLayout.labelLayoutPriority`), which is where the reasoning and the measured
//     numbers live. X66's opposite rule — chip first, labels give way — is retired, not merely relaxed.
//   - THE STATUS CHIP HAS NO STATE DOT. It is the media glyph and the counter, nothing else; the plate is
//     cropped to match and its contents ride right into the space the dot held. The dot could only ever draw
//     "pending" on either surface that mounts this band, because both address an undecided frame.

import SwiftUI

// MARK: - Pure models (testable without SwiftUI)

/// Band vertical layout — the row height, the scrim's ramp, and the root-overlay frame seated on the picture's
/// bottom edge. PURE so the seating law and the scrim are regression-checkable without a device.
enum LightTableControlBandLayout {
    /// The base row (Lens · Provenance … Status) — since C5 the band's ONLY row. Device-tunable.
    static let baseRowHeight: CGFloat = 34

    /// The band's TOTAL height — what the root overlay draws. C5: exactly the base row, for stills, Live Photos
    /// and plain video alike, because no media type grows a playback row on the strip any more. It takes no
    /// media argument on purpose: a band height that could vary by media type is precisely the mechanism C5
    /// removed. C3: it is no longer a RESERVE either — nothing subtracts it from a picture aperture; it is the
    /// height of an overlay laid on top of the photo.
    static var bandHeight: CGFloat { baseRowHeight }

    /// The soft scrim's DESIGNED ramp height, measured UP from the band's bottom edge: the text row plus the
    /// fade above it. Chosen as a little over two rows so the darkening under the labels arrives gradually — a
    /// fade shorter than the row it protects reads as an edge, which is the bar C3 set out to remove.
    ///
    /// This is the ramp's height, NOT necessarily the painted height. On the FILMSTRIP the two are the same
    /// (the band sits on the picture's bottom edge, so the whole ramp lands on the photo). In the LOUPE the band
    /// is anchored to the SCREEN's bottom and the picture may end well above it, so only the part of the ramp
    /// that actually overlaps the photo is painted — `LightTableBandScrimExtent`, computed by
    /// `LoupeChromeStack.placement`. The ramp itself is never compressed: it is drawn at this height and
    /// CLIPPED, so the fade's shape is identical on both surfaces.
    static let scrimHeight: CGFloat = 72

    /// The scrim's gradient ramp, top (0) to bottom (1), as black opacities. Values, not a formula, because the
    /// shape is a judgement about legibility and is meant to be read and tuned on device:
    ///   - it must reach ~0.5 by the time it is behind the 11pt labels (locations ~0.6–0.75) so white text holds
    ///     against the worst case, a blown-out sky or sand;
    ///   - it must still be near zero for the top third, or the fade reads as an edge;
    ///   - it never reaches full black — the bottom of the photo must stay visible THROUGH it.
    /// Monotonic non-decreasing, starting at 0 — pinned by test, because a non-monotonic ramp draws a visible
    /// band edge in exactly the place this exists to avoid one.
    static let scrimStops: [(location: CGFloat, opacity: CGFloat)] = [
        (0.00, 0.00),
        (0.18, 0.05),
        (0.34, 0.15),
        (0.48, 0.32),
        (0.62, 0.50),
        (0.80, 0.65),
        (1.00, 0.74),
    ]

    /// THE FILMSTRIP's band width: the plate's picture APERTURE width (plate width minus the two black gutters),
    /// so it lines up exactly with the photo, not with the film sprocket margins. On the strip the photo FILLS
    /// its aperture, so aperture width IS picture width and this one number serves both.
    ///
    /// THE LOUPE DOES NOT USE THIS. There the photo is aspect-FIT inside a full-screen-wide aperture, so the
    /// aperture is wider than the picture on every height-limited fit, and the loupe seats its band at the
    /// FITTED PICTURE's width instead (`LoupeChromeStack.Placement.bandWidth`). Reaching for this function there
    /// is what painted the scrim across the frosted backdrop either side of the photo.
    static func bandWidth(plateSize: CGSize, gutter: CGFloat) -> CGFloat {
        max(0, plateSize.width - 2 * gutter)
    }

    // MARK: the band's TAP TARGETS (C3 follow-up — the near-miss that edited the photo)

    /// How far a tap-to-popup label's hit rect reaches PAST its glyphs, left and right. Small on purpose: the
    /// Lens and Provenance targets sit `labelGap` apart on the drawn band, and a slop that ate the whole gap
    /// would let a tap aimed at one label open the other's popover.
    static let labelHitSlop: CGFloat = 4

    /// The gap DRAWN between the Lens and Provenance labels. Held as a constant rather than written into the
    /// `HStack` so `labelStackSpacing` can trade spacing for slop without the gap on screen changing.
    static let labelGap: CGFloat = 12

    /// The `HStack` spacing that still DRAWS `labelGap` once each label carries `labelHitSlop` on both sides:
    /// `slop + spacing + slop == labelGap`. Floored at zero, and pinned by test to stay strictly positive — at
    /// zero the two labels' hit rects would touch, and a tap on the boundary is a coin flip between two popovers.
    static var labelStackSpacing: CGFloat { max(0, labelGap - 2 * labelHitSlop) }

    /// A tap-to-popup label's HIT RECT for glyphs measuring `textSize` — the glyphs plus `labelHitSlop` either
    /// side, and ALWAYS the band's full row height.
    ///
    /// THE DEFECT THIS EXISTS TO PIN. C3 took away the band's opaque plate (so face taps reach the photo behind
    /// the scrim) but left the labels as bare 11pt `Text` with a glyph-tight `contentShape` — roughly 14pt tall
    /// inside a 34pt row that is now live photo. On device a tap at the right-hand glyph edge of "As Taken", and
    /// a tap in the band's empty middle, BOTH fell through and placed a manual mask. The empty middle falling
    /// through is the deliberate trade (see the file header); the near-miss on a label is not.
    static func labelHitSize(textSize: CGSize) -> CGSize {
        hitSize(contentSize: textSize, horizontalSlop: labelHitSlop)
    }

    /// The Status chip's HIT RECT: its drawn plate widened by nothing (the plate already carries its own
    /// padding) and raised to the full row height. The chip opens nothing — its tap is a SWALLOW, so that a tap
    /// on a thing that draws as a control cannot place a mask on the photo underneath it.
    ///
    /// A81 shrank the PLATE (the state dot and its 5pt of stack spacing left it, ~11pt), so this returns a
    /// narrower rect than it used to. The SWALLOW is unchanged and must stay: the target is still the whole row
    /// height, and the chip still reports it, so a tap on the chip is still a deliberate no-op rather than a
    /// manual mask on the picture behind it.
    static func chipHitSize(plateSize: CGSize) -> CGSize {
        hitSize(contentSize: plateSize, horizontalSlop: 0)
    }

    // MARK: THE ROW'S WIDTH LAW (A81 — the labels win)

    /// THE LAYOUT PRIORITY THE TWO TAP-TO-POPUP LABELS CARRY, and the whole of A81's first half: the Lens and
    /// Provenance labels are sized BEFORE anything else in the row, against the row's full width, so they reach
    /// their ideal width and NEVER TRUNCATE.
    ///
    /// THE DEFECT, MEASURED (Carl, device build 2369; reproduced by `LightTableBandNoTruncateTests`). The row
    /// used to run on X66's rule — the Status chip carried `.layoutPriority(1)` and the two labels, being the
    /// only flexible elements, were the designated things that gave way. A45 then seated a 34pt speaker in that
    /// same row, and the labels paid for all of it. At the strip's real band width (305pt) with a two-digit
    /// counter ("73 / 76") the Lens label rendered at 73.3pt against an ideal of 89.3 — "Lens: As Ta..." — WHILE
    /// THE ROW'S `Spacer` HELD 13pt. That is the shape of the bug: an `HStack` divides what is left among the
    /// members of a priority group, and a `Spacer` in that group takes its share instead of leaving it to a
    /// sibling that is about to truncate. A label must not share a priority group with a spacer.
    ///
    /// WHAT YIELDS INSTEAD, in order:
    ///   1. THE GAP. It is ranked BELOW everything that draws a glyph (`gapLayoutPriority`) and gives back every
    ///      point it holds before any of them shortens.
    ///   2. THE COUNTER. The chip sits at the DEFAULT priority and its counter is `lineLimit(1)` but no longer
    ///      `fixedSize`, so a genuinely impossible row shortens `123 / 456` rather than a label. (X66's real
    ///      requirement — never TWO LINES — is `lineLimit(1)` and is untouched.)
    ///   3. Nothing else. The speaker is a 34pt tap target and rigid by design.
    ///
    /// THE ONE CASE THIS STILL CANNOT SAVE, stated rather than hidden: an ACTIVE LENS draws the Click's name in
    /// place of "As Taken" (`LensCornerLabel.value`), and a long one — the repro roster's "Greenfield Primary
    /// School Marketing", 238pt — is wider than the row's whole content budget. There is no width at which that
    /// fits beside a counter and a control, so it still truncates; it just does so LAST, after the gap and the
    /// counter have given everything they have.
    static let labelLayoutPriority: Double = 1

    /// THE GAP'S RANK: beneath the default, so the row's gap is sized AFTER every element that draws something.
    /// Promoting the labels alone was not enough — it only moved the victim from the labels to the chip
    /// (measured: the chip at 60pt against an ideal of 71, at Carl's own width and counter, while the gap held
    /// ~19pt). A gap must never be able to outbid a glyph. NOTE that this only bites because the gap stopped
    /// being a `Spacer`: `Spacer` ignores `layoutPriority` entirely.
    static let gapLayoutPriority: Double = -1

    /// THE GAP'S OWN FLOOR — zero, deliberately. The separation that has to survive is between the Provenance
    /// LABEL'S TAP TARGET and the speaker's, and that is already guaranteed by the two `labelStackSpacing` gaps
    /// this sits between (8pt, twice what the two labels get from each other) — those are stack spacing and
    /// never compress. The gap it used to carry (`Spacer(minLength: 8)`) was the last 8pt standing between
    /// "Lens: As Taken" and its own glyphs at the narrowest supported band: the row needs 297.3pt there and the
    /// band is 300.7pt, so an 8pt floor would have overdrawn the budget by 4.6 and made the counter pay for it.
    /// At any width where there IS room the gap is simply wider than this — nothing on screen moves.
    static let gapMinWidth: CGFloat = 0

    /// THE ROW-HEIGHT LAW, in one place: anything in the band that takes a tap claims the row's FULL vertical
    /// extent, whatever its glyphs measure. Horizontal reach is per-element (`horizontalSlop`) because widening
    /// sideways is what risks two neighbours overlapping; widening vertically cannot.
    static func hitSize(contentSize: CGSize, horizontalSlop: CGFloat) -> CGSize {
        CGSize(width: max(0, contentSize.width) + 2 * max(0, horizontalSlop), height: baseRowHeight)
    }

    /// THE PLATE'S PICTURE APERTURE — the container `NegativeTrimFrame` hands the photo, and the basis every
    /// projection off the strip reads (the tap un-projection, the marker layer, the score-caption band, the
    /// teleport photo rect). Plate size inset by the film gutter left/right and the rebate top/bottom.
    ///
    /// `isCentrePlate` and `bandVisible` ARE DELIBERATELY IGNORED. They are on the signature so C3's contract is
    /// stated in the type and provable in a test: the centred plate's picture is exactly the same size as every
    /// neighbour's, band up or band down. Before C3 the centred plate subtracted `bandHeight` here — which is
    /// both the pulse the founder filmed AND the reason the drawn picture (aperture minus the reserve) stopped
    /// matching the un-projection basis (the full aperture), so a tap on a face near the bottom of a centred
    /// plate mapped to the wrong image point. One reserve, two defects; deleting it fixes both.
    static func pictureAperture(plateSize: CGSize, gutter: CGFloat, rebate: CGFloat,
                                isCentrePlate: Bool, bandVisible: Bool) -> CGSize {
        CGSize(width: max(0, plateSize.width - 2 * gutter),
               height: max(0, plateSize.height - 2 * rebate))
    }

    /// The band's centre Y as an offset from SCREEN CENTRE, seating the band's BOTTOM edge on the picture
    /// aperture's bottom edge — the bottom of the photo itself. `plateCentreOffsetY` is the strip's
    /// `centreOffset` (the plate is centred then lifted by it — the same value the in-aperture play/pause
    /// offsets by). aperture bottom (from the plate centre) = plateHeight/2 − rebate; the band's centre sits
    /// half a band above that edge, so the band (and the scrim above it) lies ON the picture. Nothing is
    /// reserved for it, and the seating is bottom-pinned, so a taller band reaches further up the photo rather
    /// than pushing anything.
    static func bandCentreOffsetY(plateCentreOffsetY: CGFloat, plateSize: CGSize,
                                  rebate: CGFloat, bandHeight: CGFloat) -> CGFloat {
        let apertureBottomFromPlateCentre = plateSize.height / 2 - rebate
        return plateCentreOffsetY + apertureBottomFromPlateCentre - bandHeight / 2
    }
}

// MARK: - How much of the scrim actually paints (the SCREEN-BOTTOM STACK — a band that can miss the picture)

/// THE PAINTED EXTENT OF THE BAND'S SCRIM — the C3-fallout guarantee, carried across the loupe's move to the
/// screen bottom.
///
/// WHAT IT PROTECTS. `7a888a36` fixed a shipped defect: the loupe seated the band at `screen.width` while the
/// photo is aspect-FIT, so on every height-limited fit the scrim painted black onto the
/// `FrostedViewfinderBackdrop` either side of the picture (~163pt per side for a 16:9 photo in landscape). The
/// rule it established — THE SCRIM DARKENS THE PICTURE, NEVER THE BACKDROP — is unchanged. What changed is that
/// the loupe's band now anchors to the SCREEN's bottom rather than the picture's, so it can miss the picture
/// VERTICALLY as well as horizontally: aspect-fit almost any photo into the loupe's aperture and the picture's
/// bottom edge lands well above the safe-inset floor the band sits on.
///
/// Horizontal containment is still handled by the SEAT (the band is seated at the fitted picture's `minX` /
/// `width`, so its scrim can never be wider than the photo). This value handles the VERTICAL half: how tall the
/// ramp is allowed to paint, and how far above the band's own bottom edge it has to stop.
///
/// WHEN THE ROW MISSES THE PICTURE ENTIRELY the height is ZERO and no scrim draws at all — the frosted backdrop
/// already carries white text, and a gradient laid on it would be the black bar C3 removed, just relocated.
struct LightTableBandScrimExtent: Equatable {
    /// How tall the scrim PAINTS, measured up from its own bottom edge. Zero draws nothing.
    let height: CGFloat
    /// How far ABOVE the band's own bottom edge the painted scrim stops — the strip of the row that lies below
    /// the picture and must stay clean.
    let bottomInset: CGFloat

    /// THE FILMSTRIP's, and the default: the plate photo FILLS its aperture and the band seats on that
    /// aperture's bottom edge, so the whole designed ramp lands on the photo and nothing is trimmed. The strip
    /// passed on device with exactly this; it does not compute an extent and must not start.
    static let full = LightTableBandScrimExtent(height: LightTableControlBandLayout.scrimHeight, bottomInset: 0)

    /// No scrim at all — the row is entirely off the picture. Named `unpainted` rather than `none` on purpose:
    /// `.none` on an optional of this type would silently mean `nil`, and the two must never be confused.
    static let unpainted = LightTableBandScrimExtent(height: 0, bottomInset: 0)
}

// MARK: - The band's tap targets, reported (so the loupe's window-level tap observer can swallow them)

/// WHY A REPORTED RECT AND NOT JUST A `contentShape`. On the FILMSTRIP a bigger `contentShape` is the whole fix:
/// the strip routes taps through SwiftUI's hit-test graph, so the topmost shape wins and the label takes it. The
/// LOUPE does not work that way. `LoupeTapCatcher` is a WINDOW-LEVEL `UITapGestureRecognizer` that observes every
/// touch, recognises simultaneously with everything, and is scoped only by "is the point inside the loupe's
/// bounds" — it never hit-tests, so a SwiftUI view on top of it cannot take a tap away from it. Device-proven:
/// after the labels were widened, a tap 13pt above "As Taken" opened the Lens popover AND placed a manual mask,
/// because both the label's SwiftUI gesture and the window recogniser saw the same touch.
///
/// So the band joins the catcher's existing SWALLOW-FIRST convention (the same one the video play/pause, the Live
/// key-photo prompt and the marker handles use): each drawn element publishes its hit rect, and
/// `LightTableInspectEditor.handleCatcherTap` returns early for a tap inside one. The rects are REPORTED rather
/// than computed because their widths are text — "Lens: As Taken" measures what the type renderer says it does.
struct LightTableBandTargetsKey: PreferenceKey {
    static var defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// Publish this band element's frame as a tap target, in `space`. Applied AFTER the element's `contentShape`
    /// so the reported rect is the padded target, not the glyph box.
    func lightTableBandTarget(in space: CoordinateSpace) -> some View {
        background(
            GeometryReader { g in
                Color.clear.preference(key: LightTableBandTargetsKey.self, value: [g.frame(in: space)])
            }
        )
    }
}

/// THE SWALLOW DECISION, pure — which loupe taps belong to the band's chrome rather than to the photo.
///
/// WHY THE BAND STILL HAS ITS OWN GATE AFTER C24. C24 introduced ONE general mechanism for exactly this problem
/// (`ChromeTouchClaim`: a drawn surface plants a live claim, and `LoupeTapCatcher` refuses any touch inside one),
/// and every floating-toolbar surface plus the loupe's own transport rows now use it. The band does NOT, for one
/// specific reason: it is the only chrome with TWO SIMULTANEOUS COPIES on screen. The filmstrip draws a band on
/// the centred plate and the loupe draws its own, so the STRIP's copy would register claims at the strip's screen
/// position and swallow loupe taps there. C24b's surface scope does NOT help: it is per-ROOM (camera / Stream /
/// Light Table), which is what makes it a stamp applied once at a surface's root instead of a flag every plate
/// has to carry — and both copies of this band are in the same room. Distinguishing them would mean passing a
/// flag down into the shared band, i.e. going back to the thing someone has to remember, which is what C24
/// removed. Reported rects, plumbed by the loupe alone, stay the honest answer here.
///
/// The two mechanisms are the same rule stated twice, and the band's version is the device-proven one; if the band
/// ever stops being drawn on both surfaces at once, it should move to `claimsChromeTouches` and this can go.
enum LightTableBandHitGate {
    /// The coordinate space the band's targets report into. The loupe names its band SEAT with this, and the
    /// seat is a screen-sized box positioned exactly where `LoupeTapCatcher`'s tracked view sits, so a reported
    /// rect and the catcher's tap point are in the SAME space with no conversion.
    static let targetSpace = "lightTableBandTargets"

    /// True when a loupe-space tap lands on one of the band's drawn elements and must NOT reach the photo.
    ///
    /// THE GAPS ARE NOT IN `targets`, DELIBERATELY. Only the Lens label, the Provenance label and the Status chip
    /// report, so a tap in the band's empty middle returns false and goes on to the photo — a face in the bottom
    /// 34pt of the picture stays reachable. That is the trade C3 bought by dropping the band's opaque plate; do
    /// not "fix" a near-miss by swallowing the whole band row instead.
    static func swallowsTap(_ point: CGPoint, targets: [CGRect], bandVisible: Bool) -> Bool {
        guard bandVisible else { return false }
        return targets.contains { !$0.isNull && $0.width > 0 && $0.height > 0 && $0.contains(point) }
    }
}

// MARK: - Status chip (merged counter + media glyph)

/// The RIGHT-hand chip: the media-type shutter glyph and the `index / total` counter, merged into ONE chip —
/// the on-photo `NegativeTrimFrame.numberChip`, relocated out of the picture's corner. Subtle chip background so
/// it reads as one control; it sits on the darkest part of the band's scrim, which is what carries it over a
/// bright photo.
///
/// A81 (Carl 2026-08-08, on build 2369): IT NO LONGER CARRIES A STATE DOT. The chip used to end in a small
/// filled/hollow circle reading KEPT vs PENDING, moved here out of the picture's corner where Carl had
/// specified it. He did not recognise it on device, and the plate is cropped to match — the glyph and the
/// counter ride RIGHT into the ~11pt the dot and its spacing occupied, because the chip is trailing-anchored in
/// the band's row. That 11pt is not incidental: it is most of what pays for A81's other half, the labels'
/// no-truncate rule below.
///
/// WHAT THE DOT COST NOTHING TO LOSE. It resolved from `LightTableFrame.isKept` (`state == .stamped`), and the
/// two surfaces that mount this band both address an UNDECIDED frame — the strip pages `negativeFrames`
/// (`state == .undecided` by construction) and the loupe opens onto the same paged set. A kept frame LEAVES that
/// set the instant it is stamped. So the dot could only ever draw its `pending` ring; the `kept` fill was
/// unreachable in the shipped app. Keep/pending is still visible where it always was — a kept photo is one that
/// has left the strip.
struct LightTableStatusChip: View {
    let counter: String
    let mode: CaptureMode

    var body: some View {
        HStack(spacing: 5) {
            ShutterModeIcon(mode: mode, size: 13, isRecording: false)
                .accessibilityHidden(true)
            Text(counter)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                // X66, RESTATED (A81). The rule X66 actually needed is THIS line: the `index / total` counter
                // must never fold onto two lines. `lineLimit(1)` is what guarantees that, and it is untouched.
                //
                // WHAT X66 ALSO DID, AND WHY IT IS GONE. It pinned the counter to its ideal width
                // (`fixedSize(horizontal:)`) and gave the whole chip `.layoutPriority(1)` in the assembled band,
                // making the Lens / Provenance labels the designated things that give way. A45 then put a 34pt
                // speaker in the same row and the labels — the only flexible elements left — paid for all of it:
                // on device at build 2369, "Lens: As Taken" rendered as "As Ta..." while the row's `Spacer` held
                // 13pt of measured slack. Carl's ruling is that the LABELS WIN. So the chip is now the row's
                // designated YIELDER instead: it keeps one line, and it is allowed to shorten.
                .lineLimit(1)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        // FULL-ROW TARGET, AND IT SWALLOWS (`chipHitSize`). The chip is a READ — it opens nothing — but it draws
        // as a control on a band that now lies ON the photo, so a tap that lands on it must do NOTHING rather
        // than fall through and place a manual mask on the picture behind it. The empty tap gesture is the
        // swallow; the frame + shape are what make the plate's ~21pt of glyphs a 34pt target.
        .frame(height: LightTableControlBandLayout.baseRowHeight)
        .contentShape(Rectangle())
        .onTapGesture { }
        .lightTableBandTarget(in: .named(LightTableBandHitGate.targetSpace))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("lt-band-status-chip")
        // A81 — the trailing ", kept" / ", pending" is gone with the dot it named. The label is the same
        // media-and-position sentence the on-photo `numberChip` reads, and nothing else, because nothing else
        // is drawn here any more.
        .accessibilityLabel(CaptureMode.lightTableChipAccessibilityLabel(mode: mode, frameNumber: counter))
    }
}

// MARK: - Lens band label (relocated "Lens: As Taken", tap-to-popup)

/// The LEFT-most label: "Lens: As Taken" (underlined, tappable — opens the contributing-Clicks popover) or
/// "Lens: <Click>" while a lens is active (plain, no popover). Reuses the pure `LensCornerLabel` /
/// `ContributingClicksContext` state; rendered plain-on-band (no chip box — it is a label, not a chip). The
/// popover appears transiently over the image on tap, which is the intended behaviour.
struct LensBandLabel: View {
    let label: LensCornerLabel
    let context: ContributingClicksContext

    @State private var showingContext = false

    var body: some View {
        HStack(spacing: 4) {
            Text(LensCornerLabel.prefix)
                .foregroundStyle(.white.opacity(0.5))
            Text(label.value)
                .foregroundStyle(.white)
                .underline(label.underlinesValue, color: .white.opacity(0.6))
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
        // FULL-ROW TARGET (`labelHitSize`). 11pt glyphs are a ~14pt-tall target inside a 34pt row, and since C3
        // the rest of that row is live photo — so a tap a few points high, low or wide of "As Taken" placed a
        // manual mask instead of opening the popover. Slop first, then the row height, then the shape, so the
        // shape covers the padded box and not just the glyphs. The popover anchors off this box too, which is
        // why its arrow now points at the band's row edge rather than at the text's own baseline.
        .padding(.horizontal, LightTableControlBandLayout.labelHitSlop)
        .frame(height: LightTableControlBandLayout.baseRowHeight)
        .contentShape(Rectangle())
        // A tap while a lens is ACTIVE opens nothing — and must still be swallowed here rather than fall
        // through to the photo, for the same reason the Status chip swallows.
        .onTapGesture {
            guard label.opensContextPopover else { return }
            showingContext = true
        }
        .lightTableBandTarget(in: .named(LightTableBandHitGate.targetSpace))
        .popover(isPresented: $showingContext, arrowEdge: .bottom) {
            ContributingClicksPopover(context: context)
                .presentationCompactAdaptation(.popover)
        }
        .accessibilityIdentifier("lt-band-lens-label")
        .accessibilityLabel("Lens: \(label.value)")
    }
}

/// The Lens popover body — contributing Click names one per row, or the plain no-context line (founder voice).
private struct ContributingClicksPopover: View {
    let context: ContributingClicksContext

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if context.isEmpty {
                Text(ContributingClicksContext.emptyLine)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else {
                Text(ContributingClicksContext.header)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.4)
                ForEach(context.names, id: \.self) { name in
                    Text(name).font(.system(size: 14, weight: .medium))
                }
            }
        }
        .padding(14)
        .frame(minWidth: 180, alignment: .leading)
        .accessibilityIdentifier("lt-band-lens-popover")
    }
}

// MARK: - Provenance band label (relocated provenance pill/toggle, tap-to-popup)

/// The Provenance label: always present on the band, tap-to-popup (transient, local state). This retires the old
/// persistent on-photo provenance pill. The floating-toolbar Provenance toggle stays UNCHANGED and still drives
/// `session.showProvenance` for the loupe's provenance overlay; on the strip the band label is the always-on
/// affordance. Shown only when the frame actually carries a provenance stamp.
struct ProvenanceBandLabel: View {
    let summary: ProvenanceOverlaySummary

    @State private var showing = false

    private var content: ProvenancePillContent { ProvenancePillContent(summary: summary) }

    var body: some View {
        Text("Provenance")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white)
            .underline(true, color: .white.opacity(0.6))
            .lineLimit(1)
            // FULL-ROW TARGET (`labelHitSize`) — same law as the Lens label beside it: since C3 the band's row
            // is live photo, so a glyph-tight shape means a near-miss places a manual mask.
            .padding(.horizontal, LightTableControlBandLayout.labelHitSlop)
            .frame(height: LightTableControlBandLayout.baseRowHeight)
            .contentShape(Rectangle())
            .onTapGesture { showing.toggle() }
            .lightTableBandTarget(in: .named(LightTableBandHitGate.targetSpace))
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                ProvenanceBandPopover(content: content)
                    .presentationCompactAdaptation(.popover)
            }
            .accessibilityIdentifier("lt-band-provenance-label")
            .accessibilityLabel(content.accessibilityLabel)
    }
}

/// The Provenance popover body — the same lines the retired pill showed, from the pure `ProvenancePillContent`.
private struct ProvenanceBandPopover: View {
    let content: ProvenancePillContent

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(content.lines.enumerated()), id: \.offset) { _, line in
                Text(line).lineLimit(2).minimumScaleFactor(0.85)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .monospacedDigit()
        .padding(14)
        .frame(minWidth: 200, alignment: .leading)
        .accessibilityIdentifier("lt-band-provenance-popover")
    }
}

// MARK: - Compact play/pause

/// A compact play/pause. The in-aperture `EmbeddedVideoPlayPauseControl` is a 56pt centre-of-photo control; this
/// is its small sibling — same accessibility identifiers (`EmbeddedVideoPlayPauseChrome.accessibilityIdentifier`)
/// so automation still finds it. It was named for the band, which is where it started; since C5 the band grows no
/// playback row and the ONLY caller is the loupe's Live key-photo scrub row (`LivePhotoKeyPhotoScrub`, which
/// passes `surface: .loupe`). It stays here because it is the band file's compact-chrome vocabulary, not because
/// the band still mounts it.
struct BandPlayPauseButton: View {
    let isPlaying: Bool
    let surface: EmbeddedVideoPlayPauseChrome.Surface
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(
            EmbeddedVideoPlayPauseChrome.accessibilityIdentifier(surface: surface, isPlaying: isPlaying))
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}

// MARK: - The scrim (C3 — the soft gradient that replaced the solid plate)

/// The band's backing: black fading UP into the photo, drawn from `LightTableControlBandLayout.scrimStops`.
///
/// NON-INTERACTIVE BY CONTRACT. The band lies on the picture (on the strip always; in the loupe whenever the
/// photo reaches down to the screen's bottom), so anything in it that takes a hit takes it away from the photo
/// — a face tap, a manual mask placement. Only the three DRAWN elements have shapes (the Lens label, the
/// Provenance label, and the Status chip, which swallows rather than acts); the scrim behind them must not, or
/// the bottom 34pt of the photo becomes untappable. The caller applies `allowsHitTesting(false)`; this view
/// adds no shape of its own.
///
/// That is the other half of the tap-target law in the file header: the drawn elements' targets were widened to
/// the full row height precisely BECAUSE the scrim between them stays transparent to taps.
struct LightTableBandScrim: View {
    var body: some View {
        LinearGradient(
            stops: LightTableControlBandLayout.scrimStops.map {
                Gradient.Stop(color: .black.opacity($0.opacity), location: $0.location)
            },
            startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - The assembled band

/// The static control band on the bottom edge of the photo: ONE row, identical for every media type. C5 removed
/// the host-supplied `playbackRow` slot (and with it the `playbackKind` selector and the internal seam) — the
/// band is chrome for the SET's context labels, never a transport, so it stays free of the surface controllers
/// by construction rather than by the host politely passing `EmptyView`.
///
/// C3: it OVERLAYS the picture and reserves nothing (see the file header). The soft scrim is bottom-aligned and
/// TALLER than the row, so it reaches up over the photo and fades out; the row's own text stays inside
/// `baseRowHeight`. The text carries a tight shadow as well as the scrim: over sand or a blown-out sky the
/// gradient alone is a thin margin, and the shadow is what makes the labels read without darkening the whole
/// bottom of the frame. That shadow is what carries the labels in the loupe's common case now, where the row
/// sits below the picture on the frosted backdrop and there is no scrim behind it at all (`scrim`).
struct LightTableControlBand: View {
    let lens: (label: LensCornerLabel, context: ContributingClicksContext)?
    let provenance: ProvenanceOverlaySummary?
    let statusCounter: String
    let statusMode: CaptureMode
    /// Inset from the band's own left/right edges to its content. The band's WIDTH is the PICTURE's width on
    /// both surfaces (so the scrim's vertical edges land on the photo's edges and are invisible); the text is
    /// inset by this instead. The strip's plate is narrow (10); the loupe is full-glass and breathes wider (22).
    ///
    /// HOW EACH SURFACE ACTUALLY DELIVERS THAT WIDTH — they do it differently, and assuming otherwise was a
    /// shipped defect. On the FILMSTRIP the photo fills its plate aperture, so `bandWidth(plateSize:gutter:)`
    /// is both. In the LOUPE the photo is aspect-FIT inside a full-screen-wide aperture, so the band must be
    /// seated at the FITTED PICTURE's x-origin and width (`LoupeChromeStack.Placement.bandMinX` / `.bandWidth`);
    /// it used to be seated at `screen.width`, which painted the scrim onto the frosted backdrop either side of
    /// the picture — ~163pt each side of a 16:9 photo in landscape.
    var contentInset: CGFloat = 10
    /// How much of the scrim's designed ramp actually paints, and where its bottom edge stops. Defaults to the
    /// WHOLE ramp, which is the FILMSTRIP's case and stays untouched: there the band seats on the plate's
    /// picture-aperture bottom, so every point of the ramp is over the photo.
    ///
    /// The LOUPE passes a computed extent (`LoupeChromeStack.Placement.bandScrim`) because its band anchors to
    /// the SCREEN's bottom now: on a letterboxed photo the row sits below the picture entirely, and darkening
    /// the frosted backdrop there would be the black bar C3 removed, relocated. See `LightTableBandScrimExtent`.
    var scrim: LightTableBandScrimExtent = .full
    /// The scrim's DESIGNED ramp height for THIS mount. The strip keeps the shared constant; the LOUPE passes a
    /// taller ramp (A63) so the gradient reaches past the transport row stacked above the band instead of dying
    /// 38pt above the band's own top edge, leaving the transport on undarkened picture.
    ///
    /// IT IS A PER-MOUNT PARAMETER AND NOT A BUMP TO `LightTableControlBandLayout.scrimHeight`, which the
    /// FILMSTRIP also reads. Nothing is stacked above the strip's band, so a taller ramp there would simply wash
    /// 65 more points of every centred photo for no reason. Whatever is passed here must ALSO be handed to
    /// `LoupeChromeStack.placement(scrimHeight:)`, or the painted extent and the drawn ramp are computed against
    /// two different ramps and the gradient trims in the wrong place.
    var scrimRampHeight: CGFloat = LightTableControlBandLayout.scrimHeight
    /// A45 — THE SOUND GLYPH, and the one control this band carries. `nil` draws nothing.
    ///
    /// FED BY THE FILMSTRIP ONLY. Both surfaces mount this same struct, so feeding it from the loupe too would
    /// put a SECOND sound glyph in the loupe — its transport row already carries one. The loupe passes nil.
    ///
    /// WHY A CONTROL IS ALLOWED IN A BAND THAT CARRIES NO TRANSPORT (C5 stands). Sound does not seek, scrub, play
    /// or pause; it answers "may this thing make noise at me", which belongs to whichever surface is doing the
    /// playing — and the strip AUTOPLAYS the centred clip. C5 removed the band's playback ROW (a 44pt play +
    /// scrubber that grew the band's height); this glyph sits in the existing base row and moves no constant.
    var sound: (state: PlaybackSoundState, onToggle: () -> Void)?

    var body: some View {
        // SPACING PAYS FOR SLOP. Each label carries `labelHitSlop` either side so its hit rect is not glyph-
        // tight; the `HStack` gives back exactly that much, so the DRAWN gap is still `labelGap` and the two
        // targets stay `labelStackSpacing` apart rather than touching.
        HStack(spacing: LightTableControlBandLayout.labelStackSpacing) {
            if let lens {
                LensBandLabel(label: lens.label, context: lens.context)
                    .layoutPriority(LightTableControlBandLayout.labelLayoutPriority)
            }
            if let provenance {
                ProvenanceBandLabel(summary: provenance)
                    .layoutPriority(LightTableControlBandLayout.labelLayoutPriority)
            }
            // THE ROW'S ONLY GROWABLE ELEMENT, and — since A81 — the LAST thing sized. It absorbs whatever the
            // labels, the speaker and the chip do not want, and gives every point of it back before any of them
            // shortens. What still guarantees the Provenance target clears the speaker's is the two
            // `labelStackSpacing` gaps either side of this, which are on top of it and never compress.
            //
            // WHY THIS IS NOT A `Spacer` ANY MORE. `Spacer` IGNORES `layoutPriority` — measured, not assumed:
            // ranking one below the row's glyphs changed nothing. An `HStack` divides what is left among the
            // members of a priority group, and a spacer sitting in a group takes its share of that division
            // rather than leaving it to a sibling that is about to give up glyphs. That is the entire mechanism
            // of the defect A81 fixes. Promoting the labels above it only moved the victim: at the strip's real
            // 305pt band with Carl's own "73 / 76" the CHIP then rendered at 60pt against an ideal of 71, while
            // the spacer held ~19pt it had no use for. A gap must never be able to outbid a glyph, so it is a
            // plain flexible `Color.clear` — a view that DOES honour a priority — ranked beneath everything
            // that draws something.
            //
            // AND IT TAKES NO HITS. A `Spacer` is not hit-testable; `Color.clear` is, so the `allowsHitTesting`
            // is load-bearing, not decoration. The band's C3 law (see the file header) is that the gaps between
            // its drawn elements stay transparent so a face in the bottom 34pt of the picture is still tappable
            // through them. Drop that modifier and this view silently takes the whole middle of the row away
            // from face taps and manual masks.
            Color.clear
                .frame(minWidth: LightTableControlBandLayout.gapMinWidth, maxWidth: .infinity)
                .allowsHitTesting(false)
                .layoutPriority(LightTableControlBandLayout.gapLayoutPriority)
            // A45 — THE SOUND GLYPH, immediately left of the Status chip. It is 34pt square, which is exactly
            // `baseRowHeight`, so it seats in the existing row and the band's height is untouched. It sits on the
            // RIGHT because that is the control end of the band: the two labels on the left open popovers about
            // the photo, the chip on the right is a read, and this is the one thing here that changes state.
            //
            // A81 — ITS SEAT IS THE SAME, BUT IT NO LONGER COSTS THE LABELS ANYTHING. Adding a 34pt element to
            // a row whose only flexible members were the two labels is what made "Lens: As Taken" render as
            // "As Ta..." on build 2369. The labels now outrank this glyph (`labelLayoutPriority`), so it is
            // sized out of what is left rather than out of their glyphs. It is RIGID at 34 either way — its
            // width is a tap target, not a preference — so it is never the thing that yields.
            //
            // IT ALSO REPORTS ITS RECT, like the three drawn elements around it. Only the loupe reads those
            // reports (`LightTableBandTargetsKey` → `handleCatcherTap`) and the loupe never mounts this glyph, so
            // on the strip the report goes nowhere — it is here because the band's row-height law is "every drawn
            // element claims its rect", and an element that silently opted out is how the near-miss that placed a
            // manual mask on the photo got in the first time. A `Button` already wins a SwiftUI hit test; the
            // report is what would ALSO make it win against a window-level observer, if this glyph ever moved.
            if let sound {
                PlaybackSoundButton(state: sound.state,
                                    accessibilityIdentifier: PlaybackSoundControlIdentifier.strip,
                                    onToggle: sound.onToggle)
                    .lightTableBandTarget(in: .named(LightTableBandHitGate.targetSpace))
            }
            // A81 — THE ROW'S DESIGNATED YIELDER, at the DEFAULT priority. X66 used to give this chip
            // `.layoutPriority(1)` and state the opposite law: the counter holds its ideal width and the labels
            // give way. That is reversed. See `labelLayoutPriority` for the measured reason.
            LightTableStatusChip(counter: statusCounter, mode: statusMode)
        }
        .frame(height: LightTableControlBandLayout.baseRowHeight)
        // ASYMMETRIC, so the hit slop costs the layout nothing: the leading inset gives back the leading
        // label's slop, which puts the first glyph back at exactly `contentInset` from the band's edge (and
        // lets its target reach that much closer to the edge). The trailing side is untouched — the Status
        // chip carries no slop, so it still sits `contentInset` in.
        .padding(.leading, max(0, contentInset - LightTableControlBandLayout.labelHitSlop))
        .padding(.trailing, contentInset)
        // Legibility over the worst case (a blown-out sky). Applied BEFORE the scrim so it shadows the text and
        // the chip, not the gradient.
        .shadow(color: .black.opacity(0.65), radius: 2.5, y: 0.5)
        .background(alignment: .bottom) {
            // DRAW THE RAMP AT ITS DESIGNED HEIGHT AND CLIP IT — never compress it into the painted height. The
            // stops are a legibility judgement tuned against a blown-out sky; squeezing 72pt of fade into the
            // 20pt that happens to overlap a letterboxed photo would put 0.74 black straight onto the picture's
            // bottom edge, which is the hard bar this scrim exists to avoid. Clipping keeps the fade's shape and
            // simply stops it where the photo stops. `padding(.bottom,)` then lifts it off the band's own bottom
            // edge by the strip of row that lies below the picture. Nothing draws at all when the row misses the
            // picture entirely — see `LightTableBandScrimExtent`.
            if scrim.height > 0 {
                LightTableBandScrim()
                    // `scrimRampHeight`, NOT the shared constant: the loupe draws a taller ramp than the strip
                    // (A63), and the same number is what `LoupeChromeStack.placement` measured `scrim` against.
                    .frame(height: scrimRampHeight)
                    .frame(height: scrim.height, alignment: .top)
                    .clipped()
                    .padding(.bottom, max(0, scrim.bottomInset))
                    .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("lt-control-band")
    }
}
