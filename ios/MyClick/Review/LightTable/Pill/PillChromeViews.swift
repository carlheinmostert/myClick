// MyClick/Review/LightTable/Pill/PillChromeViews.swift
//
// L1 icon-only chips and L2 captionStatus tiles for the redesigned Floating Tool Pill.
// Mirrors floating-toolbar-l2-mockup.html / ToolCard tile chrome. No bottom card.

import SwiftUI

/// L1 icon-only chip — glyph in a circular well; filled when on / branch open.
struct PillL1Chip: View {
    let node: PillNode
    let size: CGFloat
    var branchOpen: Bool = false
    var isRecording: Bool = false
    let onTap: () -> Void

    var body: some View {
        let on = node.kind == .branch ? branchOpen : node.isOn()
        let accent = node.kind == .branch && branchOpen
        Button(action: onTap) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Circle()
                        .fill(on ? (accent ? Color.accentColor : Color.white) : Color.white.opacity(0.12))
                        .overlay(Circle().stroke(.white.opacity(on ? 0 : 0.35), lineWidth: 1))
                    glyphContent(on: on, accent: accent)
                }
                .frame(width: size, height: size)
                if let badge = node.badge?(), badge > 0 {
                    Text("\(min(badge, 99))")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, badge > 9 ? 4 : 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.white))
                        .offset(x: 4, y: -4)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.l1.\(node.id)")
        .accessibilityLabel(a11yLabel(on: on))
    }

    @ViewBuilder
    private func glyphContent(on: Bool, accent: Bool) -> some View {
        let tint: Color = on ? (accent ? .white : .black) : .white
        switch node.glyph {
        case .custom(let kind):
            ToolIconView(kind: kind, on: on, tint: tint, size: size * 0.82)
        case .sfSymbol(let onName, let offName):
            Image(systemName: on ? onName : (offName ?? onName))
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(tint)
        case .shutter(let mode):
            ShutterModeIcon(mode: mode, size: size * 0.72, isRecording: isRecording)
        case .unset:
            Image(systemName: "ellipsis")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(tint)
        }
    }

    private func a11yLabel(on: Bool) -> String {
        switch node.kind {
        case .toggle: return "\(node.label), \(on ? "on" : "off")"
        case .branch: return "\(node.label), \(branchOpen ? "open" : "closed")"
        case .action: return node.label
        case .navigate: return node.label
        }
    }
}

/// L2 captionStatus tile — icon + caption + status (ToolCard-style).
struct PillL2Tile: View {
    let node: PillNode
    var armed: Bool = false
    var armProgress: CGFloat = 0
    var isRecording: Bool = false
    let onTap: () -> Void

    private let glyphSize: CGFloat = 46
    private let tileWidth: CGFloat = 88

    var body: some View {
        let on = node.isOn() || armed || (node.kind == .branch && false)
        Button(action: onTap) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(on || armed ? Color.white : Color.white.opacity(0.10))
                        .overlay(
                            Circle().stroke(.white.opacity(on || armed ? 0 : 0.40), lineWidth: 1)
                        )
                    if armed {
                        Circle()
                            .trim(from: 0, to: armProgress)
                            .stroke(Color.black.opacity(0.55), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .padding(2)
                    }
                    glyphContent(on: on || armed)
                }
                .frame(width: glyphSize, height: glyphSize)

                VStack(spacing: 2) {
                    Text(node.label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                    Text(node.statusLine(armed: armed))
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(width: tileWidth)
        }
        .buttonStyle(.plain)
        .disabled(!node.isEnabled() && node.kind == .action)
        .opacity(node.isEnabled() || node.kind != .action ? 1 : 0.4)
        .accessibilityIdentifier("toolbar.l2.\(node.id)")
        .accessibilityLabel("\(node.label), \(node.statusLine(armed: armed))")
    }

    @ViewBuilder
    private func glyphContent(on: Bool) -> some View {
        let tint: Color = on ? .black : .white
        switch node.glyph {
        case .custom(let kind):
            ToolIconView(kind: kind, on: on, tint: tint, size: glyphSize * 0.60)
        case .sfSymbol(let onName, let offName):
            Image(systemName: on ? onName : (offName ?? onName))
                .font(.system(size: glyphSize * 0.42, weight: .semibold))
                .foregroundStyle(tint)
        case .shutter(let mode):
            ShutterModeIcon(mode: mode, size: glyphSize * 0.72, isRecording: isRecording)
        case .unset:
            Image(systemName: "ellipsis")
                .font(.system(size: glyphSize * 0.38, weight: .semibold))
                .foregroundStyle(tint)
        }
    }
}

/// L2 row: optional back chevron + captionStatus tiles.
struct PillL2Row: View {
    let nodes: [PillNode]
    var canGoBack: Bool
    var armedActionID: String?
    var armProgress: CGFloat
    var isRecording: Bool = false
    let onBack: () -> Void
    let onTap: (PillNode) -> Void

    var body: some View {
        HStack(spacing: 6) {
            if canGoBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("toolbar.l2.back")
                .accessibilityLabel("Back")
            }
            ForEach(nodes) { node in
                PillL2Tile(
                    node: node,
                    armed: armedActionID == node.id,
                    armProgress: armProgress,
                    isRecording: isRecording,
                    onTap: { onTap(node) }
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }
}
