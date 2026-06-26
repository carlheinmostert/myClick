// MyClick/Review/LightTable/Pill/ToolCard.swift
//
// THE TOOL CARD — an Apple-Camera-style panel that rises from the bottom of the screen when the floating
// tool pill is TAPPED. It REPLACES the old fan-out tray (a cramped vertical stack of bare glyphs) with a
// labelled, two-section sheet, used identically on BOTH surfaces (the camera viewfinder and the Light Table).
//
// LAYOUT (the locked spec):
//   - A grab handle + a scrim behind the card (tap the scrim or the handle to dismiss).
//   - TOGGLES section at the top: one-tap, instant, reversible controls (mic / manual-obscure / markers),
//     each a labelled tile whose fill shows on/off.
//   - A hairline DIVIDER.
//   - ACTIONS section below: tap-to-ARM, tap-again-to-CONFIRM destructive finalizers (develop-all / delete-all),
//     each an `ActionTile` running the arm-confirm gate (the retired hold-to-commit UX is gone — see ActionTile).
//   The viewfinder card has NO actions today (toggles-only): its actions section is simply omitted.
//
// MONOCHROME (the app UI rule): a single accent (white on dark), no colour-coding. "On" / "armed" reads as a
// FILL + a ring, never a hue. Destructive actions earn their weight from the confirm step, never from red.
//
// ORIENTATION: every tile glyph counter-rotates by the host's `glyphRotation` so the icons stay upright in
// landscape, matching the pill and the status HUD. The card itself is bottom-anchored in both orientations.

import SwiftUI

struct ToolCard: View {
    /// The surface this card serves — only used for the card's title copy (the controls themselves come from
    /// `tools`). Viewfinder reads "Camera tools"; the Light Table reads "Table tools".
    let surface: PillSurface
    /// Every tool the surface vends, in registration order. The card SPLITS them by `kind`: `.toggle`s fill the
    /// top section, `.action`s the bottom. The pill passes the same array it always vended.
    let tools: [PillTool]
    /// The device-orientation glyph counter-rotation, threaded from the host so tile glyphs stay upright in
    /// landscape (matches the pill + HUD). `.zero` in portrait.
    let glyphRotation: Angle
    /// Extra bottom inset that lifts the card content up off the pill frame's bottom (AH15) when that frame's
    /// device-true height overhangs the visible area — so the bottom row lands on the visible bottom. 0 normally.
    var bottomInset: CGFloat = 0
    /// The current drill depth (part 5) — drives the passive "you are here" breadcrumb header at the top of the
    /// card. A READOUT, not a control: the card mirrors ACTIONS and TOGGLES but NAVIGATION stays bar-only, so the
    /// header shows where you are (e.g. loupe, fit) without offering a second exit. Derived from the surface.
    var depth: PillNavDepth { PillNavDepth.from(surface: surface) }
    /// The id of the single currently-armed action (or nil). Owned by the pill (single-arm is enforced there);
    /// the card reads it to render the armed tile and passes taps back up via `onActionTap`.
    let armedActionID: String?
    /// The wall-clock progress (0 -> 1) the armed action's ring has raced so far, driven by the pill's timer.
    /// Ignored for non-armed tiles. Under reduce-motion the pill pins this full (a static ring) — see ActionTile.
    let armProgress: CGFloat
    /// Whether reduce-motion is on — threaded so the armed ring is STATIC (full, no sweep) instead of racing.
    let reduceMotion: Bool
    /// A TOGGLE tile was tapped — flip it (the pill calls `tool.activate()` and disarms any armed action).
    let onToggleTap: (PillTool) -> Void
    /// An ACTION tile was tapped — the pill runs the arm-confirm gate (arm / fire) and updates `armedActionID`.
    let onActionTap: (PillTool) -> Void
    /// Dismiss the card (scrim tap, handle tap, or a swipe-down on the handle).
    let onDismiss: () -> Void

    /// Live downward-drag offset while the user pulls the card down to collapse it (item 4). 0 at rest; the
    /// card follows the finger downward, then either dismisses past a threshold / on a fling, or springs back.
    @State private var dragOffset: CGFloat = 0
    /// AH17 — the transient hint shown briefly when a toggle is flipped (the description that used to sit
    /// permanently on the tile's second line). It FLOATS above the card so it never reflows the tiles.
    @State private var transient: TransientHint?

    private var toggles: [PillTool] { ToolCardSections.toggles(tools) }
    private var actions: [PillTool] { ToolCardSections.actions(tools) }

