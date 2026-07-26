# ADR 0028 — Light Table publish: one consolidated streaming line, per-photo flick is the review gate, no bulk publish

*Status: Proposed (2026-06-30). **Amended 2026-07-26 — the manual Pin affordance is gone. There is no pin control and no pin state anywhere on the publish surface: Live (arm) is the sole promotion signal, and chip order is derived, never manually held. Sections 2.3 and 2.4 below record the original pin/arm design as history and no longer describe the shipped surface — see [section 8](#8-amendment-2026-07-26--the-manual-pin-is-gone-live-is-the-sole-promotion-signal).** Records the locked Light Table publish design — a UX/design decision with no crypto or data-flow change (recorded here as a no-op). North is the laser-shredder dot row: drag a photo **up** through the laser to destroy it (this is destruction, not pagination). South is publish: flick a photo **down** into the armed streams. There is **one** consolidated, always-live streaming line that carries the upload animation — not one animated lane per stream; when a photo publishes to N armed streams, N uploads sweep across that one line on their own staggered timers, because real cloud uploads finish at different moments. Below the line sits a compact, scrollable stream **selection**; each destination chip carries a **LENS** section (tap to view that destination's outgoing render, radio semantics) and a **LIVE** section (tap to arm or disarm, sticky and durable), and the chips **order themselves** — armed destinations first, then un-armed Clicks by faces-in-this-photo, then My Photos when it is un-armed. The filmstrip is centred with balanced top and bottom space. Zoom is three discrete levels, and the viewfinder is not one of them. There is **no bulk publish / no "Develop all", by design** — the per-photo flick **is** the deliberate per-photo review gate, guaranteeing a human acted on each photo before it left the device. Extends the develop-is-the-leak-boundary principle. Tracks feedback items #18 and #20c. Builds on [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 North is the laser shredder; South is publish](#21-north-is-the-laser-shredder-south-is-publish)
   - [2.2 One consolidated streaming line](#22-one-consolidated-streaming-line)
   - [2.3 The stream selection: pin vs arm](#23-the-stream-selection-pin-vs-arm) *(pin superseded — see §8)*
   - [2.4 Apple Photos is pinned by default, through the same mechanism](#24-apple-photos-is-pinned-by-default-through-the-same-mechanism) *(pin superseded — see §8)*
   - [2.5 Filmstrip layout and the three zoom levels](#25-filmstrip-layout-and-the-three-zoom-levels)
   - [2.6 No bulk publish, by design](#26-no-bulk-publish-by-design)
3. [Why the per-photo flick is the review gate](#3-why-the-per-photo-flick-is-the-review-gate)
4. [What does not change](#4-what-does-not-change)
5. [Consequences](#5-consequences)
6. [Affected artifacts](#6-affected-artifacts)
7. [Relates to](#7-relates-to)
8. [Amendment 2026-07-26 — the manual pin is gone; Live is the sole promotion signal](#8-amendment-2026-07-26--the-manual-pin-is-gone-live-is-the-sole-promotion-signal)

## 1. Context

The Light Table is the post-capture (and post-import) review surface — where a photographer decides what happens to each developed photo. [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) fixed the cryptographic and product model for streaming and publish (a blind relay, instant publish, retraction in two forms, the locked verbs Publish / Download / Retract / Shred). What that ADR left open was the **interaction and motion design** of the publish surface itself: how a photo is destroyed, how it is published, how multiple streams are presented, what the upload animation looks like, and whether there is any batch operation.

This ADR records the locked answer to all of that. It is a **UX/design** decision — it changes how the Light Table looks and behaves, not what it seals or sends. The crypto, the relay, the verbs, and the data-flow are all [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)'s, unchanged.

## 2. Decision

### 2.1 North is the laser shredder; South is publish

The Light Table has two directional gestures on a photo, and they are deliberately opposite in meaning:

- **North (drag up) is the laser shredder.** At the top is a **laser-shredder dot row**; dragging a photo **up** through the laser **destroys** it (the local Shred from [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)). This is destruction. It is explicitly **not pagination** — up does not mean "previous photo" or "scroll the day"; up means gone.
- **South (flick down) is publish.** Flicking a photo **down** publishes it into the **armed streams** (the Publish verb).

The two directions read as a physical metaphor: up into the laser to burn it, down into the streams to send it. Nothing about navigation is bound to the vertical axis, so the gestures stay unambiguous.

### 2.2 One consolidated streaming line

There is **one consolidated, always-live streaming line** that carries the upload animation — **not** one animated lane per stream. When a photo is published to **N** armed streams, **N uploads sweep across that single line**, each on its **own staggered timer**. They are staggered, not synchronised, because **real cloud uploads finish at different moments** — a photo going to four streams genuinely completes those four uploads at four different times, and the animation tells that truth rather than pretending they finish together. One line with N independently-timed sweeps is both simpler on screen (no proliferating lanes) and more honest (the motion reflects the real, asynchronous completion of each upload). The line is always live — it is the surface where in-flight uploads are visible — not a thing that appears only during a publish.

### 2.3 The stream selection: pin vs arm

Below the streaming line sits a **compact, scrollable stream selection** — the set of streams this photo could publish to. Two orthogonal controls govern a stream:

- **Pin** governs **position and visibility.** A pinned stream **holds its position** in the selection (it does not move as you page between photos). Unpinned streams **reorder by faces-in-this-photo** — the streams most relevant to the photo currently under review (the ones whose people appear in it) float toward the front, so the relevant destinations are where your thumb is. Pinning a stream opts it out of that reordering and nails it in place.
- **Arm** is a **separate toggle** that governs whether a flick-down **publishes** to that stream. Arming is the act that puts a stream into the set the South flick sends to.

The two are independent: a stream can be pinned but not armed (always visible in a fixed spot, but not a publish target), or armed but not pinned (a publish target that still reorders by relevance). Pin is about *where it sits*; arm is about *whether it receives*.

**Amended 2026-07-26 — pin is gone; the second control is the LENS, and order is derived (see [§8](#8-amendment-2026-07-26--the-manual-pin-is-gone-live-is-the-sole-promotion-signal)).** The pin half of this section is **superseded** and describes no shipped control. The chip's second section is not a pin but a **lens** — a view, not a position — and nothing on the surface holds a position by hand. The arm half stands, renamed **LIVE**.

### 2.4 Apple Photos is pinned by default, through the same mechanism

**Apple Photos (the My Photos / Download destination) is pinned by default — through the same pin mechanism as every other stream, not special-cased.** It is not a separate hard-coded slot; it is a stream that ships pinned. The one difference from an ordinary stream is that **it is unpinnable** — the user cannot un-pin Apple Photos, so it always holds its position in the selection. But it uses the ordinary pin machinery to do so; the code path is the shared one, with a flag that forbids un-pinning, not a parallel special case. This keeps the model uniform: there is one kind of thing (a stream), one pin mechanism, and Apple Photos is simply a stream that starts pinned and stays pinned.

**Amended 2026-07-26 — no pin mechanism exists, so My Photos cannot ride one (see [§8](#8-amendment-2026-07-26--the-manual-pin-is-gone-live-is-the-sole-promotion-signal)).** This section is **superseded in full**. The uniformity goal survives on a different mechanism: My Photos is an ordinary destination chip with the same LENS and LIVE sections as every Click, and it takes its place from the **same derived order** — first when armed, last when not. It is never held anywhere by hand, and it is not a fixed slot.

### 2.5 Filmstrip layout and the three zoom levels

- The **filmstrip is centred**, with **balanced top and bottom space** — the photo under review sits in the middle of the table, not crowded to one edge, with symmetric breathing room above and below.
- **Zoom is three discrete levels** (not a continuous pinch). The three levels are the defined zoom states of the table.
- **The viewfinder is not a zoom level.** Zooming out to the widest of the three levels does **not** land on the live camera viewfinder — the viewfinder is a separate surface, reached by its own navigation, not the far end of the Light Table's zoom range. The three zoom levels are all *review* states; none of them is *capture*.

### 2.6 No bulk publish, by design

**There is no bulk publish. There is no "Develop all" / "Publish all" / "Save all" affordance, and that absence is a design decision, not a missing feature.** Each photo leaves the device only by its own individual South flick. There is no control that publishes the whole table at once.

This is intentional and load-bearing (see §3). The product will not offer a one-tap "send everything" button on the Light Table, because that button would let a batch of photos leave the device without a per-photo human decision — exactly what the per-photo flick exists to prevent.

## 3. Why the per-photo flick is the review gate

**The per-photo flick is the deliberate per-photo review gate.** Requiring a separate, physical flick for each photo guarantees that **a human acted on each photo before it left the device** — the photographer looked at this specific photo, on the table, and chose to send this one. There is no path by which a photo is published without that individual act.

This **extends the develop-is-the-leak-boundary principle.** That principle already says the develop step (the moment a photo crosses into Apple Photos / iCloud, the irretrievable leak) must be gated, and that bulk "Develop all" must be gated rather than automatic. This ADR goes one step further: for the Light Table publish surface we **do not merely gate bulk publish — we do not offer it at all.** The strongest form of "a human reviewed each photo before it left" is to make per-photo review the *only* way out. A gated bulk action still lets a distracted user dump a batch with one confirmation; no bulk action at all makes the per-photo decision unavoidable. For a privacy product whose core promise is that the wrong faces never leave, that is the right trade: the small friction of flicking each photo is the cost of the guarantee that no photo leaves unreviewed.

## 4. What does not change

**This is a UX/design ADR. There is no crypto change and no data-flow change — recorded here explicitly as a no-op.** The blind relay, the instant-publish semantics, the retraction-in-two-forms model, the locked verbs (Publish / Download / Retract / Shred), the group-key distribution, and the encrypted-pocket seal are all exactly as [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) fixed them. `PROTOCOL.md` is **unchanged** — this ADR adds no key material, no new sealed artifact, no new server data-flow; it describes motion, layout, and the absence of a bulk control. Publishing one photo to N streams still does cryptographically what [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) says; this ADR only fixes how that act looks and how the user invokes it.

## 5. Consequences

- **One always-live streaming line, not a forest of per-stream lanes.** Simpler on screen, and the staggered sweeps tell the honest story of asynchronous upload completion.
- **A uniform stream model.** Pin (position/visibility) and arm (publish target) are clean, orthogonal controls; Apple Photos is just a pinned, unpinnable stream, with no special-case branch to maintain. *(Amended 2026-07-26 — pin is gone; the uniformity holds on LENS + LIVE and a derived order. See [§8](#8-amendment-2026-07-26--the-manual-pin-is-gone-live-is-the-sole-promotion-signal).)*
- **Relevance-sorted destinations.** Unpinned streams reorder by faces-in-this-photo, so the streams that matter for the photo under review are nearest the thumb; pinning overrides that for streams the user wants nailed down. *(Amended 2026-07-26 — nothing overrides the sort; armed destinations lead it instead. See [§8](#8-amendment-2026-07-26--the-manual-pin-is-gone-live-is-the-sole-promotion-signal).)*
- **A centred, three-zoom review surface** that never collapses into the live viewfinder by accident.
- **No bulk-publish button, ever.** Every photo leaves by an individual, deliberate flick — the per-photo human review gate is guaranteed by construction, extending develop-is-the-leak-boundary to its strongest form. The cost is per-photo friction on large batches; the benefit is that no photo can leave unreviewed.
- **No privacy-posture or protocol change** — the "what we store" page and `PROTOCOL.md` need no update for this ADR.

## 6. Affected artifacts

This is recorded as a design decision; the implementation lands on the Streaming / Light Table surfaces (Swift, on the feature branch flow — not part of this ADR's scope to write). The surfaces it governs:

- The **Light Table publish surface** — the North laser-shredder row, the South publish flick, the single consolidated streaming line with N staggered upload sweeps, the centred filmstrip, and the three discrete zoom levels.
- The **stream selection** component — the compact scrollable selector, the pin mechanism (shared, with Apple Photos as a pinned-and-unpinnable instance), the separate arm toggle, and the faces-in-this-photo reorder of unpinned streams. *(Amended 2026-07-26 — no pin mechanism was built or shipped; the component is the two-section LENS/LIVE chip with a derived order. See [§8](#8-amendment-2026-07-26--the-manual-pin-is-gone-live-is-the-sole-promotion-signal).)*
- **The deliberate absence** of any bulk-publish / "Develop all" control on these surfaces.

No migration, no `PROTOCOL.md` change, no `data-model.md` change.

## 7. Relates to

- **[ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)** — the streaming relay, distribution consent, and Light Table publish-and-save model this ADR fixes the interaction design for. The crypto, the verbs (Publish / Download / Retract / Shred), instant publish, and retraction-in-two-forms are all ADR-0016's, unchanged; this ADR adds only the motion, layout, destination-chip model (originally pin/arm, now LENS/LIVE per [§8](#8-amendment-2026-07-26--the-manual-pin-is-gone-live-is-the-sole-promotion-signal)), and the no-bulk-publish rule.
- **[ADR-0014](0014-unified-photo-provenance.md)** — the identity-free provenance stamp written on every developed photo; written unchanged regardless of how the publish gesture is presented.
- **[ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md)** — the on-device encrypted pocket the Light Table reviews from and publishes out of; untouched by this design change.
- **[ADR-0021](0021-smart-pocket-persistent-local-replica.md)** — the smart-pocket persistence the Light Table sits on top of; this ADR's publish gesture is the act that sends a pocketed photo out.
- **CLAUDE.md** — the "develop is the leak boundary" feedback principle this ADR extends (do not merely gate bulk develop — do not offer it), and the "privacy is the product / fail-closed" posture the per-photo review gate serves.

## 8. Amendment 2026-07-26 — the manual pin is gone; Live is the sole promotion signal

*A UX correction to §2.3 and §2.4, brought in line with the shipped Light Table publish surface. Still a UX/design change only — no crypto, no data-flow, no `PROTOCOL.md` or `data-model.md` change; §2.1, §2.2, §2.5, §2.6, §3 and §4 stand untouched.*

**There is no pin.** The pin affordance described in §2.3 and §2.4 was never shipped and no longer exists in the design. There is no pin control, no pin state, and no "pinned" or "unpinned" class of destination anywhere on the publish surface. Any doc, comment, or test that still speaks of pinning a stream, of pinned rows holding position, or of Apple Photos riding a shared pin mechanism, is describing a retired design.

**What the destination chip is now: two sections, LENS and LIVE.**

- **LENS (the chip body).** Tapping the chip body makes that destination the **active lens** — the table renders the photo exactly as *that* destination will receive it (the per-Click obscure and the consent re-blur made visible before send). Radio semantics: one lens at a time; tapping the active lens again returns to your own copy ("As Taken"). A lens is a **transient inspection**, not persisted across launches, and viewing **never** arms.
- **LIVE (the leading switch).** Tapping LIVE **arms or disarms** that destination — the set the South flick publishes into. Arming is **sticky and durable**, persisted in `ArmedClicksStore`, so a photographer's standing intent survives paging and relaunch. LIVE is the deliberate colour exception on this surface (red).

The two sections are orthogonal in the way §2.3 claimed pin and arm were — but the second axis is a **view**, not a **position**. Nothing on this surface is held in place by hand.

**Order is derived, never held.** `validBands(for:)` computes chip order fresh for the photo under review, in three groups:

1. **Armed destinations first** — My Photos when it is armed, then the armed Clicks.
2. **Un-armed Clicks next**, sorted by **faces-in-this-photo** (coverage) descending, ties broken by the roster's server list order.
3. **My Photos last** when it is un-armed.

Live is therefore the **sole promotion signal**: the only way a destination rises to the front is by being armed. The faces-in-this-photo relevance sort that §2.3 gave to "unpinned" streams survives — it simply governs *every* un-armed Click, with no exemption available.

**My Photos is an ordinary chip.** §2.4's goal (one kind of thing, no special-case slot) is met more completely than the original design managed: My Photos carries the same LENS and LIVE sections as any Click and takes its place from the same derived order — first when armed, last when not. It is not a fixed slot, not unpinnable, and not special-cased.

**Why.** A manual pin asked the photographer to curate a list before publishing, and then competed with the relevance sort for the same screen position — two mechanisms fighting over one axis. Arming already expresses the only intent the surface cares about ("this photo is going here"), so promoting armed destinations makes the ordering fall out of the decision the photographer already made, with one control fewer to explain and no way for a stale pin to strand an irrelevant destination under the thumb. The freed second axis went to the lens, which is worth far more on a privacy surface: seeing the exact outgoing render before the flick.

**Shipped mechanism:** `LightTablePublishModel.validBands(for:)` (order), `toggleArm` / `ArmedClicksStore` (LIVE), `toggleViewing` / `activeLensName` / `DestinationLensEngine` (LENS), rendered by `StreamSelection` / `StreamChip` in `PublishBandRack.swift`. **Also corrected in this wave:** [ADR-0033 §2.3 and §4](0033-light-table-publish-destinations-streaming-on.md) and [data-model.md §4.4](../data-model.md) (both carried the pinned/unpinned sort rule forward), and the STREAMS caption quoted in [light-table-layout-spec.md](../light-table-layout-spec.md).
