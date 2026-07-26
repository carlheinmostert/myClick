# Light Table and Stream overlay design

> The rules for where every overlay lives on the two photo surfaces — the Light Table (the post-capture edit surface) and the Stream (the browse surface) — across the three media types a myClick item can be: photo, video, and Live Photo. Approved by Carl on 2026-07-12. This spec is the shared home for four worklines: **X52** (the Lens label lost behind the video Play/Pause), **X48** (the Stream media-type glyph), **X49** (the Stream bucket number), and the removal of the per-cell **YOURS** tag. It settles the structural question those four each poked at from a different angle: what is allowed to sit on top of a photo, and where does each thing go.
>
> **Amended 2026-07-26 — the filmstrip control band does NOT grow a playback row, for any media type. The band is the base row only (Lens / Provenance on the left, the merged status chip on the right) whether the item is a still, a video, or a Live Photo; playback transport lives in the Loupe. The Live half of the original went stale on 2026-07-22 when PR [#929](https://github.com/carlheinmostert/myClick/pull/929) (`23e78ffa`) deleted `BandLivePlaybackRow` and flipped `isLivePhoto` to `.none`; the video half goes stale with change C5, landing alongside this amendment. [The "Video and Live — the band grows a playback row" section](#video-and-live--the-band-grows-a-playback-row), three rows of the [overlay-to-zone reference](#overlay-to-zone-reference), and one [open dial](#open-dials) are superseded and preserved below as history — see [section 12](#12-amendment-2026-07-26--the-strip-band-grows-no-playback-row-transport-lives-in-the-loupe). The governing reserved-zone principle is untouched, and the strip keeps its playback GESTURES. *(Its "untouched" claim is itself narrowed later the same day — see the next note.)***
>
> **Amended 2026-07-26 (later the same day) — the Lens/Provenance base row NO LONGER RESERVES SPACE in the picture. It is drawn as an OVERLAY on the bottom of the photo, behind a soft gradient scrim for legibility, and no photo resizes for it. The reserve was applied only to the CENTRED filmstrip plate, so every photo shrank by the band's 34pt the instant it became the centred one and grew back when it stopped being centred — scrolling the strip made every photo pulse (founder-reported with a screen recording, 2026-07-26; his words: "I want no photo resize"). The reserved-zone principle SURVIVES for the Loupe's play/scrub transport, and is now STRONGER there: that reserve is CONSTANT — held whether or not a transport is currently mounted — so paging from a still to a video, and opening the Loupe on a video while its movie is still loading, no longer resize the picture either. [Rule 3 of the governing principle](#governing-principle--every-overlay-has-a-reserved-zone), the Light Table half of [edit versus view](#edit-versus-view--clean-canvas-versus-convenience), [the clean editing canvas](#the-clean-editing-canvas), [the static control band](#the-static-control-band), the Light Table zone column of the [overlay-to-zone reference](#overlay-to-zone-reference), and one more [open dial](#open-dials) are superseded in part and preserved below as history — see [section 13](#13-amendment-2026-07-26--the-base-row-overlays-the-picture-the-transport-reserve-turns-constant). Rules 1 and 2 of the governing principle, the whole [Stream cell](#the-stream-cell) section, and everything §12 settled are untouched.**

## Table of contents

1. [What this settles](#what-this-settles)
2. [Governing principle — every overlay has a reserved zone](#governing-principle--every-overlay-has-a-reserved-zone) *(rule 3 is half-reversed — see §13)*
3. [Edit versus view — clean canvas versus convenience](#edit-versus-view--clean-canvas-versus-convenience) *(the Light Table half is narrowed — see §13)*
4. [The Light Table plate](#the-light-table-plate) *(the playback-row subsection is superseded — see §12; the band's reserve and lift are superseded — see §13)*
5. [The Stream cell](#the-stream-cell)
6. [The Live hold-ring glyph](#the-live-hold-ring-glyph)
7. [Overlay-to-zone reference](#overlay-to-zone-reference) *(three Light Table rows superseded — see §12; the band zone is now an on-picture overlay — see §13)*
8. [What each workline gets from this spec](#what-each-workline-gets-from-this-spec)
9. [Diagrams](#diagrams)
10. [Open dials](#open-dials) *(the internal-seam dial is closed — see §12; the portrait-lift dial is closed — see §13)*
11. [Provenance](#provenance)
12. [Amendment 2026-07-26 — the strip band grows no playback row; transport lives in the Loupe](#12-amendment-2026-07-26--the-strip-band-grows-no-playback-row-transport-lives-in-the-loupe)
13. [Amendment 2026-07-26 — the base row overlays the picture; the transport reserve turns constant](#13-amendment-2026-07-26--the-base-row-overlays-the-picture-the-transport-reserve-turns-constant)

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

**Amended 2026-07-26 — rule 3 is half reversed; rules 1 and 2 are untouched (see [§13](#13-amendment-2026-07-26--the-base-row-overlays-the-picture-the-transport-reserve-turns-constant)).** Rule 3 no longer governs the **Lens/Provenance base row**, which reserves **nothing**: it overlays the bottom of the picture behind a gradient scrim, and the picture keeps every point it had. Rule 3 **does** still govern the **Loupe's play/scrub transport**, and there it is now applied harder than this text asks — the transport slot is reserved **constantly**, not merely "even when empty for a still", so a still, a video and a Live Photo all reserve the same number and no media-type change can resize the picture. The rule's *purpose* — "adding a control for one media type can never reflow the layout for another" — is what survives in both halves; a reserve that comes and goes was itself a reflow. The text above is preserved as the original 2026-07-12 decision.

This is the structural fix for X52. The Lens label could only be lost behind the Play/Pause because the two overlays were competing for one un-owned corner. Give each a reserved zone and the collision is impossible by construction, not merely avoided by careful tuning.

## Edit versus view — clean canvas versus convenience

The two surfaces answer the "may an overlay touch the image?" question differently, and they answer it differently on purpose.

**The Light Table is an editing surface.** The photographer is judging the render — deciding whether the obscuring is right before they develop or publish. That judgement needs an honest, uncluttered view of the pixels. So on the Light Table the image is a **clean canvas**: the only overlays allowed to touch the image are **face markers**, because a face marker is **content-anchored** — it sits on the face it describes and is part of reading the render, not chrome laid over it. Every **system-placed** control — labels, counter, state, playback — lives **off the image**, in a band below it.

**The Stream is a viewing surface.** The user is browsing a feed, not editing a render. Here **convenience wins**: overlays **are** allowed on the cell, because putting a Play button where the thumb already rests beats protecting a canvas nobody is editing. Inspection still exists on the Stream — it happens in the single-photo loupe (the Stream's editing-equivalent), which is out of scope for this spec; the cell itself is for browsing, and browsing tolerates a control on the picture.

This single distinction — **is this surface for editing or for viewing?** — is the test to apply to any future overlay. If it belongs to editing, it goes in a band off the image; if it belongs to viewing convenience, it may sit on the cell.

**Amended 2026-07-26 — the Light Table half is narrowed: "off the image" no longer means "out of the picture's space" (see [§13](#13-amendment-2026-07-26--the-base-row-overlays-the-picture-the-transport-reserve-turns-constant)).** The Lens/Provenance base row now draws **over** the bottom of the picture, behind a soft gradient scrim. The clean-canvas covenant is kept a different way: the row is a thin strip of text at the very bottom edge, scrimmed rather than slabbed, and it takes **no** space from the render — where the old band bought its clean canvas by shrinking the photo, and shrank it only sometimes. The edit-versus-view test itself still holds, and the Stream half of this section is untouched.

## The Light Table plate

### The clean editing canvas

The photo occupies the film-strip band (see the [Light Table layout spec](../light-table-layout-spec.md) for the vertical band math). **Only face markers touch the image.** No labels, no counter, no playback controls are drawn over the picture. The photographer sees the render as it is.

**Amended 2026-07-26 — the labels and the counter DO touch the image now (see [§13](#13-amendment-2026-07-26--the-base-row-overlays-the-picture-the-transport-reserve-turns-constant)).** Lens, Provenance and the index/total counter are drawn over the bottom of the picture behind a gradient scrim. **Playback controls still never touch it** — that half of the sentence stands, and is why the Loupe's transport keeps a reserved slot rather than joining the overlay. Face markers remain the only *content-anchored* on-image overlay; the base row is system-placed chrome that overlays without reserving, which this original text did not anticipate as a possibility.

### The static control band

A **static control band** sits **below the photo**, and **the photo lifts to make room for it** rather than the band overlapping the picture:

- **Landscape shot:** the photo letterboxes inside the film strip, leaving black above and below. The band uses that already-present **letterbox black** — no lift needed; the band simply occupies space the photo was never using.
- **Portrait shot:** the photo fills more of the strip, so it **lifts slightly** to open the band beneath it.

Either way the band is in a **consistent place**; the photo yields to the band, the band never yields to the photo. The band is where all system-placed controls live, which is what keeps the canvas clean.

**Amended 2026-07-26 — this subsection is superseded for the Lens/Provenance row: the band yields to the photo now, and nothing lifts (see [§13](#13-amendment-2026-07-26--the-base-row-overlays-the-picture-the-transport-reserve-turns-constant)).** There is no lift, no letterbox-versus-portrait distinction, and no space made for the base row on either Light Table surface: the row is drawn **on** the picture's bottom edge, behind a soft gradient scrim, and the photo is exactly the size it would be with no band at all. The "consistent place" goal is met more completely than the lift managed — the band was consistent in *position* but not in *cost*, since only the centred plate ever paid the 34pt, which is precisely the defect §13 records. The rule as written survives **only** for the Loupe's play/scrub transport, where the picture still yields — see §13. The text above is preserved as the original 2026-07-12 decision.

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

**Amended 2026-07-26 — this whole subsection is superseded; the band grows nothing (see [§12](#12-amendment-2026-07-26--the-strip-band-grows-no-playback-row-transport-lives-in-the-loupe)).** The filmstrip control band is the **base row only** — Lens and Provenance on the left, the merged status chip on the right — for **every** media type: still, video, and Live Photo. There is no playback row, no scrubber, and no internal seam on the strip band. Playback **transport** lives in the **Loupe**. The Live half went stale on 2026-07-22 (PR [#929](https://github.com/carlheinmostert/myClick/pull/929), `23e78ffa`) and the video half with change C5 on 2026-07-26. The X52 fix survives intact and is in fact stronger — see §12. The text above is preserved as the original 2026-07-12 decision.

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
| Play/Pause (video) | Band playback row (grows on top, internal seam) *(superseded — see §12)* | Centre of the cell, on the picture |
| Scrubber (video / Live) | Band playback row (full-width) *(superseded — see §12)* | Not on the cell |
| Hold-ring (Live) | Playback via the band's play/pause row *(superseded — see §12)* | Centre of the cell, on the picture |
| Ownership (YOURS) | n/a | Removed — carried by the Outbound / Inbound toggle |
| FloatingToolPill | Floats free, excluded from the band | n/a |

The single row that used to collide — Lens label versus video Play/Pause — is now two rows in two different zones (band-left label; band playback row on the Light Table, centre-of-cell on the Stream), and they can never occupy the same space again.

**Amended 2026-07-26 — the three Light Table playback rows above are superseded (see [§12](#12-amendment-2026-07-26--the-strip-band-grows-no-playback-row-transport-lives-in-the-loupe)).** On the Light Table **strip**, Play/Pause, the scrubber, and the Live hold-ring have **no band zone at all** — the strip band carries only the left labels and the right status chip. Their zone is in the **Loupe**. The Stream column of every row is unchanged. §12 carries the replacement rows.

**Amended 2026-07-26 — the Light Table "Band" zone is an ON-PICTURE overlay, not a strip below the photo (see [§13](#13-amendment-2026-07-26--the-base-row-overlays-the-picture-the-transport-reserve-turns-constant)).** Every Light Table cell above that reads *Band, left* or *Merged into the right-hand status chip* still names the right **zone** — the base row's left and right ends — and those zones are still exclusively owned. What changed is where that zone **is**: over the bottom of the picture, behind a gradient scrim, taking no space from it. Read "Band" throughout this table as "the base row overlaying the picture's bottom edge". The Stream column is unchanged.

## What each workline gets from this spec

- **X52 — Lens label lost behind the video Play/Pause.** Root cause: ad-hoc placement let two overlays claim one un-owned image corner. Fix: the zone principle ([above](#governing-principle--every-overlay-has-a-reserved-zone)) plus relocating the Lens label off the image into the Light Table band's left, and moving video playback into the band's playback row. On the Stream, the Lens label is not a cell overlay at all, so no collision is possible there either. *(Amended 2026-07-26 — the second half of the fix landed differently: video playback moved out of the strip entirely, into the Loupe, rather than into a band playback row. The X52 collision is still impossible, and by a stronger argument — the two overlays are now on two different **surfaces**, not merely in two zones of one band. See [§12](#12-amendment-2026-07-26--the-strip-band-grows-no-playback-row-transport-lives-in-the-loupe).)*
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
- **Internal-seam treatment of the band's playback row.** Weight and inset of the seam between the playback row and the label/chip row — a shared feel dial with the FloatingToolPill's own seam; prototype off-device. *(**Closed 2026-07-26 — moot.** There is no playback row on the strip band and therefore no seam to tune. The FloatingToolPill's own seam is unaffected and keeps its dial. See [§12](#12-amendment-2026-07-26--the-strip-band-grows-no-playback-row-transport-lives-in-the-loupe).)*
- **Hold-ring race duration.** The ring races the clip length (~1.5s); decide the behaviour for an unusually long clip (cap the race, or let it run the full length).
- **Portrait band lift.** How far a portrait photo lifts to open the band — a feel dial to settle on device. *(**Closed 2026-07-26 — moot.** Nothing lifts: the base row overlays the picture and reserves no space, so there is no lift distance to tune on either surface. The dial is replaced by two new ones — the scrim's gradient depth and the row's inset from the picture's bottom edge — recorded in [§13](#13-amendment-2026-07-26--the-base-row-overlays-the-picture-the-transport-reserve-turns-constant).)*

## Provenance

Approved by Carl on 2026-07-12. This spec is the shared home for worklines X52 (Lens label loss), X48 (Stream media glyph), X49 (Stream bucket number), and the per-cell YOURS removal.

Related documents: the [Light Table layout spec](../light-table-layout-spec.md) (the vertical band math and the tool-pill exclusion), the [video and Live Photo capture and Light Table note](video-live-photo/video-live-photo-capture-and-light-table.md) and [ADR-0034](../adr/0034-video-and-live-photo-async-pocket-render.md) (the FloatingToolPill grow-a-row grammar and the media-type model), the [obscure styles and destination lenses design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) (the origin of the Lens label, relocated here), [ADR-0014](../adr/0014-unified-photo-provenance.md) (the identity-free provenance stamp behind the provenance label), and [myClick Streaming](../myclick-streaming.md) (the Stream browse model, the Outbound/Inbound toggle, and the seen-map behind the state mnemonic).

## 12. Amendment 2026-07-26 — the strip band grows no playback row; transport lives in the Loupe

*Supersedes the ["Video and Live — the band grows a playback row"](#video-and-live--the-band-grows-a-playback-row) subsection in full, three Light Table rows of the [overlay-to-zone reference](#overlay-to-zone-reference), the second half of the [X52 workline note](#what-each-workline-gets-from-this-spec), and one [open dial](#open-dials). The [governing reserved-zone principle](#governing-principle--every-overlay-has-a-reserved-zone), the [edit-versus-view distinction](#edit-versus-view--clean-canvas-versus-convenience), the [clean editing canvas](#the-clean-editing-canvas), the [always-carries base row](#the-band-always-carries--left-labels-right-status), the whole [Stream cell](#the-stream-cell) section, the [Live hold-ring glyph](#the-live-hold-ring-glyph), and the [X48 / X49 / YOURS](#what-each-workline-gets-from-this-spec) worklines are all untouched. Original text preserved in place as history.*

### 12.1 The shipped model

**The filmstrip control band is the base row only, for every media type.** A still, a plain video, and a Live Photo all get exactly the same band:

- **Left** — Lens and Provenance, as tap-to-popup labels.
- **Right** — the merged status chip (counter + media-type glyph + seen/kept state dot).

That is the whole band. There is no playback row, no play/pause button, no scrubber, and no internal seam anywhere on the strip band. The band's height is a single constant for all three media types, and it no longer changes when the centred item changes type.

**Playback transport lives in the Loupe.** Play/pause, the scrubber, and Make Key Photo are Loupe controls. The Loupe is where you work on the photo; the strip is where you work on the set.

### 12.2 Why both halves went stale

The original subsection was wrong in two independent steps, on two different dates.

- **The Live half went stale on 2026-07-22.** PR [#929](https://github.com/carlheinmostert/myClick/pull/929) (commit `23e78ffa`, *"strip Live is long-press play-once, no scrub chrome"*) **deleted `BandLivePlaybackRow`** and flipped `isLivePhoto` to `.none` in `ControlBandPlaybackKind.resolve`. From that commit onward a Live Photo grew no band row. **Nobody updated this document** — that is the four-day gap this amendment closes.
- **The video half goes stale with change C5, 2026-07-26.** C5 removes plain video's playback row from the strip as well, landing alongside this amendment. With it, `ControlBandPlaybackKind` resolves to the base row for every media type and the strip band's grow-a-row behaviour is gone entirely.

### 12.3 What the strip KEEPS — gestures, not chrome

**Removing the playback row removed chrome, not capability.** Every playback gesture the strip already had survives, unchanged:

- **Autoplay when centred.** A plain video autoplays as soon as the focused plate's surface is ready, and pauses when it is scrolled past or when the Loupe takes over.
- **Tap the centred plate to toggle play/pause.** A browse-mode tap on a focused plain video toggles play/pause in place (after the face and score handlers have had their look at the tap).
- **Long-press a Live Photo to play it once.** The in-aperture press-and-hold play-once is the strip's Live affordance and is unchanged.

These are **gestures**, and gestures are not overlays — they occupy no zone, draw nothing over the picture, and reserve no space in the band. That is precisely why they stay while the chrome goes: the reason to remove the row was that a control bar belongs to the photo, and the photo belongs to the Loupe. A gesture on the centred plate belongs to the strip's own browse posture.

### 12.4 The standing rule this follows

> **The Filmstrip owns the SET of photos — import, shred, publish. The Loupe owns the PHOTO — every edit and every transport.**
>
> Founder rule, 2026-07-26.

This is the rule to apply to any future Light Table control, and it is the reason the split falls where it does. Transport is an operation on one photo, so it is the Loupe's. Shred and publish are operations on the set — which photos survive, which leave the device — so they are the strip's. The same rule, on the same day, removed the Loupe's north and south decision gestures ([ADR-0016 §6](../adr/0016-streaming-relay-distribution-and-light-table-publish.md#6-amendment-2026-07-26--the-loupes-north-and-south-gestures-are-gone-and-the-loupes-south-was-never-a-publish)) — the mirror-image correction, cutting set-level actions out of the Loupe as this one cuts photo-level chrome out of the strip.

### 12.5 The X52 fix is stronger, not weaker

X52 was the Lens label being lost behind the video Play/Pause. The original fix put the two overlays in two zones of one band. The shipped model puts them on **two different surfaces**: the Lens label is on the strip band, and the Play/Pause is in the Loupe. Two overlays that never render at the same time cannot collide, so the guarantee is now structural at a level above the zone rule rather than dependent on it.

The [reserved-zone principle](#governing-principle--every-overlay-has-a-reserved-zone) itself is unchanged and still governs everything drawn on both surfaces. What changed is only which overlays are present on the Light Table strip — and per rule 2 of that principle, media type deciding *presence* is exactly what the principle permits. The strip band now happens to present the same set for all three media types, which is the most stable form that rule can take.

**Amended 2026-07-26, later the same day — "the principle itself is unchanged" no longer holds in full (see [§13](#13-amendment-2026-07-26--the-base-row-overlays-the-picture-the-transport-reserve-turns-constant)).** Rules 1 and 2 are unchanged, and everything §12 decided stands. Rule 3 — *zones are reserved even when empty* — was **half reversed** hours after this section was written: the base row now reserves nothing and overlays the picture, while the Loupe's transport reserve became **constant**. The paragraph's own argument survives the change and in fact points at it: presenting "the same set for all three media types" is the stable form, and a **constant** reserve is what makes that stability true in points as well as in presence.

### 12.6 The replacement overlay-to-zone rows

These rows replace the three superseded Light Table entries in [§7](#overlay-to-zone-reference). The Stream column is unchanged in every case.

| Overlay | Light Table strip (edit surface) | Light Table Loupe | Stream cell (view surface) |
|---|---|---|---|
| Play/Pause (video) | No zone — not present. Autoplay when centred; tap the centred plate to toggle | Transport controls | Centre of the cell, on the picture |
| Scrubber (video) | No zone — not present | Transport controls (with Make Key Photo for Live) | Not on the cell |
| Hold-ring (Live) | No band zone — long-press the centred plate to play once, in-aperture | Transport controls | Centre of the cell, on the picture |

Every other row of §7 stands as written.

## 13. Amendment 2026-07-26 — the base row overlays the picture; the transport reserve turns constant

*Supersedes, in part: [rule 3 of the governing principle](#governing-principle--every-overlay-has-a-reserved-zone), the Light Table half of [edit versus view](#edit-versus-view--clean-canvas-versus-convenience), the no-labels-on-the-image sentence in [the clean editing canvas](#the-clean-editing-canvas), [the static control band](#the-static-control-band) subsection in full, the Light Table zone column of the [overlay-to-zone reference](#overlay-to-zone-reference), the "principle itself is unchanged" claim in [§12.5](#125-the-x52-fix-is-stronger-not-weaker), and the portrait-band-lift [open dial](#open-dials). **Rules 1 and 2 of the governing principle, the whole [Stream cell](#the-stream-cell) section, the [Live hold-ring glyph](#the-live-hold-ring-glyph), the X48 / X49 / YOURS worklines, and every decision [§12](#12-amendment-2026-07-26--the-strip-band-grows-no-playback-row-transport-lives-in-the-loupe) recorded stand untouched.** Original text preserved in place as history. Recorded the same day as §12, later: §12 settled **which** overlays the strip band carries; this settles **whether the band costs the picture any space**, and the answer is no.*

### 13.1 The shipped model

**The Lens/Provenance base row reserves nothing. It overlays the bottom of the picture.**

- The base row — **Lens**, **Provenance**, and the **index/total counter** — is drawn **on** the photo, seated at its bottom edge, with a **soft gradient scrim** behind the text so it stays legible over a bright or busy render.
- It takes **no** space from the aperture. The picture is exactly the size it would be if the band did not exist, on every media type, in every layout state, on both Light Table surfaces.
- Nothing lifts. The [portrait-lift / letterbox-black distinction](#the-static-control-band) has no subject any more: there is no space to open.

**The Loupe's play/scrub transport still reserves — and now reserves constantly.**

- The Loupe's transport row (play/pause plus the scrubber, and the Live key-photo scrub) keeps a **reserved slot** below the picture. It does **not** overlay. That is deliberate, and it is the half of the reserved-zone principle that survives.
- The reserve is **held whether or not a transport is currently mounted**. A still reserves it. A video reserves it. A Live Photo reserves it — before, during and after the movie loads.

### 13.2 Why the base row's reserve had to go — every photo pulsed

The reserve was **applied only to the centred filmstrip plate**. A photo therefore **shrank by the band's 34pt at the exact moment it became the centred one, and grew back the moment it stopped being centred**. Scrolling the strip made every photo in it pulse: shrink on arrival at centre, expand on departure, over and over for the length of the scroll.

Carl reported it on **2026-07-26 with a screen recording**, and the instruction was one line:

> **"I want no photo resize"**

That is the rule this amendment encodes, and it is worth stating as a general one for the Light Table: **a photo's rendered size must not depend on transient state** — not on whether it is the centred plate, not on which media type it is, not on whether an asset has finished loading. Chrome may appear and disappear; the picture may not change size underneath it.

The old rule read *"the photo yields to the band, the band never yields to the photo."* For the base row it now reads exactly backwards: **the band yields to the photo — it takes nothing.** The scrim is the price of that, and it is the right price: a gradient behind two labels and a counter costs a sliver of legibility at the very bottom edge of the frame, where the old design was costing 34pt of the render itself, intermittently.

### 13.3 Why the transport does NOT overlay — AN-T4 / OCD46

The obvious question is why the same treatment was not given to the play/scrub row. It was tried, and **the founder rejected it on device**: **AN-T4 / OCD46** — the play/scrub capsule, overlaid, **cut across the subject** (his report was of the capsule cutting a hoodie). A transport capsule is a tall, opaque, interactive object sitting where a person's body usually is; a scrimmed line of small text at the very bottom edge is not the same kind of intrusion, and the two do not have to be decided together.

**Carl confirmed on 2026-07-26 that the AN-T4 rejection was about the play/scrub capsule only — never about the Lens/Provenance row.** So the two halves of this amendment are not in tension: one control was measured against the picture and found too heavy to overlay, the other light enough. Recording the scope of that rejection is the point of this section — a future reader must not cite AN-T4 as a reason the base row cannot overlay, nor cite this amendment as a reason the transport can.

### 13.4 Why the transport reserve is CONSTANT, not conditional

Reserving the transport slot only when a transport was mounted reproduced the same defect the base row had, in two places:

- **Paging from a still to a video resized the picture.** The still reserved nothing; the video reserved the transport row; the photo changed size at the page boundary.
- **Opening the Loupe on a video resized the picture a second time**, moments later, as the movie finished loading and the transport mounted.

Holding the reserve constant removes both, and it costs a fixed strip of aperture on stills that will never show a transport. That is the correct trade under the founder rule in §13.2: **a constant reserve is not a resize; a conditional reserve is a resize by another name.** It also strengthens rule 3 rather than weakening it — the original rule reserved a zone "even when empty" *for a given media type*, and the constant reserve extends that to "even when empty *for every media type*", which is the only version that actually guarantees the layout never reflows.

### 13.5 What the reserved-zone principle now says

Restated, with the halves separated:

1. **Every overlay has exactly one zone, and no two overlays share a zone.** *Unchanged.* The base row's zone is now a region **of** the picture rather than a strip below it, but it is still exclusively that row's, and nothing else draws there.
2. **Media type changes which overlays are present — never where a present overlay sits.** *Unchanged, and now easier to keep:* the strip band presents the same set for all three media types (§12), and the Loupe reserves the same points for all three (§13.4).
3. **Zones are reserved even when empty.** *Half reversed.* It does **not** apply to the Lens/Provenance base row, which reserves nothing at all. It **does** apply to the Loupe's play/scrub transport, more strictly than before: that slot is reserved constantly, for every media type, mounted or not.

The [§12.6 replacement rows](#126-the-replacement-overlay-to-zone-rows) are unaffected — Play/Pause, the scrubber and the Live hold-ring keep the zones §12 gave them. What §13 adds to those rows is that the Loupe's *Transport controls* zone is **always reserved**, and that the Light Table band zone in both §7 and §12.6 is an **on-picture overlay**.

### 13.6 The feel dials this opens, and what is now stale

The closed portrait-lift dial is replaced by two new ones, both to settle on device:

- **Scrim depth and gradient falloff.** Enough to hold small text over a bright render, little enough that it does not read as a slab across the bottom of the photo.
- **The row's inset from the picture's bottom edge**, and its behaviour when face markers sit low in a portrait render — the marker-versus-chrome crowding question, which the old design answered by lifting the photo and this one has to answer with z-order and scrim.

**Stale artifact, recorded rather than fixed:** the companion mockup [lt-control-band.html](../mockups/lt-control-band.html) still draws the band as a lifted strip **below** the photo, and still shows the playback row §12 removed. It is historical on both counts; the normative description is §12.1 plus §13.1.

**Shipped mechanism.** The band's height constant is `LightTableControlBandLayout.baseRowHeight` (34pt), and `LightTableControlBandLayout.bandHeight` is exactly that base row since C5. The centred plate no longer subtracts it from the aperture — the band is drawn as a root overlay seated on the picture's bottom edge, with the gradient scrim behind its text. In the Loupe, the bottom-chrome stack (`LoupeChromeStack`, whose transport term is composed from `LoupeTransportRow`) is reserved with the transport present unconditionally, so `stackHeight` is the same number for a still, a plain video and a Live Photo. The corresponding Loupe-side doc is [the loupe control-band doc's §12](light-table-loupe-control-band.md#12-amendment-2026-07-26--the-band-overlays-the-picture-the-transport-reserve-turns-constant).
