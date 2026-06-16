import SwiftUI

/// The SHARED capture-set chip selector: one chip per labelled set — "Bare" first, then each named
/// eyewear variant — with selection read via fill/weight, never colour (house rule). One component, two
/// surfaces (the `PoseConstellationLayout` pattern): the in-session review's set selector and the person
/// card's set switcher (device-feedback item 8's card-chips unification) — extracted so the
/// one-gesture-everywhere promise can never drift between them.
///
/// Pure presentation: the caller owns the selection state and the meaning of each variant token
/// (`nil` is always the bare base set).
struct SetChipRow: View {
    /// The sets on offer, in display order: `nil` is the bare base set, a name is an eyewear variant.
    let variants: [String?]
    /// The currently selected set's variant (`nil` = the bare base set).
    let selected: String?
    /// Called with the tapped chip's variant. The caller owns the selection state.
    let onSelect: (String?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(variants, id: \.self) { variant in
                let isSelected = (variant == selected)
                Button {
                    Haptics.tap()
                    onSelect(variant)
                } label: {
                    Text(Self.displayName(variant))
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .fixedSize()
                        .padding(.vertical, 6).padding(.horizontal, 12)
                        .background(Color(.secondarySystemBackground)
                            .opacity(isSelected ? 1.0 : 0.5), in: Capsule())
                        .overlay(
                            Capsule().stroke(Color.primary.opacity(isSelected ? 0.6 : 0.15),
                                             lineWidth: isSelected ? 1.5 : 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(Self.displayName(variant)) set\(isSelected ? ", showing" : "")")
            }
        }
        // Content-hugging on BOTH axes. The old `.frame(maxWidth: .infinity)` made the row claim the full
        // width of whatever container hosted it; inside the person card's Section that greedy spread is what
        // squeezed the trailing "Add a look" chip and let its Capsule overlay stretch to the full Section
        // row height (the tall white block). Hugging content keeps each chip at its intrinsic 31pt height and
        // lets the caller own alignment (the review panel's VStack still centres it; the card left-aligns it).
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The display name of a set: "Bare" for the base set, the user-given variant name (first letter
    /// uppercased, the rest as typed) otherwise.
    static func displayName(_ variant: String?) -> String {
        guard let variant, let first = variant.first else { return "Bare" }
        return first.uppercased() + variant.dropFirst()
    }
}
