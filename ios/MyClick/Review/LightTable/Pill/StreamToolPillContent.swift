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
// reads as a FILL, never a hue. Model B refactor: the UI auto-rotates, so glyphs/labels stay upright with no
// manual counter-rotation, matching the rest of the pill.
//
// These are pure presentational views over plain inputs + closures (no StreamViewModel / StreamZoom / ClickID
// import) — the model wiring lives in StreamView, which builds the `StreamPillChrome`.

import SwiftUI

/// THE DIRECTION BUTTON (item 5) — ONE tri-state cycling button replacing the old two-segment In|Out. Each tap
/// advances `Both -> In -> Out -> Both`. The BAR variant shows the single glyph ALONE (icon only — the standing
/// pattern: toggles go on the bar icon-only); the CARD variant pairs the glyph with the word (Both/In/Out). The
/// glyphs: Both = arrow.up.arrow.down, In = arrow.down, Out = arrow.up — set by `StreamSide.directionGlyph`.
struct StreamDirectionButton: View {
    let glyph: String
    /// The word to show beside the glyph (card only); nil on the bar (icon-only).
    var word: String? = nil
    let height: CGFloat
    let onCycle: () -> Void

    var body: some View {
        Button(action: onCycle) {
            HStack(spacing: 7) {
                Image(systemName: glyph)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                if let word {
                    Text(word)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(maxWidth: word == nil ? nil : .infinity)
            .padding(.horizontal, word == nil ? 0 : 14)
            .frame(height: height)
            .frame(minWidth: word == nil ? height : nil)
            .background(
                Capsule().fill(.white.opacity(0.12))
                    .overlay(Capsule().stroke(.white.opacity(0.3), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stream-direction")
        .accessibilityLabel("Direction")
        .accessibilityValue(word ?? glyph)
    }
}

/// THE SELECT TOGGLE (item 5 — the toolbar toggle). OFF: a tap on a photo PEEKS it; ON: a tap MULTI-SELECTS for
/// batch actions. Standing toggle pattern: the BAR shows it icon-only (a filled checkmark-disc when on); the
/// CARD pairs the icon with the word "Select". Monochrome: ON reads as a white FILL (no colour-coding).
struct StreamSelectToggle: View {
    let on: Bool
    /// nil on the bar (icon-only); "Select" in the card.
    var word: String? = nil
    let height: CGFloat
    let onToggle: (Bool) -> Void

    var body: some View {
        Button { onToggle(!on) } label: {
            HStack(spacing: 7) {
                Image(systemName: on ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(on ? Color.black : Color.white.opacity(0.85))
                if let word {
                    Text(word)
                        .font(.system(size: 12, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Color.black : Color.white.opacity(0.85))
                }
            }
            .frame(maxWidth: word == nil ? nil : .infinity)
            .padding(.horizontal, word == nil ? 0 : 14)
            .frame(height: height)
            .frame(minWidth: word == nil ? height : nil)
            .background(
                Capsule().fill(on ? Color.white : Color.white.opacity(0.12))
                    .overlay(Capsule().stroke(.white.opacity(on ? 0 : 0.3), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stream-select-toggle")
        .accessibilityLabel("Select")
        .accessibilityValue(on ? "on" : "off")
    }
}

struct StreamHeartFilterChip: View {
    let on: Bool
    let height: CGFloat
    let onToggle: (Bool) -> Void

    var body: some View {
        Button { onToggle(!on) } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.white.opacity(0.85))
                .frame(width: height, height: height)
                .background(
                    Circle().fill(on ? Color.white : Color.white.opacity(0.12))
                        .overlay(Circle().stroke(.white.opacity(on ? 0 : 0.35), lineWidth: 1))
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stream-heart-filter-chip")
        .accessibilityLabel("Only hearts")
        .accessibilityValue(on ? "on" : "off")
    }
}

/// THE SHOW-HIDDEN bar shortcut (Row E) — eye.slash when off, eye when on (dimmed hidden photos visible).
struct StreamShowHiddenChip: View {
    let on: Bool
    let height: CGFloat
    let onToggle: (Bool) -> Void

    var body: some View {
        Button { onToggle(!on) } label: {
            Image(systemName: on ? "eye" : "eye.slash")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.white.opacity(0.85))
                .frame(width: height, height: height)
                .background(
                    Circle().fill(on ? Color.white : Color.white.opacity(0.12))
                        .overlay(Circle().stroke(.white.opacity(on ? 0 : 0.35), lineWidth: 1))
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stream-show-hidden-chip")
        .accessibilityLabel("Show hidden")
        .accessibilityValue(on ? "on" : "off")
    }
}

/// UNSEEN FILTER bar chip (notification accumulation #51) — count circle of inbound unseen; tap filters feed.
struct StreamUnseenFilterChip: View {
    let on: Bool
    let count: Int
    let height: CGFloat
    let onToggle: (Bool) -> Void

    var body: some View {
        Button { onToggle(!on) } label: {
            HStack(spacing: 4) {
                Image(systemName: "circle.dotted")
                    .font(.system(size: 12, weight: .semibold))
                if count > 0 {
                    Text(count > 999 ? "999+" : "\(count)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                }
            }
            .foregroundStyle(on ? Color.black : Color.white.opacity(0.85))
            .padding(.horizontal, count > 0 ? 8 : 0)
            .frame(minWidth: height, minHeight: height)
            .background(
                Capsule().fill(on ? Color.white : Color.white.opacity(0.12))
                    .overlay(Capsule().stroke(.white.opacity(on ? 0 : 0.35), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .opacity(count > 0 || on ? 1 : 0.45)
        .accessibilityIdentifier("stream-unseen-filter-chip")
        .accessibilityLabel("Unseen only")
        .accessibilityValue(on ? "on, \(count)" : "off, \(count)")
    }
}

/// Card toggle for show hidden — worded pair to the bar chip.
struct StreamShowHiddenToggle: View {
    let on: Bool
    let onToggle: (Bool) -> Void

    var body: some View {
        Button { onToggle(!on) } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "eye" : "eye.slash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(on ? Color.black : Color.white.opacity(0.82))
                Text(on ? "Showing hidden" : "Show hidden")
                    .font(.system(size: 12, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Color.black : Color.white.opacity(0.8))
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(
                Capsule().fill(on ? Color.white : Color.white.opacity(0.10))
                    .overlay(Capsule().stroke(.white.opacity(on ? 0 : 0.3), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stream-show-hidden")
    }
}

/// Card toggle for unseen filter — worded pair to the bar chip, with live count.
struct StreamUnseenFilterToggle: View {
    let on: Bool
    let count: Int
    let onToggle: (Bool) -> Void

    var body: some View {
        Button { onToggle(!on) } label: {
            HStack(spacing: 8) {
                Image(systemName: "circle.dotted")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(on ? Color.black : Color.white.opacity(0.82))
                Text(on ? "Unseen only" : "Show unseen")
                    .font(.system(size: 12, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Color.black : Color.white.opacity(0.8))
                if count > 0 {
                    Text(count > 999 ? "999+" : "\(count)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(on ? Color.black.opacity(0.7) : Color.white.opacity(0.7))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().stroke(on ? Color.black.opacity(0.35) : Color.white.opacity(0.45), lineWidth: 1)
                        )
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(
                Capsule().fill(on ? Color.white : Color.white.opacity(0.10))
                    .overlay(Capsule().stroke(.white.opacity(on ? 0 : 0.3), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stream-unseen-filter")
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

// TRULY-CONTINUOUS ZOOM (2026-06-30): the Stream's zoom card segment was REMOVED. The zoom is a CONTINUOUS size
// axis driven entirely by the pinch — there is no discrete "level" to display or jump to, so the old
// `StreamZoomSegment` (Feed / Big … Tiny rungs) is gone along with its `zoomLabels` / `zoomIndex` / `setZoom`
// wiring. Showing a rounded rung in the card was the visible discrete tell that made the zoom feel stepped; with
// it gone the card no longer exposes any zoom granularity. The pinch is the only zoom control.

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
    var bottomInset: CGFloat = 0
    let armedActionID: String?
    let armProgress: CGFloat
    let reduceMotion: Bool
    let onCycleDirection: () -> Void
    let onSetSelectMode: (Bool) -> Void
    let onToggleClick: (String) -> Void
    let onSetHeartFilter: (Bool) -> Void
    let onSetShowHiddenPhotos: (Bool) -> Void
    let onSetUnseenFilter: (Bool) -> Void
    let onDownloadTap: () -> Void
    let onBatchDownloadTap: () -> Void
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
                StreamDirectionButton(glyph: chrome.directionGlyph, word: chrome.directionWord,
                                      height: 34,
                                      onCycle: onCycleDirection)
            }

            section("Select") {
                StreamSelectToggle(on: chrome.selectOn, word: "Select", height: 34,
                                   onToggle: onSetSelectMode)
            }

            if !chrome.clicks.isEmpty {
                section("Show Clicks") {
                    StreamFilterPills(clicks: chrome.clicks, onToggle: onToggleClick)
                }
            }

            section("Hearts") {
                StreamHeartFilterToggle(on: chrome.heartFilterOn,
                                        onToggle: onSetHeartFilter)
            }

            section("Hidden photos") {
                StreamShowHiddenToggle(on: chrome.showHiddenPhotos,
                                       onToggle: onSetShowHiddenPhotos)
            }

            section("Unseen") {
                StreamUnseenFilterToggle(on: chrome.unseenFilterOn,
                                         count: chrome.unseenCount,
                                         onToggle: onSetUnseenFilter)
            }

            // TRULY-CONTINUOUS ZOOM The zoom is a continuous size axis the
            // pinch drives directly — there is no discrete level to display or jump to, so the segment was removed.

            // SELECT ON -> the BATCH section (item 5): a Batch Download tile gated on ≥1 picked photo. Develop
            // is the leak boundary, so it ARM-CONFIRMS with the explicit count ("Save N photos to your
            // library?") via the SAME StreamActionTile arm + countdown ring as the single-photo Download.
            // SELECT OFF -> the existing one-photo Selected-photo section (Download / Retract).
            if chrome.selectOn {
                section("Selected") {
                    VStack(spacing: 10) {
                        Text(chrome.selectionCount == 0
                             ? "Tap photos to select"
                             : "\(chrome.selectionCount) selected")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(chrome.selectionCount == 0 ? 0.4 : 0.7))
                            .italic(chrome.selectionCount == 0)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 22) {
                            StreamActionTile(systemImage: "square.and.arrow.down.on.square",
                                             label: "Download",
                                             enabled: chrome.canBatchDownload,
                                             isArmed: armedActionID == FloatingToolPill.streamBatchDownloadID,
                                             armProgress: armProgress,
                                             confirmText: "Tap again to save \(chrome.selectionCount) photo\(chrome.selectionCount == 1 ? "" : "s") to your library",
                                             onTap: onBatchDownloadTap)
                            Spacer(minLength: 0)
                        }
                    }
                }
            } else {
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
                                             onTap: onDownloadTap)
                            StreamActionTile(systemImage: "arrow.uturn.backward", label: "Retract",
                                             enabled: chrome.canRetract,
                                             isArmed: armedActionID == FloatingToolPill.streamRetractID,
                                             armProgress: armProgress,
                                             confirmText: "Tap again to retract",
                                             onTap: onRetractTap)
                            Spacer(minLength: 0)
                        }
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
