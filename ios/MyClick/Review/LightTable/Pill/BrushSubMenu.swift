import SwiftUI

/// THE CONTEXTUAL BRUSH SUB-MENU (redesign 2026-07-08 — item 3). The touch-up brush is no longer a flat,
/// always-visible pill toggle (the retired `refineFocus` chip). Instead each per-photo edit MODE — Depth of
/// field and Remove person — raises this one-row sub-menu directly under the floating pill, MIRRORING the
/// Styles rack's UX: the host hands it to `FloatingToolPill.cascade`, which folds it into the pill's single
/// container so it rises from the bottom as a seamless extension (same fill, same clip, no seam). It is only
/// ever present while its mode is active — it disappears the instant the mode turns off or the other mode
/// takes over (the host computes which cascade, if any, to supply).
///
/// The brush is a MENU BUTTON, not an auto-armed status light: tapping it ARMS the shared touch-up brush,
/// tapping again disarms. It NEVER auto-arms when the mode turns on — pan/zoom stays the default until the
/// user reaches for the brush. When armed the chip shows the blue action accent (a filled tint + accent
/// ring); disarmed it is the monochrome hollow chip the cascade uses elsewhere.
///
/// DOMAIN-FREE: it knows only "is the brush armed" + a tap closure + a per-mode caption. DoF passes "Refine
/// focus"; Remove passes "Erase brush". The chip cosmetic (44pt round disc, accent-when-active ring) matches
/// `MultiLevelSelectBar`'s chips so the two racks read as one family.
struct BrushSubMenu: View {
    /// Whether the shared touch-up brush is currently ARMED (drives the blue active state).
    let armed: Bool
    /// The short caption under the chip naming what the brush does in this mode ("Refine focus" / "Erase brush").
    let caption: String
    /// Stable id fragment for the accessibility identifier, so a UI test can target the right mode's button.
    let modeID: String
    /// Tap the brush button — the host toggles the shared armed flag (explicit arm/disarm, never auto).
    let onTap: () -> Void

    private static let chipDiameter: CGFloat = 44

    var body: some View {
        // ONE cascade row — the same padding + chip metrics as `MultiLevelSelectBar.cascadeRow`, so it folds
        // seamlessly into the pill's container beneath the bar row. No background / corners of its own; it
        // inherits the pill's fill + clip (exactly like the Styles cascade rows).
        HStack(spacing: 8) {
            Button(action: onTap) {
                VStack(spacing: 5) {
                    ZStack {
                        Circle()
                            .fill(armed ? Color.accentColor.opacity(0.9) : Color.white.opacity(0.06))
                        Image(systemName: "paintbrush.pointed.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(armed ? Color.white : Color.white.opacity(0.92))
                    }
                    .frame(width: Self.chipDiameter, height: Self.chipDiameter)
                    .clipShape(Circle())
                    .overlay(
                        Circle().stroke(armed ? Color.accentColor : Color.white.opacity(0.35),
                                        lineWidth: armed ? 3 : 1.5)
                    )
                    .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)

                    Text(caption)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(armed ? Color.accentColor : Color.white.opacity(0.85))
                        .fixedSize()
                }
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityIdentifier("brushSubMenu.\(modeID).brush")
            .accessibilityLabel("Touch-up brush")
            .accessibilityValue(armed ? "Armed" : "Off")
            .accessibilityAddTraits(armed ? [.isButton, .isSelected] : .isButton)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        // C24 — the row carries no background of its own (it inherits the pill container's fill + clip), so in
        // the pill it is already inside the container's claim. It claims anyway, for the same reason it draws its
        // own chip: the row is a standalone view and the next host to mount it must not have to remember that a
        // window-level tap observer exists. Claiming twice costs one rect test.
        .claimsChromeTouches("toolbar.cascade.brush.\(modeID)")
        .accessibilityIdentifier("brushSubMenu.\(modeID)")
    }
}
