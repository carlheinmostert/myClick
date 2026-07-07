import Foundation

// The PURE, view-independent navigation model for the RADIAL STYLE WHEEL (Obscure Styles v2, the
// wheel that replaces the flat StyleRackView). It encodes the wheel-proto-8.html tree + drill /
// back / apply semantics with no SwiftUI, so the state machine (level, category, applied tracking,
// single-vs-double-tap intent) is unit-testable with no host. The SwiftUI `StyleWheelView` renders
// this and drives it; it holds none of the navigation logic itself.
//
// SHAPE (proto tree). One CORE + ONE concentric ring of wedges, always two levels deep, constant
// radius. The root ring is the four FAMILIES; drilling a family that has variants re-divides the
// SAME ring into that family's variants and slides its preview into the core:
//
//   root ─┬─ App default (leaf → mosaic.square is the app default look)
//         ├─ Mosaic     ─┬─ Square / Hex / Crystal
//         ├─ Painterly  ─┬─ Watercolor / Dots
//         └─ Sticker    ─┬─ Smiley / Star / Heart
//
// The App-default wedge is a LEAF at the root (no drill). The core is the painter's-palette mark at
// root, and each drilled category's live preview elsewhere; tapping the core steps BACK one level and
// is inert at root (it never closes the wheel — dismiss is the pill toggle or a scrim tap).

/// One category of looks that occupies the root ring and re-divides it on drill. `appDefault` is the
/// singleton leaf wedge (it applies the app default look and has no variants).
enum StyleWheelCategory: String, CaseIterable, Equatable {
    case appDefault
    case mosaic
    case painterly
    case sticker

    /// Root-ring order, matching the proto (App default, Mosaic, Painterly, Sticker).
    static let rootOrder: [StyleWheelCategory] = [.appDefault, .mosaic, .painterly, .sticker]

    /// The wedge label shown on the root ring.
    var label: String {
        switch self {
        case .appDefault: return "App default"
        case .mosaic:     return "Mosaic"
        case .painterly:  return "Painterly"
        case .sticker:    return "Sticker"
        }
    }

    /// Whether this category drills into a variant ring. `appDefault` is a leaf; the rest have variants.
    var hasVariants: Bool { self != .appDefault }

    /// The variant leaves of this category, in ring order — each a concrete `ObscureStyle` + label.
    /// `appDefault` has none (it is itself a leaf). Mosaic/Painterly/Sticker mirror the proto exactly.
    var variants: [StyleWheelLeaf] {
        switch self {
        case .appDefault:
            return []
        case .mosaic:
            return [.init(label: "Square",  style: .mosaic(.square)),
                    .init(label: "Hex",     style: .mosaic(.hex)),
                    .init(label: "Crystal", style: .mosaic(.crystal))]
        case .painterly:
            return [.init(label: "Watercolor", style: .painterly(.watercolor)),
                    .init(label: "Dots",       style: .painterly(.dots))]
        case .sticker:
            return [.init(label: "Smiley", style: .sticker(.smiley)),
                    .init(label: "Star",   style: .sticker(.star)),
                    .init(label: "Heart",  style: .sticker(.heart))]
        }
    }

    /// The look shown on the category's OWN root wedge (its representative preview). App default is
    /// the app default look; the others preview their first (default) variant. Sticker previews the
    /// smiley glyph.
    func wedgePreview(appDefault: ObscureStyle) -> ObscureStyle {
        switch self {
        case .appDefault: return appDefault
        case .mosaic:     return .mosaic(.square)
        case .painterly:  return .painterly(.watercolor)
        case .sticker:    return .sticker(.smiley)
        }
    }

    /// Which category a concrete style belongs under (for reopening at the applied leaf's level and
    /// for the "applied under here" selection marks).
    static func of(_ style: ObscureStyle) -> StyleWheelCategory {
        switch style {
        case .mosaic:    return .mosaic
        case .painterly: return .painterly
        case .sticker:   return .sticker
        }
    }
}

/// One leaf wedge — a concrete applicable look with its ring label.
struct StyleWheelLeaf: Equatable, Identifiable {
    let label: String
    let style: ObscureStyle
    var id: String { style.token }
}

/// The two levels the wheel is ever at: the root ring (families) or a drilled category (its variants).
enum StyleWheelLevel: Equatable {
    case root
    case category(StyleWheelCategory)
}

/// What a wedge tap resolves to, given the current level — the pure intent the view acts on. A tap on
/// a category wedge with variants DRILLS; a tap on any leaf APPLIES (single) or COMMITS (double).
enum StyleWheelTap: Equatable {
    case drill(StyleWheelCategory)   // parent wedge with variants → re-center into it
    case apply(ObscureStyle)         // leaf wedge → apply the look (single tap), wheel stays open
}

