import Foundation

/// The user-selectable obscuring STYLE — "what do strangers look like?" (Obscure Styles v2 spec,
/// 2026-07-07). A style touches ONLY stranger heads: the mask / feather / fail-closed decision
/// machinery in the obscurers is unchanged; the style is the FILL rendered inside that mask (see
/// `StyleFill`). Gaussian is RETIRED from selection — there is deliberately NO `.gaussian` case; it
/// survives only as `legacyToken` so provenance stamps of photos developed before this change still
/// resolve to a name.
enum ObscureStyle: Equatable, Hashable {
    case mosaic(MosaicVariant)
    case painterly(PainterlyVariant)
    case sticker(StickerGlyph)

    /// The three approved mosaic variants (spec section 3.1), all native CoreImage.
    enum MosaicVariant: String, CaseIterable {
        case square      // CIPixellate — the factory default
        case hex         // CIHexagonalPixellate
        case crystal     // CICrystallize (stained-glass)
    }

    /// The two approved painterly variants (spec section 3.2). NO feature warping — hard rule: both
    /// are applied over a diffuse base only; the base blur destroys identity before any treatment.
    enum PainterlyVariant: String, CaseIterable {
        case watercolor  // gaussian base -> posterize -> bloom
        case dots        // CIPointillize
    }

    /// The initial friendly glyph set (spec section 3.3). Artwork is provisional pending the brand
    /// sprint; per-Click mascot glyphs are Phase 2 (they cascade with per-Click styles).
    enum StickerGlyph: String, CaseIterable {
        case smiley, star, heart
    }

    /// The factory default a FRESH install ships with: painterly watercolor — the softest, most photo-native
    /// obscuring (a base blur destroys identity before the painterly treatment). Only the fresh-install /
    /// no-existing-preference case sees this; a user with a persisted style keeps their own choice (the
    /// UserDefaults token is only consulted, never overwritten, when present — see `AppSettings`).
    static let factoryDefault: ObscureStyle = .painterly(.watercolor)

    /// The vocabulary token persisted in UserDefaults (the app default), the pocket sidecar
    /// (`PocketRecord.styleToken`), and the provenance stamp's `style` field. "family.variant".
    var token: String {
        switch self {
        case .mosaic(let v):    return "mosaic.\(v.rawValue)"
        case .painterly(let v): return "painterly.\(v.rawValue)"
        case .sticker(let g):   return "sticker.\(g.rawValue)"
        }
    }

    /// The legacy vocabulary value for photos developed BEFORE styles existed (the retired Gaussian).
    /// Deliberately not constructible as an `ObscureStyle` — no user can select it going forward; it
    /// exists only so old stamps/records resolve to a name (spec section 1).
    static let legacyToken = "gaussian"

    /// Parse a vocabulary token. Nil for the legacy Gaussian token, unknown families, and unknown
    /// variants — callers fall back to `factoryDefault` (settings) or keep the raw token for display
    /// (provenance, via `displayName(forToken:)`).
    init?(token: String) {
        let parts = token.split(separator: ".").map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "mosaic":
            guard let v = MosaicVariant(rawValue: parts[1]) else { return nil }
            self = .mosaic(v)
        case "painterly":
            guard let v = PainterlyVariant(rawValue: parts[1]) else { return nil }
            self = .painterly(v)
        case "sticker":
            guard let g = StickerGlyph(rawValue: parts[1]) else { return nil }
            self = .sticker(g)
        default:
            return nil
        }
    }

    /// Picker display names. PROVISIONAL copy — founder-voice naming is an open spec question
    /// (section 11); one place to change when the words land.
    var displayName: String {
        switch self {
        case .mosaic(.square):        return "Mosaic"
        case .mosaic(.hex):           return "Mosaic (hex)"
        case .mosaic(.crystal):       return "Mosaic (crystal)"
        case .painterly(.watercolor): return "Watercolor"
        case .painterly(.dots):       return "Paint dots"
        case .sticker:                return "Sticker"
        }
    }

    /// Resolve ANY vocabulary token to a display name — including tokens this build cannot construct:
    /// the legacy Gaussian and unknown future tokens surface gracefully (never "tampered").
    static func displayName(forToken token: String) -> String {
        if token == legacyToken { return "Blur (legacy)" }
        return ObscureStyle(token: token)?.displayName ?? token
    }

    /// Every selectable look, in flat picker order (spec section 11: flat "one look per swatch" is the
    /// Phase 1 pick). Sticker appears ONCE — its glyph is a style-scoped sub-choice, not a new look.
    static var allSelectable: [ObscureStyle] {
        MosaicVariant.allCases.map { .mosaic($0) }
            + PainterlyVariant.allCases.map { .painterly($0) }
            + [.sticker(.smiley)]
    }
}

extension ObscureStyle: Codable {
    /// Codable as the bare token string, so the persisted shape is one small value and the vocabulary
    /// has exactly one codec (`token` / `init(token:)`).
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let style = ObscureStyle(token: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "unknown obscure-style token '\(raw)'"))
        }
        self = style
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(token)
    }
}
