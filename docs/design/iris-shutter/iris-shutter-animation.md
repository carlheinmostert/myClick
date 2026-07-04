# Iris shutter animation (22 x 38)

## Table of Contents

1. [What this is](#what-this-is)
2. [Design intent](#design-intent)
3. [The physical model](#the-physical-model)
4. [Geometry reference](#geometry-reference)
5. [Motion](#motion)
6. [Colour](#colour)
7. [Files and links](#files-and-links)
8. [Revision history](#revision-history)

---

## What this is

An animated camera iris designed to fit a 22 x 38 pt slot in the app UI. Six blades
slice in from the frame edges over flood light, breathing between a bright opening
that stops short of the frame and a lit pinpoint — never fully open, never fully
shut. The deliverable is one self-contained SVG with native SMIL motion (no
scripts), so it plays anywhere an SVG renders; for the app itself, the companion
[SwiftUI implementation spec](iris-shutter-swiftui-spec.md) carries the same
numbers into a native component.

- Asset: [`docs/design/iris-shutter/iris-shutter-22x38.svg`](iris-shutter-22x38.svg)
- Interactive study (controls, filmstrip, source):
  [`docs/design/iris-shutter/iris-shutter-study.html`](iris-shutter-study.html)
- SwiftUI spec: [`docs/design/iris-shutter/iris-shutter-swiftui-spec.md`](iris-shutter-swiftui-spec.md)

## Design intent

Carl's brief, distilled across five revisions:

- **Model the physics honestly.** The blades are real mechanism parts with real
  pivots and one degree of freedom — not a morphing mask.
- **The rectangle is the viewfinder.** No circular barrel in view: the 22 x 38
  window is a crop over a larger iris, as if zoomed in with the frame as a
  viewfinder over the scene. Blades are anchored beyond the edges and enter from
  them.
- **Flood light behind.** The icon is very small; whatever the blades leave open
  must glow. Behind the mechanism is a white radial flood.
- **Never fully open.** The aperture stops short of the viewport boundary — the
  blades keep every edge and corner at all times.
- **Never fully shut.** The stop-down lands on a lit pinpoint (~1.6 pt), then the
  iris reopens and the loop repeats.
- **Defined outlines.** Every visible blade boundary is drawn in the same white
  bevel — cutting edge, overlap seam, and a hairline where the blades meet the
  frame — so the blades stay defined against whatever sits behind the icon.
- **Monochrome.** House rule; the signature colour stays open for the brand
  sprint. Nothing in this asset picks a colour.

## The physical model

The mechanism is a classic fan iris, drawn 2.6x larger than the frame and turned
30 degrees, which places all six pivot pins outside the visible rectangle.

- **Fixed pins, one motion.** Each blade rides a pivot pin 9.6 mechanism units
  from the optical centre, one pin every 60 degrees. The only motion in the whole
  mechanism is each blade swinging about its own pin — the single degree of
  freedom a real actuation ring drives.
- **Edges that close by geometry.** Every cutting edge is a circular arc (radius
  6.8 mechanism units). Wide open the six arcs share one centre and form a round
  aperture; as the blades swing, each arc's centre walks away and the arc advances
  on the middle, passing exactly through the optical centre at 41.5 degrees of
  swing.
- **The swing is capped at both ends.** It runs 19.5 to 39.5 degrees. At 19.5 the
  aperture is a rounded hexagon whose farthest reach is 9.85 pt against the
  frame's 11 pt half-width, so the opening never touches the frame. At 39.5 — two
  degrees short of geometric closure — a ~1.6 pt pinpoint of light remains.
- **Blades sized for the closed state.** Each blade is drawn in its closed pose,
  where six of them must tile past the frame's far corners (half-diagonal 21.95 pt
  against a covered radius of 27.6 pt). Opening rotates them back out; whatever
  swings past the edges simply leaves the crop, the way real blades tuck into a
  lens housing.
- **Overlap, root over tip.** Blades stack the way a real fan iris does: each
  blade's tip slides under the root of its neighbour. The bevel highlight on each
  cutting edge fades toward the tip as it disappears into the neighbour's shadow.
  2-D stacking cannot close the cyclic loop (real irises flex in 3-D), so the one
  impossible seam is handled two ways: the blade fill is a single radial gradient
  about the mechanism axis, making all six fills coincide exactly in the closed
  pose (overlap seams show while the blades move and all but vanish at the
  pinpoint), and a wedge-clipped repaint of blade 0 restores correct stacking over
  blade 5's tip near the open pose, fading out during the close.

## Geometry reference

All coordinates are mechanism units in the blade's closed pose, y-down, origin at
the optical centre. The mechanism group transform is
`translate(11 19) rotate(30) scale(2.6)`.

| Constant | Value |
|---|---|
| Canvas | 22 x 38, centre (11, 19) |
| Mechanism scale | 2.6 |
| Mechanism rotation | 30 deg |
| Pivot pin (per blade, local) | (9.6, 0), pitch 60 deg |
| Cutting-edge arc | centre (2.812, -6.788), radius 6.8, from (8.38, -2.89) to (-2.4, -2.42) |
| Leading edge | quadratic from (-2.4, -2.42), control (-1.87, 4.74), to (2.74, 10.24) |
| Outer rim arc | centre (0, 0), radius 10.6, back to (10.08, -3.28) |
| Root cap | quadratic, control (9.4, -3.6), to (8.38, -2.89) |
| Swing (about pivot, from drawn closed pose) | -25.5 deg (open) to -5.5 deg (pinpoint) |
| Geometric closure | at -3.5 deg in this frame (41.5 deg from design full-open); the animation stops 2 deg short |
| Open aperture reach | inradius 9.23 pt, corners 9.85 pt (frame half-width 11 pt) |
| Pinpoint | ~1.6 pt across |
| Seam wedge clip | sector 0,0 to (12.98, -5.25) arc r14 to (10.72, 9) |
| Frame hairline | rect inset 0.25, stroke width 0.5 |

The full path data and gradient definitions are in the SVG itself, which is
commented and is the canonical source for exact values.

## Motion

One 3 s loop, four phases with holds at both ends:

| Phase | keyTimes | Easing (cubic bezier) |
|---|---|---|
| Hold open | 0.00 - 0.12 | — |
| Close | 0.12 - 0.38 | 0.55, 0, 0.45, 1 |
| Hold pinpoint | 0.38 - 0.55 | — |
| Open | 0.55 - 0.85 | 0.3, 0, 0.25, 1 |
| Hold open | 0.85 - 1.00 | — |

The seam-patch layer animates opacity 1 -> 0 -> 1 on the same clock (visible near
open, gone by the pinpoint).

## Colour

Monochrome greys only — the brand accent is deliberately not chosen here.

| Token | Value | Use |
|---|---|---|
| Flood light | #ffffff -> #f0f0f5 -> #cfcfd8 (radial, r 12 pt) | behind the blades |
| Blade fill | #1d1d23 -> #26262c -> #3b3b43 (radial about mechanism axis, r 12 mech units) | blade bodies |
| Bevel white | #9a9aa4 | cutting edge, overlap seam, frame hairline |
| Cutting-edge fade | opacity 1 -> 0 toward tip (stops 0.42 / 0.7 / 1) | tip slides under neighbour |
| Seam fade | opacity 0 at tip -> 0.95 at rim (stops 0.5 / 0.8) | outline weighted toward the frame |
| Frame hairline | #9a9aa4 at 60% opacity, 0.5 wide | bounds blades at the crop |

## Files and links

- [`iris-shutter-22x38.svg`](iris-shutter-22x38.svg) — the animated asset
  (self-contained SMIL; drop into any SVG-rendering surface).
- [`iris-shutter-study.html`](iris-shutter-study.html) — interactive design study:
  live loop with motion/speed/stage controls, actual-size chips, stop-by-stop
  filmstrip, and the full source with a download button.
- [`iris-shutter-swiftui-spec.md`](iris-shutter-swiftui-spec.md) — implementation
  spec for the native SwiftUI component.

## Revision history

| Rev | Change |
|---|---|
| 1 | Circular barrel iris, full close, pins and ring visible |
| 2 | Frame-native: barrel removed, mechanism scaled 2.6x / turned 30 deg, blades enter from the edges; closed-pose blade design for full coverage |
| 3 | Never fully shut: swing stops at 39.5 deg leaving a pinpoint |
| 4 | Flood light behind the blades; open end capped at 19.5 deg so the aperture stays inside the frame |
| 5 | Defined outlines: white overlap seams (frame-weighted) and frame hairline |
