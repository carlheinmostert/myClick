import XCTest
@testable import MyClick

/// The pure current-group SPOTLIGHT treatment (`StreamGroupSpotlight.treatment`) the Stream grid applies per cell:
/// the bucket at the top of the viewport stays fully lit while every other bucket recedes (dim + desaturate). This
/// replaces the old per-cell "# / total" badge with a continuous visual cue. There is no scale channel (AF20: the
/// lit swell was dropped so highlighted cells never enlarge into their neighbours). No SwiftUI host — pure value
/// logic. (The fail-closed mapping of an indeterminate top group → "in group" lives at the call site in
/// `StreamViewModel.isInCurrentSpotlightGroup`; this type only maps the boolean to numbers.)
final class StreamGroupSpotlightTests: XCTestCase {

    // MARK: In-group ⇒ full brightness + colour (no scale swell — AF20)

    func test_inCurrentGroup_isFullyLit() {
        let t = StreamGroupSpotlight.treatment(isInCurrentGroup: true)
        XCTAssertEqual(t.opacity, 1.0, accuracy: 0.0001, "the current group stays at full opacity (a ×1 multiplier)")
        XCTAssertEqual(t.saturation, 1.0, accuracy: 0.0001, "the current group keeps full colour")
    }

    // MARK: Out-of-group ⇒ recede (dim + desaturate)

    func test_notInCurrentGroup_dimsAndDesaturates() {
        let t = StreamGroupSpotlight.treatment(isInCurrentGroup: false)
        XCTAssertEqual(t.opacity, StreamGroupSpotlight.dimmedOpacity, accuracy: 0.0001)
        XCTAssertEqual(t.saturation, StreamGroupSpotlight.dimmedSaturation, accuracy: 0.0001)
    }

    // MARK: The "multiply, don't clobber" contract with the existing per-cell opacity

    func test_inGroupOpacityIsANeutralMultiplier() {
        // The cell folds this onto its own `photoTimelineOpacity` by MULTIPLYING. A current-group cell must be a
        // ×1 no-op so it never fights the show-hidden dim (e.g. 0.42 stays 0.42, not lifted back to full).
        let base = 0.42
        let t = StreamGroupSpotlight.treatment(isInCurrentGroup: true)
        XCTAssertEqual(base * t.opacity, base, accuracy: 0.0001)
    }

    func test_outGroupOpacityCompoundsWithTheExistingDim() {
        // A receded cell that is ALSO show-hidden-dimmed compounds: 0.42 × 0.30 — dimmer than either alone, as
        // intended (it is both hidden and outside the current group).
        let base = 0.42
        let t = StreamGroupSpotlight.treatment(isInCurrentGroup: false)
        XCTAssertEqual(base * t.opacity, base * StreamGroupSpotlight.dimmedOpacity, accuracy: 0.0001)
        XCTAssertLessThan(base * t.opacity, base, "the recede multiplier always dims below the base opacity")
    }

    // MARK: House-rule invariants (monochrome + blur-free + still-present recede)

    func test_recedeIsAValidDimNotAVanish() {
        // Recede must leave the photo clearly PRESENT (context, not gone) — a strictly-positive opacity, never 0.
        XCTAssertGreaterThan(StreamGroupSpotlight.dimmedOpacity, 0.0)
        XCTAssertLessThan(StreamGroupSpotlight.dimmedOpacity, 1.0, "recede must actually dim")
    }

    func test_recedeDesaturatesTowardGreyWithoutFullyDraining() {
        // Desaturation is the second recede channel (there is NO colour tint and NO blur — house rules). It softly
        // mutes the colour but stays in the valid [0, 1) range so the receded photo stays an obvious colour image.
        XCTAssertGreaterThanOrEqual(StreamGroupSpotlight.dimmedSaturation, 0.0)
        XCTAssertLessThan(StreamGroupSpotlight.dimmedSaturation, 1.0, "recede must actually desaturate")
    }

    func test_animationDurationIsAGentleGlide() {
        XCTAssertGreaterThan(StreamGroupSpotlight.animationDuration, 0.0)
        XCTAssertLessThanOrEqual(StreamGroupSpotlight.animationDuration, 0.6, "a glide, not a slow crawl")
    }

    // MARK: The lit and receded treatments are genuinely distinct on every channel

    func test_litAndRecedeDifferOnEveryChannel() {
        let lit = StreamGroupSpotlight.treatment(isInCurrentGroup: true)
        let dim = StreamGroupSpotlight.treatment(isInCurrentGroup: false)
        XCTAssertGreaterThan(lit.opacity, dim.opacity, "lit is brighter than receded")
        XCTAssertGreaterThan(lit.saturation, dim.saturation, "lit is more saturated than receded")
    }
}
