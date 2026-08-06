// MyClick/Review/LightTable/Pill/ActionTile.swift
//
// THE ARM-CONFIRM ACTION TILE — a labelled tile in the tool card's ACTIONS section (develop-all / delete-all)
// that gates a destructive / irreversible finalizer behind a TWO-TAP confirm. It REPLACES the retired
// press-and-hold-while-a-ring-sweeps `.holdToCommit` UX. The pure transition law lives in `ActionGate`; this
// view renders it:
//   - IDLE: a hollow chip with the action's glyph + name (Apple-style labelled tile).
//   - ARMED (first tap): the chip INVERTS (monochrome fill, no hue) and a ring "races" around it as a ~3s
//     countdown; an on-screen HINT names the action and the stakes ("Tap again to develop all 3 to Photos").
//     A second tap WITHIN the window CONFIRMS and runs the action; the window expiring auto-DISARMS — the
//     action NEVER fires on its own, only the confirm tap fires it. The pill owns the timer, the countdown,
//     and the single-arm rule (only one tile armed at a time); this tile reports its taps up and renders the
//     armed state the pill hands back (`isArmed` + `armProgress`).
//
// HAPTICS: the pill fires a light haptic on ARM and a firmer one on CONFIRM (via the app's `Haptics` seam) —
// this view is haptic-free so the model stays the single source of feedback timing.
//
// REDUCE MOTION: when reduce-motion is on, the pill pins `armProgress` to FULL and this tile draws the ring
// STATIC (no sweep) — the fill + the hint carry the "armed" signal without animation.
//
// DISABLED: an action with nothing to act on (no kept prints to develop / no negatives to delete) reads
// dimmed and cannot arm (the pill's `ActionGate.tap` returns `.ignore` for a disabled tile).

import SwiftUI

struct ActionTile: View {
    let tool: PillTool
    /// Whether THIS tile is the single currently-armed action (the pill enforces one-at-a-time).
    let isArmed: Bool
    /// The countdown ring's raced fraction (0 -> 1) while armed, driven by the pill's wall-clock timer. Under
    /// reduce-motion the pill pins this to 1 so the ring is drawn static-full.
    let armProgress: CGFloat
    let reduceMotion: Bool
    /// Report a tap up to the pill, which runs `ActionGate.tap` (arm / fire / ignore) and the haptics.
    let onTap: () -> Void

    private var enabled: Bool { tool.isEnabled() }

    var body: some View {
        VStack(spacing: 8) {
            Button(action: onTap) {
                chip
            }
            .buttonStyle(.plain)
            .disabled(!enabled)

            Text(tool.label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(enabled ? 0.85 : 0.4))
                .lineLimit(1)
        }
        .frame(width: 78)
        .opacity(enabled ? 1 : 0.5)
        // C24 — the tile claims its own touches, because it is mounted in TWO places and only one of them sits
        // inside a claimed slab: the tool card (covered by `toolcard.card` anyway) and the loupe's remove-person
        // ARM-CONFIRM RING, which floats free over the picture. There, arming or confirming a person-removal also
        // sent the same tap to the photo — the loupe's tap observer is a window-level recogniser that no SwiftUI
        // shape outranks. Claiming on the tile keeps it correct wherever it is mounted next.
        .claimsChromeTouches("actionTile.\(tool.id)")
        .accessibilityIdentifier("toolcard.action.\(tool.id)")
        .accessibilityLabel(accessibilityLabel)
        // The armed HINT floats ABOVE the tile so it never reflows the card. It names the action + the stakes
        // count (develop crosses the privacy-leak boundary, so its copy says how many and where they go).
        .overlay(alignment: .top) {
            if isArmed, let cue = tool.confirmCue {
                Text(cue)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 150)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.black.opacity(0.85), in: Capsule())
                    // C24 — the armed hint is offset ABOVE the tile, outside the tile's own claim, so it claims
                    // separately. Same rule as every other floating capsule: drawn means owned.
                    .claimsChromeTouches("actionTile.cue.\(tool.id)")
                    .offset(y: -54)
                    .transition(.opacity)
            }
        }
    }

    private var chip: some View {
        ZStack {
            // The chip body: ARMED inverts to a white fill (monochrome, never a hue); idle is a hollow well.
            Circle()
                .fill(isArmed ? Color.white : Color.white.opacity(0.10))
                .overlay(Circle().stroke(.white.opacity(isArmed ? 0 : 0.4), lineWidth: 1))

            // The COUNTDOWN RING racing around the chip while armed. Under reduce-motion `armProgress` is pinned
            // full, so this draws a STATIC complete ring (the fill + hint carry the signal, no sweep). The ring
            // is a single white stroke — monochrome, no colour-code.
            if isArmed {
                Circle()
                    .trim(from: 0, to: armProgress)
                    .stroke(.black.opacity(0.55), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(3)
            }

            // The rich custom card glyph (items M / N — keep-all washing line, shred-all laser) when the action
            // vends one, else its SF Symbol. Tint inverts with the armed fill (dark on the white armed chip).
            // Model B refactor: upright via UI auto-rotation, no manual counter-rotation.
            if let icon = tool.cardIcon {
                ToolIconView(kind: icon, tint: isArmed ? .black : .white, size: 30)
            } else {
                Image(systemName: tool.glyph)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(isArmed ? Color.black : Color.white)
            }
        }
        .frame(width: 50, height: 50)   // tighter chip (AH8), consistent with the toggle chips
    }

    private var accessibilityLabel: String {
        if !enabled { return "\(tool.label), unavailable" }
        if isArmed { return tool.confirmCue ?? "\(tool.label), tap again to confirm" }
        return tool.label
    }
}
