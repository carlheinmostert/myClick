# Camera viewfinder — zoom + tap-to-focus (locked)

*Status: Locked. Product + interaction source of truth for viewfinder **zoom** (Variant G) and **tap-to-focus / exposure** (issues #26 / #32). Implement against this doc. HTML mockups are the visual / gesture reference. Session refinements locked 2026-07-22 (pull placement / no-jump, pull-expand presets + drag tip, shutter pull-only, reticle ~1.5s, display-space zoom ladder, **Mid** pull/chip size, pull-expand tip = EV coach card shell / no Got it / ~1s).*

*Formerly: `camera-zoom-control-variant-g.md` — renamed when tap-to-focus was folded into the same workline (`AP` / `feat/camera-tap-focus-and-zoom`) because zoom and focus share the pull and the vertical-drag gesture.*

## Table of contents

1. [Summary](#summary)
2. [Shared control: the pull](#shared-control-the-pull)
3. [Pull-expand optical presets](#pull-expand-optical-presets)
4. [Modes of the vertical drag](#modes-of-the-vertical-drag)
5. [Temporary adjustment banner](#temporary-adjustment-banner)
6. [Zoom — gesture model](#zoom--gesture-model)
7. [Zoom — display factors + optical vs digital](#zoom--display-factors--optical-vs-digital)
8. [Zoom — factor colors](#zoom--factor-colors)
9. [Tap-to-focus + exposure](#tap-to-focus--exposure)
10. [AE/AF Lock](#aeaf-lock)
11. [Silent face-follow (AF default)](#silent-face-follow-af-default)
12. [Coach copy](#coach-copy)
13. [Show zoom pill (Settings › Viewfinder)](#show-zoom-pill-settings--viewfinder)
14. [Shutter readout](#shutter-readout)
15. [Trust face markers](#trust-face-markers)
16. [Capture modes](#capture-modes)
17. [Out of scope / non-goals](#out-of-scope--non-goals)
18. [Reference](#reference)

---

## Summary

One viewfinder control surface covers **zoom** and **tap-to-focus / exposure**:

| Idle (no focus chrome) | After tap / while AE/AF locked |
|---|---|
| Vertical drag = **zoom** | Vertical drag = **exposure bias (EV)** |
| Pull shows zoom factor + swipe icon | Pull shows EV figure + **focus-mode icon** (stand-in OK until asset lands) |
| Zoom factor colors (gold / white / red) | Pull ink is **fixed gold** — does **not** track lens tones |
| Pinch zoom + double-tap optical cycle | Zoom gestures off until chrome clears |
| Silent AF/AE toward recognised faces | Face-follow paused; user POI (or lock) wins |

Also locked:

- Yellow focus reticle on tap (~**1.5 s** fade when unlocked); never baked into saved media.
- Long-press → **AE/AF Lock** (persistent chrome + badge until unlock).
- **Temporary adjustment banner (option A)** — top-center glass pill while zoom or EV gesturing only (not the pull-expand tip).
- **Zoom-mode pull tap → expand optical presets** trailing (device stops in display space) + short non-modal coach-card tip; not a modal zoom coach. Outside tap collapses chips **and** still sets tap-to-focus.
- **EV-mode pull tap → exposure coach** (not zoom chips).
- One **shared** pull capsule — content switches in place; **must not jump** when entering focus / EV chrome.
- Pull sits at **true top-leading of usable chrome** (under Dynamic Island / status), not on the letterboxed image’s top edge.
- Ring **bean handles hide** while focus chrome (reticle / lock) is up.
- Camera flip clears tap, lock, EV bias, and resumes idle zoom + face-follow.
- Mode A **photo + video** (including while recording). Not Mode B import.
- UI zoom figures are **display space** via `displayVideoZoomFactorMultiplier` (e.g. iPhone 17 Pro ladder often **0.5 · 1 · 2 · 4 · 8**).
- **No zoom factor inside the shutter** — pull-only for zoom / EV figures; shutter stays mode icon (+ recording chrome).

Shelved zoom alternatives (right gutter scrub, shutter-scrub, always-on chip rails, hold-to-fan) stay in the zoom prototype for history only — do not ship them. Discrete optical chips are **pull-expand only**, not an idle default chip rail.

---

## Shared control: the pull

Spoken / product nickname: **the pull**. Engineering: **zoom capsule** (`ZoomCapsuleView`) — same chrome when it shows zoom or EV.

One **shared** glass capsule. Zoom factor and EV swap **in place** in that same control — layout / frame must **not jump** when focus chrome comes up (stable figure width, same top-leading pin).

| | Zoom mode (idle) | Focus / EV mode (reticle or lock) |
|---|---|---|
| **Contents** | Swipe icon + zoom factor only | Focus-mode icon + `EV ±x.x` only |
| **Icon** | Touch trail (candidate F) — [`icon-swipe-vertical.svg`](../mockups/assets/icon-swipe-vertical.svg) | **Separate** focus/EV icon (stand-in: same swipe glyph until the asset is chosen) |
| **Never show** | “slide to zoom”, Digital badge, subtitle | EV slider / sun rail beside the reticle |
| **Ink** | Optical / between / digital tones | Fixed gold `#fbbf24` |
| **Tap pull →** | Expand optical presets trailing (see [Pull-expand](#pull-expand-optical-presets)) | Exposure coach |

Idle vs dragging may change capsule emphasis (e.g. slight bloom while gesturing); content stays icon + figure.

**Size (locked — mock Mid):** shared pull and optical chips match Mid in [`tap-to-focus-viewfinder.html`](../mockups/tap-to-focus-viewfinder.html) — ~halfway Compact→Comfort. Row height **33 pt**, swipe icon **21 pt**, figure/chip type **14 pt** bold rounded, capsule horizontal padding **10 pt**, icon–figure gap **6 pt**, chip padding **11×6 pt**, chip gap **5 pt**, presets leading gap **9 pt**, figure slot width **68 pt**. Compact (28/12/18) felt too small on device; rejected ~2×: 56 / 24 / 36. Zoom and EV states share the same metrics; only ink/copy change.

**Placement — true top-leading of the app’s usable chrome:**

- Just below safe area / Dynamic Island / Apple status chrome (`deviceSafeArea.top` + small gutter ≈ 8 pt, leading inset).
- **Not** parked on the top edge of the letterboxed live image, and **not** in the black margin above the picture.
- Pin from the full glass; do **not** double-count the parent safe-area inset (that historically dropped the pull onto the letterbox / image-top band).
- Same pin for zoom and EV; only contents and ink change.

**Settings title** remains “Show zoom pill” for the visibility preference (see below) — even though the pull also shows EV in focus mode.

---

## Pull-expand optical presets

**Locked via mock iteration** ([`tap-to-focus-viewfinder.html`](../mockups/tap-to-focus-viewfinder.html)).

In **zoom mode** (no focus chrome), tapping the pull expands a non-modal row of optical-stop chips to the **trailing** side of the capsule:

- Chip list = the device’s real `opticalStops` (not a hard-coded mock list).
- **No modal coach**, no scrim, no “Got it” card for zoom discovery.
- Chips **stay expanded** until:
  - the user taps a chip → jump to that stop (animated) and **collapse**, or
  - the user taps **anywhere else** on the viewfinder → **collapse and still deliver tap-to-focus** (zoom unchanged; the tap is not swallowed). Double-tap while expanded collapses only (no optical cycle).
- Starting a real vertical drag or pinch collapses the row, then the gesture continues as zoom.
- Entering focus chrome (tap / lock) or covering the camera with review collapses the row.

On expand, flash a short tip that reuses the **same Focus Mode coach card** as the EV coach (`FocusModeCoachCard` / `FocusModeCoachCardContent`): ultraThinMaterial, corner radius 20, padding 22×24, 72 pt vertical-swipe icon, title3/semibold title, subheadline body — but **non-modal**: no scrim, **no Got it** (`showsDismissButton: false`), not blocking, `allowsHitTesting(false)`. **Not** the temporary Zoom/Exposure adjustment-banner glass pill.

**Title:** Drag up or down to zoom

**Body:**

> Slide up to zoom in, down to zoom out — anywhere on the viewfinder.

**Placement:** top-center, **below** the pull + expanded optical chip row with a clear gap (prefer measured pull-wrap bottom + ~12 pt; never share the chip band). Lifetime ~**1 s**, or clear immediately on any touch / when a live zoom or EV drag starts. Chip lifetime is independent of this tip (chips do not auto-time out).

In **EV mode**, pull tap opens the **exposure coach** path — not zoom chips (see [Coach copy](#coach-copy)).

---

## Modes of the vertical drag

One gesture family; **ownership switches** with focus chrome:

1. **Idle** — vertical drag (and pinch) drive **zoom**.
2. **Focus chrome up** (unlocked reticle after tap, or AE/AF Lock) — the same vertical drag drives **EV**. Zoom drag/pinch/double-tap are off for that window.
3. When unlocked reticle **fades** (~1.5 s) — EV bias **resets to neutral**, zoom ownership returns, silent face-follow resumes if a recognised face is present.

Arm after a short vertical threshold (~8–10 pt) so short taps set focus without starting a drag. A drag that crossed the threshold must **not** retarget focus on lift.

**Ignore drag / tap-to-focus start** on:

- Shutter (and the bottom chrome band around it)
- The pull (capsule + expanded preset chips) — tap expands presets or opens EV coach; does not set POI
- Beans / floating toolbar / other tappable chrome
- Letterboxed bars outside the live image

---

## Temporary adjustment banner

**Locked: option A** (mock: [`tap-to-focus-viewfinder.html`](../mockups/tap-to-focus-viewfinder.html)).

Top-center **glass pill** under the Dynamic Island / status bar while Zoom or Exposure is gesturing. Overlay only — never in saved media. Observe zoom/focus in a leaf host (AF99c), not in `ViewfinderView` body for high-frequency ticks.

This banner is **only** the live Zoom / Exposure readout. The pull-expand drag tip uses a separate **Focus Mode coach card** (non-modal) — see [Pull-expand optical presets](#pull-expand-optical-presets).

| Kind | Label | Figure |
|---|---|---|
| Zoom drag / pinch active | `Zoom` (muted white) | Factor via existing capsule format, e.g. `2.4×` |
| EV / exposure drag active | `Exposure` (**gold** `#fbbf24`) | Signed figure, e.g. `+0.5` / `-1.0` (white) — **exposure** wording, not “focus” |

Visibility:

- Overlay only while the matching gesture is active (never in saved media).
- After Zoom/EV release: linger ~**0.4 s**, then fade out.
- When the **AE/AF LOCK** chip is up, the banner sits **below** the lock chip (no collision).

---

## Zoom — gesture model

*(Variant G — unchanged in spirit; ownership only while idle.)*

### Vertical drag

- Drag vertically on the viewfinder to change zoom.
- **Up** = zoom in; **down** = zoom out.
- Arm after a short vertical threshold so taps do not accidentally zoom.
- Ignore zones: see [Modes of the vertical drag](#modes-of-the-vertical-drag).

### Pinch

- Standard pinch-to-zoom remains available **in idle / zoom ownership**.
- Pinch and drag share the **same** zoom factor / session.

### Distance-based log-ish mapping

While dragging, map **vertical distance** (not velocity) into log-space zoom:

- Equal pixels of drag ≈ equal **relative** zoom change.
- **No velocity gain**.

Device-tuned reference (keep the shape; numbers may nudge on device):

- Anchor at the arm point: `logZoom0 = ln(zoomAtArm)`.
- `dist = originY - currentY` (up positive).
- `zoom = exp(logZoom0 + dist * K)` with `logDragK ≈ 0.009` → roughly **~110 pt ≈ one e-fold** (~**2×** prior Variant G / first mock pass).

### Magnets (optical stops)

- **While dragging:** soft magnets **stronger** than the first mock pass (`softMagnetRadius ≈ 0.16`, strength ≈ `0.58`).
- **On release:** stronger snap when within a small window (~0.12×) — release snap retained.
- Crossing / landing on an optical stop fires a **light** selection haptic tick (debounced per stop while gesturing; `Haptics.selectionTick`).

### Double-tap — cycle optical stops

Double-tap the viewfinder (same ignore zones), **only while zoom owns the gesture**:

1. If already **on** an optical stop → jump to the **next** stop, wrapping after the last (example 17 Pro display ladder: `0.5 → 1 → 2 → 4 → 8 → 0.5`).
2. If **between** or **digital** → jump to the next stop **at or above** the current factor; wrap past the last.

Use the device’s real optical stop list in **display space** — do not hard-code a phone’s ladder in product code.

---

## Zoom — display factors + optical vs digital

UI and magnets speak **display space**, not raw `AVCaptureDevice.videoZoomFactor`.

| Concept | Meaning |
|---|---|
| **Display factor** | What the pull shows. `display = hardware × displayVideoZoomFactorMultiplier`. On iPhone 17 Pro, hardware min is typically `1.0` (ultra-wide) while the multiplier is `0.5`, so the UI shows **`0.5×`** at that floor. |
| **Optical stops** | Switch-over factors plus secondary native-resolution factors, converted into display space (and including wide `1×` when in range). A typical 17 Pro display ladder: **0.5 · 1 · 2 · 4 · 8**. Always query the live device — ladders differ by phone. |
| **Digital** | Any zoom **beyond** the highest optical stop. Pull ink goes **red** while showing zoom in digital. |

Rules:

- Query the real device for min / max / switch-overs / secondary native factors; build `opticalStops` in display space.
- Soft magnets + release snap + pull-expand chips + double-tap cycle use **optical** stops only.
- Double-tap never lands “in digital”; it always lands on an optical stop (or wraps).

---

## Zoom — factor colors

Apply only while the pull shows **zoom** (not EV). Same color on the **pull factor** and **pull icon tint**. Shutter has no zoom figure — these tones do not apply there.

| State | Color | When |
|---|---|---|
| On optical stop | Gold `#fbbf24` | Within epsilon of a device optical stop |
| Between stops | Default (white on dark chrome) | Between optical stops, not digital |
| Digital | Red `#ff453a` | Zoom past optical max (red tone on the pull when showing zoom) |

**Priority:** digital > on-lens > default.

Display formatting:

- Pull (zoom): one decimal, e.g. `0.5×`, `1.0×`, `2.4×`.

---

## Tap-to-focus + exposure

### Tap

- Tap the live image → set **focus point of interest** and **exposure point of interest** together (Apple pairing).
- Show a **fixed-size yellow square** reticle centred on the tap (not sized to a face). Overlay only — never in the saved photo/video.
- White recognised-face trust boxes **stay visible** underneath (unless the user has turned trust display off).
- Enter **focus chrome** → vertical drag ownership switches to EV; beans hide.

### Reticle lifetime (unlocked)

- ~**1.5 seconds**, then fade.
- Any EV drag **resets** the fade timer.
- On fade: clear reticle, **reset EV bias to neutral**, return zoom ownership, resume silent face-follow if applicable.

### Exposure (no on-screen slider)

- While focus chrome is up, vertical drag anywhere (same mapping family as zoom) adjusts **exposure target bias**.
- **Up** = brighter; **down** = darker.
- Drag gain is ~**+30%** vs the original mock (~60 pt ≈ 1 EV → `evDragK = 1/60 × 1.3`, ~46 pt ≈ 1 EV). Device-tuned; keep the shape if numbers nudge.
- Feedback is the **pull** (`EV ±x.x`, fixed gold) plus the temporary adjustment banner while gesturing — not a sun rail glued to the reticle.
- Bias without chrome is invisible control → bias resets when unlocked chrome fades. Lock is the intentional “keep this exposure” path.

### Preview geometry

Preview is a processed image (not `AVCaptureVideoPreviewLayer`). Convert tap → device point via the same scaled-to-fit / letterbox math as `faceOverlayRect` (including front-camera mirror).

---

## AE/AF Lock

- **Long-press** (~0.45s) on the viewfinder → lock focus + exposure at that point.
- Persistent yellow reticle (locked variant) + **AE/AF LOCK** chip.
- No fade timer while locked; EV drag still works; pull stays in EV mode.
- **Lock beats** silent face-follow.
- Unlock / retarget: short tap elsewhere (or retarget). Starting a vertical EV drag does not unlock by itself.
- Flip camera: clear lock, EV, tap state.

---

## Silent face-follow (AF default)

When idle (no user tap chrome, not locked):

- If one or more **recognised** faces are on screen, steer AF/AE to the winner — **no yellow reticle**.
- Winner score: **area × (1 − normalised distance from frame centre)**, with hysteresis (~20%) so the winner does not flicker.
- **Follow** the face as it moves (throttled POI updates — not every frame).
- Unrecognised / stranger faces do **not** win (they are for blur only).
- If no recognised face: device continuous AF (no forced centre point).
- After unlocked reticle fades (or unlock from lock with no retarget holding chrome): resume face-follow when a recognised face is present.

---

## Coach copy

**Zoom mode** no longer opens a modal coach — see [Pull-expand optical presets](#pull-expand-optical-presets) (chips + short non-modal coach-card tip using the same card shell, no Got it, ~1 s).

**EV mode** (pull showing exposure): tap the pull to show the exposure coach — same Focus Mode **coach card** shell as the pull-expand tip (`FocusModeCoachCardContent`: ultraThinMaterial, 20 pt radius, icon + title + body), with **Got it** (`showsDismissButton: true`). **Non-modal:** no dimming scrim, not blocking. Dismiss with **Got it**, tap outside, or starting a real vertical drag. Discovery, not a one-time tip — each EV pull tap may present it again.

### Pull-expand tip (zoom-mode pull tap)

Same card as Exposure coach; **no Got it**; auto-dismiss ~1 s (or any touch).

**Title:** Drag up or down to zoom

**Body:** Slide up to zoom in, down to zoom out — anywhere on the viewfinder.

### Exposure coach (pull showing EV)

**Title:** Drag to adjust exposure

**Body:**

> Slide **up** to brighten, **down** to darken — anywhere on the viewfinder.

No EV slider; the pull is readout + coach entry, not a fiddle control.

### Legacy zoom coach copy (retired for pull tap)

Kept only if some other entry point ever needs it — **not** wired to the pull:

**Title:** Drag to zoom

**Body:** Slide **up** to zoom in, **down** to zoom out — anywhere on the viewfinder. Double-tap steps through the lenses.

---

## Show zoom pill (Settings › Viewfinder)

| | |
|---|---|
| **Title** | Show zoom pill |
| **Description** | Keep the zoom capsule visible on the viewfinder. Off: hide it at rest — it only appears while you drag or pinch, then goes away when you let go (even if still zoomed). |
| **Default** | **On** |

Behavior:

- **On (default):** pull always visible (zoom or EV figures depending on mode).
- **Off:** pull visible **only while actively dragging or pinching** in zoom ownership; hidden at rest even if zoom ≠ 1×. Hide immediately on gesture end.
- While **focus chrome** is up, keep the pull visible for EV readout regardless of this setting (exposure feedback must not vanish mid-adjust). Confirm on device if Off + focus-tap feels right; do not hide EV figures during an active reticle/lock.
- Zoom factor lives on the pull only (no shutter readout).

---

## Shutter readout

- **No zoom factor inside the shutter.** Zoom and EV figures are **pull-only**.
- Shutter stays the capture-mode icon (and recording stop / progress chrome) only.
- Do not put zoom scrubbing on the shutter (shelved).

---

## Trust face markers

White recognised-face outlines + names (trust display):

- Default **on**.
- Stay visible under the yellow reticle (they do not steal hits).
- Optional **user kill switch** (Settings / developer-style) if clutter bothers on a shoot — not auto-hide when focus chrome appears.
- Silent face-follow may continue using recognised face rects even when the white overlay is hidden.

---

## Capture modes

Photo, Video, and Live Photo **share one zoom session**:

- Switching capture mode must not reset zoom to 1×.
- The same zoom gesture model, pull, colors, and Show-zoom-pill behavior apply in all three when zoom owns the drag.
- Tap-to-focus / EV / lock apply in Mode A **photo and video** (including mid-recording). Respect platform limits; clamp factors rather than inventing a second UI.

**Out of product for this doc:** Mode B import (no live AF/AE session).

---

## Out of scope / non-goals

Do **not** ship or expose:

- On-screen EV sun slider / rail beside the reticle (Apple’s sticky control — replaced by full-viewfinder drag + pull readout)
- Velocity-based gain on the drag curve
- User-facing Settings for curve type / sensitivity profiles
- Right-edge gutter scrub (Variant F and earlier)
- Shutter-disc scrub / hold-to-zoom-on-shutter
- Apple-style discrete chip cluster as the **primary** always-visible / idle-default zoom control (pull-expand chips on zoom-mode pull tap are in scope; a permanent chip rail is not)
- Capsule subtitle, persistent “slide to zoom” under the pull, or a Digital badge
- Baking reticle / coach / pull / adjustment banner into saved media
- Tap-to-focus on Mode B import
- Modal zoom coach / blocking scrim / Got-it card on zoom-mode pull tap (replaced by non-modal pull-expand + short coach-card tip, no scrim / Got it)

---

## Reference

### Mockups and assets

| Path | Role |
|---|---|
| [`docs/mockups/tap-to-focus-viewfinder.html`](../mockups/tap-to-focus-viewfinder.html) | **Integrated** zoom + tap-to-focus / EV / lock / pull-expand presets / temporary Zoom–Exposure adj-banner (option A) / non-modal pull-expand coach-card tip / EV coach / face kill switch. Primary reference for the combined workline. |
| [`docs/mockups/camera-zoom-control-prototype.html`](../mockups/camera-zoom-control-prototype.html) | Zoom-only Variant G history — open with `?variant=G`. |
| [`docs/mockups/icon-swipe-vertical-lab.html`](../mockups/icon-swipe-vertical-lab.html) | Icon candidates A–F; **F (Touch trail)** locked for zoom. |
| [`docs/mockups/assets/icon-swipe-vertical.svg`](../mockups/assets/icon-swipe-vertical.svg) | Locked zoom pull / coach glyph (24×24). Focus-mode icon TBD. |
| [`docs/mockups/assets/vf-zoom-scene.jpg`](../mockups/assets/vf-zoom-scene.jpg) | Viewfinder scene used in the G zoom mock. |

Serve the mockup folder over localhost when reviewing feel.

### Related issues

- **#26** — tap-to-focus
- **#32** — exposure + AE/AF lock (paired with #26; shared reticle / pull)
- **#27** — pinch zoom (retained alongside drag)
- **#28** — zoom buttons / discrete chips (chip-primary idle rail out of scope; optical stops via pull-expand chips + double-tap + magnets)
- **#664** — toolbar / expandable picker language (beans and toolbar stay ignore zones; pull sits in the same chrome family)

### Workline

- Wave board **AP** — `feat/camera-tap-focus-and-zoom` (zoom from former AO absorbed).
