import Foundation

// MARK: - StreamGroupSpotlight — the "current-group spotlight" per-cell treatment (pure)
//
// The continuous Stream grid is one seamless strip, but photos are grouped into day-period BUCKETS (Morning /
// Afternoon / Evening — see `StreamDayPeriodBucket`). To make the CURRENT group legible without a hard divider
// and without any colour, the grid SPOTLIGHTS the bucket that owns the item at the TOP of the viewport: that
// bucket's photos stay fully lit while every OTHER photo RECEDES — dimmed + desaturated. As the feed
// scrolls and a new bucket reaches the top, the spotlight follows. This REPLACES the old per-cell "# / total"
// bucket-position badge with a continuous visual cue.
//
// This is the single home for the treatment — the constants Carl dials + the pure lit/recede decision — so the
// look can be tuned in one place. It is deliberately MONOCHROME and BLUR-FREE (myClick house rules):
//   • Recede is OPACITY + DESATURATION only — brightness and colour carry the whole signal. There is NO scale
//     swell on the lit group (dropped AF20): enlarging highlighted cells made them overlap their neighbours when
//     the grid was zoomed out. No colour ever signals membership either (the app UI is monochrome; the blue
//     accent is reserved for ACTIONS, never for data / grouping).
//   • No BLUR — a blurred photo in myClick already means "a face is obscured" (privacy). Reusing blur for
//     grouping would collide with that core visual language. Hard no.
//
// Pure value logic — no view, no store, no clock, no protocol/EXIF seam. The caller composes `opacity` on TOP of
// any existing per-cell opacity (e.g. the show-hidden dim) by MULTIPLYING, so the two treatments never fight.
enum StreamGroupSpotlight {

    // MARK: Dials (Carl tunes these on real data — single home)

    /// How far a NON-current-group photo dims — a MULTIPLIER folded onto the cell's existing opacity (never a
    /// replacement). 1.0 would be no dim; 0.0 would vanish. 0.60 is a GENTLE mute — receded photos stay clearly
    /// present and readable while browsing, plainly subordinate to the lit group but not pushed toward near-black.
    static let dimmedOpacity: Double = 0.60

    /// How far a NON-current-group photo desaturates. 1.0 is full colour; 0.0 is greyscale. 0.50 softly mutes the
    /// colour so the receded band reads as "context", not "content", while the photos stay obviously colour images.
    static let dimmedSaturation: Double = 0.50

    /// The duration the caller animates when the current group changes, so the spotlight GLIDES to the new group
    /// rather than snapping. Keyed to the current-group key changing (not to every scroll tick).
    static let animationDuration: Double = 0.28

    // MARK: The pure decision

    /// The treatment for a cell, given whether it belongs to the current top-of-viewport group. In-group cells are
    /// FULL (opacity ×1, full colour); out-of-group cells dim + desaturate. There is no scale channel — the lit
    /// group is carried by brightness + colour alone (AF20: the swell was dropped so highlighted cells never
    /// enlarge into their neighbours when the grid is zoomed out).
    ///
    /// FAIL-CLOSED lives at the CALL SITE, not here: an indeterminate current group must resolve
    /// `isInCurrentGroup` to TRUE so an unknown top bucket lights EVERYTHING rather than dimming everything. This
    /// function only maps the boolean to numbers.
    static func treatment(isInCurrentGroup: Bool) -> (opacity: Double, saturation: Double) {
        isInCurrentGroup
            ? (opacity: 1.0, saturation: 1.0)
            : (opacity: dimmedOpacity, saturation: dimmedSaturation)
    }
}