    var body: some View {
        ZStack(alignment: .bottom) {
            // SCRIM — a dim wash behind the card; tapping it dismisses (Apple-sheet behaviour). Monochrome. It
            // fills the whole surface so any tap outside the card closes it, and it FADES as the card is pulled
            // down (item 4), so the drag-to-collapse reads as one continuous, reversible gesture.
            Color.black.opacity(0.35 * scrimFade)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }
                .transition(.opacity)

            card
                .offset(y: dragOffset)               // follows the finger while collapsing (item 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        // Lay the whole sheet out against the FULL surface, bottom-anchored, so the card autosizes to its
        // content height and always sits flush to the bottom edge (item C — the card was not sizing to its two
        // tile rows on the Light Table). The card's own VStack is content-sized; this just pins the stage.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    /// Scrim opacity factor (1 at rest, fading toward 0 as the card is dragged down) — a continuous cue that
    /// pulling further dismisses. Clamped so a small drag barely dims it and a big one fully clears the scrim.
    private var scrimFade: Double { Double(max(0, 1 - max(0, dragOffset) / 320)) }

    private var card: some View {
        VStack(spacing: 0) {
            grabHandle

            // THE PASSIVE DEPTH BREADCRUMB HEADER (part 5) — a "you are here" orientation readout at the top of
            // the card, NOT a duplicated control. The card mirrors the bar's ACTIONS + TOGGLES, but NAVIGATION
            // stays bar-only (a second exit inside this screen-covering overlay would be a confusing double-exit),
            // so this header is purely informational: the four-dot depth gauge + the current rung's name. Shown
            // only on the Light Table (where there is real depth to read); the viewfinder card omits it.
            if depth != .camera {
                breadcrumbHeader
            }

            // No card title (item 6 — Carl: the surface-name label read as inappropriate and earned nothing;
            // the labelled tiles speak for themselves and the divider carries the toggles-vs-actions grouping).
            // TOGGLES — one-tap, instant, reversible. A row of labelled tiles. The section now spans three
            // tile kinds: binary toggles, multi-state toggles (item 2a), and dropdowns (item 2b). Each renders
            // its own tile but shares the row layout.
            if !toggles.isEmpty {
                tileRow(toggles) { tool in
                    switch tool.kind {
                    case .multiToggle:
                        // A multi-state toggle tile (item 2a): the CURRENT state's glyph + its named status. A tap
                        // cycles to the next state, then floats that state's meaning (AH17).
                        ToggleTile(tool: tool, glyphRotation: glyphRotation) {
                            onToggleTap(tool)
                            showTransient(for: tool)
                        }
                    case .dropdown:
                        // A dropdown tile (item 2b): tapping it OPENS the multi-select panel (handled by the
                        // pill's bar chip). On the card the tile is a shortcut into the same panel via onToggleTap,
                        // which the pill routes to opening the dropdown. No transient hint (the panel is the surface).
                        DropdownTile(tool: tool, glyphRotation: glyphRotation) {
                            onToggleTap(tool)
                        }
                    default:
                        ToggleTile(tool: tool, glyphRotation: glyphRotation) {
                            onToggleTap(tool)            // flips the state...
                            showTransient(for: tool)     // ...then floats the new-state hint briefly (AH17)
                        }
                    }
                }
            }

            // The hairline DIVIDER between the reversible toggles and the gated actions. Only drawn when BOTH
            // sections exist — a toggles-only viewfinder card has nothing to divide, so the divider is omitted.
            if ToolCardSections.showsDivider(tools) {
                Divider()
                    .overlay(Color.white.opacity(0.14))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
            }

            // ACTIONS — tap-to-arm, tap-again-to-confirm. Omitted entirely on a toggles-only surface (the
            // viewfinder today): no empty actions section, no placeholder — the card simply ends after toggles.
            if !actions.isEmpty {
                tileRow(actions) { tool in
                    ActionTile(tool: tool,
                               glyphRotation: glyphRotation,
                               isArmed: armedActionID == tool.id,
                               armProgress: armProgress,
                               reduceMotion: reduceMotion) { onActionTap(tool) }
                }
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 28 + bottomInset)   // +overhang lifts the content onto the visible bottom (AH15)
        .frame(maxWidth: .infinity)
        .background(
            // The card material — a deep frosted slab, the same dark monochrome family as the pill + HUD. A
            // faint top hairline lifts it off the scrim. Rounded only at the TOP (it sits flush to the bottom edge).
            UnevenRoundedRectangle(topLeadingRadius: 26, bottomLeadingRadius: 0,
                                   bottomTrailingRadius: 0, topTrailingRadius: 26)
                .fill(.black.opacity(0.86))
                .overlay(
                    UnevenRoundedRectangle(topLeadingRadius: 26, bottomLeadingRadius: 0,
                                           bottomTrailingRadius: 0, topTrailingRadius: 26)
                        .stroke(.white.opacity(0.12), lineWidth: 1)
                )
        )
        .ignoresSafeArea(edges: .bottom)
        // AH17 — the transient hint floats ABOVE the card top, so it explains what a toggle does at the moment
        // you flip it without ever reflowing the tiles. Auto-dismisses after a couple of seconds.
        .overlay(alignment: .top) {
            if let t = transient {
                Text(t.text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 230)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.black.opacity(0.92), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
                    .offset(y: -44)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .id(t.id)
            }
        }
    }

    /// Flip-time hint (AH17): float the new state's description for ~2s, then fade. The `id` counter makes a
    /// fresh toggle supersede an older one's auto-dismiss, so rapid toggling never clears the latest early.
    private func showTransient(for tool: PillTool) {
        guard let hint = tool.stateMeaning, !hint.isEmpty else {
            withAnimation(.easeOut(duration: 0.18)) { transient = nil }
            return
        }
        let next = (transient?.id ?? 0) + 1
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            transient = TransientHint(id: next, text: hint)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard transient?.id == next else { return }
            withAnimation(.easeIn(duration: 0.3)) { transient = nil }
        }
    }

    /// The grab handle — a short rounded bar at the top of the card, sitting in a FULL-WIDTH drag band so the
    /// drag-to-collapse is reliable (item K — Carl on device: "I have to try more than once, and then it
    /// stutters on the way down"). The fixes:
    ///   - a wide, tall, transparent hit band (the whole card top, not just the 40pt bar) so the gesture is
    ///     easy to start;
    ///   - a `.highPriorityGesture` so the drag WINS over any ancestor/scrim gesture instead of intermittently
    ///     losing the touch (the "try more than once" symptom);
    ///   - `dragOffset` is set directly with NO implicit animation, so the card tracks the finger 1:1 on the
    ///     way down (the "stutters" symptom — an animated offset chasing the finger). The spring runs ONLY on a
    ///     release that snaps back.
    /// Tapping the band also dismisses (the standard sheet affordance). Monochrome.
    private var grabHandle: some View {
        Capsule()
            .fill(.white.opacity(0.35))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity)                  // span the card width...
            .padding(.top, 10)
            .padding(.bottom, 16)
            .contentShape(Rectangle())                   // ...so the whole top band is the drag/tap target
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

    /// THE PASSIVE BREADCRUMB HEADER (part 5) — a four-dot depth gauge + the current rung's plain name, a quiet
    /// readout at the top of the card. Monochrome (filled dots up to the current depth, dimmed beyond); the dots
    /// counter-rotate so they read upright in landscape, matching the bar's breadcrumb. NOT tappable — it carries
    /// no gesture; navigation stays on the bar.
    private var breadcrumbHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(PillNavDepth.allCases, id: \.rawValue) { d in
                    Circle()
                        .fill(.white.opacity(d.rawValue <= depth.rawValue ? 0.95 : 0.28))
                        .frame(width: 5, height: 5)
                }
            }
            .rotationEffect(glyphRotation)
            Text(depthName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
        }
        .padding(.bottom, 6)
        .accessibilityElement()
        .accessibilityLabel("You are here")
        .accessibilityValue(depthName)
    }

    /// The plain-English name of the current drill rung for the header readout (part 5).
    private var depthName: String {
        switch depth {
        case .camera: return "Camera"
        case .table:  return "Table"
        case .photo:  return "Photo, fit"
        case .zoom:   return "Photo, zoomed"
        }
    }

    /// The most tiles that fit across one row before wrapping. The Light Table ACTIONS section now vends FOUR
    /// (Keep / Develop / Shred / Undo, since the gated Develop action joined the set) — four 78pt action tiles +
    /// spacing + the card's horizontal padding overflow an iPhone portrait width — so a section longer than this
    /// wraps onto a second centred row rather than running off the edge. Three keeps every row comfortably inside
    /// the narrowest portrait width; the toggles (three) still sit on one row.
    private static let tilesPerRow = 3

    /// One or more horizontal rows of labelled tiles, evenly spread, wrapping at `tilesPerRow`. Generic over the
    /// tile builder so the toggles and the actions sections share one layout. A section of three-or-fewer renders
    /// as a single centred `HStack`; a longer one (the four Light Table actions) chunks into stacked centred rows.
    private func tileRow<Tile: View>(_ items: [PillTool], @ViewBuilder tile: @escaping (PillTool) -> Tile) -> some View {
        // Chunk into rows of at most `tilesPerRow`, preserving registration order across rows.
        let rows = stride(from: 0, to: items.count, by: Self.tilesPerRow).map { start in
            Array(items[start ..< min(start + Self.tilesPerRow, items.count)])
        }
        return VStack(spacing: 16) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 18) {
                    ForEach(row) { item in
                        tile(item)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 22)
    }
}

