# Light Table and Stream overlay design

> The rules for where every overlay lives on the two photo surfaces — the Light Table (the post-capture edit surface) and the Stream (the browse surface) — across the three media types a myClick item can be: photo, video, and Live Photo. Approved by Carl on 2026-07-12. This spec is the shared home for four worklines: **X52** (the Lens label lost behind the video Play/Pause), **X48** (the Stream media-type glyph), **X49** (the Stream bucket number), and the removal of the per-cell **YOURS** tag. It settles the structural question those four each poked at from a different angle: what is allowed to sit on top of a photo, and where does each thing go.

## Table of contents

1. [What this settles](#what-this-settles)
2. [Governing principle — every overlay has a reserved zone](#governing-principle--every-overlay-has-a-reserved-zone)
3. [Edit versus view — clean canvas versus convenience](#edit-versus-view--clean-canvas-versus-convenience)
4. [The Light Table plate](#the-light-table-plate)
5. [The Stream cell](#the-stream-cell)
6. [The Live hold-ring glyph](#the-live-hold-ring-glyph)
7. [Overlay-to-zone reference](#overlay-to-zone-reference)
8. [What each workline gets from this spec](#what-each-workline-gets-from-this-spec)
9. [Diagrams](#diagrams)
10. [Open dials](#open-dials)
11. [Provenance](#provenance)

---

## What this settles

A myClick item is one of three media types: a **photo**, a **video**, or a **Live Photo**. Each type wants slightly different controls — a still needs no playback, a video needs play/pause and a scrubber, a Live needs a press-and-hold to play. When those controls were placed ad hoc, one media type's control landed on top of another overlay's spot. The clearest symptom was **X52**: the corner Lens label vanished behind the video Play/Pause button, because both had been dropped onto the same corner of the picture with no shared rule about who owns that corner.

This spec replaces ad-hoc placement with a single, boring, load-bearing rule: **every overlay has a reserved home, and media type only decides which overlays are present — never lets one overlay evict another's home.** From that rule, the two surfaces diverge deliberately (the Light Table keeps the image clean; the Stream lets controls sit on the cell), and the four worklines all resolve as consequences of the same layout, not as four separate patches.

## Governing principle — every overlay has a reserved zone

An **overlay** is anything drawn over or beside the media: the Lens label, the provenance label, the photo counter, the media-type glyph, the seen/kept state dot, playback controls, the scrubber. A **zone** is a named, reserved slot in the layout that a specific overlay owns.

Three rules govern zones:

1. **Every overlay has exactly one zone, and no two overlays share a zone.** The Lens label's zone is the Lens label's zone. The video Play/Pause has its own zone. They are never the same slot, so they can never collide.
2. **Media type changes which overlays are present — never where a present overlay sits.** Switching an item from photo to video does not move, shrink, or hide the still-photo overlays. It lights up the zones reserved for playback (which are simply empty for a still) and leaves every other overlay exactly where it was. Presence is conditional on media type; position is not negotiable.
3. **Zones are reserved even when empty.** A still photo's playback zone is vacant, but it is still that zone's space — nothing else spills into it. This is what guarantees that adding a control for one media type can never reflow the layout for another.

This is the structural fix for X52. The Lens label could only be lost behind the Play/Pause because the two overlays were competing for one un-owned corner. Give each a reserved zone and the collision is impossible by construction, not merely avoided by careful tuning.

## Edit versus view — clean canvas versus convenience

The two surfaces answer the "may an overlay touch the image?" question differently, and they answer it differently on purpose.

**The Light Table is an editing surface.** The photographer is judging the render — deciding whether the obscuring is right before they develop or publish. That judgement needs an honest, uncluttered view of the pixels. So on the Light Table the image is a **clean canvas**: the only overlays allowed to touch the image are **face markers**, because a face marker is **content-anchored** — it sits on the face it describes and is part of reading the render, not chrome laid over it. Every **system-placed** control — labels, counter, state, playback — lives **off the image**, in a band below it.

**The Stream is a viewing surface.** The user is browsing a feed, not editing a render. Here **convenience wins**: overlays **are** allowed on the cell, because putting a Play button where the thumb already rests beats protecting a canvas nobody is editing. Inspection still exists on the Stream — it happens in the single-photo loupe (the Stream's editing-equivalent), which is out of scope for this spec; the cell itself is for browsing, and browsing tolerates a control on the picture.

This single distinction — **is this surface for editing or for viewing?** — is the test to apply to any future overlay. If it belongs to editing, it goes in a band off the image; if it belongs to viewing convenience, it may sit on the cell.

## The Light Table plate

### The clean editing canvas

The photo occupies the film-strip band (see the [Light Table layout spec](../light-table-layout-spec.md) for the vertical band math). **Only face markers touch the image.** No labels, no counter, no playback controls are drawn over the picture. The photographer sees the render as it is.

### The static control band

A **static control band** sits **below the photo**, and **the photo lifts to make room for it** rather than the band overlapping the picture:

- **Landscape shot:** the photo letterboxes inside the film strip, leaving black above and below. The band uses that already-present **letterbox black** — no lift needed; the band simply occupies space the photo was never using.
- **Portrait shot:** the photo fills more of the strip, so it **lifts slightly** to open the band beneath it.

Either way the band is in a **consistent place**; the photo yields to the band, the band never yields to the photo. The band is where all system-placed controls live, which is what keeps the canvas clean.

### The band always carries — left labels, right status

The band **always** carries three things, regardless of media type:

**Left — Lens and Provenance, as tap-to-popup labels.**

- **Lens** — default reads `Lens: As Taken`; while a destination lens is active it reads `Lens: <Click name>`. Tapping it opens the anchored popover listing the photo's contributing Clicks by name (the recognition context at capture — the ADR-0014 provenance set). This label previously lived on the image itself (bottom-right corner — see the [destination-lenses design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md)); this spec **relocates it off the image into the band's left**, so it never competes with playback for an image corner. That relocation is the X52 fix made concrete.
- **Provenance** — opens the item's identity-free provenance summary (obscuring mode, the count of contributing Clicks, kept/obscured face counts, develop timestamp, app version — the [ADR-0014](../adr/0014-unified-photo-provenance.md) stamp read back).

Both are **tap-to-popup**: their popovers are **transient and user-triggered**, so a popover flashing briefly over the image is fine — the resting state is a clean canvas, and the momentary popover is a deliberate, dismissable act, not persistent chrome. Tap-away dismisses.

**Right — a single merged status chip.** The photo **counter**, the **media-type glyph**, and the **seen/kept state dot** are **merged into one chip** on the right of the band. They read as one status object, not three marks scattered around the frame. The media-type glyph tells the photographer at a glance whether the item under review is a still, a clip, or a Live; the counter says where they are in the review set; the state dot carries the same seen/kept vocabulary the Stream cell uses (see [The Stream cell](#the-stream-cell)).

### Video and Live — the band grows a playback row

For a **video** or a **Live Photo**, the band **grows a playback row on top** of the always-present label/chip row:

- a **play/pause toggle**, and
- a **full-width scrubber**.

It is **one continuous band with an internal seam** between the playback row and the label/chip row — deliberately the same **grow-a-row grammar** the FloatingToolPill uses (one capsule that grows rows in place, a single outline with an internal seam; see the [video and Live Photo design note §3](video-live-photo/video-live-photo-capture-and-light-table.md)). The band reads as one object that got taller for a clip, not as a separate playback bar bolted on.

Because playback lives in the band, **off the image**, the Light Table keeps its clean canvas even for video and Live — and, critically, the video Play/Pause is in the band's playback row, structurally unable to land on the Lens label. This is the same X52 collision, resolved by the same zone rule.

### The FloatingToolPill floats free

The FloatingToolPill is **excluded from this band**. It floats wherever the user pulls it (consistent with the [Light Table layout spec](../light-table-layout-spec.md), where the tool pill is excluded from the band math). The control band is for the fixed, always-there status and playback overlays; the pill is the movable action surface, and the two do not merge.

## The Stream cell

The Stream is a viewing surface, so overlays **are** allowed on the cell. Each cell carries a **centre control** (media-dependent) and a **one-line bottom info bar** (every cell).

### Centre control, by media type

- **Photo** — **no centre control.** Tap the image to open the loupe.
- **Video** — a **familiar centre Play/Pause button** on the picture. Tapping the button toggles play/pause **in place** (the clip plays inside the cell); tapping the image elsewhere opens the loupe. This is the standard, expected video-cell affordance — it needs no learning.
- **Live** — a **centre hold-ring glyph** (see [The Live hold-ring glyph](#the-live-hold-ring-glyph)). **Press and hold** to play the Live; **release** to stop. Tapping (not holding) opens the loupe.

### The bottom info bar

Every cell — photo, video, and Live — carries **one line along the bottom**:

- **Left — media-type glyph** (an **indicator**, not a control): tells a still from a video from a Live at a glance. This is **X48**.
- **Left — bucket position** `# / total`: where this cell sits in its time bucket. This is **X49**.
- **Right — state mnemonic**: the item's single-glyph state, in the same vocabulary as the Light Table status chip's state dot — **unseen dot -> heart -> hidden eye** (unseen, then seen/kept, then hidden). The exact semantics tie to the Stream seen-map read-state (see [myClick Streaming](../myclick-streaming.md)).

### No per-cell YOURS tag

There is **no per-cell YOURS tag.** Ownership is already carried by the top-level **Outbound | Inbound** toggle — your own published photos are the Outbound side. A per-cell tag would repeat, on every cell, what the toggle states once for the whole feed. Remove it.

## The Live hold-ring glyph

The Live cell's centre control is a **hold-ring**: the standard **Live concentric rings** (the familiar Live badge) **wrapped in an outer ring that races round** while you press and hold.

- **Press and hold** starts playback; the outer ring **races from 0 to 360 degrees** over the clip length (about **1.5 seconds**), a live progress readout of how far through the clip you are.
- **Release** stops playback and resets the ring.
- **Tap** (a press that does not become a hold) opens the loupe instead of playing.

The racing ring **deliberately rhymes with the ActionTile arm-confirm racing ring** — the same press-and-hold-while-a-ring-races gesture the app already uses to confirm an armed action. Reusing that motion means a myClick user reads the Live hold-ring as **native**, part of the app's existing gesture family, rather than as a foreign media control. Press-and-hold-to-play is also the platform-familiar Live Photo gesture, so the control is doubly legible: familiar as a Live Photo, and familiar as a myClick racing-ring.

## Overlay-to-zone reference

Which overlays are present, and the zone each occupies, on each surface. Empty cells mean the overlay is not present on that surface; a reserved-but-empty zone is noted where it matters.

| Overlay | Light Table (edit surface) | Stream cell (view surface) |
|---|---|---|
| Face markers | On the image (content-anchored) | Not on the cell |
| Lens label | Band, left (tap-to-popup) | Not on the cell (lives in the loupe) |
| Provenance label | Band, left (tap-to-popup) | Not on the cell (lives in the loupe) |
| Photo counter | Merged into the right-hand status chip | Bottom bar as `# / total` bucket position (X49) |
| Media-type glyph | Merged into the right-hand status chip | Bottom bar, left, as an indicator (X48) |
| Seen/kept state | Merged into the right-hand status chip (state dot) | Bottom bar, right, as the state mnemonic |
| Play/Pause (video) | Band playback row (grows on top, internal seam) | Centre of the cell, on the picture |
| Scrubber (video / Live) | Band playback row (full-width) | Not on the cell |
| Hold-ring (Live) | Playback via the band's play/pause row | Centre of the cell, on the picture |
| Ownership (YOURS) | n/a | Removed — carried by the Outbound / Inbound toggle |
| FloatingToolPill | Floats free, excluded from the band | n/a |

The single row that used to collide — Lens label versus video Play/Pause — is now two rows in two different zones (band-left label; band playback row on the Light Table, centre-of-cell on the Stream), and they can never occupy the same space again.

## What each workline gets from this spec

- **X52 — Lens label lost behind the video Play/Pause.** Root cause: ad-hoc placement let two overlays claim one un-owned image corner. Fix: the zone principle ([above](#governing-principle--every-overlay-has-a-reserved-zone)) plus relocating the Lens label off the image into the Light Table band's left, and moving video playback into the band's playback row. On the Stream, the Lens label is not a cell overlay at all, so no collision is possible there either.
- **X48 — Stream media-type glyph.** The media-type glyph indicator on the Stream cell's bottom bar (left), so a still, a video, and a Live are distinguishable at a glance. Mirrored in the Light Table status chip's glyph.
- **X49 — Stream bucket number.** The `# / total` bucket position on the Stream cell's bottom bar (left), so the user knows where a cell sits within its time bucket. Mirrored in the Light Table status chip's counter.
- **YOURS removal.** Drop the per-cell YOURS tag; the Outbound | Inbound toggle already carries ownership for the whole feed.

## Diagrams

Three self-contained companion diagrams accompany this spec (house dark style, theme-aware):

- [Light Table control band — still versus video/Live](../mockups/lt-control-band.html) — the band below the photo, the always-present left labels and right status chip, and the playback row that grows on top for a clip. (Library deep link: [#docs-mockups-lt-control-band-html](#docs-mockups-lt-control-band-html).)
- [Stream cell overlays — photo / video / Live](../mockups/stream-cell-overlay.html) — the centre control per media type and the one-line bottom info bar. (Library deep link: [#docs-mockups-stream-cell-overlay-html](#docs-mockups-stream-cell-overlay-html).)
- [The Live hold-ring glyph](../mockups/live-hold-ring.html) — the anatomy of the press-and-hold racing ring and its rhyme with the ActionTile arm-confirm. (Library deep link: [#docs-mockups-live-hold-ring-html](#docs-mockups-live-hold-ring-html).)

## Open dials

- **State-glyph vocabulary.** The exact shapes for unseen / seen-kept / hidden, and whether the heart reads as "kept" or "favourite" — tie to the Stream seen-map semantics before final art.
- **Internal-seam treatment of the band's playback row.** Weight and inset of the seam between the playback row and the label/chip row — a shared feel dial with the FloatingToolPill's own seam; prototype off-device.
- **Hold-ring race duration.** The ring races the clip length (~1.5s); decide the behaviour for an unusually long clip (cap the race, or let it run the full length).
- **Portrait band lift.** How far a portrait photo lifts to open the band — a feel dial to settle on device.

## Provenance

Approved by Carl on 2026-07-12. This spec is the shared home for worklines X52 (Lens label loss), X48 (Stream media glyph), X49 (Stream bucket number), and the per-cell YOURS removal.

Related documents: the [Light Table layout spec](../light-table-layout-spec.md) (the vertical band math and the tool-pill exclusion), the [video and Live Photo capture and Light Table note](video-live-photo/video-live-photo-capture-and-light-table.md) and [ADR-0034](../adr/0034-video-and-live-photo-async-pocket-render.md) (the FloatingToolPill grow-a-row grammar and the media-type model), the [obscure styles and destination lenses design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) (the origin of the Lens label, relocated here), [ADR-0014](../adr/0014-unified-photo-provenance.md) (the identity-free provenance stamp behind the provenance label), and [myClick Streaming](../myclick-streaming.md) (the Stream browse model, the Outbound/Inbound toggle, and the seen-map behind the state mnemonic).
