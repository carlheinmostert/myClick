import SwiftUI

/// Which surface the status strip is on. The strip DISCRIMINATES BY MODE (Carl): the viewfinder cares
/// about the microphone; the light table (review) cares about mute too AND about the floating tool
/// pill's toggles — the "Manual obscure" toggle (default off) and "Markers" (default on), see the
/// 2026-06-14 tool-pill handover. Adding a surface here is how a new mode opts into its own glyphs.
enum CameraSurface {
    case viewfinder
    case lightTable
}

/// One glyph in the heads-up status strip. BOTH states of a toggle yield a glyph (the strip reflects
/// the current STATE, not just the non-default state, per Carl's correction) — only the symbol changes
/// between states. `id` is stable across states so SwiftUI animates the symbol in place.
///
/// ONE SOURCE OF TRUTH (item 8). A `StatusGlyph` is DERIVED from a `ToggleSpec` (the single catalogue the
/// card reads too), so the HUD glyph and the card tile for the same toggle can never drift again — they
/// resolve the same symbol + the same plain-English meaning from one definition.
///
/// NO COLOUR (item 7). The old `isAccent` highlight is GONE. Colour no longer encodes state anywhere on the
/// HUD. State reads STRUCTURALLY instead — one consistent rule for every toggle on both surfaces:
///   - ON  -> the FILLED symbol variant, drawn at FULL opacity.
///   - OFF -> the OUTLINE symbol variant, drawn slightly DIMMER.
/// "True always looks one way, false always the other, everywhere." The words (the accessibility `label`,
/// sourced from the spec's `meaning`) carry the state too, so the colour-free design is never ambiguous.
struct StatusGlyph: Equatable, Identifiable {
    let id: String
    let systemName: String
    /// Whether this glyph's toggle is ON — drives the structural ON/OFF treatment (full vs dimmed), NOT a hue.
    let on: Bool
    let label: String

    /// Build a HUD glyph for a toggle's current state from its single-source-of-truth `ToggleSpec` (item 8).
    /// The symbol comes from `spec.glyph(on:)` (filled when on, outline when off — the one rule, item 7), the
    /// accessibility label from `spec.meaning(on:)` prefixed with the control name, and the id is the spec's id
    /// (so the SAME toggle has the SAME id on the card and the HUD). One definition, two consumers.
    static func from(_ spec: ToggleSpec, on: Bool) -> StatusGlyph {
        StatusGlyph(id: spec.id,
                    systemName: spec.glyph(on: on),
                    on: on,
                    label: "\(spec.name): \(spec.meaning(on: on))")
    }

    /// The microphone / mute glyph — a thin convenience over `from(.mic, on:)`.
    static func microphone(enabled: Bool) -> StatusGlyph { .from(.mic, on: enabled) }
    /// The "Manual obscure" glyph — a thin convenience over `from(.manualObscure, on:)`.
    static func manualObscure(on: Bool) -> StatusGlyph { .from(.manualObscure, on: on) }
    /// The "Markers" glyph — a thin convenience over `from(.markers, on:)`.
    static func markers(on: Bool) -> StatusGlyph { .from(.markers, on: on) }
}

/// The PURE "which glyphs, in which order" rule — Carl's mode discrimination, kept as a unit-testable
/// table rather than logic buried in a view body (the same pattern as `CameraSession.orientation(for:)`
/// and `ViewfinderModel.glyphAngle(for:)`). Each surface returns only the glyphs RELEVANT to it.
enum CameraStatus {
    /// `manualObscureOn` / `markersOn` are the floating tool pill's two Light Table toggle states
    /// (defaults match the pill spec: Manual obscure OFF, Markers ON). They are ignored by the
    /// viewfinder, which has no such tools, so the viewfinder call site need not pass them.
    static func glyphs(for surface: CameraSurface,
                       micEnabled: Bool,
                       manualObscureOn: Bool = false,
                       markersOn: Bool = true) -> [StatusGlyph] {
        switch surface {
        case .viewfinder:
            // Taking pictures: only the mic state is relevant.
            return [.microphone(enabled: micEnabled)]
        case .lightTable:
            // Reviewing: mute, plus the tool pill's Manual obscure and Markers toggles. INTEGRATION
            // POINT for feat/floating-tool-pill: mount `CameraStatusStrip` on the Light Table view and
            // feed `manualObscureOn` / `markersOn` from the pill's shared (strip+loupe) toggle state.
            return [.microphone(enabled: micEnabled),
                    .manualObscure(on: manualObscureOn),
                    .markers(on: markersOn)]
        }
    }
}

/// A small, always-on row of status glyphs — a heads-up display of the camera's environment state.
/// Deliberately quiet: small, low-key, and `.allowsHitTesting(false)` so it never intercepts a tap.
/// The caller supplies the already-filtered glyph set (via `CameraStatus.glyphs(for:...)`) and the
/// counter-rotation that keeps icon glyphs upright when the phone turns (build 56 rule: icons rotate
/// to stay upright, text does not — these are icons).
///
/// MONOCHROME (item 7). Every glyph is plain white; state reads from the FILLED-vs-OUTLINE symbol and a
/// full-vs-dimmed opacity, never from the brand accent (held entirely in reserve now).
struct CameraStatusStrip: View {
    let glyphs: [StatusGlyph]
    var glyphRotation: Angle = .zero

    var body: some View {
        HStack(spacing: 10) {
            ForEach(glyphs) { glyph in
                Image(systemName: glyph.systemName)
                    .font(.footnote.weight(.semibold))
                    // NO colour: state is the filled/outline symbol (from the spec) plus full-vs-dimmed
                    // opacity. ON = full white; OFF = a quieter white. Consistent for every toggle, both
                    // surfaces — the brand accent encodes nothing here any more.
                    .foregroundStyle(.white.opacity(glyph.on ? 0.95 : 0.55))
                    .rotationEffect(glyphRotation)
                    .animation(.easeInOut(duration: 0.25), value: glyphRotation)
                    .accessibilityLabel(glyph.label)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.black.opacity(0.4), in: Capsule())
        .allowsHitTesting(false)
    }
}
