import SwiftUI

/// The look-switcher row on the person card (item 53): one chip per recorded set (the SHARED
/// `SetChipRow`, fill/weight selection, no colour) followed by the dashed "Add a look" chip. ALWAYS
/// shown — even for a single bare look, because the row carries the Add-a-look entry point and (the
/// device root-cause) the old `count > 1` guard hid every chip for a one-look person, so the card
/// showed no labels at all.
///
/// Extracted from `PersonDetailView` (issue #344, phase 2) as a pure structural lift — the rendering is
/// byte-identical to the inline `cardChipRow` + `addALookChip` it replaces. The PARENT keeps ownership
/// of the selection state and the add-a-look routing: the component takes the selected variant as a
/// shared `@Binding` and mints the new-look default name on tap, handing it up through `onAddLook` for
/// the parent to drive its `startAddALook` navigation. The component never navigates or mutates roster
/// state itself.
struct LookSwitcherChipRow: View {
    /// The sets on offer, in display order (`nil` is the bare base set) — the person's `captureSets`
    /// variants, mapped by the parent.
    let variants: [String?]
    /// The eyewear-variant names already on the person, so a freshly-minted "Add a look" default never
    /// collides with one the person already carries (the store's clash guard). The parent passes
    /// `person.eyewearVariants`.
    let existingVariants: [String]
    /// The selected set's variant, owned by the parent as `@State` and shared here so a chip tap updates
    /// the same value the compass grid reads.
    @Binding var selected: String?
    /// Called with the sensible default name minted for a new look when the dashed "Add a look" chip is
    /// tapped (never a blank form, house rule). The parent seeds its add-a-look buffer with this and
    /// pushes the scoped enrolment sweep for the new variant.
    let onAddLook: (String) -> Void

    var body: some View {
        // ONE compact, content-hugging, LEFT-aligned row directly under the "Bare looks" header. A
        // horizontal ScrollView so a person with many looks scrolls sideways instead of wrapping or
        // stretching; `.fixedSize(vertical:)` pins the row to the chips' intrinsic ~31pt height so the
        // Section can never gift it dead vertical space (the device "tall white block": the old
        // maxWidth:.infinity SetChipRow + an unconstrained dashed Capsule on the add chip stretched the
        // row to ~171pt and shoved the face array far down). No colour anywhere (house rule).
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                SetChipRow(variants: variants,
                           selected: selected) { variant in
                    selected = variant
                }
                addALookChip
            }
            .padding(.vertical, 1)   // a hair of breathing room so the stroked chips aren't clipped
            // A little trailing content padding so the last chip ("+ Look") has breathing room from the
            // card's right inset instead of butting it; when the chips overflow this is the slack the
            // scroll rests against (Carl: the add chip ran off the right screen edge with two sets present).
            .padding(.trailing, 4)
        }
        // CLIP to the row's own bounds so the dashed add chip — and any future overflow — can never bleed
        // past the card's content width to the screen edge: when the chips exceed the width the ScrollView
        // scrolls sideways (the whole point) instead of spilling. `.scrollClipDisabled(false)` makes the
        // clip explicit even where an ancestor List would otherwise let cell content extend to the edge.
        .scrollClipDisabled(false)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("look-switcher")
    }

    /// The dashed "Add a look" chip — the NEW entry point to enrol an additional look/variant for this
    /// person (Carl: "I don't have any way to register different looks at this point"). Tapping it mints a
    /// sensible default look name (never a blank form, house rule) and hands it up through `onAddLook`;
    /// the parent selects it and pushes straight into the scoped enrolment sweep for that new variant. The
    /// bare set and any existing variants ride untouched; once captured the new look appears as its own
    /// chip, renamable inline.
    private var addALookChip: some View {
        Button {
            Haptics.tap()
            onAddLook(Self.defaultNewLookName(existing: existingVariants))
        } label: {
            // Compact: a "+" plus the single word "Look" (Carl: the longer "Add a look" ran the chip off
            // the right screen edge with two sets present), monochrome (the system-accent blue the plain
            // SF Symbol rendered with is a colour-coding violation — state/affordance reads via the dashed
            // stroke alone). The accessibility label below stays the descriptive "Add a look". `.fixedSize()`
            // pins the chip to its intrinsic size so its dashed Capsule can never be stretched to the Section
            // row height (the tall-block cause).
            Label("Look", systemImage: "plus")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize()
                .padding(.vertical, 6).padding(.horizontal, 12)
                .overlay(
                    Capsule().stroke(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        .foregroundStyle(.secondary)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("add-a-look")
        .accessibilityLabel("Add a look")
    }

    /// A sensible default name for a freshly-added look, never colliding with a variant the person already
    /// carries (so the mint never fails the store's clash guard). "New look", then "New look 2", "New look
    /// 3", ... — the user renames it inline on the chip afterward.
    static func defaultNewLookName(existing: [String]) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        let base = "New look"
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while taken.contains("\(base.lowercased()) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
}
