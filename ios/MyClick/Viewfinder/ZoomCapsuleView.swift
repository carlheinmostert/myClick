import SwiftUI

/// Viewfinder pull capsule — Touch-trail icon F + zoom factor **or** EV figure.
///
/// Idle / zoom ownership: swipe icon + zoom factor (lens tone colors).
/// Focus chrome: same icon (stand-in) + `EV ±x.x` in fixed gold.
///
/// Zoom-mode tap expands optical presets trailing (not a modal coach). EV-mode tap
/// still opens the exposure coach via `onCapsuleTap`.
///
/// Metrics match mock **Mid** (Carl 2026-07-22): row 33 / type 14 / icon 21
/// (~halfway Compact→Comfort). Compact (28/12/18) felt too small on device;
/// rejected ~2× (56/24/36) was too large.
struct ZoomCapsuleView: View {
    enum Content: Equatable {
        case zoom(factor: CGFloat, tone: ZoomFactorTone)
        case exposure(bias: Float)
    }

    /// Fixed pull-row height so expand / zoom↔EV never change vertical metrics (mock Mid).
    static let rowHeight: CGFloat = 33
    static let iconSide: CGFloat = 21
    static let figureFontSize: CGFloat = 14
    static let iconFigureSpacing: CGFloat = 6
    static let capsuleHorizontalPadding: CGFloat = 10
    static let chipSpacing: CGFloat = 5
    static let chipHorizontalPadding: CGFloat = 11
    static let chipVerticalPadding: CGFloat = 6
    static let presetsExpandedMaxWidth: CGFloat = 560
    static let presetsLeadingGap: CGFloat = 9

    let content: Content
    /// Slight bloom while a zoom or EV drag is active (mock “mode-active”).
    var isGestureActive: Bool = false
    /// Optical preset row expanded (zoom mode only).
    var isExpanded: Bool = false
    var opticalStops: [CGFloat] = []
    var currentZoomFactor: CGFloat = 1
    var onCapsuleTap: () -> Void
    var onSelectOpticalStop: (CGFloat) -> Void = { _ in }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            capsuleButton

