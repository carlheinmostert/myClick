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

// MARK: - Dark-glass card surface (the Light Table aesthetic, app-wide)

/// The soft DARK gradient backdrop the dark-glass cards float over. A multi-stop charcoal/slate ground with
/// a barely-there warm-then-cool tint top-to-bottom — the same calm, always-dark ground the Light Table
/// floats its photo film over, so Settings, Clicks, the roster, premises and the hub read as the same
/// frosted glass. Deliberately low-contrast and hueless-feeling (the tint is a few points of warmth, not a
/// colour): the glass and the hairlines carry the card shape, never a colour (house rule). Always dark,
/// regardless of system light/dark appearance — the Light Table is always dark, and these match it.
struct DarkGlassBackdrop: View {
    /// The navigation-bar tint that matches the top of the backdrop gradient — a deep charcoal so the bar
    /// blends into the dark plate rather than reading as a separate light strip. Used by
    /// `translucentCardList`'s `.toolbarBackground`.
    static let barTint = Color(red: 0.10, green: 0.10, blue: 0.12)

    var body: some View {
        ZStack {
            // Base wash: deep charcoal top, slightly lifted slate at the bottom, so the surface reads as a
            // softly-lit dark plate rather than flat black.
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.07, green: 0.07, blue: 0.09), location: 0.0),
                    .init(color: Color(red: 0.10, green: 0.10, blue: 0.13), location: 0.5),
                    .init(color: Color(red: 0.15, green: 0.155, blue: 0.185), location: 1.0),
                ],
                startPoint: .top, endPoint: .bottom)

            // Two soft radial GLOWS — the bit that makes the frost read as glass. A frosted material only
            // looks like glass when there's something luminous beneath it to scatter; on a flat dark ground
            // `.ultraThinMaterial` vanishes. These low-opacity orbs (a warm one top-left, a cool one
            // bottom-right) give the glass a gentle bloom to refract, so each card visibly frosts the
            // backdrop. Kept faint + warm/cool, not saturated — depth, never "a colour" (house rule).
            RadialGradient(
                colors: [Color(red: 0.42, green: 0.36, blue: 0.30).opacity(0.34), .clear],
                center: UnitPoint(x: 0.16, y: 0.10), startRadius: 4, endRadius: 360)
            RadialGradient(
                colors: [Color(red: 0.26, green: 0.32, blue: 0.42).opacity(0.32), .clear],
                center: UnitPoint(x: 0.9, y: 0.92), startRadius: 4, endRadius: 420)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// The app's standard DARK-GLASS CARD surface for a `List` / `Form`, so Settings, Clicks, the roster,
    /// premises and the hub read as the same frosted glass the Light Table floats over its photo film —
    /// "kind of pretty" (Carl). Four parts:
    ///
    ///   1. `.scrollContentBackground(.hidden)` drops the List's own OPAQUE system-grouped fill, so the
    ///      material below can actually frost instead of being painted over.
    ///   2. A soft DARK gradient backdrop (`DarkGlassBackdrop`, full-bleed) sits behind the whole list, so
    ///      the glass has a dark ground to read against — the same calm dark plate the Light Table uses.
    ///   3. Every row is backed by `.ultraThinMaterial` with a 1px light hairline, so the dark backdrop
    ///      shows through as a FROSTED GLASS card with a clean glass edge.
    ///   4. `.environment(\.colorScheme, .dark)` forces these screens dark regardless of the system
    ///      appearance — so (a) the system materials frost to DARK glass and (b) every `.primary` /
    ///      `.secondary` label, toggle, menu and inline affordance (the eye, the share icon, the dashed
    ///      "Your name" underline, the owed-approvals badge) flips to a LIGHT foreground automatically,
    ///      legible on the dark glass. The Light Table is always dark; these cards match it.
    ///
    /// Why `.ultraThinMaterial`, like the Light Table: on a DARK ground ultra-thin reads as clean,
    /// genuinely-translucent glass (the backdrop's gradient and tint show through), where thicker materials
    /// creep toward opaque. The previous attempt used `.regularMaterial` on a PALE backdrop, which read as a
    /// solid white card — the exact failure this replaces. Monochrome throughout: no hue, no colour-coding —
    /// the translucency and the hairlines carry the card shape (house rule).
    func translucentCardList() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(DarkGlassBackdrop())
            .listRowBackground(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.ultraThinMaterial)
                    // A whisper of white over the frost lifts the pane off the dark ground so the card reads
                    // as a glass surface, not a hole in the backdrop — without tipping toward opaque.
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white.opacity(0.05))
                    )
                    .overlay(
                        // A gradient glass RIM — brighter at the top edge (where light catches a glass lip),
                        // fading down the sides. This top highlight is what reads as "a pane of glass" rather
                        // than a flat fill. White at low opacity so it's a lit edge, never a colour.
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.35), Color.white.opacity(0.08)],
                                    startPoint: .top, endPoint: .bottom),
                                lineWidth: 1)
                    )
                    // Soft elevation so the frosted card floats above the backdrop glows.
                    .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 4)
                    .padding(.vertical, 2)
                    .padding(.horizontal, 1)
            )
            .environment(\.colorScheme, .dark)
            // Match the navigation bar to the dark plate: a translucent dark toolbar with light title +
            // bar-button text, so the title doesn't read as a light strip floating over the dark glass.
            // `.automatic` visibility keeps the bar's own blur, just re-schemed dark.
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(DarkGlassBackdrop.barTint, for: .navigationBar)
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
