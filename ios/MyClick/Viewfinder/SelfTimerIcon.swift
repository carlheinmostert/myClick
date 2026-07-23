// MyClick/Viewfinder/SelfTimerIcon.swift
//
// Approach D · Clock hand — timer face + hand angle for delay + yellow digit badge when armed.
// Drawn in the same spirit as `ShutterModeIcon` so L1 / L2 stay one visual family.

import SwiftUI

/// Self-timer glyph for the viewfinder FT (design 2026-07-23, mockup approach D).
struct SelfTimerIcon: View {
    let delay: SelfTimerDelay
    let size: CGFloat
    /// Ink colour for the face / hand (follows pill well: white on hollow, black on filled).
    var tint: Color = .white

    var body: some View {
        ZStack(alignment: .topTrailing) {
            timerFace
                .frame(width: size, height: size)
            if let badge = delay.badgeText {
                Text(badge)
                    .font(.system(size: max(8, size * 0.28), weight: .heavy, design: .rounded))
                    .foregroundStyle(Color(red: 0.12, green: 0.12, blue: 0.14))
                    .padding(.horizontal, badge.count > 1 ? 3.5 : 4)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color(red: 0.98, green: 0.75, blue: 0.14))
                    )
                    .offset(x: size * 0.12, y: -size * 0.08)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        if delay.isArmed {
            return "Timer, \(delay.shortLabel)"
        }
        return "Timer, Off"
    }

    private var timerFace: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            let cx = canvasSize.width * 0.5
            let cy = canvasSize.height * 0.52
            let r = s * 0.30
            let line = max(1.4, s * 0.07)
            let handOpacity: Double = delay.isArmed ? 1.0 : 0.45

            var ring = Path()
            ring.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            context.stroke(ring, with: .color(tint), lineWidth: line)

            // Top button stem
            var stem = Path()
            stem.move(to: CGPoint(x: cx, y: cy - r - s * 0.14))
            stem.addLine(to: CGPoint(x: cx, y: cy - r - s * 0.02))
            context.stroke(
                stem, with: .color(tint),
                style: StrokeStyle(lineWidth: line, lineCap: .round))

            // Crown arc
            var crown = Path()
            crown.move(to: CGPoint(x: cx - s * 0.12, y: cy - r - s * 0.12))
            crown.addQuadCurve(
                to: CGPoint(x: cx + s * 0.12, y: cy - r - s * 0.12),
                control: CGPoint(x: cx, y: cy - r - s * 0.20))
            context.stroke(
                crown, with: .color(tint),
                style: StrokeStyle(lineWidth: line * 0.9, lineCap: .round))

            // Hand — angle from 12 o'clock, clockwise (mockup approach D).
            let angleDeg = -90.0 + delay.handAngleDegrees
            let rad = angleDeg * .pi / 180
            let handLen = r * 0.67
            let hx = cx + handLen * Foundation.cos(rad)
            let hy = cy + handLen * Foundation.sin(rad)
            var hand = Path()
            hand.move(to: CGPoint(x: cx, y: cy))
            hand.addLine(to: CGPoint(x: hx, y: hy))
            context.stroke(
                hand,
                with: .color(tint.opacity(handOpacity)),
                style: StrokeStyle(lineWidth: line * 0.95, lineCap: .round))

            let hub = Path(ellipseIn: CGRect(
                x: cx - s * 0.045, y: cy - s * 0.045,
                width: s * 0.09, height: s * 0.09))
            context.fill(hub, with: .color(tint.opacity(handOpacity)))
        }
    }
}
