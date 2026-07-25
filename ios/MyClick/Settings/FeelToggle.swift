// MyClick/Settings/FeelToggle.swift
import SwiftUI

#if MYCLICK_DEVELOPER

// MARK: - FeelToggle — a developer toggle whose CODE DEFAULT is always on screen (AF84)

/// The boolean sibling of `FeelSlider`. `FeelSlider` shows a dial's shipped default and resets to it from ONE
/// `defaultValue`, so its readout and its reset can never disagree (the AF73 shape). The ~8 Settings > Developer
/// TOGGLES had no such signal: you could flip one — most dangerously `pauseDetectionDuringBurst`, whose code
/// default is TRUE — and nothing on screen told you you had drifted from what the app actually ships. Now that
/// the whole Developer section ships in Release and is only hidden at runtime (ADR-0047), that silence is a
/// real trap: a dev-flipped lever persists across a force-quit with no on-screen reminder that it is not the
/// default.
///
/// This makes the menu state the truth Carl asked for: the CODE DEFAULT, your VALUE (the switch), and a RESET.
/// `defaultValue` is one parameter feeding BOTH the "Default: On/Off" readout AND the reset action, so — exactly
/// like `FeelSlider` — the displayed default and the reset target are the same number and cannot drift apart.
/// Every caller passes the observable's own `default*` constant, never a literal, so each toggle's default has a
/// single home in `AppSettings`.
///
/// The default line is ALWAYS shown, matching or not, so the default is legible even when you have not touched
/// the switch. When the live value has DRIFTED from the default the line says so and the Reset control appears
/// (an action, so it takes the app's single blue accent); when the value matches, the line is a quiet secondary
/// note and there is nothing to reset.
struct FeelToggle: View {
    let title: String
    @Binding var isOn: Bool
    /// The shipped default — ALWAYS the observable's own `default*` constant, never a literal.
    let defaultValue: Bool
    /// Accessibility-id stem for the reset control, so a UI test can assert the drift affordance appears.
    let identifier: String

    private var drifted: Bool { isOn != defaultValue }
    private func label(_ v: Bool) -> String { v ? "On" : "Off" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(title, isOn: $isOn)
                .accessibilityIdentifier(identifier)
            HStack {
                Text(drifted
                     ? "Default: \(label(defaultValue)) · differs from default"
                     : "Default: \(label(defaultValue))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("\(identifier)-default")
                if drifted {
                    Spacer()
                    Button("Reset") { isOn = defaultValue }
                        .font(.footnote)
                        .accessibilityIdentifier("\(identifier)-reset")
                }
            }
        }
    }
}

#endif
