// MyClick/Review/LightTable/Pill/ToolIcons.swift
//
// THE RICH, CUSTOM-DRAWN TOOL-CARD GLYPHS (items D / H / M / N). The status HUD and the merged toolbar draw a
// toggle with its small SF Symbol (which reads crisply at strip size); the TOOL CARD — the roomy "teacher"
// surface — instead draws these bespoke illustrative glyphs for the four tools Carl called out:
//
//   - manualObscure  -> a face going soft (blurred) under a fingertip. OFF: a sharp face. The fingertip is the
//                       "you tap a face to place a mask" cue Carl asked to tie it all together.
//   - faceMarkers    -> a face boxed by a recognition marker under a fingertip. OFF: the box drops to a faint
//                       dashed outline. Same face + same fingertip as manual obscure, plus the box — Carl: "same
//                       icon, same animation, just put the block around the face", and "the hand is the trick".
//   - keepAll        -> RETIRED glyph (#20) — Keep all bulk action was removed; case kept so `ToolIconKind`
//                       stays exhaustive. (Was: photos pegged to a washing line, swaying gently — the drying
//                       line they hung on after a bulk keep.) Do not reintroduce without restoring the action.
//   - shredAll       -> a photo fed UP through a dotted laser line, emerging as separated strips above it,
//                       looping. The solid picture is below the laser, the shreds above — exactly Carl's note.
//   - developAll     -> RETIRED glyph (#20) — Develop bulk action was removed; case kept so `ToolIconKind`
//                       stays exhaustive. (Was: a print released DOWN off the drying line into the developing
//                       tray below it — the leak boundary made visual.) Do not reintroduce without restoring the action.
//
// MONOCHROME: everything is drawn in ONE passed-in `tint` (white on a hollow chip, black on a filled/armed
// chip), never a hue — the app-UI colour rule. The glyphs are sized to a nominal `size` (the tile passes ~28
// for toggles, ~24 for actions) and lay out relative to it so they read from the card chip down to the HUD's
// fallback. CARD vs HUD is a designed split, not drift: both still resolve from one `ToggleSpec` entry.

import SwiftUI