/// A labelled TOGGLE tile — an icon chip with the control's name underneath, Apple-style. The chip FILLS when
/// the toggle is on (monochrome: a white fill + dark glyph) and is hollow when off. One tap flips it.
private struct ToggleTile: View {
    let tool: PillTool
    let glyphRotation: Angle
    let onTap: () -> Void

    var body: some View {
        let on = tool.isOn()
        return Button(action: onTap) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(on ? Color.white : Color.white.opacity(0.10))
                        .overlay(Circle().stroke(.white.opacity(on ? 0 : 0.4), lineWidth: 1))
                    // The rich custom card glyph (items D / H) when the toggle vends one, else its SF Symbol.
                    // The tint inverts with the chip (dark glyph on the white ON fill, white on the hollow OFF
                    // chip) so the monochrome on/off inversion (item 7) holds for the drawn icons too.
                    if let icon = tool.cardIcon {
                        // Fills most of the (now smaller) chip so the white circle crops tightly (AH8).
                        ToolIconView(kind: icon, on: on, tint: on ? .black : .white, size: 34)
                            .rotationEffect(glyphRotation)
                    } else {
                        // The mic SF Symbol, sized to MATCH the custom icons' faces (AH7 — it read oversized
                        // before) rather than filling the whole chip.
                        Image(systemName: tool.glyph)
                            .font(.system(size: 23, weight: .medium))
                            .foregroundStyle(on ? Color.black : Color.white)
                            .rotationEffect(glyphRotation)
                    }
                }
                .frame(width: 46, height: 46)   // tighter chip (AH8) — the circle hugs the glyph, more space around

