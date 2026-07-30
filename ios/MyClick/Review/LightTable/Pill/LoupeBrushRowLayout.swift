// MyClick/Review/LightTable/Pill/LoupeBrushRowLayout.swift
//
// THE ONE-ROW BUDGET for the loupe's armed-erase-brush L2 panel (Carl, 2026-07-28).
//
// The brush-size slider moved OFF the photo and INTO the floating toolbar's L2 panel, and it must sit on ONE
// row beside the back chevron and the brush chips — a two-row panel was explicitly rejected. That row has a
// fixed 288pt of content to spend (the loupe's L1 capsule is 308pt and the panel keeps 10pt of padding each
// side under l2-no-widen), and the slider is the one item in it that can absorb whatever is left over.
//
// So the row's width is DECIDED HERE, in pure arithmetic, and the view spends exactly what this says. Nothing
// in the row carries a hardcoded width that "works at default size": the chevron and the icon-only chips are
// fixed by construction, the captioned chips are MEASURED against the live Dynamic Type category, and the
// slider takes `.frame(maxWidth: .infinity)` so it soaks up the remainder rather than pushing anything onto a
// second line. A fixed slider width would fit at default and wrap the row at Large — which is precisely the
// failure this file exists to make impossible.
//
// THE ONE DEGRADATION, and why. A captioned chip is as wide as its caption, and captions scale: "Erase brush"
// is ~71pt at the default text size and ~110pt at AX1. With the Apply-brush chip alongside it (it appears the
// moment a stroke resolves, and the erase brush stays armed underneath it — C-T33), two captions at AX1 eat
// the row and leave the slider ~15pt. There is no arrangement of a captioned two-chip row that keeps a usable
// slider on one line at accessible text sizes. So the row drops to ICON-ONLY chips whenever captions would
// starve the slider — the same trade a tab bar makes at large text. Nothing is lost but the drawn word: the
// chips keep their disc, their on/off fill, their arm ring, and their full VoiceOver labels, and the armed
// consequence still rides the floating `PillArmedCueCapsule`. The alternative — truncating "Erase brush" to
// "Erase b…" — tells the user less than the icon does.

import CoreGraphics
import Foundation
import SwiftUI
import UIKit

/// Pure geometry for the bespoke `.brushSize` L2 row. No SwiftUI: the view reads a `Plan` and spends it, so
/// the numbers under test and the numbers on the glass are the same numbers.
enum LoupeBrushRowLayout {

    // MARK: - the fixed furniture

    /// Gap between row items. Matches the caption grid's own tile spacing so the panel reads as one family.
    static let spacing: CGFloat = 6
    /// The back chevron's drawn disc (`PillL2Row.backButton`). Drilling Edit → Remove sets `canGoBack`, so the
    /// chevron is always present in this row and must never be the thing that gets dropped to make space.
    static let backChevronWidth: CGFloat = 34
    /// A chip's glyph disc (`PillL2Tile.glyphSize`), which is also the icon-only chip's whole width.
    static let discDiameter: CGFloat = 46
    /// Gap between the slider and each of its flanking size glyphs.
    static let sliderGlyphSpacing: CGFloat = 10
    /// The flanking glyphs' unscaled point sizes — a small dot and a large dot, so the direction of the track
    /// reads at a glance without a word.
    static let smallGlyphPointSize: CGFloat = 7
    static let largeGlyphPointSize: CGFloat = 15
    /// A drawn `circle.fill` is very slightly narrower than its point size; reserve a hair more so the disc is
    /// never clipped by the column the plan hands it.
    static let glyphWidthRatio: CGFloat = 1.15

    /// WHERE THE GLYPHS STOP GROWING. The two dots are magnitude CUES, not text — they say "this end is a
    /// small brush, that end is a big one". Left to scale freely they reach ~35pt each at AX3 and eat the
    /// track they are labelling, which would make the control worse for exactly the users the scaling is for.
    /// They scale up to AX1 and hold. The slider itself stays fully adjustable by VoiceOver at any size, and
    /// its own accessibility value — not these dots — is what a non-sighted user reads.
    static let glyphScalingCeiling: UIContentSizeCategory = .accessibilityMedium

