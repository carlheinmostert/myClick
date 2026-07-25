import SwiftUI

/// Shared Focus Mode coach **card** chrome (material, radius, padding, title type).
/// Used by the non-modal pull-expand tip and the non-modal EV coach — never the
/// Zoom/Exposure adjustment-banner glass pill.
enum FocusModeCoachCard {
    static let cornerRadius: CGFloat = 20
    static let maxWidth: CGFloat = 300
    static let horizontalPadding: CGFloat = 22
    static let verticalPadding: CGFloat = 24
    static let outerGutter: CGFloat = 28
    static let strokeOpacity: Double = 0.22
    static let iconSize: CGFloat = 72
    static let contentSpacing: CGFloat = 16

    static var titleFont: Font { .title3.weight(.semibold) }
    static var bodyFont: Font { .subheadline }

    @ViewBuilder
    static func background<S: Shape>(_ shape: S) -> some View {
        shape.fill(.ultraThinMaterial)
    }

    static func stroke() -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .stroke(.white.opacity(strokeOpacity), lineWidth: 1)
    }
}

/// Shared coach-card interior: vertical swipe icon + title + body, optional Got it.
/// Tip variant: `showsDismissButton == false`. EV coach: `true`.
struct FocusModeCoachCardContent: View {
    let title: String
    let bodyText: String
    var showsDismissButton: Bool = false
    var onDismiss: (() -> Void)? = nil
    /// Accessibility id for the Got it control when shown.
    var dismissAccessibilityIdentifier: String = "zoom-coach-got-it"

    var body: some View {
        VStack(spacing: FocusModeCoachCard.contentSpacing) {
            ZoomSwipeVerticalIcon()
                .frame(width: FocusModeCoachCard.iconSize, height: FocusModeCoachCard.iconSize)
                .foregroundStyle(.white)
                .accessibilityHidden(true)

            Text(title)
                .font(FocusModeCoachCard.titleFont)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            Text(bodyText)
                .font(FocusModeCoachCard.bodyFont)
                .foregroundStyle(.white.opacity(0.88))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if showsDismissButton {
                Button("Got it") { onDismiss?() }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(Color.accentColor, in: Capsule())
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                    .accessibilityIdentifier(dismissAccessibilityIdentifier)
            }
        }
        .focusModeCoachCardChrome()
    }
}

extension View {
    /// Apply Focus Mode coach card chrome (rounded material + hairline stroke).
    func focusModeCoachCardChrome() -> some View {
        self
            .padding(.horizontal, FocusModeCoachCard.horizontalPadding)
            .padding(.vertical, FocusModeCoachCard.verticalPadding)
            .frame(maxWidth: FocusModeCoachCard.maxWidth)
            .background(
                FocusModeCoachCard.background(
                    RoundedRectangle(cornerRadius: FocusModeCoachCard.cornerRadius, style: .continuous)))
            .overlay(FocusModeCoachCard.stroke())
    }
}
