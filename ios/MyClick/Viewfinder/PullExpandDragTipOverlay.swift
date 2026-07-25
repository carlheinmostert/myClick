import SwiftUI

/// Brief non-modal tip after zoom-mode pull expand (“Drag up or down to zoom”).
///
/// Same Focus Mode coach **card** shell as the EV coach (`FocusModeCoachCardContent`) —
/// icon, title, body, material / radius / padding — but **no** Got it, no scrim, not
/// blocking. Lifetime host-owned (~1 s or clear on any touch).
/// Optical chips are independent and must stay clear of this tip.
enum PullExpandDragTipTiming {
    static let visibleSeconds: TimeInterval = 1.0
    static let fadeSeconds: TimeInterval = 0.18
}

enum PullExpandDragTipCopy {
    static let title = "Drag up or down to zoom"
    static let body = "Slide up to zoom in, down to zoom out — anywhere on the viewfinder."
}

struct PullExpandDragTipOverlay: View {
    var isActive: Bool
    /// Device-true safe-area top — same basis as the pull pin (`deviceSafeArea.top`).
    var safeTop: CGFloat
    /// Bottom edge of the pull (+ expanded chips) in this overlay’s coordinate space.
    /// When > 0, tip sits just below that edge; otherwise a conservative fallback.
    var pullBottomY: CGFloat = 0

    @State private var opacity: Double = 0

    var body: some View {
        GeometryReader { _ in
            ZStack(alignment: .top) {
                if opacity > 0.01 {
                    tipCard
                        .padding(.top, topPadding)
                        .padding(.horizontal, FocusModeCoachCard.outerGutter)
                        .opacity(opacity)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("viewfinder.pull-expand-drag-tip")
                        .accessibilityLabel(PullExpandDragTipCopy.title)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .onAppear { sync(animated: false) }
        .onChange(of: isActive) { _, _ in sync(animated: true) }
    }

    private var tipCard: some View {
        FocusModeCoachCardContent(
            title: PullExpandDragTipCopy.title,
            bodyText: PullExpandDragTipCopy.body,
            showsDismissButton: false)
    }

    /// Clear of the expanded optical chip row: prefer measured pull bottom + gap.
    private var topPadding: CGFloat {
        if pullBottomY > 1 {
            return pullBottomY + 12
        }
        // Pull at safeTop+8, Mid row height, +12 gap — never share the chip band.
        return max(safeTop, 12) + 8 + ZoomCapsuleView.rowHeight + 12
    }

    private func sync(animated: Bool) {
        let duration = animated ? PullExpandDragTipTiming.fadeSeconds : 0.01
        withAnimation(.easeOut(duration: duration)) {
            opacity = isActive ? 1 : 0
        }
    }
}
