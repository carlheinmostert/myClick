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
//   - keepAll        -> photos pegged to a washing line, swaying gently (the drying line they hang on after a
//                       bulk keep). A gentle sway loop unless reduce-motion is on.
//   - shredAll       -> a photo fed UP through a dotted laser line, emerging as separated strips above it,
//                       looping. The solid picture is below the laser, the shreds above — exactly Carl's note.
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
            case .manualObscure: ManualObscureGlyph(on: on, tint: tint, size: size)
            case .faceMarkers:   FaceMarkersGlyph(on: on, tint: tint, size: size)
            case .keepAll:       KeepAllGlyph(tint: tint, size: size, animate: !reduceMotion)
            case .shredAll:      ShredAllGlyph(tint: tint, size: size, animate: !reduceMotion)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - the shared face

/// A small neutral face (head outline, two eyes, a mouth), drawn in `tint`, optionally going soft (blurred).
/// Shared by the manual-obscure and face-markers glyphs so the two read as the SAME face — only the treatment
/// (a blur vs a box) differs, which is exactly Carl's "same icon, just put the block around the face".
private struct FaceCore: View {
    let tint: Color
    var blurred: Bool = false
    let diameter: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(tint, lineWidth: max(1, diameter * 0.085))
            Circle().fill(tint)
                .frame(width: diameter * 0.13, height: diameter * 0.13)
                .offset(x: -diameter * 0.18, y: -diameter * 0.07)
            Circle().fill(tint)
                .frame(width: diameter * 0.13, height: diameter * 0.13)
                .offset(x: diameter * 0.18, y: -diameter * 0.07)
            Capsule().fill(tint)
                .frame(width: diameter * 0.30, height: max(1, diameter * 0.075))
                .offset(y: diameter * 0.20)
        }
        .frame(width: diameter, height: diameter)
        .blur(radius: blurred ? diameter * 0.085 : 0)
    }
}

/// The fingertip accent at the lower-right CORNER — the "tap a face" cue Carl wanted on both glyphs. A small
/// corner accent so it never pushes the face/box off-centre (AH9).
private struct Fingertip: View {
    let tint: Color
    let size: CGFloat
    var body: some View {
        Image(systemName: "hand.point.up.left.fill")
            .font(.system(size: size * 0.34, weight: .regular))
            .foregroundStyle(tint)
            .offset(x: size * 0.27, y: size * 0.28)
    }
}

// MARK: - manual obscure (item D): a face being blurred under a fingertip

private struct ManualObscureGlyph: View {
    let on: Bool
    let tint: Color
    let size: CGFloat

    var body: some View {
        // The face is CENTRED and fills most of the glyph (AH7 — match the mic's visual weight; AH9 — centred).
        let face = size * 0.72
        ZStack {
            FaceCore(tint: tint, blurred: on, diameter: face)
            // ON: a frosted patch over the face reads as the placed mask, on top of the already-softened face.
            if on {
                RoundedRectangle(cornerRadius: size * 0.10)
                    .fill(tint.opacity(0.22))
                    .frame(width: face * 0.80, height: face * 0.52)
            }
            Fingertip(tint: tint, size: size)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - face markers (item H): a face boxed by a recognition marker, under a fingertip

private struct FaceMarkersGlyph: View {
    let on: Bool
    let tint: Color
    let size: CGFloat

    var body: some View {
        // Box + face both CENTRED and filling the glyph (AH9 — was offset up-left and read off-centre).
        let box = size * 0.74
        ZStack {
            // The marker BOX: a solid frame when ON, a faint dashed outline when OFF (the off state still says
            // "this is the face-marker control", just hidden).
            RoundedRectangle(cornerRadius: size * 0.10)
                .stroke(tint,
                        style: StrokeStyle(lineWidth: max(1, size * 0.06),
                                           dash: on ? [] : [size * 0.10, size * 0.08]))
                .opacity(on ? 1 : 0.4)
                .frame(width: box, height: box)
            FaceCore(tint: tint, diameter: box * 0.72)
            Fingertip(tint: tint, size: size)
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
