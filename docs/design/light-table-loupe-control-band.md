# The loupe joins the control band — one overlay system for the whole Light Table

> **Workline X52 (loupe half).** The [Light Table + Stream overlay design](light-table-stream-overlay-spec.md) (approved 2026-07-12) settled where every overlay lives on the Light Table's centred **plate** and on the Stream cell — and explicitly held the **loupe** (the magnified single-photo inspect/edit surface, `LightTableInspectEditor`) out of scope. The plate's control band shipped as **X58** (build 1688, Pass). The loupe was left on the old model: labels drawn **on the photo** and scrubbers pinned to the **bottom edge**. This doc records Carl's decision (2026-07-13) to finish the job: **the loupe joins the same reserved-zone control-band system.** One coherent overlay system spanning the strip and the loupe — not two.

## Table of contents

1. [What this settles](#1-what-this-settles)
2. [The two Light Table surfaces today](#2-the-two-light-table-surfaces-today)
3. [The shared overlay contract](#3-the-shared-overlay-contract)
4. [What moves in the loupe — from on-photo chips to the band](#4-what-moves-in-the-loupe--from-on-photo-chips-to-the-band)
5. [The reserved-zone layout in the loupe](#5-the-reserved-zone-layout-in-the-loupe)
6. [Why one system, not two](#6-why-one-system-not-two)
7. [Overlay-to-zone reference (loupe)](#7-overlay-to-zone-reference-loupe)
8. [What this does not change](#8-what-this-does-not-change)
9. [Diagram](#9-diagram)
10. [Open dials](#10-open-dials)
11. [Provenance](#11-provenance)

---

## 1. What this settles

The [overlay spec](light-table-stream-overlay-spec.md) gave the Light Table one boring, load-bearing
rule: **every overlay has a reserved home, and media type only decides which overlays are present — never
lets one overlay evict another's home.** It built that rule into the plate's **control band**: a clean
image with a band below it carrying the Lens and Provenance tap-to-popup labels on the left, a merged
status chip on the right, and a playback row that grows on top for video and Live.

But the plate is only one of the Light Table's two surfaces. The **loupe** — the surface you are actually
in when you judge a render face by face, before you develop — never got the band. It still draws its Lens
label **on the picture** and hangs its scrubber off the **bottom edge**. That is precisely the ad-hoc
placement the overlay spec retired everywhere else, still living on the one surface where an honest,
uncluttered canvas matters most. Two surfaces on two different overlay systems is a split-brain: a control
sits in one place on the strip and a different place in the loupe, and the same collision class the band
fixed on the plate is still latent in the loupe.

This doc closes that gap. **The loupe mounts the same control band as the plate.** Same contract, same
zones, same grow-a-row playback grammar — so the whole Light Table reads as one system.

## 2. The two Light Table surfaces today

The Light Table has two zoom levels, and they answer the "may an overlay touch the image?" question
differently only by accident of history, not by design:

- **The strip (the centred plate).** Photos sit in the film strip; the centred one is the plate. It wears
  the **X58 control band** — clean canvas (only content-anchored face markers on the image), Lens and
  Provenance as tap-to-popup labels band-left, the merged status chip (counter + media glyph + seen/kept
  dot) band-right, a playback row growing on top for a clip. Mounted as a root overlay for the plate.
- **The loupe (`LightTableInspectEditor`).** Tap the plate and it opens magnified for the real editing
  work — per-face keep/obscure, add/move/resize a face, re-identify, set a Live's key photo, brush the
  render. This surface is **still on the pre-band model**: the Lens label is drawn on the photo corner,
  and video/Live scrubbing hangs off a separate bottom-edge control rather than the band.

Both are **editing** surfaces — the photographer is judging the render, not browsing a feed — so both
deserve the overlay spec's clean-canvas treatment. Only one has it. The fix is not new rules; it is
**applying the rules we already approved to the surface that was left out.**

## 3. The shared overlay contract

The overlay spec's [governing principle](light-table-stream-overlay-spec.md#governing-principle--every-overlay-has-a-reserved-zone)
is now **shared across both Light Table surfaces**, not re-derived per surface. Restated, because it is
the load-bearing part:

1. **Every overlay has exactly one zone, and no two overlays share a zone.** The Lens label's zone is the
   Lens label's zone; the scrubber has its own. They can never collide.
2. **Media type changes which overlays are present — never where a present overlay sits.** Switching a
   loupe item from photo to video lights up the playback zone (empty for a still) and moves nothing else.
3. **Zones are reserved even when empty.** A still's playback zone is vacant but still owned; nothing
   spills into it.

The concrete embodiment of the contract is **one control-band component**, mounted by both the plate and
the loupe. It is not copied or re-implemented per surface — the same band, the same zones, the same
grow-a-row seam. The **only** on-image overlay permitted on either surface is the **face marker**, because
it is content-anchored (it sits on the face it describes and is part of reading the render). Everything
system-placed lives **off the image, in the band**.

## 4. What moves in the loupe — from on-photo chips to the band

Everything the loupe currently draws on the photo or hangs off the bottom edge relocates into the band:

- **Lens label.** Was on the photo (corner). Moves to the **band, left**, as a tap-to-popup: default
  `Lens: As Taken`; while a destination lens is active, `Lens: <Click name>`. Tapping opens the anchored
  popover listing the photo's contributing Clicks by name (the [ADR-0014](../adr/0014-unified-photo-provenance.md)
  provenance set). Identical to the plate.
- **Provenance label.** Moves to the **band, left**, as a tap-to-popup — the item's identity-free
  provenance summary (obscuring mode, count of contributing Clicks, kept/obscured counts, develop
  timestamp, app version). Both popovers are transient and user-triggered, so a popover flashing briefly
  over the image is fine; the resting state is a clean canvas.
- **Counter, media-type glyph, seen/kept state.** Merge into the **single status chip, band-right** — one
  status object, not three marks scattered around the frame.
- **Video / Live scrubber and play/pause.** Were a separate bottom-edge control. Move into the band's
  **playback row**, which **grows on top** of the label/chip row with an internal seam — the same
  grow-a-row grammar the FloatingToolPill uses (one band that got taller for a clip, not a playback bar
  bolted on). For a Live Photo, the loupe's **key-photo** scrub reuses this same expanding row (it already
  scrubs the *obscured* clip — unchanged; see the [video and Live Photo note §4](video-live-photo/video-live-photo-capture-and-light-table.md)).
- **Face markers.** Stay **on the image** — the one allowed on-image overlay, and in the loupe the
  load-bearing one: per-face editing is the loupe's whole job, so the markers must sit on their faces.
- **The FloatingToolPill.** Unchanged — it still **floats free**, excluded from the band. The band is for
  fixed status and playback; the pill is the movable action surface (brushes — including the
  [soft-keep brush, ADR-0044](../adr/0044-refine-third-brush-pull-into-soft-render.md) — styles, remove,
  key-photo, zoom). The two do not merge on either surface.

## 5. The reserved-zone layout in the loupe

The loupe is a near-full-bleed single photo. The band sits **below** the photo, and — exactly as on the
plate — **the photo yields to the band, never the reverse**:

- **Landscape shot:** the photo letterboxes; the band uses the already-present **letterbox black** — no
  lift needed.
- **Portrait shot:** the photo fills more of the surface, so it **lifts slightly** to open the band
  beneath it.

The band is in a **consistent place** whether you are on the strip or zoomed into the loupe — that
consistency is the point. A reader glancing between the two surfaces finds the Lens label in the same
place, the status chip in the same place, the scrubber in the same place.

```
  Loupe — clean canvas, band below (same contract as the plate)

  +-------------------------------------------------+
  |                                                 |
  |            [ face marker ]                       |   <- ONLY face markers
  |                              [ face marker ]     |      touch the image
  |                                                 |
  |          (the render, judged honestly)          |
  |                                                 |
  +-------------------------------------------------+
  |  Lens: As Taken   Provenance      [ 3/12  ▷ ♥ ] |   <- band, always present
  | ----------------------------------------------- |      left labels · right chip
  |  ⏵  ────────────●───────────────────────────    |   <- playback row grows on
  +-------------------------------------------------+      TOP for video / Live
                                                            (internal seam)

     ( FloatingToolPill floats free, excluded from the band )
```

The loupe generally has **more vertical room** than the strip's plate (a single photo versus a film-strip
band), so the band may breathe more here — but the placement rule is identical, so the two never feel like
different systems.

## 6. Why one system, not two

- **Consistency.** A control is in the same place on both surfaces. Muscle memory built on the strip
  transfers straight into the loupe.
- **The clean-canvas covenant, where it matters most.** The loupe is the **most** editing-focused surface
  — you are judging per-face renders before the irreversible develop. That judgement needs the most honest,
  least-cluttered view of the pixels. Keeping labels and scrubbers off the loupe image is not tidiness; it
  is the covenant *you saw exactly what leaves*.
- **Reuse.** One band component, one grow-a-row playback grammar, one merged status chip — mounted by both
  surfaces. No parallel loupe implementation to keep in sync.
- **It closes the X52 collision class on the loupe too.** The plate's Lens-label-behind-playback collision
  ([X52's original symptom](light-table-stream-overlay-spec.md#what-each-workline-gets-from-this-spec)) was
  latent in the loupe as well — an on-photo label plus a bottom-edge scrubber is the same un-owned-corner
  problem. Reserved zones make it impossible by construction, not merely avoided by careful tuning.

## 7. Overlay-to-zone reference (loupe)

Which overlays are present in the loupe, and the zone each occupies (mirroring the
[overlay spec's plate column](light-table-stream-overlay-spec.md#overlay-to-zone-reference)):

| Overlay | Loupe (edit surface) |
|---|---|
| Face markers | On the image (content-anchored) |
| Lens label | Band, left (tap-to-popup) — **relocated from the photo corner** |
| Provenance label | Band, left (tap-to-popup) |
| Photo counter | Merged into the right-hand status chip |
| Media-type glyph | Merged into the right-hand status chip |
| Seen/kept state | Merged into the right-hand status chip (state dot) |
| Play/Pause (video) | Band playback row (grows on top, internal seam) — **relocated from the bottom edge** |
| Scrubber (video / Live) | Band playback row (full-width) — **relocated from the bottom edge** |
| Key-photo scrub (Live) | Band playback row (the expanding-row grammar) |
| FloatingToolPill | Floats free, excluded from the band |

## 8. What this does not change

- **The Stream cell is untouched.** The Stream is a **viewing** surface; overlays are allowed on the cell
  (a centre Play/Pause for video, a centre hold-ring for Live, the one-line bottom info bar). This doc is
  about the Light Table's two **editing** surfaces only. The overlay spec's edit-versus-view test is the
  same; only the loupe's classification (edit, therefore clean canvas + band) is being enforced.
- **The plate band is unchanged.** X58 stands as built; the loupe adopts it, it is not redesigned.
- **The provenance and consent semantics are unchanged.** Relocating the Lens and Provenance labels moves
  *where they sit*, not *what they say* — the [ADR-0014](../adr/0014-unified-photo-provenance.md) stamp and
  the destination-lens model behind the Lens label are the same.
- **No new data, no protocol change.** This is a UI-layout unification; it touches no stored data class and
  no cryptographic contract.

## 9. Diagram

The inline layout sketch in [§5](#5-the-reserved-zone-layout-in-the-loupe) is the working reference. A
polished, theme-aware house-standard companion diagram — the loupe control band, still versus video/Live,
alongside the existing plate diagram ([lt-control-band.html](../mockups/lt-control-band.html)) so the two
surfaces read as one system — is a **follow-up** for the Library.

## 10. Open dials

- **Loupe band size and inset.** The loupe has more room than the strip's plate; whether the band breathes
  more here (taller, more inset) or stays pixel-identical is a feel dial to settle on device.
- **Portrait lift in the loupe.** How far a portrait photo lifts to open the band — a feel dial, as on the
  plate.
- **Tap targets in both orientations.** The band's left labels and right chip, and the playback row, must
  be comfortably hittable in **both** orientations in the loupe as well as the plate — device verification
  before final.
- **Marker-versus-band crowding.** With dense per-face markers near the bottom of a portrait render,
  confirm the lift keeps markers and band from crowding.

## 11. Provenance

Decided by Carl on 2026-07-13. Extends the [Light Table + Stream overlay design](light-table-stream-overlay-spec.md)
(approved 2026-07-12) — the loupe half of workline **X52**; the plate half shipped as **X58** (build 1688).

Related documents: the [overlay spec](light-table-stream-overlay-spec.md) (the reserved-zone principle and
the plate band this doc extends to the loupe), the [Light Table layout spec](../light-table-layout-spec.md)
(the vertical band math and the tool-pill exclusion), the [video and Live Photo capture and Light Table
note](video-live-photo/video-live-photo-capture-and-light-table.md) and [ADR-0034](../adr/0034-video-and-live-photo-async-pocket-render.md)
(the FloatingToolPill grow-a-row grammar and the media-type model), the [obscure styles and destination
lenses design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) (the origin
of the Lens label, relocated here), [ADR-0014](../adr/0014-unified-photo-provenance.md) (the identity-free
provenance stamp behind the provenance label), and [ADR-0044](../adr/0044-refine-third-brush-pull-into-soft-render.md)
(the soft-keep brush, a FloatingToolPill action the loupe hosts).
