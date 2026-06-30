// MyClick/Review/LightTable/Pill/StreamToolPillContent.swift
//
// THE STREAM SURFACE'S PILL CONTENT (§15.2 / #494) — the presentational pieces the shared `FloatingToolPill`
// renders when it is handed a `StreamPillChrome`. The Stream consolidates ALL of its chrome into the one
// floating pill: it has NO top app bar and NO bottom action bar. The COMPACT BAR (built in FloatingToolPill)
// shows the Inbound|Outbound segment + the tool button; tapping the tool button opens the `StreamPillCard` here,
// which holds the direction, the per-Click display filters, the zoom ladder, and the selected-photo
// Download / Retract arm-confirm actions.
//
// MONOCHROME (the app UI rule): a single accent (white on dark), no colour-coding. "Active" / "on" / "armed"
// reads as a FILL, never a hue. Glyphs/labels counter-rotate by the host's `glyphRotation` so they stay upright
// in landscape, matching the rest of the pill.
//
// These are pure presentational views over plain inputs + closures (no StreamViewModel / StreamZoom / ClickID
// import) — the model wiring lives in StreamView, which builds the `StreamPillChrome`.

import SwiftUI

/// The compact Inbound|Outbound segmented control. Two tappable segments; the active one fills white (dark
/// text). Used on the bar (compact) AND inside the card. `onSelect(true)` = Outbound (your publishes),
/// `onSelect(false)` = Inbound (what you receive).
struct StreamDirectionSegment: View {
    let isOutbound: Bool
    let width: CGFloat
    let height: CGFloat
    let glyphRotation: Angle
    let onSelect: (Bool) -> Void

    var body: some View {
        HStack(spacing: 2) {
            seg(title: "In", active: !isOutbound) { onSelect(false) }
            seg(title: "Out", active: isOutbound) { onSelect(true) }
        }
        .padding(2)
        .frame(width: width, height: height)
        .background(
            Capsule().fill(.white.opacity(0.08))
                .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
        )
    }

    private func seg(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.black : Color.white.opacity(0.85))
                .rotationEffect(glyphRotation)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Capsule().fill(active ? Color.white : Color.clear))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stream-dir-\(title == "In" ? "in" : "out")")
    }
}

/// The per-Click display-filter pills — a horizontal scroll of chips, one per subscribed Click. A lit (filled)
/// chip means that Click's photos are SHOWN; tapping toggles it. A PURE display filter — it never changes what
/// is received. Scrolls horizontally so any number of Clicks fits without overflowing the card.
struct StreamFilterPills: View {
    let clicks: [StreamPillChrome.ClickChip]
    let onToggle: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(clicks) { c in
                    Button { onToggle(c.id) } label: {
                        Text(c.name)
                            .font(.system(size: 12, weight: c.on ? .semibold : .regular))
                            .foregroundStyle(c.on ? Color.black : Color.white.opacity(0.8))
                            .lineLimit(1)
                            .padding(.horizontal, 11).padding(.vertical, 6)
                            .background(
                                Capsule().fill(c.on ? Color.white : Color.white.opacity(0.10))
                                    .overlay(Capsule().stroke(.white.opacity(c.on ? 0 : 0.3), lineWidth: 1))
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("stream-filter-\(c.id.prefix(4))")
                }
            }
        }
    }
}

/// The HEART display-filter toggle (Heart Slice A) — ONE heart icon, TWO states: an OUTLINE heart (off = show
/// all) vs a FILLED heart (on = show only hearted). A pure display filter, like the Click pills. Tapping flips
/// it (the model filters `visible` + persists). Monochrome to match the card's house style (the per-photo heart
/// carries the dark-red fill; this filter chip is just the on/off state).
struct StreamHeartFilterToggle: View {
    let on: Bool
    let glyphRotation: Angle
    let onToggle: (Bool) -> Void

