import SwiftUI

// MARK: - StreamHide — per-photo hide-from-timeline (Row E)
//
// A pure on-device display filter: hiding removes a photo from the user's stream timeline (NOT from the relay /
// stream). Persisted in the encrypted display-cache sidecar alongside favourite / ViewTime — same privacy posture,
// never synced, no server write. Retention / heart behaviour is unchanged when a photo is hidden.

/// The per-photo hide/unhide control — a light eye / eye.slash icon with a subtle shadow for legibility on photos.
struct HideButton: View {
    /// True when the photo is currently hidden from the timeline (showing the unhide affordance).
    let hidden: Bool
    let onTap: () -> Void

    private let size: CGFloat = 22

    var body: some View {
        // FIX 1: the tap is owned by a real `UIControl` (`streamTapZone`) rather than a SwiftUI `Button`, so the
        // Stream grid's single-tap arbitration YIELDS to it (a SwiftUI Button never surfaces as a `UIControl`, so
        // the grid used to steal every hide-eye tap into 1-up). Same eye/eye.slash glyph as before.
        Image(systemName: hidden ? "eye" : "eye.slash")
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
            .frame(width: size + 12, height: size + 12)
            // FIX 3 — tap zone ~2× the glyph (100% margin all round), never below 44pt. The left-edge zone stays
            // clear of the cell centre, which keeps opening 1-up.
            .streamTapZone(diameter: max(44, size * 2),
                           accessibilityLabel: hidden ? "Unhide photo" : "Hide photo",
                           onTap: onTap)
    }
}

enum StreamHideHUDPlacement {
    case screenLeadingCenter(leadingInset: CGFloat = 14)
    case photoTopLeading
}

struct StreamHideHUD: View {
    let hidden: Bool
    let placement: StreamHideHUDPlacement
    let onTap: () -> Void

    var body: some View {
        switch placement {
        case .photoTopLeading:
            HideButton(hidden: hidden, onTap: onTap)
        case .screenLeadingCenter(let inset):
            HStack(spacing: 0) {
                HideButton(hidden: hidden, onTap: onTap)
                    .padding(.leading, inset)
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - StreamHeartHUD — ViewTime heart HUD placement (Heart Slice A chrome)

enum StreamHeartHUDPlacement {
    case photoTopTrailing
    case screenTrailingCenter(trailingInset: CGFloat = 14)
}

struct StreamHeartHUD: View {
    let filled: Bool
    let fillFraction: Double
    let placement: StreamHeartHUDPlacement
    let onTap: () -> Void

    var body: some View {
        switch placement {
        case .photoTopTrailing:
            HeartButton(filled: filled, fillFraction: fillFraction, onTap: onTap)
        case .screenTrailingCenter(let inset):
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                HeartButton(filled: filled, fillFraction: fillFraction, onTap: onTap)
                    .padding(.trailing, inset)
            }
        }
    }
}