            // Always keep the trailing slot in the tree (zero width when collapsed / EV)
            // so content swaps and expand only grow trailing — never reflow the capsule origin.
            presetRow
                .frame(maxWidth: presetsVisible ? Self.presetsExpandedMaxWidth : 0, alignment: .leading)
                .opacity(presetsVisible ? 1 : 0)
                .padding(.leading, presetsVisible ? Self.presetsLeadingGap : 0)
                .frame(height: Self.rowHeight)
                .clipped()
                .allowsHitTesting(presetsVisible)
                .accessibilityHidden(!presetsVisible)
                .animation(.spring(response: 0.28, dampingFraction: 0.86), value: presetsVisible)
        }
        .frame(height: Self.rowHeight, alignment: .leading)
        .background {
            GeometryReader { geo in
                Color.clear.preference(
                    key: ZoomCapsuleFrameKey.self,
                    value: geo.frame(in: .named(ViewfinderZoomCoordinateSpace.name)))
            }
        }
    }

    private var presetsVisible: Bool {
        if case .zoom = content { return isExpanded }
        return false
    }

    private var capsuleButton: some View {
        let ink = inkColor
        return Button(action: onCapsuleTap) {
            HStack(spacing: Self.iconFigureSpacing) {
                ZoomSwipeVerticalIcon()
                    .frame(width: Self.iconSide, height: Self.iconSide)
                    .foregroundStyle(ink)
                    .accessibilityHidden(true)

                Text(figureText)
                    .font(.system(size: Self.figureFontSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    // Capsule intentionally resizes to fit its content — the label sizes to
                    // itself so the pill grows/shrinks as the value changes and when it swaps
                    // between the zoom factor and the EV readout. `fixedSize` prevents the
                    // label being truncated as the capsule sizes to content.
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, Self.capsuleHorizontalPadding)
            .frame(height: Self.rowHeight)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.black.opacity(isGestureActive ? 0.62 : 0.45))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(
                        isGestureActive
                            ? Color.white.opacity(0.28)
                            : Color.white.opacity(0.14),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("viewfinder.zoom-capsule")
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityHint(accessibilityHintText)
        .accessibilityAddTraits(isExpanded ? .isSelected : [])
    }

    private var presetRow: some View {
        HStack(spacing: Self.chipSpacing) {
            ForEach(opticalStops, id: \.self) { stop in
                let isCurrent = abs(stop - currentZoomFactor) < ZoomMath.lensEpsilon
                Button {
                    onSelectOpticalStop(stop)
                } label: {
                    Text(ZoomFactorChrome.formatPresetChip(stop))
                        .font(.system(size: Self.figureFontSize, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(ZoomFactorChrome.opticalStopColor)
                        .padding(.horizontal, Self.chipHorizontalPadding)
                        .padding(.vertical, Self.chipVerticalPadding)
                        .frame(minHeight: Self.rowHeight)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    isCurrent
                                        ? ZoomFactorChrome.opticalStopColor.opacity(0.22)
                                        : Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
                                            .opacity(0.55)
                                )
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(
                                    isCurrent
                                        ? ZoomFactorChrome.opticalStopColor.opacity(0.55)
                                        : Color.white.opacity(0.18),
                                    lineWidth: 1
                                )
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("viewfinder.zoom-preset.\(ZoomFactorChrome.formatPresetChip(stop))")
                .accessibilityLabel("Zoom \(ZoomFactorChrome.formatCapsule(stop))")
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
    }

    private var inkColor: Color {
        switch content {
        case .zoom(_, let tone):
            return ZoomFactorChrome.capsuleForeground(tone)
        case .exposure:
            return ZoomFactorChrome.opticalStopColor
        }
    }

    private var figureText: String {
        switch content {
        case .zoom(let factor, _):
            return ZoomFactorChrome.formatCapsule(factor)
        case .exposure(let bias):
            return FocusMath.formatEV(bias)
        }
    }

    private var accessibilityLabelText: String {
        switch content {
        case .zoom(let factor, _):
            return "Zoom \(ZoomFactorChrome.formatCapsule(factor))"
        case .exposure(let bias):
            return "Exposure \(FocusMath.formatEV(bias))"
        }
    }

    private var accessibilityHintText: String {
        switch content {
        case .zoom:
            return isExpanded
                ? "Collapses optical zoom presets"
                : "Expands optical zoom presets"
        case .exposure:
            return "Shows how to drag to adjust exposure"
        }
    }
}

/// Named coordinate space shared by the zoom gesture layer and capsule frame preference.
enum ViewfinderZoomCoordinateSpace {
    static let name = "viewfinder.zoom"
}

/// Compact zoom factor drawn on the viewfinder shutter disc only (not pill miniatures).
struct ZoomShutterFactorLabel: View {
    let factor: CGFloat
    let tone: ZoomFactorTone

    var body: some View {
        let ink = ZoomFactorChrome.shutterForeground(tone)
        Text(ZoomFactorChrome.formatShutter(factor))
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(ink)
            .shadow(color: shutterHalo(tone), radius: tone == .opticalStop ? 1.2 : 0.6, x: 0, y: 0)
            .shadow(color: Color.black.opacity(tone == .between ? 0 : 0.45), radius: 0, x: 0, y: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func shutterHalo(_ tone: ZoomFactorTone) -> Color {
        switch tone {
        case .opticalStop: return Color.black.opacity(0.75)
        case .digital: return Color.black.opacity(0.55)
        case .between: return .clear
        }
    }
}

/// Observes zoom + focus chrome and draws the pull when Settings / gesture / focus chrome say so.
/// Leaf observation so factor / EV ticks do not need to be read in `ViewfinderView`’s body (AF99c).
///
/// Zoom-mode capsule tap expands optical presets (chips stay until chip / outside tap).
/// Focus / EV mode capsule tap still opens the exposure coach.
struct ViewfinderZoomCapsuleHost: View {
    @ObservedObject var zoom: ZoomController
    @ObservedObject var focus: FocusController
    let showZoomPill: Bool
    @Binding var isPullExpanded: Bool
    var onFlashDragHint: () -> Void
    var onClearDragHint: () -> Void
    var onShowExposureCoach: () -> Void

    var body: some View {
        Group {
            if ZoomPillVisibility.isVisible(
                showZoomPill: showZoomPill,
                isZoomGesturing: zoom.isGestureActive,
                focusChromeVisible: focus.isChromeVisible)
            {
                ZoomCapsuleView(
                    content: capsuleContent,
                    isGestureActive: zoom.isGestureActive || focus.isEVGestureActive,
                    isExpanded: isPullExpanded && !focus.isChromeVisible,
                    opticalStops: zoom.opticalStops,
                    currentZoomFactor: zoom.factor,
                    onCapsuleTap: handleCapsuleTap,
                    onSelectOpticalStop: selectOpticalStop)
            } else {
                // Clear stale ignore rect so a hidden capsule cannot keep eating drag hits.
                Color.clear
                    .frame(width: 0, height: 0)
                    .preference(key: ZoomCapsuleFrameKey.self, value: .zero)
            }
        }
        .onChange(of: focus.isChromeVisible) { _, chrome in
            if chrome { collapsePull(clearHint: true) }
        }
    }

    private var capsuleContent: ZoomCapsuleView.Content {
        if focus.isChromeVisible {
            return .exposure(bias: focus.exposureBias)
        }
        return .zoom(
            factor: zoom.factor,
            tone: ZoomFactorChrome.tone(
                isDigital: zoom.isDigital,
                isOnOpticalStop: zoom.isOnOpticalStop))
    }

    private func handleCapsuleTap() {
        if focus.isChromeVisible {
            collapsePull(clearHint: true)
            onShowExposureCoach()
            return
        }
        // Zoom mode: expand / collapse optical presets — not the modal coach.
        if isPullExpanded {
            collapsePull(clearHint: true)
            return
        }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            isPullExpanded = true
        }
        onFlashDragHint()
        Haptics.selectionTick()
    }

    private func selectOpticalStop(_ stop: CGFloat) {
        zoom.setFactor(stop, animated: true)
        Haptics.selectionTick()
        collapsePull(clearHint: true)
    }

    private func collapsePull(clearHint: Bool) {
        if isPullExpanded {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                isPullExpanded = false
            }
        }
        if clearHint { onClearDragHint() }
    }
}

/// Observes a zoom chrome source and draws the always-on shutter factor label.
struct ViewfinderZoomShutterFactorHost<Source: ObservableObject & ZoomChromeSource>: View {
    @ObservedObject var source: Source

    var body: some View {
        ZoomShutterFactorLabel(
            factor: source.factor,
            tone: ZoomFactorChrome.tone(
                isDigital: source.isDigital,
                isOnOpticalStop: source.isOnOpticalStop))
    }
}

/// Touch-trail icon F — finger-dot + vertical trail + N/S chevrons.
/// Geometry matches `docs/mockups/assets/icon-swipe-vertical.svg` (24×24 optical grid).
/// Catalog asset: `IconSwipeVertical` (template). Drawn via Canvas so tint tracks `foregroundStyle`.
struct ZoomSwipeVerticalIcon: View {
    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height)
            let scale = s / 24
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * scale, y: y * scale)
            }

            var chevronUp = Path()
            chevronUp.move(to: p(8.3, 5.15))
            chevronUp.addLine(to: p(12, 1.8))
            chevronUp.addLine(to: p(15.7, 5.15))

            var trailUp = Path()
            trailUp.move(to: p(12, 6.4))
            trailUp.addLine(to: p(12, 9.5))

            var trailDown = Path()
            trailDown.move(to: p(12, 14.5))
            trailDown.addLine(to: p(12, 17.6))

            var chevronDown = Path()
            chevronDown.move(to: p(8.3, 18.85))
            chevronDown.addLine(to: p(12, 22.2))
            chevronDown.addLine(to: p(15.7, 18.85))

            let stroke = StrokeStyle(lineWidth: 2.1 * scale, lineCap: .round, lineJoin: .round)
            context.stroke(chevronUp, with: .foreground, style: stroke)
            context.stroke(trailUp, with: .foreground, style: stroke)
            context.fill(
                Path(ellipseIn: CGRect(
                    x: (12 - 2.35) * scale,
                    y: (12 - 2.35) * scale,
                    width: 4.7 * scale,
                    height: 4.7 * scale)),
                with: .foreground)
            context.stroke(trailDown, with: .foreground, style: stroke)
            context.stroke(chevronDown, with: .foreground, style: stroke)
        }
        .accessibilityHidden(true)
    }
}
