# The loupe joins the control band — one overlay system for the whole Light Table

> **Workline X52 (loupe half).** The [Light Table + Stream overlay design](light-table-stream-overlay-spec.md) (approved 2026-07-12) settled where every overlay lives on the Light Table's centred **plate** and on the Stream cell — and explicitly held the **loupe** (the magnified single-photo inspect/edit surface, `LightTableInspectEditor`) out of scope. The plate's control band shipped as **X58** (build 1688, Pass). The loupe was left on the old model: labels drawn **on the photo** and scrubbers pinned to the **bottom edge**. This doc records Carl's decision (2026-07-13) to finish the job: **the loupe joins the same reserved-zone control-band system.** One coherent overlay system spanning the strip and the loupe — not two.
>
> **Amended 2026-07-26 — the Lens/Provenance base row NO LONGER RESERVES SPACE; it overlays the bottom of the picture behind a soft gradient scrim, and no photo resizes for it. The reserve was applied only to the CENTRED filmstrip plate, so every photo shrank by the band's 34pt the instant it became the centred one and grew back when it stopped being centred — scrolling the strip made every photo pulse (founder-reported with a screen recording, 2026-07-26; his words: "I want no photo resize"). The reserved-zone principle SURVIVES for this surface's play/scrub transport, and is now STRONGER there: the loupe's transport reserve is CONSTANT — held whether or not a transport is currently mounted — so paging from a still to a video, and opening the loupe on a video while its movie is still loading, no longer resize the picture. The transport still RESERVES rather than overlays, deliberately: AN-T4 / OCD46 rejected the overlaid play/scrub capsule on device, and that rejection was confirmed on 2026-07-26 to be about the play/scrub capsule only, never the Lens/Provenance row. [Rule 3 of the shared contract](#3-the-shared-overlay-contract), the band bullets in [§4](#4-what-moves-in-the-loupe--from-on-photo-chips-to-the-band), [the reserved-zone layout](#5-the-reserved-zone-layout-in-the-loupe) with its sketch, the band column of [§7](#7-overlay-to-zone-reference-loupe), the plate-band claim in [§8](#8-what-this-does-not-change), and two [open dials](#10-open-dials) are superseded in part and preserved below as history — see [section 12](#12-amendment-2026-07-26--the-band-overlays-the-picture-the-transport-reserve-turns-constant). The one-system decision this doc exists to record is untouched — the two surfaces still share one band, and they now share one no-resize rule as well.**

## Table of contents