/// THE WHEEL NAVIGATION STATE MACHINE. Pure value semantics: mutate it and read its derived ring /
/// core state; the view renders from it. Carries the app default (so App default resolves) and the
/// currently-applied style (for reopen level + selection marks).
struct StyleWheelModel: Equatable {
    /// The app-wide default look — what the "App default" wedge applies and previews.
    let appDefault: ObscureStyle
    /// The current center level (root or a drilled category).
    private(set) var level: StyleWheelLevel = .root
    /// The style currently applied to the photo (per-photo override or the app default).
    private(set) var applied: ObscureStyle

    init(appDefault: ObscureStyle, applied: ObscureStyle) {
        self.appDefault = appDefault
        self.applied = applied
    }

    // MARK: derived ring / core

    /// The wedges of the CURRENT ring, in order. At root: the four families (App default first). In a
    /// category: that category's variants.
    var ringWedges: [StyleWheelWedge] {
        switch level {
        case .root:
            return StyleWheelCategory.rootOrder.map { cat in
                StyleWheelWedge(label: cat.label,
                                preview: cat.wedgePreview(appDefault: appDefault),
                                kind: cat.hasVariants ? .category(cat) : .leaf(appDefault),
                                selected: appliedUnder(cat))
            }
        case .category(let cat):
            return cat.variants.map { leaf in
                StyleWheelWedge(label: leaf.label,
                                preview: leaf.style,
                                kind: .leaf(leaf.style),
                                selected: appliedIs(leaf.style))
            }
        }
    }

    /// The core's current look, or nil at root (the root core shows the palette MARK, not a preview).
    var corePreview: ObscureStyle? {
        switch level {
        case .root:            return nil
        case .category(let c): return c.wedgePreview(appDefault: appDefault)
        }
    }

    /// Whether tapping the core steps BACK (true in a category) or is inert (false at root).
    var coreGoesBack: Bool {
        if case .category = level { return true }
        return false
    }

    /// Whether the applied style lives under the current center (tints the core / marks the ring).
    var appliedUnderCurrentCenter: Bool {
        switch level {
        case .root:            return true   // every look lives under root
        case .category(let c): return appliedUnder(c)
        }
    }

    // MARK: navigation

    /// Resolve a wedge tap to its intent WITHOUT mutating — the view uses this to decide drill vs apply
    /// and to gate the double-tap (double only commits on a leaf).
    func tapIntent(for wedge: StyleWheelWedge) -> StyleWheelTap {
        switch wedge.kind {
        case .category(let c): return .drill(c)
        case .leaf(let style): return .apply(style)
        }
    }

    /// Drill into a category (re-center). No-op if the category has no variants (App default is a leaf).
    mutating func drill(into cat: StyleWheelCategory) {
        guard cat.hasVariants else { return }
        level = .category(cat)
    }

    /// Step BACK one level. From a category → root; at root this is inert (the wheel never closes here).
    mutating func back() {
        level = .root
    }

    /// Record an applied leaf (single-tap "try it on"). Updates the applied style; the level is unchanged
    /// (apply keeps the wheel open on the same ring).
    mutating func apply(_ style: ObscureStyle) {
        applied = style
    }

    /// The level the wheel should REOPEN at: the applied style's category (so reopening lands on the
    /// ring the applied look lives in), or root when the applied look is the App default.
    var reopenLevel: StyleWheelLevel {
        applied == appDefault ? .root : .category(StyleWheelCategory.of(applied))
    }

    // MARK: selection helpers

    /// Whether the applied style is exactly this leaf.
    func appliedIs(_ style: ObscureStyle) -> Bool { applied == style }

    /// Whether the applied style lives under this category (any of its variants, or App default itself).
    func appliedUnder(_ cat: StyleWheelCategory) -> Bool {
        switch cat {
        case .appDefault: return applied == appDefault
        case .mosaic:     if case .mosaic    = applied { return true }; return false
        case .painterly:  if case .painterly = applied { return true }; return false
        case .sticker:    if case .sticker   = applied { return true }; return false
        }
    }
}

/// One rendered wedge of the current ring — its label, the look to PREVIEW in its fill, whether it
/// drills or applies, and whether the applied style lives under it (for the blue selection mark).
struct StyleWheelWedge: Equatable, Identifiable {
    enum Kind: Equatable {
        case category(StyleWheelCategory)   // drillable — re-centers into its variants
        case leaf(ObscureStyle)             // applies this concrete look
    }
    let label: String
    let preview: ObscureStyle
    let kind: Kind
    let selected: Bool

    /// Whether this wedge is a drillable category (draws the "more inside" dot in the proto).
    var isCategory: Bool { if case .category = kind { return true }; return false }
    /// Whether this wedge is a STICKER preview (glyph-only, no sample face — proto's sticker rule).
    var isSticker: Bool {
        if case .leaf(.sticker) = kind { return true }
        if case .category(.sticker) = kind { return true }
        return false
    }
    /// The sticker glyph to draw when `isSticker` (the preview's glyph), else nil.
    var stickerGlyph: ObscureStyle.StickerGlyph? {
        if case .sticker(let g) = preview { return g }
        return nil
    }

    var id: String { label + "|" + preview.token }
}
