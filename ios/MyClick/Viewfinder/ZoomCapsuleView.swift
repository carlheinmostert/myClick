import SwiftUI

/// Viewfinder zoom capsule (variant G) — Touch-trail icon F + factor only.
///
/// Tap → `onCapsuleTap` (host presents the coach). Visibility is owned by the
/// host via `ZoomPillVisibility` + Settings › Show zoom pill.
struct ZoomCapsuleView: View {
    let factor: CGFloat
    let tone: ZoomFactorTone
    /// Slight bloom while a zoom drag/pinch is active (mock “mode-active”).
    var isGestureActive: Bool = false
    var onCapsuleTap: () -> Void

    var body: some View {
        let ink = ZoomFactorChrome.capsuleForeground(tone)
        Button(action: onCapsuleTap) {
            HStack(spacing: 5) {
                ZoomSwipeVerticalIcon()
                    .frame(width: 18, height: 18)
                    .foregroundStyle(ink)
                    .accessibilityHidden(true)

                Text(ZoomFactorChrome.formatCapsule(factor))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(ink)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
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
        .background {
            GeometryReader { geo in
                Color.clear.preference(
                    key: ZoomCapsuleFrameKey.self,
                    value: geo.frame(in: .named(ViewfinderZoomCoordinateSpace.name)))
            }
        }
        .accessibilityIdentifier("viewfinder.zoom-capsule")
        .accessibilityLabel("Zoom \(ZoomFactorChrome.formatCapsule(factor))")
        .accessibilityHint("Shows how to drag to zoom")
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

/// Observes a zoom chrome source and draws the capsule when Settings / gesture say so.
/// Leaf observation so factor ticks do not need to be read in `ViewfinderView`’s body (AF99c).
struct ViewfinderZoomCapsuleHost<Source: ObservableObject & ZoomChromeSource>: View {
    @ObservedObject var source: Source
    let showZoomPill: Bool
    var onCapsuleTap: () -> Void

    var body: some View {
        Group {
            if ZoomPillVisibility.isVisible(
                showZoomPill: showZoomPill,
                isZoomGesturing: source.isGestureActive)
            {
                ZoomCapsuleView(
                    factor: source.factor,
                    tone: ZoomFactorChrome.tone(
                        isDigital: source.isDigital,
                        isOnOpticalStop: source.isOnOpticalStop),
                    isGestureActive: source.isGestureActive,
                    onCapsuleTap: onCapsuleTap)
            } else {
                // Clear stale ignore rect so a hidden capsule cannot keep eating drag hits.
                Color.clear
                    .frame(width: 0, height: 0)
                    .preference(key: ZoomCapsuleFrameKey.self, value: .zero)
            }
        }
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