    /// THE FLOOR — the narrowest slider track this row will ship. Below this the control stops being a control
    /// and the row should not be shipped at all (`Plan.fits` goes false and the caller must say so rather than
    /// draw a stub). The thumb is ~27.5pt, so 80pt leaves ~52pt of travel across the 0.01…0.08 radius range —
    /// about 7.5pt of drag per hundredth of the frame, which is a comfortable granularity for a brush. For
    /// reference the retired on-glass control had a hardcoded 150pt track (~122pt of travel) and the whole
    /// screen to float in; this row is inside a 288pt panel that also carries the chevron and the chips.
    static let minimumSliderWidth: CGFloat = 80

    /// The caption + status fonts `PillL2Tile` draws with, mirrored here so a measured chip is exactly as wide
    /// as the chip that gets drawn.
    static let captionPointSize: CGFloat = 12.5
    static let statusPointSize: CGFloat = 11
    /// Slack added to a measured caption so kerning/rounding differences can never truncate it to an ellipsis.
    static let captionSlack: CGFloat = 2

    // MARK: - inputs

    /// One chip in the row: the two strings `PillL2Tile` would draw under its disc.
    struct Chip: Equatable {
        var label: String
        var status: String

        init(label: String, status: String) {
            self.label = label
            self.status = status
        }
    }

    /// How the row resolved. `showsCaptions` picks the chip form; the widths are what the view must spend.
    struct Plan: Equatable {
        /// Whether the chips draw their caption + status beneath the disc, or collapse to the bare disc.
        var showsCaptions: Bool
        /// Per-chip widths, in row order, matching the `chips` passed in.
        var chipWidths: [CGFloat]
        /// The reserved columns for the two flanking size glyphs.
        var smallGlyphWidth: CGFloat
        var largeGlyphWidth: CGFloat
        /// The scaled point sizes those glyphs draw at (capped — see `glyphScalingCeiling`).
        var smallGlyphPointSize: CGFloat
        var largeGlyphPointSize: CGFloat
        /// What is left for the slider track once everything else has been paid for. The view does NOT set
        /// this as a frame — the slider takes `maxWidth: .infinity` and arrives here by subtraction — but the
        /// two agree by construction, which is what lets the row be asserted without rendering it.
        var sliderWidth: CGFloat
        /// Whether the slider still clears `minimumSliderWidth`. False means the row must not be drawn.
        var fits: Bool
    }

    // MARK: - the plan

    /// Resolve the row for a given panel content width, chip set and text size.
    ///
    /// `contentWidth` is the panel's INNER width (capsule width minus the panel's horizontal padding) — 288pt
    /// in the loupe. `showsBack` mirrors `PillL2Row.canGoBack`.
    static func plan(
        contentWidth: CGFloat,
        chips: [Chip],
        showsBack: Bool,
        sizeCategory: UIContentSizeCategory
    ) -> Plan {
        let glyphs = glyphPointSizes(for: sizeCategory)
        let smallWidth = (glyphs.small * glyphWidthRatio).rounded(.up)
        let largeWidth = (glyphs.large * glyphWidthRatio).rounded(.up)
        let glyphColumns = smallWidth + largeWidth + sliderGlyphSpacing * 2

        // Tier 1 — captions on. Preferred: the chip names itself in the panel exactly as it does in the grid.
        let captioned = chips.map { captionedChipWidth($0, sizeCategory: sizeCategory) }
        let captionedSlider = sliderWidth(
            contentWidth: contentWidth, chipWidths: captioned,
            showsBack: showsBack, glyphColumns: glyphColumns)
        if captionedSlider >= minimumSliderWidth {
            return Plan(showsCaptions: true,
                        chipWidths: captioned,
                        smallGlyphWidth: smallWidth,
                        largeGlyphWidth: largeWidth,
                        smallGlyphPointSize: glyphs.small,
                        largeGlyphPointSize: glyphs.large,
                        sliderWidth: captionedSlider,
                        fits: true)
        }

        // Tier 2 — icon only. Text-size invariant by construction, so this tier's width is the same at AX5 as
        // it is at the default: it cannot be the tier that wraps.
        let compact = Array(repeating: discDiameter, count: chips.count)
        let compactSlider = sliderWidth(
            contentWidth: contentWidth, chipWidths: compact,
            showsBack: showsBack, glyphColumns: glyphColumns)
        return Plan(showsCaptions: false,
                    chipWidths: compact,
                    smallGlyphWidth: smallWidth,
                    largeGlyphWidth: largeWidth,
                    smallGlyphPointSize: glyphs.small,
                    largeGlyphPointSize: glyphs.large,
                    sliderWidth: compactSlider,
                    fits: compactSlider >= minimumSliderWidth)
    }

