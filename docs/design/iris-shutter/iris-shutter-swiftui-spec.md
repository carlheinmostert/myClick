# Iris shutter — SwiftUI implementation spec

## Table of Contents

1. [Scope](#scope)
2. [Source of truth](#source-of-truth)
3. [Coordinate system](#coordinate-system)
4. [The blade shape](#the-blade-shape)
5. [Per-blade layers](#per-blade-layers)
6. [Assembly](#assembly)
7. [Motion](#motion)
8. [The seam patch](#the-seam-patch)
9. [Colour tokens](#colour-tokens)
10. [Accessibility and performance](#accessibility-and-performance)
11. [Acceptance checks](#acceptance-checks)

---

## Scope

Re-implement [`iris-shutter-22x38.svg`](iris-shutter-22x38.svg) as a native
SwiftUI component, `IrisShutterView`, defaulting to a 22 x 38 pt frame but
resolution-independent (all geometry derives from the frame size). The component
loops autonomously and exposes a way to hold the open or pinpoint pose.

Design rationale and physics narrative live in
[`iris-shutter-animation.md`](iris-shutter-animation.md); this document is the
build recipe.

## Source of truth

The SVG is canonical. Where this spec and the SVG disagree, the SVG wins — it is
commented, self-contained, and every constant below is copied from it. Verify the
Swift build against the SVG side by side (open both at ~10x) before shipping.

## Coordinate system

Everything is defined in **mechanism space**: origin at the slot centre, y-down
(SwiftUI's native orientation, same as the SVG — coordinates carry over with no
sign flips). The mechanism-to-slot transform, applied once around the slot
centre `(w/2, h/2)`:

```
rotate(30 deg) then scale(2.6 * w / 22)
```

At the default 22 x 38 the scale factor is exactly 2.6. Blade geometry below is
in mechanism units, drawn in the blade's **closed pose**.

## The blade shape

One `Shape` (or `Path` builder for `Canvas`), five segments:

| # | Segment | Command | Values (mechanism units, y-down) |
|---|---|---|---|
| 1 | Start (root of cutting edge) | move | (8.38, -2.89) |
| 2 | Cutting edge | arc | centre (2.812, -6.788), radius 6.8, startAngle 35.0 deg, endAngle 140.0 deg, sweeping in the +angle direction |
| 3 | Leading edge (to rim) | quad curve | control (-1.87, 4.74), end (2.74, 10.24) |
| 4 | Outer rim | arc | centre (0, 0), radius 10.6, startAngle 75.0 deg, endAngle -18.0 deg, sweeping in the -angle direction |
| 5 | Root cap | quad curve | control (9.4, -3.6), end (8.38, -2.89), then close |

Angles are measured in the y-down space (`atan2(y, x)`); "+angle direction" means
increasing `atan2` angle, which is visually clockwise on screen. Beware the
`Path.addArc(clockwise:)` flag: in flipped (y-down) coordinates its meaning is
inverted relative to what is drawn on screen. Segment 2 sweeps 35 -> 140 in the
+angle direction and segment 4 sweeps 75 -> -18 in the -angle direction; assert
correctness visually against the SVG, not by the flag name.

Sketch:

```swift
struct IrisBladeShape: Shape {
    // Mechanism units; caller applies the mechanism transform.
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 8.38, y: -2.89))
        p.addArc(center: CGPoint(x: 2.812, y: -6.788), radius: 6.8,
                 startAngle: .degrees(35), endAngle: .degrees(140),
                 clockwise: false) // verify visually: sweep 35 -> 140 in +angle
        p.addQuadCurve(to: CGPoint(x: 2.74, y: 10.24),
                       control: CGPoint(x: -1.87, y: 4.74))
        p.addArc(center: .zero, radius: 10.6,
                 startAngle: .degrees(75), endAngle: .degrees(-18),
                 clockwise: true) // verify visually: sweep 75 -> -18 in -angle
        p.addQuadCurve(to: CGPoint(x: 8.38, y: -2.89),
                       control: CGPoint(x: 9.4, y: -3.6))
        p.closeSubpath()
        return p
    }
}
```

## Per-blade layers

Each blade draws three layers, in order:

1. **Fill** — radial gradient centred at the blade-local origin, radius 12
   mechanism units: `#1d1d23` at 0, `#26262c` at 0.5, `#3b3b43` at 1. Because the
   gradient is defined in blade-local space and the blade is drawn in its closed
   pose, all six fills coincide exactly at the pinpoint — this is what makes the
   overlap seams melt at full stop-down. Do not replace with a per-blade linear
   gradient.
2. **Overlap-seam bevel** — stroke the leading-edge quad (segment 3 only), width
   0.16, round caps, linear gradient along it from the tip end to the rim end:
   `#9a9aa4` at opacity 0, 0.3, 0.85, 0.95 (stops 0, 0.5, 0.8, 1). Gradient
   endpoints in blade-local space: (-2.4, -2.42) to (2.74, 10.24).
3. **Cutting-edge bevel** — stroke the cutting-edge arc (segment 2 only), width
   0.16, round caps, linear gradient from root to tip: `#9a9aa4` at opacity 1, 1,
   0.25, 0 (stops 0, 0.42, 0.7, 1). Endpoints: (8.38, -2.89) to (-2.4, -2.42).

## Assembly

Recommended: a single `Canvas` inside a `TimelineView(.animation)` — exact affine
control, one draw pass, no view-tree rotation anchoring issues.

Draw order per frame:

1. Flood light: fill the slot rect with a radial gradient centred at the slot
   centre, radius 12 slot pt: `#ffffff` -> `#f0f0f5` (0.55) -> `#cfcfd8` (1).
2. Push the mechanism transform (translate to centre, rotate 30 deg, scale).
3. For `k in 0..<6`: push `rotate(60 * k)`, then `rotate(swing, around: (9.6, 0))`
   — i.e. translate(9.6, 0), rotate(swing), translate(-9.6, 0) — then draw the
   three blade layers.
4. Seam patch (see below).
5. Pop to slot space; stroke the frame hairline: rect inset 0.25, stroke width
   0.5, `#9a9aa4` at 60% opacity.

The blades paint over each other in `k` order — this produces the root-over-tip
stacking and is load-bearing; do not reorder.

## Motion

`swing` runs between **-25.5 deg (open)** and **-5.5 deg (pinpoint)**, measured
from the drawn closed pose. One 3 s loop:

| Phase | Time (s) | swing | Easing |
|---|---|---|---|
| Hold open | 0.00 - 0.36 | -25.5 | — |
| Close | 0.36 - 1.14 | -25.5 -> -5.5 | cubic bezier (0.55, 0, 0.45, 1) |
| Hold pinpoint | 1.14 - 1.65 | -5.5 | — |
| Open | 1.65 - 2.55 | -5.5 -> -25.5 | cubic bezier (0.3, 0, 0.25, 1) |
| Hold open | 2.55 - 3.00 | -25.5 | — |

Implement with a `KeyframeTimeline<Double>` (iOS 17, matches min target) sampled
inside the `TimelineView` closure by `t = now.truncatingRemainder(dividingBy: 3)`.
`CubicKeyframe` control points map 1:1 from the beziers above.

## The seam patch

2-D stacking cannot close the cyclic overlap (blade 0 should cover blade 5's tip
near the open pose). Repaint blade `k = 0` once more, after the six blades,
clipped to the wedge sector — in mechanism space: `(0,0)` to `(12.98, -5.25)`,
arc of radius 14 in the +angle direction to `(10.72, 9)`, close — with opacity
keyframed on the same 3 s clock: 1 until 0.36 s, fading to 0 by 0.9 s, 0 until
1.86 s, back to 1 by 2.55 s. (In the SVG: values `1;1;0;0;1;1` at keyTimes
`0;0.12;0.3;0.62;0.85;1`.)

## Colour tokens

Monochrome only — the brand accent is not chosen yet and nothing here may pick
one.

| Token | Value |
|---|---|
| floodCore / floodMid / floodEdge | #ffffff / #f0f0f5 / #cfcfd8 |
| bladeCore / bladeMid / bladeRim | #1d1d23 / #26262c / #3b3b43 |
| bevel | #9a9aa4 (opacity per gradient stop, see layers) |
| frameHairline | #9a9aa4 at 0.6 |

## Accessibility and performance

- Respect `accessibilityReduceMotion`: render the static open pose
  (swing -25.5) with no timeline.
- The whole draw is 19 paths and 2 rects per frame — trivially 60/120 fps in
  `Canvas`; no `drawingGroup()` needed. Avoid per-blade SwiftUI views with
  `rotationEffect`, which makes pivot anchoring awkward and adds layout cost.
- The component is decorative: mark it `accessibilityHidden(true)` unless it
  doubles as a control, in which case the host supplies the label.

## Acceptance checks

1. Side-by-side with the SVG at 10x: blade silhouette, bevel placement, and
   stacking match in the open, mid (swing -15), and pinpoint poses.
2. Wide open, the aperture polygon's farthest reach is 9.85/11 of half-width —
   the opening never touches the frame at any time in the loop.
3. At the pinpoint hold, a lit dot ~1.6 pt across remains (never a blackout).
4. On a black host background and on a busy photo background, each blade reads
   as an outlined shape (bevels + frame hairline).
5. Reduce Motion shows the static open pose.
6. No colour anywhere — greys only.
