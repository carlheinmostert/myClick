# Camera zoom control — Variant G (locked)

*Status: Locked. Product + interaction source of truth for viewfinder zoom. Implement against this doc; the HTML mockup is the visual / gesture reference.*

## Table of contents

1. [Summary](#summary)
2. [Gesture model](#gesture-model)
3. [Optical vs digital](#optical-vs-digital)
4. [Zoom factor colors](#zoom-factor-colors)
5. [Zoom capsule (“the pull”)](#zoom-capsule-the-pull)
6. [Show zoom pill (Settings › Viewfinder)](#show-zoom-pill-settings--viewfinder)
7. [Shutter readout](#shutter-readout)
8. [Coach copy](#coach-copy)
9. [Modes](#modes)
10. [Out of scope / non-goals](#out-of-scope--non-goals)
11. [Reference](#reference)

---

## Summary

Variant **G** is the locked zoom control for the myClick camera viewfinder:

- Vertical drag **anywhere on the viewfinder** zooms (up = in, down = out).
- Pinch still works (same zoom factor).
- Double-tap the viewfinder cycles optical lens stops.
- One glass **zoom capsule** shows the current factor (icon + number only).
- The shutter always shows the same factor as a redundant readout.
- Factor color tells optical stop / between / digital at a glance.

Shelved alternatives (right gutter scrub, shutter-scrub, discrete chip rails, hold-to-fan) stay in the prototype for history only — do not ship them.

---

## Gesture model

### Vertical drag

- Drag vertically on the viewfinder to change zoom.
- **Up** = zoom in; **down** = zoom out.
- Arm after a short vertical threshold (~10 pt in the mock) so taps do not accidentally zoom.
- **Ignore drag start** on these hit targets (same zones for double-tap):
  - Shutter (and the bottom chrome band around it)
  - Zoom capsule
  - Beans / floating toolbar (and any other chrome that must keep its own gestures)

### Pinch

- Standard pinch-to-zoom remains available.
- Pinch and drag share the **same** zoom factor / session — one continuous value, not two competing scales.

### Distance-based log-ish mapping

While dragging, map **vertical distance** (not velocity) into log-space zoom:

- Equal pixels of drag ≈ equal **relative** zoom change.
- Not linear in zoom factor.
- **No velocity gain** (fast flicks must not amplify sensitivity).

Mock reference (tune feel on device, keep the shape):

- Anchor at the arm point: `logZoom0 = ln(zoomAtArm)`.
- `dist = originY - currentY` (up positive).
- `zoom = exp(logZoom0 + dist * K)` with `K ≈ 0.0045` → roughly **~220 pt ≈ one e-fold** (~2.7× relative).

Pinch should feel consistent with the same factor range and magnets, even if the OS supplies the pinch delta.

### Magnets (optical stops)

- **While dragging:** soft pull toward nearby optical stops (gentle bias, still continuous).
- **On release:** stronger snap onto an optical stop when within a small window (~0.12× in the mock).
- Crossing / landing on a stop may fire a light haptic (product polish; not load-bearing for v1).

### Double-tap — cycle optical stops

Double-tap the viewfinder (same ignore zones as drag):

1. If already **on** an optical stop → jump to the **next** stop left→right, wrapping after the last (mock order: `0.5 → 1 → 2 → 3 → 0.5`).
2. If **between** stops or in **digital** → jump to the next stop **at or above** the current factor; if past the last stop, wrap to the first (e.g. past 3× → 0.5).

Implementation must use the device’s real optical stop list (see [Optical vs digital](#optical-vs-digital)), not hard-code 0.5/1/2/3.

---

## Optical vs digital

| Kind | Meaning |
|---|---|
| **Optical stops** | Native lens / camera switch points from the device (AVFoundation / device zoom factors). The mock uses `0.5 / 1 / 2 / 3` as a stand-in. |
| **Digital** | Any zoom **beyond** the highest optical stop. |

Rules:

- Query the real device for optical factors; do not assume Ultra Wide / 1× / 2× / 3× on every phone.
- Soft magnets + release snap apply to **optical** stops only.
- Digital range continues past optical max up to a platform-sensible ceiling (mock allows up to 10× for demo).
- Double-tap never lands “in digital”; it always lands on an optical stop (or wraps to the first).

---

## Zoom factor colors

Apply the same color state to the **capsule factor** and the **shutter readout** (and tint the capsule icon with the factor when on-lens or digital).

| State | Color | When |
|---|---|---|
| On optical stop | Gold `#fbbf24` | Current zoom is within epsilon of a device optical stop |
| Between stops | Default | Between optical stops, not digital — white on dark chrome; dark (`#111`) on the white shutter disc |
| Digital | Red `#ff453a` | Zoom past optical max |

**Priority:** digital > on-lens > default.

Shutter note: gold on a white disc needs a dark halo / text-shadow so `#fbbf24` still reads as gold (mock does this). Red gets a lighter halo for the same reason.

Display formatting (mock):

- Capsule: one decimal, e.g. `1.0×`, `2.4×`.
- Shutter: compact, e.g. `1×`, `2.4×`, `10×`.

---

## Zoom capsule (“the pull”)

A single glass capsule on the viewfinder:

- **Contents:** custom swipe icon + zoom factor only.
- **Never show:** “slide to zoom”, a Digital badge, or any subtitle.
- **Icon:** custom **Touch trail** (candidate F) — finger-dot with a vertical trail and N/S chevrons. No SF Symbol match. Source: [`docs/mockups/assets/icon-swipe-vertical.svg`](../mockups/assets/icon-swipe-vertical.svg); compare sizes in [`docs/mockups/icon-swipe-vertical-lab.html`](../mockups/icon-swipe-vertical-lab.html). Capsule size ~18 pt; coach hero ~72 pt.
- **Tap capsule →** open the coach overlay (see [Coach copy](#coach-copy)).
- Idle vs dragging may change capsule emphasis (e.g. slight bloom while gesturing); content stays icon + factor.

---

## Show zoom pill (Settings › Viewfinder)

Add a Viewfinder setting:

| | |
|---|---|
| **Title** | Show zoom pill |
| **Description** | Keep the zoom capsule visible on the viewfinder. Off: hide it at rest — it only appears while you drag or pinch, then goes away when you let go (even if still zoomed). |
| **Default** | **On** |

Behavior:

- **On (default):** capsule always visible.
- **Off:** capsule visible **only while actively dragging or pinching**; hidden at rest even if zoom ≠ 1× (including 0.5×, telephoto optical, or digital). Hide immediately on gesture end.
- Shutter readout is unaffected — always on (see below).

---

## Shutter readout

- Always show the current zoom factor **inside** the shutter disc.
- Same color rules as the capsule (default / gold / red), with contrast treatment for the white disc.
- Purpose: redundancy when “Show zoom pill” is Off, and a constant glanceable position while framing.

Do not put zoom scrubbing on the shutter (shelved).

---

## Coach copy

Tap the zoom capsule to show a one-shot coach overlay on the viewfinder. Dismiss with **Got it** or by tapping outside / starting a real drag.

**Title:** Drag to zoom

**Body:**

> Slide **up** to zoom in, **down** to zoom out — anywhere on the viewfinder. Double-tap steps through the lenses (0.5 → 1 → 2 → 3, then around again — including back through 1×).

Notes for implementation:

- Replace the example stop list in copy with the device’s actual optical stops when they differ from the mock, or keep a short generic line (“Double-tap steps through the lenses”) if the stop list is long.
- Coach is teaching, not a Settings surface — no controls other than dismiss.
- Centered idle “discovery coach” chevrons are **not** part of the locked idle chrome; discovery is the capsule + optional tap-for-coach.

---

## Modes

Photo, Video, and Live Photo **share one zoom session**:

- Switching capture mode must not reset zoom to 1×.
- The same gesture model, capsule, shutter readout, colors, and Show-zoom-pill behavior apply in all three.
- Respect platform limits per mode (e.g. a mode that cannot reach a given factor should clamp; do not invent a second zoom UI).

---

## Out of scope / non-goals

Do **not** ship or expose:

- Velocity-based gain on the drag curve
- User-facing Settings for curve type / sensitivity profiles
- Right-edge gutter scrub (Variant F and earlier)
- Shutter-disc scrub / hold-to-zoom-on-shutter
- Apple-style discrete chip cluster as the primary control (held only as historical prototypes A–E)
- Capsule subtitle, “slide to zoom” hint text, or a Digital badge

Haptics on lens ticks are optional polish; absence must not block shipping the gesture model.

---

## Reference

### Mockup and assets

| Path | Role |
|---|---|
| [`docs/mockups/camera-zoom-control-prototype.html`](../mockups/camera-zoom-control-prototype.html) | Interactive prototype — open with `?variant=G` (default). Idle vs dragging phones side by side. |
| [`docs/mockups/icon-swipe-vertical-lab.html`](../mockups/icon-swipe-vertical-lab.html) | Icon candidates A–F; **F (Touch trail)** is locked. |
| [`docs/mockups/assets/icon-swipe-vertical.svg`](../mockups/assets/icon-swipe-vertical.svg) | Locked capsule / coach glyph (24×24 optical grid). |
| [`docs/mockups/assets/vf-zoom-scene.jpg`](../mockups/assets/vf-zoom-scene.jpg) | Viewfinder scene used in the G mock. |

Serve the mockup folder over localhost and open the HTML in a browser (not as a raw `file://` editor preview) when reviewing feel.

### Related issues

From the mockup notes:

- **#28** — zoom buttons / discrete chips (G replaces chip-primary UX; optical stops remain via double-tap + magnets)
- **#27** — pinch zoom (retained alongside drag)
- **#664** — toolbar / expandable picker language (beans and toolbar stay ignore zones; capsule sits in the same chrome family)
