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
/// the current STATE, not just the non-default state, per Carl's correction) — only the symbol and
/// tint change between states. `id` is stable across states so SwiftUI animates the symbol in place.
struct StatusGlyph: Equatable, Identifiable {
    let id: String
    let systemName: String
    let isAccent: Bool
    let label: String

    // Tint convention: `isAccent` highlights the ATTENTION-WORTHY state (the one you'd want to notice
    // at a glance), not simply the non-default one — mic claiming audio, manual-obscure placement
    // armed, markers hidden. The SF Symbol names are provisional/design-tunable (the brand sprint /
    // design will finalise them), as elsewhere in this codebase.

    /// The microphone glyph. Muted (default) reads as a slashed mic in plain white ("other audio keeps
    /// playing"); on reads as a filled mic in the accent colour.
    static func microphone(enabled: Bool) -> StatusGlyph {
        enabled
            ? StatusGlyph(id: "mic", systemName: "mic.fill", isAccent: true,
                          label: "Microphone on")
            : StatusGlyph(id: "mic", systemName: "mic.slash.fill", isAccent: false,
                          label: "Microphone muted, other audio keeps playing")
    }

    /// The tool pill's "Manual obscure" toggle (default OFF). ON makes tap-to-place modal, so it is the
    /// attention-worthy state (accent): a stray tap will drop a mask. OFF is the quiet default.
    static func manualObscure(on: Bool) -> StatusGlyph {
        on
            ? StatusGlyph(id: "manualObscure", systemName: "hand.draw.fill", isAccent: true,
                          label: "Manual obscure on, tap a photo to place a mask")
            : StatusGlyph(id: "manualObscure", systemName: "hand.draw", isAccent: false,
                          label: "Manual obscure off")
    }

    /// The tool pill's "Markers" toggle (default ON — shows the obscuring footprint, never the faces).
    /// ON is the quiet default; OFF (no footprint drawn) is the attention-worthy state (accent), since
    /// it changes what you see on the table.
    static func markers(on: Bool) -> StatusGlyph {
        on
            ? StatusGlyph(id: "markers", systemName: "rectangle.dashed", isAccent: false,
                          label: "Markers on, obscuring footprint shown")
            : StatusGlyph(id: "markers", systemName: "rectangle.slash", isAccent: true,
                          label: "Markers off, obscuring footprint hidden")
    }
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
struct CameraStatusStrip: View {
    let glyphs: [StatusGlyph]
    var glyphRotation: Angle = .zero

    var body: some View {
        HStack(spacing: 10) {
            ForEach(glyphs) { glyph in
                Image(systemName: glyph.systemName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(glyph.isAccent ? Color.brandAccent : .white.opacity(0.9))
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