1. [What this settles](#1-what-this-settles)
2. [The two Light Table surfaces today](#2-the-two-light-table-surfaces-today)
3. [The shared overlay contract](#3-the-shared-overlay-contract) *(rule 3 is half-reversed — see §12)*
4. [What moves in the loupe — from on-photo chips to the band](#4-what-moves-in-the-loupe--from-on-photo-chips-to-the-band) *(the band is now an on-picture overlay; the transport is a separate reserved row — see §12)*
5. [The reserved-zone layout in the loupe](#5-the-reserved-zone-layout-in-the-loupe) *(the yields-to-the-band rule and the lift are superseded — see §12)*
6. [Why one system, not two](#6-why-one-system-not-two)
7. [Overlay-to-zone reference (loupe)](#7-overlay-to-zone-reference-loupe) *(the band zone is now an on-picture overlay — see §12)*
8. [What this does not change](#8-what-this-does-not-change) *(the plate band did change — see §12)*
9. [Diagram](#9-diagram)
10. [Open dials](#10-open-dials) *(two dials are closed and two open — see §12)*
11. [Provenance](#11-provenance)
12. [Amendment 2026-07-26 — the band overlays the picture; the transport reserve turns constant](#12-amendment-2026-07-26--the-band-overlays-the-picture-the-transport-reserve-turns-constant)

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

**Amended 2026-07-26 — rule 3 is half reversed, and "off the image" no longer means "out of the picture's space" (see [§12](#12-amendment-2026-07-26--the-band-overlays-the-picture-the-transport-reserve-turns-constant)).** Rules 1 and 2 stand. Rule 3 no longer governs the **Lens/Provenance base row**, which reserves **nothing** and is drawn **over** the picture's bottom edge behind a gradient scrim; it still governs the **play/scrub transport**, which keeps a reserved slot below the picture and now holds it **constantly**, mounted or not. The **one-component** claim survives and is the reason both surfaces changed together. The face marker remains the only *content-anchored* on-image overlay; the base row is system-placed chrome that overlays **without reserving** — a third case this contract did not anticipate. The **grow-a-row seam** clause is separately stale: change C5 deleted the strip band's playback row and the seam with it (see the [overlay spec §12](light-table-stream-overlay-spec.md#12-amendment-2026-07-26--the-strip-band-grows-no-playback-row-transport-lives-in-the-loupe)), and in the loupe the transport is a **separate row above the band**, not a row grown inside it.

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

**Amended 2026-07-26 — the destinations above are right, the geometry beneath them is not (see [§12](#12-amendment-2026-07-26--the-band-overlays-the-picture-the-transport-reserve-turns-constant)).** The Lens label, the Provenance label and the merged status chip **do** leave the photo corners for the band, exactly as this section says — but the band they land in is now an **overlay on the picture's bottom edge** behind a gradient scrim, not a strip carved out below the photo. The **scrubber / play-pause** bullet is superseded in its mechanism: the transport does not become a row of the band that "grows on top" with an internal seam. It is a **separate row seated above the band**, in its own **reserved** slot, and that slot is reserved **constantly** — for a still as much as for a video or a Live Photo. The Live **key-photo scrub** is the same capsule in the same slot, so it inherits the same constant reserve. Face markers and the FloatingToolPill bullets are untouched.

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

**Amended 2026-07-26 — this section is superseded for the band: the band yields to the photo now, and nothing lifts (see [§12](#12-amendment-2026-07-26--the-band-overlays-the-picture-the-transport-reserve-turns-constant)).** The Lens/Provenance row draws **on** the picture's bottom edge behind a soft gradient scrim and takes **no** space, so there is no lift, no landscape-versus-portrait fork, and no letterbox-black case to describe. The sketch above still shows the retired geometry — read the band row in it as sitting **over** the bottom of the render, and the playback row as a **separate, always-reserved** row above it rather than a seamed row inside one band. The "consistent place" goal survives and is better served: the band was consistent in *position* but not in *cost*, because only the centred plate ever paid for it. What still yields to chrome in the loupe is the **transport** slot — see §12. The text and sketch above are preserved as the original 2026-07-13 decision.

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

**Amended 2026-07-26 — the zones are right, their geometry is not (see [§12](#12-amendment-2026-07-26--the-band-overlays-the-picture-the-transport-reserve-turns-constant)).** Every *Band, left* and *right-hand status chip* cell above still names the correct, exclusively-owned zone; read "Band" throughout as **the base row overlaying the picture's bottom edge**, taking no space from it. The three *Band playback row* cells — Play/Pause, Scrubber, Key-photo scrub — should read **the transport row: a separate row above the band, in a slot the aperture reserves constantly**, not a row grown inside the band with an internal seam. §12.6 carries the replacement rows.

## 8. What this does not change

- **The Stream cell is untouched.** The Stream is a **viewing** surface; overlays are allowed on the cell
  (a centre Play/Pause for video, a centre hold-ring for Live, the one-line bottom info bar). This doc is
  about the Light Table's two **editing** surfaces only. The overlay spec's edit-versus-view test is the
  same; only the loupe's classification (edit, therefore clean canvas + band) is being enforced.
- **The plate band is unchanged.** X58 stands as built; the loupe adopts it, it is not redesigned.
  *(**Amended 2026-07-26 — the plate band did change, twice, and the loupe follows it both times.** C5 removed
  its playback row entirely ([overlay spec §12](light-table-stream-overlay-spec.md#12-amendment-2026-07-26--the-strip-band-grows-no-playback-row-transport-lives-in-the-loupe)),
  and the same day its reserve was removed in favour of an on-picture overlay
  ([§12 here](#12-amendment-2026-07-26--the-band-overlays-the-picture-the-transport-reserve-turns-constant)).
  The clause that matters survives: the loupe **adopts** the plate's band rather than redesigning one, which is
  why both corrections landed on both surfaces at once.)*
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
  more here (taller, more inset) or stays pixel-identical is a feel dial to settle on device. *(**Restated
  2026-07-26.** The height half is closed — the band is one shared base row,
  `LightTableControlBandLayout.baseRowHeight`, and it costs the picture nothing on either surface, so there is
  no room argument left to have. The **inset from the picture's bottom edge** stays open, and gains a sibling:
  the **scrim's depth and falloff**. See [§12](#12-amendment-2026-07-26--the-band-overlays-the-picture-the-transport-reserve-turns-constant).)*
- **Portrait lift in the loupe.** How far a portrait photo lifts to open the band — a feel dial, as on the
  plate. *(**Closed 2026-07-26 — moot.** Nothing lifts for the band; it overlays. What the loupe aperture does
  reserve is the **transport** slot, and that reserve is a constant, not a dial. See
  [§12](#12-amendment-2026-07-26--the-band-overlays-the-picture-the-transport-reserve-turns-constant).)*
- **Tap targets in both orientations.** The band's left labels and right chip, and the playback row, must
  be comfortably hittable in **both** orientations in the loupe as well as the plate — device verification
  before final.
- **Marker-versus-band crowding.** With dense per-face markers near the bottom of a portrait render,
  confirm the lift keeps markers and band from crowding. *(**Reopened in a new form 2026-07-26.** There is no
  lift to do the keeping-apart any more — the band sits **on** the render, so a low face marker and the band
  can now genuinely coincide, and the answer has to come from z-order, the scrim and the row's inset instead.
  See [§12](#12-amendment-2026-07-26--the-band-overlays-the-picture-the-transport-reserve-turns-constant).)*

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

## 12. Amendment 2026-07-26 — the band overlays the picture; the transport reserve turns constant

*Supersedes, in part: [rule 3 of the shared overlay contract](#3-the-shared-overlay-contract) and its "off the image, in the band" clause, the label / chip / scrubber bullets of [§4](#4-what-moves-in-the-loupe--from-on-photo-chips-to-the-band), [the reserved-zone layout](#5-the-reserved-zone-layout-in-the-loupe) including its sketch, the band and playback cells of [§7](#7-overlay-to-zone-reference-loupe), the "plate band is unchanged" bullet in [§8](#8-what-this-does-not-change), and two [open dials](#10-open-dials). **The decision this doc exists to record — one control-band system across both Light Table surfaces, not two — is untouched, and is the reason this correction lands on both at once.** Face markers, the FloatingToolPill exclusion, the Stream cell, the provenance and consent semantics, and the no-data / no-protocol note all stand. Original text preserved in place as history. The strip-side twin of this amendment is [the overlay spec's §13](light-table-stream-overlay-spec.md#13-amendment-2026-07-26--the-base-row-overlays-the-picture-the-transport-reserve-turns-constant).*

### 12.1 The shipped model

**The Lens/Provenance base row reserves nothing; it overlays the picture.** The base row — **Lens**, **Provenance**, and the **index/total counter** in the merged status chip — is drawn **on** the photo at its bottom edge, behind a **soft gradient scrim** that keeps the text legible over a bright or busy render. It takes **no** space from the loupe's aperture. Nothing lifts, and the landscape-letterbox versus portrait-lift fork of [§5](#5-the-reserved-zone-layout-in-the-loupe) has no subject.

**The play/scrub transport still reserves — and reserves constantly.** The transport row (play/pause plus the scrubber for a plain video; the key-photo scrub capsule for a Live Photo) keeps its **reserved slot** below the picture, and the loupe **holds that reserve whether or not a transport is currently mounted**. A still holds it. A video holds it. A Live Photo holds it before, during and after its movie loads.

The two rows are therefore no longer one object: the band overlays the render, the transport sits in reserved space, and they are seated separately. The "one continuous band with an internal seam" grammar that [§4](#4-what-moves-in-the-loupe--from-on-photo-chips-to-the-band) borrowed from the FloatingToolPill does not describe this surface — the strip's composite band and its seam were deleted by change C5 the same day, and the loupe's two rows are placed as siblings with a gap between them.

### 12.2 Why the band's reserve had to go — every photo pulsed

The reserve was **applied only to the centred filmstrip plate**. A photo therefore **shrank by the band's 34pt at the instant it became the centred one, and grew back the instant it stopped being centred** — scrolling the strip made every photo pulse. Carl reported it on **2026-07-26 with a screen recording**, and the instruction was one line:

> **"I want no photo resize"**

The general rule that falls out, and that binds the loupe as much as the strip: **a photo's rendered size must not depend on transient state** — not on whether it is the centred plate, not on which media type it is, not on whether an asset has finished loading. Chrome may come and go; the picture may not change size underneath it.

For the base row, [§5](#5-the-reserved-zone-layout-in-the-loupe)'s rule — *the photo yields to the band, never the reverse* — now reads exactly backwards: **the band yields to the photo.** The scrim is what that costs, and it is the right price. A gradient behind two labels and a status chip costs a sliver of legibility at the very bottom edge of the frame; the old design was costing 34pt of the render itself, intermittently.

### 12.3 Why the transport does NOT overlay — AN-T4 / OCD46

Overlaying the play/scrub capsule was tried and **rejected by the founder on device**: **AN-T4 / OCD46** — the capsule **cut across the subject** (his report was of it cutting a hoodie). A transport capsule is tall, opaque and interactive, and it lands where a person's body usually is; a scrimmed line of small text at the very bottom edge is a different kind of object, and the two do not have to be decided together.

**Carl confirmed on 2026-07-26 that the AN-T4 rejection was about the play/scrub capsule only — never about the Lens/Provenance row.** Both halves of this amendment therefore sit comfortably together, and the scope matters for future work: AN-T4 is not a reason the base row cannot overlay, and this amendment is not a reason the transport can.

### 12.4 Why the transport reserve is CONSTANT, not conditional

Reserving the slot only when a transport was mounted reproduced the defect the band had, twice over in the loupe:

- **Paging from a still to a video resized the picture** — the still reserved nothing, the video reserved the transport row, and the photo changed size at the page boundary.
- **Opening the loupe on a video resized the picture again** moments later, when the movie finished loading and the transport mounted.

Holding the reserve constant removes both. It costs a fixed strip of aperture on stills that will never mount a transport, and that is the correct trade under the rule in §12.2: **a constant reserve is not a resize; a conditional reserve is a resize by another name.** It also strengthens rule 3 of the [shared contract](#3-the-shared-overlay-contract) rather than weakening it — "reserved even when empty" is extended from *empty for this media type* to *empty for every media type*, which is the only version that actually guarantees the layout never reflows.

### 12.5 The contract, restated

1. **Every overlay has exactly one zone, and no two overlays share a zone.** *Unchanged.* The base row's zone is now a region **of** the picture rather than a strip below it, but it is still exclusively that row's.
2. **Media type changes which overlays are present — never where a present overlay sits.** *Unchanged, and easier to keep:* the band is identical for all three media types, and the aperture reserves the same points for all three.
3. **Zones are reserved even when empty.** *Half reversed.* It does **not** apply to the Lens/Provenance base row, which reserves nothing at all. It **does** apply to the play/scrub transport, harder than before: that slot is reserved constantly, for every media type, mounted or not.

### 12.6 The replacement overlay-to-zone rows

These rows replace the band and playback entries in [§7](#7-overlay-to-zone-reference-loupe). Every other row of §7 stands as written, with "Band" read as the on-picture overlay described in §12.1.

| Overlay | Loupe (edit surface) |
|---|---|
| Lens label | Base row, left — **overlaying the picture's bottom edge**, behind a gradient scrim; reserves nothing |
| Provenance label | Base row, left — same overlay, same scrim |
| Counter / media glyph / seen-kept state | Merged status chip, base row right — same overlay, same scrim |
| Play/Pause (video) | Transport row, in a slot the aperture reserves **constantly** — a separate row above the base row, never overlaid on the picture (AN-T4 / OCD46) |
| Scrubber (video / Live) | Transport row, same constant reserve |
| Key-photo scrub (Live) | Transport row — the same capsule in the same slot, so the same constant reserve |
| Face markers | On the image (content-anchored) — unchanged |
| FloatingToolPill | Floats free, excluded from both rows — unchanged |

**Shipped mechanism.** The band's height constant is `LightTableControlBandLayout.baseRowHeight` (34pt), and `LightTableControlBandLayout.bandHeight` has been exactly that base row since C5. It is no longer subtracted from the aperture on either surface; the band is drawn as an overlay seated on the picture's bottom edge with the gradient scrim behind its text. The loupe's bottom chrome is placed by `LoupeChromeStack`, whose transport term is composed from `LoupeTransportRow` (the slider line plus the caption line plus padding, spelled out in terms rather than as a magic number so a test can prove the reserve still matches the row); that stack is now reserved with the transport present **unconditionally**, so its height is the same number for a still, a plain video and a Live Photo.
