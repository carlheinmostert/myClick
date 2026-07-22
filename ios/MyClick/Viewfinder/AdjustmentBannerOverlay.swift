import SwiftUI

/// Temporary top-center Zoom / Exposure readout (locked option A).
///
/// Overlay only — never baked into saved media. Leaf observation of `ZoomController` +
/// `FocusController` so high-frequency factor / EV ticks do not invalidate `ViewfinderView`
/// / `RingNavShell` (AF99c).
///
/// Pull-expand drag tip is a separate coach-card overlay (`PullExpandDragTipOverlay`) —
/// not this glass pill.
enum AdjustmentBannerKind: Equatable {
    case zoom
    case exposure
}

enum AdjustmentBannerTiming {
    /// Hold after gesture release before fade starts (mock ~420 ms).
    static let lingerSeconds: TimeInterval = 0.4
    /// Fade-out duration after linger.
    static let fadeSeconds: TimeInterval = 0.38
}

enum AdjustmentBannerLogic {
    /// Live kind while a gesture is active. EV wins if both were somehow true (ownership
    /// normally makes that impossible).
    static func liveKind(zoomGesturing: Bool, evGesturing: Bool) -> AdjustmentBannerKind? {
        if evGesturing { return .exposure }
        if zoomGesturing { return .zoom }
        return nil
    }
}

struct AdjustmentBannerOverlay: View {
    @ObservedObject var zoom: ZoomController
    @ObservedObject var focus: FocusController

    @State private var presentedKind: AdjustmentBannerKind?
    @State private var opacity: Double = 0
    @State private var lingerTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                if let kind = presentedKind {
                    banner(kind: kind)
                        .padding(.top, topPadding(safeTop: proxy.safeAreaInsets.top))
                        .opacity(opacity)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("viewfinder.adjustment-banner")
                        .accessibilityLabel(accessibilityLabel(kind: kind))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .onAppear { syncToState(animated: false) }
        .onChange(of: zoom.isGestureActive) { _, _ in syncToState(animated: true) }
        .onChange(of: focus.isEVGestureActive) { _, _ in syncToState(animated: true) }
    }

    @ViewBuilder
    private func banner(kind: AdjustmentBannerKind) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(kindLabel(kind))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(kindLabelColor(kind))
            Text(figureText(kind))
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
            Capsule(style: .continuous)
                .fill(Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255).opacity(0.55))
        }
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 9, x: 0, y: 6)
    }

    private func kindLabel(_ kind: AdjustmentBannerKind) -> String {
        switch kind {
        case .zoom: return "Zoom"
        case .exposure: return "Exposure"
        }
    }

    private func kindLabelColor(_ kind: AdjustmentBannerKind) -> Color {
        switch kind {
        case .zoom:
            return Color.white.opacity(0.78)
        case .exposure:
            return ZoomFactorChrome.opticalStopColor
        }
    }

    private func figureText(_ kind: AdjustmentBannerKind) -> String {
        switch kind {
        case .zoom:
            return ZoomFactorChrome.formatCapsule(zoom.factor)
        case .exposure:
            return FocusMath.formatEVFigure(focus.exposureBias)
        }
    }

    private func accessibilityLabel(kind: AdjustmentBannerKind) -> String {
        "\(kindLabel(kind)) \(figureText(kind))"
    }

    /// Top-center under Dynamic Island / status, below the pull. When AE/AF LOCK is up,
    /// sit below the lock chip.
    private func topPadding(safeTop: CGFloat) -> CGFloat {
        let belowPull = max(safeTop, 12) + 48
        if focus.mode == .locked {
            return belowPull + 28
        }
        return belowPull
    }

    private func syncToState(animated: Bool) {
        let next = AdjustmentBannerLogic.liveKind(
            zoomGesturing: zoom.isGestureActive,
            evGesturing: focus.isEVGestureActive)

        if let next {
            cancelLinger()
            let switching = presentedKind != next
            presentedKind = next
            if animated {
                withAnimation(.easeOut(duration: switching ? 0.18 : 0.22)) { opacity = 1 }
            } else {
                opacity = 1
            }
            return
        }

        guard presentedKind != nil, opacity > 0 else {
            presentedKind = nil
            return
        }
        scheduleLingerThenFade()
    }

    private func scheduleLingerThenFade() {
        cancelLinger()
        lingerTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(AdjustmentBannerTiming.lingerSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if AdjustmentBannerLogic.liveKind(
                zoomGesturing: zoom.isGestureActive,
                evGesturing: focus.isEVGestureActive) != nil {
                return
            }
            fadeOutNow(animated: true)
        }
    }

    private func fadeOutNow(animated: Bool) {
        cancelLinger()
        let duration = animated ? AdjustmentBannerTiming.fadeSeconds : 0.01
        withAnimation(.easeOut(duration: duration)) {
            opacity = 0
        }
        lingerTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if AdjustmentBannerLogic.liveKind(
                zoomGesturing: zoom.isGestureActive,
                evGesturing: focus.isEVGestureActive) == nil {
                presentedKind = nil
            }
        }
    }

    private func cancelLinger() {
        lingerTask?.cancel()
        lingerTask = nil
    }
}