    var body: some View {
        Button { onToggle(!on) } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "heart.fill" : "heart")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(on ? Color.black : Color.white.opacity(0.82))
                Text(on ? "Only hearts" : "Show all")
                    .font(.system(size: 12, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Color.black : Color.white.opacity(0.8))
            }
            .rotationEffect(glyphRotation)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(
                Capsule().fill(on ? Color.white : Color.white.opacity(0.10))
                    .overlay(Capsule().stroke(.white.opacity(on ? 0 : 0.3), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stream-heart-filter")
    }
}

/// The zoom ladder as a segmented control (Feed / 5-min / 30-min / Day). The active level fills white; tapping a
/// segment jumps to it. Mirrors the direction segment's monochrome style at full width.
struct StreamZoomSegment: View {
    let labels: [String]
    let index: Int
    let glyphRotation: Angle
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(labels.enumerated()), id: \.offset) { i, label in
                let active = i == index
                Button { onSelect(i) } label: {
                    Text(label)
                        .font(.system(size: 11, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? Color.black : Color.white.opacity(0.82))
                        .rotationEffect(glyphRotation)
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(Capsule().fill(active ? Color.white : Color.clear))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("stream-zoom-\(label)")
            }
        }
        .padding(3)
        .background(
            Capsule().fill(.white.opacity(0.08))
                .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
        )
    }
}

/// A Stream arm-confirm ACTION tile (Download / Retract) — visually identical to the Light Table `ActionTile`
/// (a chip that inverts + races a countdown ring while armed, with a floating confirm hint), but taking explicit
/// label / glyph / confirm text instead of a `PillTool` (the stream actions carry no stakes-count, so the
/// `PillTool.confirmCue` count interpolation doesn't fit). The pill owns the timer + single-arm state; this view
/// just renders the armed state it is handed and reports taps up.
struct StreamActionTile: View {
    let systemImage: String
    let label: String
    let enabled: Bool
    let isArmed: Bool
    let armProgress: CGFloat
    let confirmText: String
    let glyphRotation: Angle
    let onTap: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: onTap) {
                ZStack {
                    Circle()
                        .fill(isArmed ? Color.white : Color.white.opacity(0.10))
                        .overlay(Circle().stroke(.white.opacity(isArmed ? 0 : 0.4), lineWidth: 1))
                    if isArmed {
                        Circle()
                            .trim(from: 0, to: armProgress)
                            .stroke(.black.opacity(0.55), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .padding(3)
                    }
                    Image(systemName: systemImage)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(isArmed ? Color.black : Color.white)
                        .rotationEffect(glyphRotation)
                }
                .frame(width: 50, height: 50)
            }
            .buttonStyle(.plain)
            .disabled(!enabled)

            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(enabled ? 0.85 : 0.4))
                .lineLimit(1)
        }
        .frame(width: 84)
        .opacity(enabled ? 1 : 0.5)
        .overlay(alignment: .top) {
            if isArmed {
                Text(confirmText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 150)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.black.opacity(0.85), in: Capsule())
                    .offset(y: -54)
                    .transition(.opacity)
            }
        }
        .accessibilityIdentifier("stream-action-\(label.lowercased())")
    }
}

/// THE STREAM TOOL CARD — the panel that rises from the bottom when the Stream pill's tool button is tapped.
/// Mirrors the Light Table `ToolCard`'s chrome (scrim, grab handle, drag-to-collapse, bottom-anchored frosted
/// slab) but holds the Stream's own controls: Direction, the per-Click display filters, the Zoom ladder, and the
/// selected-photo Download / Retract arm-confirm actions. The pill owns the arm state + timer; this card renders
/// the armed tile (`armedActionID` + `armProgress`) and routes taps back up.
struct StreamPillCard: View {
    let chrome: StreamPillChrome
    let glyphRotation: Angle
    var bottomInset: CGFloat = 0
    let armedActionID: String?
    let armProgress: CGFloat
    let reduceMotion: Bool
    let onSetOutbound: (Bool) -> Void
    let onToggleClick: (String) -> Void
    let onSetHeartFilter: (Bool) -> Void
    let onSetZoom: (Int) -> Void
    let onDownloadTap: () -> Void
    let onRetractTap: () -> Void
    let onDismiss: () -> Void

