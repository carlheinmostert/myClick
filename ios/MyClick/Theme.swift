import SwiftUI
import UIKit

extension Color {
    /// Provisional brand accent (homefit coral #FF6B35). Single source of truth; the final
    /// myClick accent is pending the brand sprint. Change here only.
    static let brandAccent = Color(red: 1.0, green: 107.0 / 255.0, blue: 53.0 / 255.0)

    /// The review-screen control accent — the orange the sorting-table edge docks (Save/Discard) are
    /// painted in (issue #38). Carl locked this value (#F48C37) in the animation prototype, distinct
    /// from the provisional `brandAccent` coral above; it is the colour the rolled-lip dock gradient is
    /// computed around. When the brand sprint lands a final accent this can fold back into `brandAccent`.
    static let dockAccent = Color(red: 0xF4 / 255.0, green: 0x8C / 255.0, blue: 0x37 / 255.0)
}

/// The same provisional brand accent for UIKit layers (the build-45 marker annotation view inside the
/// scroll view's zooming content draws its handle buttons with this). Mirrors `Color.brandAccent`
/// exactly — change the RGB in ONE place if the brand-sprint accent lands.
let brandAccentUIColor = UIColor(red: 1.0, green: 107.0 / 255.0, blue: 53.0 / 255.0, alpha: 1.0)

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
}