    /// The remainder after the chevron, the chips and their gaps, and the slider's own glyph columns.
    /// The slider assembly is the LAST item, so the number of gaps equals the number of items before it.
    static func sliderWidth(
        contentWidth: CGFloat,
        chipWidths: [CGFloat],
        showsBack: Bool,
        glyphColumns: CGFloat
    ) -> CGFloat {
        var leading: [CGFloat] = []
        if showsBack { leading.append(backChevronWidth) }
        leading.append(contentsOf: chipWidths)
        let gaps = CGFloat(leading.count) * spacing
        return contentWidth - leading.reduce(0, +) - gaps - glyphColumns
    }

    /// A captioned chip is as wide as the widest thing in it: the disc, the label, or the status line.
    static func captionedChipWidth(_ chip: Chip, sizeCategory: UIContentSizeCategory) -> CGFloat {
        let label = textWidth(chip.label, pointSize: captionPointSize,
                              weight: .medium, sizeCategory: sizeCategory)
        let status = textWidth(chip.status, pointSize: statusPointSize,
                               weight: .regular, sizeCategory: sizeCategory)
        return max(discDiameter, (max(label, status) + captionSlack).rounded(.up))
    }

    /// The scaled point sizes the two flanking glyphs draw at, capped at `glyphScalingCeiling`.
    static func glyphPointSizes(for sizeCategory: UIContentSizeCategory) -> (small: CGFloat, large: CGFloat) {
        // UIKit vends the ordering operators for `UIContentSizeCategory` as free functions, not a `Comparable`
        // conformance, so this is a ternary rather than `min(_:_:)`.
        let capped = sizeCategory > glyphScalingCeiling ? glyphScalingCeiling : sizeCategory
        return (scaledPointSize(smallGlyphPointSize, sizeCategory: capped),
                scaledPointSize(largeGlyphPointSize, sizeCategory: capped))
    }

    // MARK: - measurement

    /// SwiftUI's `.font(.system(size:))` scales with Dynamic Type off the `.body` metric; this is that same
    /// scaling, asked for directly so the plan and the rendered text agree.
    static func scaledPointSize(_ pointSize: CGFloat, sizeCategory: UIContentSizeCategory) -> CGFloat {
        UIFontMetrics(forTextStyle: .body).scaledValue(
            for: pointSize,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: sizeCategory))
    }

    static func textWidth(
        _ text: String,
        pointSize: CGFloat,
        weight: UIFont.Weight,
        sizeCategory: UIContentSizeCategory
    ) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = UIFont.systemFont(ofSize: scaledPointSize(pointSize, sizeCategory: sizeCategory),
                                     weight: weight)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }
}

extension LoupeBrushRowLayout {
    /// SwiftUI's `DynamicTypeSize` (what the view reads from the environment) spelled as the UIKit category the
    /// measurement above needs. Written out rather than bridged so the mapping is visible and testable — the
    /// row's whole width budget hangs off getting this right, and a silently wrong default would show up only
    /// as a wrapped row on somebody's phone.
    static func contentSizeCategory(for size: DynamicTypeSize) -> UIContentSizeCategory {
        switch size {
        case .xSmall:  return .extraSmall
        case .small:   return .small
        case .medium:  return .medium
        case .large:   return .large
        case .xLarge:  return .extraLarge
        case .xxLarge: return .extraExtraLarge
        case .xxxLarge: return .extraExtraExtraLarge
        case .accessibility1: return .accessibilityMedium
        case .accessibility2: return .accessibilityLarge
        case .accessibility3: return .accessibilityExtraLarge
        case .accessibility4: return .accessibilityExtraExtraLarge
        case .accessibility5: return .accessibilityExtraExtraExtraLarge
        @unknown default: return .large
        }
    }
}