/// Draws the rich card glyph for a `ToolIconKind` in a single `tint`. Toggles pass their live `on`; actions
/// ignore it. Animations (keep-all sway, shred-all feed) self-scope to the card's lifetime (the icon is only
/// mounted while the card is open) and yield to reduce-motion.
struct ToolIconView: View {
    let kind: ToolIconKind
    var on: Bool = true
    var tint: Color = .white
    var size: CGFloat = 28

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch kind {
            case .faces:         FaceGlyph(tint: tint, size: size)   // L1 Faces (#49) — bare face, no frame
            case .manualObscure: ManualObscureGlyph(on: on, tint: tint, size: size)
            case .faceMarkers:   FaceMarkersGlyph(on: on, tint: tint, size: size)
            case .keepAll:       KeepAllGlyph(tint: tint, size: size, animate: !reduceMotion)
            case .shredAll:      ShredAllGlyph(tint: tint, size: size, animate: !reduceMotion)
            case .developAll:    DevelopAllGlyph(tint: tint, size: size, animate: !reduceMotion)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - the shared face (AH19)

/// A small neutral face — head outline, two eyes, a gentle smile — drawn in `tint` and CENTRED in `size`.
/// Authored so the head fills most of `size`; chip-disc fill is set by PillChromeViews (~75%).
/// Nested callers (blur/markers frames) pass a reduced `size` so the face sits inside their outer ring/box.
private struct FaceGlyph: View {
    let tint: Color
    let size: CGFloat

    var body: some View {
        let u = size / 40
        let c = size / 2
        // Head diameter 36/40 of the glyph frame (disc fill is the outer scale in PillChromeViews).
        ZStack {
            Circle()
                .stroke(tint, lineWidth: 2.2 * u)
                .frame(width: 36 * u, height: 36 * u)
            Circle().fill(tint).frame(width: 4.2 * u, height: 4.2 * u).offset(x: -6.5 * u, y: -4.8 * u)
            Circle().fill(tint).frame(width: 4.2 * u, height: 4.2 * u).offset(x: 6.5 * u, y: -4.8 * u)
            Path { p in
                p.move(to: CGPoint(x: c - 6.5 * u, y: c + 4.0 * u))
                p.addQuadCurve(to: CGPoint(x: c + 6.5 * u, y: c + 4.0 * u),
                               control: CGPoint(x: c, y: c + 8.2 * u))
            }
            .stroke(tint, style: StrokeStyle(lineWidth: 2.0 * u, lineCap: .round))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Blur (AH18/AH19): the same face inside a round DASHED box — mirrors the blur you place on the photo

private struct ManualObscureGlyph: View {
    let on: Bool      // ignored — the glyph is CONSTANT (state shows via the chip fill + the On/Off line, AH17)
    let tint: Color
    let size: CGFloat

    var body: some View {
        let u = size / 40
        ZStack {
            // Outer dashed ring fills most of the glyph frame (disc fill via PillChromeViews).
            Circle()
                .stroke(tint, style: StrokeStyle(lineWidth: 2.2 * u, lineCap: .round, dash: [3.4 * u, 2.8 * u]))
                .frame(width: 36 * u, height: 36 * u)
            FaceGlyph(tint: tint, size: size * 0.58)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Face Markers (AH19): the same face inside a SQUARE solid box — mirrors the detected-face marker

private struct FaceMarkersGlyph: View {
    let on: Bool      // ignored — CONSTANT glyph (AH17)
    let tint: Color
    let size: CGFloat

    var body: some View {
        let u = size / 40
        ZStack {
            // Outer marker box fills most of the glyph frame (disc fill via PillChromeViews).
            RoundedRectangle(cornerRadius: 6 * u)
                .stroke(tint, lineWidth: 2.2 * u)
                .frame(width: 36 * u, height: 36 * u)
            FaceGlyph(tint: tint, size: size * 0.58)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - keep all (item M): photos pegged to a washing line

private struct KeepAllGlyph: View {
    let tint: Color
    let size: CGFloat
    let animate: Bool

    @State private var sway = false

    var body: some View {
        let lineY = size * 0.24
        let w = size * 0.20
        let h = size * 0.27
        // The line + pegged photos are authored in the TOP of the box (line near y=0.24, photos hanging below),
        // so the drawn content's vertical centre sits well above the frame centre. Left uncorrected the whole
        // glyph reads as shoved UP inside the action tile's circular ring (AH30). `contentOffset` slides the
        // composition down so its visual centre lands on the frame/ring centre. Content spans ~0.21*size (peg
        // tops) to ~0.56*size (photo bottoms); its midpoint is ~0.385*size, so we nudge down by the gap to 0.5.
        let contentOffset = size * 0.115
        ZStack {
            // The washing line.
            Capsule().fill(tint)
                .frame(width: size * 0.96, height: max(1, size * 0.045))
                .position(x: size / 2, y: lineY)

            ForEach(0..<3, id: \.self) { i in
                let x = size * 0.24 + CGFloat(i) * size * 0.26
                // Each photo hangs from a peg on the line and sways about that peg. Alternating phase so the
                // line reads as gently breathing rather than marching in lockstep.
                let resting: Double = i.isMultiple(of: 2) ? -5 : 5
                let swung: Double = i.isMultiple(of: 2) ? 5 : -5
                RoundedRectangle(cornerRadius: size * 0.03)
                    .fill(tint)
                    .frame(width: w, height: h)
                    .overlay(alignment: .top) {
                        Circle().fill(tint)
                            .frame(width: size * 0.06, height: size * 0.06)
                            .offset(y: -size * 0.05)
                    }
                    .rotationEffect(.degrees(sway ? swung : resting), anchor: .top)
                    .position(x: x, y: lineY + h / 2 + size * 0.05)
            }
        }
        .offset(y: contentOffset)        // centre the washing-line content in the ring (AH30)
        .frame(width: size, height: size)
        .onAppear {
            guard animate else { return }
            withAnimation(.easeInOut(duration: 1.7).repeatForever(autoreverses: true)) { sway = true }
        }
    }
}

// MARK: - shred all (item N): a photo fed up through a dotted laser into strips

private struct ShredAllGlyph: View {
    let tint: Color
    let size: CGFloat
    let animate: Bool

    @State private var feed: CGFloat = 0

    var body: some View {
        let laserY = size * 0.52
        let photoW = size * 0.52
        let photoH = size * 0.5
        // The picture climbs from below; `feed` runs 0 -> photoH so a fresh picture re-enters the bottom as the
        // last one finishes shredding out the top — the looping feed Carl described.
        let centreY = laserY + photoH * 0.55 - feed

        ZStack {
            // BELOW the laser: the solid, intact picture (masked to the region under the line).
            RoundedRectangle(cornerRadius: size * 0.04)
                .fill(tint)
                .frame(width: photoW, height: photoH)
                .position(x: size / 2, y: centreY)
                .mask {
                    Rectangle()
                        .frame(width: size, height: size * 0.5)
                        .position(x: size / 2, y: laserY + size * 0.25)   // everything below the laser
                }

            // ABOVE the laser: the SAME climbing picture, cut into vertical strips (the shreds).
            StripedRect(tint: tint, columns: 6, gap: size * 0.018, corner: size * 0.04)
                .frame(width: photoW, height: photoH)
                .position(x: size / 2, y: centreY)
                .mask {
                    Rectangle()
                        .frame(width: size, height: size * 0.5)
                        .position(x: size / 2, y: laserY - size * 0.25)   // everything above the laser
                }

            // THE DOTTED LASER LINE, on top of both, fixed.
            DottedLine(dot: max(1, size * 0.045), gap: size * 0.05, thickness: max(1, size * 0.06), tint: tint)
                .frame(width: size * 0.96, height: max(1, size * 0.06))
                .position(x: size / 2, y: laserY)
        }
        .frame(width: size, height: size)
        .onAppear {
            guard animate else { return }
            withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: false)) { feed = photoH }
        }
    }
}

// MARK: - develop all (the leak boundary): a pegged print releases DOWN off the line into the developing tray

/// The DEVELOP-ALL glyph — the deliberate publish-to-Photos action made visual. A print hangs from the drying
/// line (the same line keep-all hangs prints on) and DROPS down into the developing tray below it, looping. It
/// is the exact REVERSE of keep-all's read (there a kept negative flies DOWN onto the line; here a kept print
/// leaves the line DOWN into the tray that carries it out to Photos). Drawn in one `tint`, monochrome — the
/// tray is an outline so the dropping print reads as the moving subject. The drop is the leak: once it lands in
/// the tray it has left the on-device line, the same one-way trip develop makes to Apple Photos.
private struct DevelopAllGlyph: View {
    let tint: Color
    let size: CGFloat
    let animate: Bool

    @State private var drop: CGFloat = 0   // 0 = pegged on the line, 1 = settled in the tray

    var body: some View {
        let lineY = size * 0.20            // the drying line, near the top
        let printW = size * 0.30
        let printH = size * 0.34
        let pegToTop = lineY + printH / 2 + size * 0.06   // print centre while pegged to the line
        let trayTopY = size * 0.66         // the developing-tray rim
        let trayBottomY = size * 0.86
        let inTrayY = (trayTopY + trayBottomY) / 2          // print centre once it has settled in the tray
        let printY = pegToTop + (inTrayY - pegToTop) * drop

        ZStack {
            // THE DRYING LINE the print leaves (matches keep-all's line vocabulary — the on-device side).
            Capsule().fill(tint)
                .frame(width: size * 0.9, height: max(1, size * 0.045))
                .position(x: size / 2, y: lineY)

            // THE DEVELOPING TRAY (out to Photos) — an open outline trough at the bottom; the print lands in it.
            Path { p in
                let l = size * 0.18, r = size * 0.82
                p.move(to: CGPoint(x: l, y: trayTopY))
                p.addLine(to: CGPoint(x: l + size * 0.06, y: trayBottomY))
                p.addLine(to: CGPoint(x: r - size * 0.06, y: trayBottomY))
                p.addLine(to: CGPoint(x: r, y: trayTopY))
            }
            .stroke(tint, style: StrokeStyle(lineWidth: max(1, size * 0.05), lineCap: .round, lineJoin: .round))

            // THE PRINT — pegged to the line, then released DOWN into the tray. The peg fades as it lets go so the
            // drop reads as "released", not "lowered on a string".
            RoundedRectangle(cornerRadius: size * 0.03)
                .fill(tint)
                .frame(width: printW, height: printH)
                .overlay(alignment: .top) {
                    Circle().fill(tint)
                        .frame(width: size * 0.06, height: size * 0.06)
                        .offset(y: -size * 0.05)
                        .opacity(Double(1 - min(1, drop * 3)))   // the peg releases first
                }
                .position(x: size / 2, y: printY)
        }
        .frame(width: size, height: size)
        .onAppear {
            guard animate else { return }
            // Drop, hold in the tray a beat, then a fresh print re-pegs on the line — the looping publish feed.
            withAnimation(.easeIn(duration: 0.8).delay(0.3).repeatForever(autoreverses: false)) { drop = 1 }
        }
    }
}

/// A rectangle drawn as `columns` vertical strips with thin gaps — the "shredded" half of the shred-all glyph.
private struct StripedRect: View {
    let tint: Color
    let columns: Int
    let gap: CGFloat
    let corner: CGFloat

    var body: some View {
        GeometryReader { geo in
            let totalGap = gap * CGFloat(columns - 1)
            let stripW = max(0.5, (geo.size.width - totalGap) / CGFloat(columns))
            HStack(spacing: gap) {
                ForEach(0..<columns, id: \.self) { i in
                    // A little vertical jitter so the strips read as separated shreds, not a solid block.
                    RoundedRectangle(cornerRadius: corner * 0.5)
                        .fill(tint)
                        .frame(width: stripW)
                        .offset(y: i.isMultiple(of: 2) ? -geo.size.height * 0.04 : geo.size.height * 0.04)
                }
            }
        }
    }
}

/// A horizontal dotted line — the laser the photo feeds through.
private struct DottedLine: View {
    let dot: CGFloat
    let gap: CGFloat
    let thickness: CGFloat
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let count = max(1, Int(geo.size.width / (dot + gap)))
            HStack(spacing: gap) {
                ForEach(0..<count, id: \.self) { _ in
                    Capsule().fill(tint).frame(width: dot, height: thickness)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
        }
    }
}
