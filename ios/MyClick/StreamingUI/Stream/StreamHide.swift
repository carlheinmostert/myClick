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
        Button(action: onTap) {
            Image(systemName: hidden ? "eye" : "eye.slash")
                .resizable().scaledToFit()
                .frame(width: size, height: size)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
                .frame(width: size + 12, height: size + 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hidden ? "Unhide photo" : "Hide photo")
    }
}

enum StreamHideHUDPlacement {
    case screenLeadingCenter(leadingInset: CGFloat = 14)
    case photoTopLeading
}

struct StreamHideHUD: View {
    let hidden: Bool
    let placement: StreamHideHUDPlacement
    var activationProgress: CGFloat = 0
    let onTap: () -> Void

    var body: some View {
        switch placement {
        case .photoTopLeading:
            HideButton(hidden: hidden, onTap: onTap)
        case .screenLeadingCenter(let inset):
            HStack(spacing: 0) {
                SideDropTargetChrome(label: "Hide",
                                     progress: activationProgress,
                                     tint: .white) {
                    HideButton(hidden: hidden, onTap: onTap)
                }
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
    var isAccumulating: Bool = false
    var activationProgress: CGFloat = 0
    let placement: StreamHeartHUDPlacement
    let onTap: () -> Void

    var body: some View {
        switch placement {
        case .photoTopTrailing:
            HeartButton(filled: filled, fillFraction: fillFraction,
                        isAccumulating: isAccumulating, onTap: onTap)
        case .screenTrailingCenter(let inset):
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                SideDropTargetChrome(label: "Love",
                                     progress: activationProgress,
                                     tint: StreamHeart.fillColour) {
                    HeartButton(filled: filled, fillFraction: fillFraction,
                                isAccumulating: isAccumulating, onTap: onTap)
                }
                    .padding(.trailing, inset)
            }
        }
    }
}

private struct SideDropTargetChrome<Content: View>: View {
    let label: String
    let progress: CGFloat
    let tint: Color
    let content: Content

    init(label: String, progress: CGFloat, tint: Color, @ViewBuilder content: () -> Content) {
        self.label = label
        self.progress = progress
        self.tint = tint
        self.content = content()
    }

    private var clampedProgress: CGFloat { min(1, max(0, progress)) }

    var body: some View {
        let p = clampedProgress
        if p > 0.001 {
            ZStack {
                content
                    .scaleEffect(1 + p * 0.38)
                    .shadow(color: tint.opacity(0.38 * Double(p)), radius: 12 * p)

                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                    .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 1)
                    .opacity(0.2 + Double(p) * 0.8)
                    .offset(y: 28 + p * 5)
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 26)
            .background {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .opacity(Double(p) * 0.75)
            }
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: p)
        } else {
            content
        }
    }
}