    @State private var dragOffset: CGFloat = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.35 * scrimFade)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }
                .transition(.opacity)

            card
                .offset(y: dragOffset)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var scrimFade: Double { Double(max(0, 1 - max(0, dragOffset) / 320)) }

    private var card: some View {
        VStack(spacing: 18) {
            grabHandle

            section("Direction") {
                StreamDirectionSegment(isOutbound: chrome.isOutbound,
                                       width: 180, height: 34,
                                       glyphRotation: glyphRotation,
                                       onSelect: onSetOutbound)
            }

            if !chrome.clicks.isEmpty {
                section("Show Clicks") {
                    StreamFilterPills(clicks: chrome.clicks, onToggle: onToggleClick)
                }
            }

            section("Hearts") {
                StreamHeartFilterToggle(on: chrome.heartFilterOn, glyphRotation: glyphRotation,
                                        onToggle: onSetHeartFilter)
            }

            section("Zoom") {
                StreamZoomSegment(labels: chrome.zoomLabels, index: chrome.zoomIndex,
                                  glyphRotation: glyphRotation, onSelect: onSetZoom)
            }

            section("Selected photo") {
                VStack(spacing: 10) {
                    Text(chrome.selectedLabel ?? "Select a photo")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(chrome.selectedLabel == nil ? 0.4 : 0.7))
                        .italic(chrome.selectedLabel == nil)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 22) {
                        StreamActionTile(systemImage: "square.and.arrow.down", label: "Download",
                                         enabled: chrome.canDownload,
                                         isArmed: armedActionID == FloatingToolPill.streamDownloadID,
                                         armProgress: armProgress,
                                         confirmText: "Tap again to save to Photos",
                                         glyphRotation: glyphRotation,
                                         onTap: onDownloadTap)
                        StreamActionTile(systemImage: "arrow.uturn.backward", label: "Retract",
                                         enabled: chrome.canRetract,
                                         isArmed: armedActionID == FloatingToolPill.streamRetractID,
                                         armProgress: armProgress,
                                         confirmText: "Tap again to retract",
                                         glyphRotation: glyphRotation,
                                         onTap: onRetractTap)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 28 + bottomInset)
        .frame(maxWidth: .infinity)
        .background(slab)
        .ignoresSafeArea(edges: .bottom)
    }

    /// One labelled card section — a small uppercased title over its control, padded into the card gutter.
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.45))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22)
    }

    /// The grab handle — a full-width drag band; tap or pull down to dismiss. Matches `ToolCard`'s handle feel
    /// (1:1 finger tracking, dismiss past a threshold / on a fling, spring back otherwise).
    private var grabHandle: some View {
        Capsule()
            .fill(.white.opacity(0.35))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
            .padding(.bottom, 2)
            .contentShape(Rectangle())
            .onTapGesture { onDismiss() }
            .highPriorityGesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in dragOffset = max(0, value.translation.height) }
                    .onEnded { value in
                        let flung = value.predictedEndTranslation.height > 200
                        if value.translation.height > 90 || flung {
                            onDismiss()
                        } else {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { dragOffset = 0 }
                        }
                    }
            )
            .accessibilityLabel("Close tools")
    }

    /// The card material — a deep frosted slab rounded only at the top, the same dark monochrome family as the
    /// Light Table tool card.
    private var slab: some View {
        UnevenRoundedRectangle(topLeadingRadius: 26, bottomLeadingRadius: 0,
                               bottomTrailingRadius: 0, topTrailingRadius: 26)
            .fill(.black.opacity(0.86))
            .overlay(
                UnevenRoundedRectangle(topLeadingRadius: 26, bottomLeadingRadius: 0,
                                       bottomTrailingRadius: 0, topTrailingRadius: 26)
                    .stroke(.white.opacity(0.12), lineWidth: 1)
            )
    }
}
