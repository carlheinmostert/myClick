import SwiftUI

// MARK: - StreamingTheme — the monochrome design-system tokens for both Streaming surfaces
//
// House rule (CLAUDE.md / memory feedback_no_colour_coding): the APP UI is monochrome with a single
// WHITE accent. Armed / unseen / selected / valid are all expressed as WHITE (brightness), never a
// hue. The ONE sanctioned colour is the Shred red — and only because Shred is destructive and red is
// descriptive of "destroy", consistent with the Light Table's existing laser red (Theme.swift
// `.chinagraph`). Everything else is neutral grey ink on a near-black ground.
//
// These tokens are deliberately a SEPARATE namespace from the app-wide `Theme` / `Color` extensions so
// the Streaming surfaces can be lifted into the real Light Table later without a token collision, and
// so the prototype's `ProtoColor` can be deleted with nothing depending on it.

public enum StreamingTheme {

    // MARK: Colour tokens (monochrome + the one Shred red)

    public enum Palette {
        public static let bg        = Color(red: 0x07 / 255, green: 0x08 / 255, blue: 0x09 / 255)
        public static let panel     = Color(red: 0x0c / 255, green: 0x0d / 255, blue: 0x0e / 255)
        public static let panel2    = Color(red: 0x14 / 255, green: 0x17 / 255, blue: 0x1b / 255)
        public static let ink       = Color(red: 0xf3 / 255, green: 0xf3 / 255, blue: 0xf1 / 255)
        public static let inkDim    = Color(red: 0xb9 / 255, green: 0xbc / 255, blue: 0xc0 / 255)
        public static let inkFaint  = Color(red: 0x74 / 255, green: 0x78 / 255, blue: 0x7e / 255)
        public static let hairline  = Color.white.opacity(0.14)
        public static let hairline2 = Color.white.opacity(0.07)
        /// Armed / valid / target / unseen / selected — WHITE, never a colour.
        public static let lit       = Color.white.opacity(0.95)
        /// A BRIGHTER white than `lit`, used for the publish-glyph chase comet (build 891) so the looping
        /// "awaiting-ack" highlight reads above the steady border. Same accent family — still monochrome.
        public static let litBright = Color.white
        /// The ONE colour: Shred (destroy). Reuses the Light Table laser red — literally the same constant.
        /// `Color.chinagraph` (Theme.swift) is the SINGLE definition site of the value (#E11D2A lives only
        /// there), so the two surfaces can never drift. Pinned in `ThemePaletteTests`.
        public static let shred     = Color.chinagraph

        // FUNCTIONAL COLOUR on the Publish band labels (streaming-publish wave, APPROVED). These are the
        // ONLY two colours used on the band rack, and ONLY on the label: a RED band = armed but this photo
        // has zero faces for that Click (advisory — it still publishes); a GREEN band = an unarmed candidate
        // (this photo has faces for it). Instructive, never decorative — the WORD still carries the meaning.
        /// Advisory RED: armed-but-no-faces. Reuses the shred red hue (one red across the surface).
        public static let alert     = shred
        /// Candidate GREEN: unarmed-but-has-faces. A muted, accessible green (not the app accent).
        public static let go        = Color(red: 64 / 255, green: 196 / 255, blue: 122 / 255)   // #40C47A
    }

    // MARK: Spacing / radius scale

    public enum Metrics {
        public static let gutter: CGFloat = 16
        public static let bandHeight: CGFloat = 58
        public static let bandCorner: CGFloat = 13
        public static let cardCorner: CGFloat = 18
        public static let glyph: CGFloat = 40
        public static let spineWidth: CGFloat = 46
        public static let pillCorner: CGFloat = 9
    }

    // MARK: Type ramp (system font, weights only — no custom face)

    public enum Fonts {
        public static func title(_ size: CGFloat = 15) -> Font { .system(size: size, weight: .semibold) }
        public static func body(_ size: CGFloat = 12) -> Font { .system(size: size) }
        public static func label(_ size: CGFloat = 10) -> Font { .system(size: size, weight: .semibold) }
        public static func caption(_ size: CGFloat = 11) -> Font { .system(size: size) }
    }

    /// Deterministic neutral "photo" gradient stops so each placeholder reads as a different scene
    /// WITHOUT colour-coding (all near-grey, varied only in tone). The real surface shows real pixels.
    static let sceneGrads: [(Color, Color)] = [
        (Color(red: 0x3a / 255, green: 0x42 / 255, blue: 0x50 / 255), Color(red: 0x1b / 255, green: 0x20 / 255, blue: 0x26 / 255)),
        (Color(red: 0x4a / 255, green: 0x3f / 255, blue: 0x44 / 255), Color(red: 0x24 / 255, green: 0x1d / 255, blue: 0x22 / 255)),
        (Color(red: 0x38 / 255, green: 0x4a / 255, blue: 0x44 / 255), Color(red: 0x1a / 255, green: 0x26 / 255, blue: 0x22 / 255)),
        (Color(red: 0x45 / 255, green: 0x41 / 255, blue: 0x52 / 255), Color(red: 0x21 / 255, green: 0x1f / 255, blue: 0x2a / 255)),
        (Color(red: 0x4a / 255, green: 0x47 / 255, blue: 0x3a / 255), Color(red: 0x23 / 255, green: 0x21 / 255, blue: 0x1a / 255)),
        (Color(red: 0x3a / 255, green: 0x46 / 255, blue: 0x50 / 255), Color(red: 0x1b / 255, green: 0x22 / 255, blue: 0x28 / 255)),
        (Color(red: 0x4d / 255, green: 0x3f / 255, blue: 0x3a / 255), Color(red: 0x24 / 255, green: 0x1d / 255, blue: 0x1a / 255)),
    ]

    static func sceneGradient(_ seed: Int) -> LinearGradient {
        let i = ((seed % sceneGrads.count) + sceneGrads.count) % sceneGrads.count
        let (a, b) = sceneGrads[i]
        return LinearGradient(colors: [a, b], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