                // AH17 — exactly TWO lines: the NAME (which must always fit in full — `minimumScaleFactor`
                // shrinks it a touch rather than truncating to "Manual obsc…") and the compact STATUS ("On" /
                // "Off"). The how-to description is gone from here; it's the transient pop-up now.
                VStack(spacing: 2) {
                    Text(tool.label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if let status = tool.statusLabel {
                        Text(status)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: 88)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolcard.toggle.\(tool.id)")
        .accessibilityLabel("\(tool.label), \(on ? "on" : "off")")
    }
}

/// A labelled DROPDOWN tile (item 2b) — an icon chip with the control's name + a summary ("All" / a count)
/// underneath. Tapping it CLOSES the card and opens the multi-select panel against the bar (the pill routes
/// this). The chip is neutral (the dropdown has no single on/off look — the summary carries the state).
private struct DropdownTile: View {
    let tool: PillTool
    let glyphRotation: Angle
    let onTap: () -> Void

    var body: some View {
        let allSelected = tool.dropdownIsAllSelected ?? true
        let count = tool.dropdownSelectedCount ?? 0
        return Button(action: onTap) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(.white.opacity(0.10))
                        .overlay(Circle().stroke(.white.opacity(0.4), lineWidth: 1))
                    Image(systemName: tool.glyph)
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(.white)
                        .rotationEffect(glyphRotation)
                }
                .frame(width: 46, height: 46)

                VStack(spacing: 2) {
                    Text(tool.label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(allSelected ? "All" : "\(count) of \(tool.dropdownOptions().count)")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            .frame(width: 88)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolcard.dropdown.\(tool.id)")
        .accessibilityLabel("\(tool.label), \(allSelected ? "all selected" : "\(count) selected")")
    }
}

/// AH17 — the flip-time hint, carried with an incrementing `id` so a fresh toggle's pop-up supersedes an older
/// one's auto-dismiss timer (rapid toggling never clears the latest hint early).
private struct TransientHint: Equatable {
    let id: Int
    let text: String
}
