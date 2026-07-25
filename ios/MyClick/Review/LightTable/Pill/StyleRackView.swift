import Foundation

/// The pure family-selection rule shared by the style picker and its test: a chip/wedge is lit when
/// the effective style is ANY member of its family (the variant strip/ring refines within the family).
///
/// The flat `StyleRackView` this rule was born with is RETIRED — the Light Table style picker is now the
/// radial `StyleWheelView` (a solid donut with drill-by-recenter), which carries its own selection logic
/// in `StyleWheelModel`. This family rule survives because it is still the clearest statement of "which
/// family does this style belong to", and it is directly unit-tested (`ObscureStyleTests`).
enum StyleRackSelection {
    static func isSelected(chip: ObscureStyle, selected: ObscureStyle) -> Bool {
        switch (chip, selected) {
        case (.mosaic, .mosaic), (.sticker, .sticker): return true
        case (.painterly(let a), .painterly(let b)):   return a == b
        default:                                       return false
        }
    }
}
