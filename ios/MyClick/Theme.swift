import SwiftUI
import UIKit

extension Color {
    /// RETIRED (issue #135 — "no coral anywhere"). This was the provisional homefit coral (#FF6B35),
    /// borrowed while the real myClick signature colour waits on the brand sprint. Every consumer now
    /// uses plain white instead, so this constant is unreferenced. Kept only so the value is documented;
    /// DO NOT reintroduce it as a UI colour — coral is homefit's accent, never myClick's. The final
    /// signature colour (NOT coral) lands at the brand sprint and gets its own named token then.
    static let brandAccent = Color(red: 1.0, green: 107.0 / 255.0, blue: 53.0 / 255.0)

    /// The review-screen control accent — the orange the sorting-table edge docks (Save/Discard) are
    /// painted in (issue #38). Carl locked this value (#F48C37) in the animation prototype, distinct
    /// from the provisional `brandAccent` coral above; it is the colour the rolled-lip dock gradient is
    /// computed around. When the brand sprint lands a final accent this can fold back into `brandAccent`.
    static let dockAccent = Color(red: 0xF4 / 255.0, green: 0x8C / 255.0, blue: 0x37 / 255.0)

    /// The Light Table's LASER RED (#153). Now used as the colour of the laser-curtain trimmer beam — the
    /// dots' red bloom and their contact sparkle (`LaserCurtain`). Red here is DESCRIPTIVE of the object (a
    /// laser point), not a colour-coded verdict, so it does not break the no-colour-coding rule (#135): cut
    /// and keep are told apart by geography, motion, the word, and the haptic, never by hue. Originally
    /// chosen as a chinagraph wax-pencil red for the keep mark; the keep mark is now a white peg on the
    /// drying line, so this red lives only on the lasers — the one sanctioned colour on the surface. It is a
    /// DELIBERATE, named domain colour, NOT the retired homefit coral (#FF6B35) and NOT the dock orange. The
    /// final brand signature colour is still pending the brand sprint and is unrelated to this red.
    static let chinagraph = Color(red: 225 / 255, green: 29 / 255, blue: 42 / 255)   // #E11D2A
}

/// RETIRED (issue #135 — "no coral anywhere"). UIKit mirror of the old provisional coral, used by the
/// marker annotation view's handle buttons; those are now white. Unreferenced — kept only to document
/// the value. DO NOT reintroduce as a UI colour.
let brandAccentUIColor = UIColor(red: 1.0, green: 107.0 / 255.0, blue: 53.0 / 255.0, alpha: 1.0)

// MARK: - Translucent card surface (Light Table glass, on a pale backdrop)

extension View {
    /// The app's standard TRANSLUCENT CARD surface for a `List` / `Form`, so Settings, Clicks, the roster,
    /// premises and the hub read as the same frosted glass the Light Table floats over its photo film —
    /// "kind of pretty" (Carl). Three parts:
    ///
    ///   1. `.scrollContentBackground(.hidden)` drops the List's own OPAQUE system-grouped fill, so the
    ///      material below can actually frost instead of being painted over.
    ///   2. A pale neutral backdrop (`Color(.systemGroupedBackground)`, full-bleed) sits behind the whole
    ///      list — the same calm ground the system uses, in both light and dark mode, so the glass has
    ///      something to read against.
    ///   3. `.listRowBackground(.regularMaterial)` frosts every row as a glass card.
    ///
    /// Why `.regularMaterial`, not the Light Table's `.ultraThinMaterial`: the Light Table glass floats over
    /// a DARK photo, where ultra-thin reads as clean glass. These cards sit on a LIGHT neutral ground, where
    /// ultra-thin nearly vanishes (a barely-there tint) and thick reads opaque. `.regularMaterial` is the
    /// one that reads as translucent-but-legible glass on a pale backdrop — and it stays legible in dark
    /// mode, where the system flips it to a dark frosted glass automatically. Monochrome throughout: no hue,
    /// no colour-coding — the translucency and the system separators carry the card shape (house rule).
    func translucentCardList() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .listRowBackground(Rectangle().fill(.regularMaterial))
    }
}

/// Shared tactile feedback for the camera action buttons (issue #100). A single helper so the shutter,
/// flip, and enrolment capture/rotate buttons all feel the same on tap across both screens, with no
/// settings toggle (always on). These are `UIImpactFeedbackGenerator` "tap" cues — deliberately distinct
/// from the `UINotificationFeedbackGenerator` success/warning buzzes the enrolment model fires on a
/// capture OUTCOME (kept / review-me). Generators are cheap, so we create one per call and let it go;
/// the tap is a discrete, infrequent event where a long-lived prepared generator buys nothing.
enum Haptics {
    /// The standard button-tap cue — a light/medium impact for secondary controls (camera flip,
    /// enrolment rotate-view).
    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// A slightly firmer impact reserved for the shutter / capture button — the "you took the shot"
    /// press should feel weightier than a plain control tap.
    static func shutter() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Light Table KEEP landing (#153, item 6): a SOFT thunk as the dragged negative clips onto the drying
    /// line. A `.soft` impact reads as the print settling on the clothesline — gentler than the shutter.
    static func keepLanded() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    /// Light Table CUT tear (#153, item 6): a SHARPER snap as the lifted negative tears apart in the air. A
    /// `.rigid` impact reads as the crisp rip of film — deliberately more incisive than the keep thunk, so
    /// the two verdicts feel distinct in the hand (the WORD/haptic carry the meaning, never colour).
    static func cutTear() {
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }

    /// The floating bar's NAVIGATION cue — fired the moment a navigation handle is pressed (drilling in to the
    /// Light Table, drilling back out a rung, or leaving the table for the camera). A `.rigid` impact is quick
    /// and sharp — the crisp family — so a navigation press lands decisively in the hand, with no soft give. It
    /// shares the `.rigid` crispness with `cutTear`, but is its own named cue for the nav context: a back/leave/
    /// open press is a different gesture from a film tear, and naming it apart keeps each call site honest.
    static func navTap() {
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }
}
