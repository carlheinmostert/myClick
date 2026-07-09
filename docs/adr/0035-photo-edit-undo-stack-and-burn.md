# ADR 0035 — A unified photo-edit undo stack, committed by "burn"

*Status: **Accepted** (2026-07-09). Carl signed off the recommended package on 2026-07-09 — all six decisions below are closed; Phase 2 (undo-stack foundation) may proceed on `feat/general2`. This ADR unifies the per-tool ad-hoc undo shipped/planned for the Light Table edit tools — the person-removal countdown and the depth-of-field / style cancel paths — into one ordered, reversible, per-photo history that commits at develop ("burn"). Relates to [ADR-0005](0005-capture-on-disk-posture.md) (no recoverable cleartext original), [ADR-0034](0034-video-and-live-photo-async-pocket-render.md) (undo is pre-develop only), [ADR-0014](0014-unified-photo-provenance.md) (provenance written at develop), and the [obscure-styles and destination-lenses design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) (the edit tools whose undo this unifies). The durable op-list field lands in myclick-protocol `PROTOCOL.md` §8 before Phase 2 implementation, per the repo's "protocol spec first" rule.*

## Table of contents

1. [Context](#1-context)
2. [Decision drivers](#2-decision-drivers)
3. [The model](#3-the-model)
4. [What this retires](#4-what-this-retires)
5. [Decisions (signed off 2026-07-09)](#5-decisions-signed-off-2026-07-09)
6. [Consequences](#6-consequences)
7. [Relates to](#7-relates-to)

## 1. Context

myClick already renders a reviewed photo **non-destructively**. The visible picture on the Light Table is not a baked file — it is the encrypted original with a set of edit operations *re-derived over it* at display time. The [obscure-styles design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) §6.4 states this plainly for styles: because the original is held encrypted until develop, "style switching is **lossless up to the leak boundary** — flip styles freely, nothing is baked." The same is true of every other edit: depth-of-field on/off, a Focus keep-sharp stroke, a Blur soften stroke, a person removal, a destination-lens tweak. The edit surface is a function applied to an untouched source, not a sequence of destructive writes.

But each tool grew its **own** small, ad-hoc undo, and they do not talk to each other:

- **Person removal** ships a **10-second countdown undo** (the removal flow controller on `feature/remove_people`, wave-board row J) — after you erase a stranger, a timer lets you take it back, then it commits.
- **Depth-of-field** has a **cancel-to-last-applied** path — turning DoF off reverts to whatever was last applied.
- **Styles** are "auditioned live and the last one is kept" — dismissing the picker keeps the current style; there is no step-back through prior styles.

Three different mental models for "take that back", each scoped to one tool, none of them able to step across tools. A user who turns on blur, brushes someone out of the blur, then removes a *different* person, and then wants to walk all three back, cannot — there is no single place that remembers the order those things happened in. Meanwhile the underlying data is *already* an original-plus-op-list; the ad-hoc undos are re-implementing, per tool and inconsistently, a history that the architecture already implies.

This ADR makes that implied history explicit and shared: **one ordered, reversible edit history per photo, walked by a single undo, committed by a single deliberate act — burn (develop).** Forward *redo* is deferred ([§5.6](#56-redo--undo-only-to-start)).

### Scope boundary — this is about *edit* history, not the keep/discard decision

To avoid conflating two different "undo"s: the Light Table strip already has a short **shred undo window** (the ~4-second window when you swipe a photo up to discard it — `LightTableSession.startShred` / `cancelShred`). That governs whether the *whole photo* stays on the table at all. This ADR is **not** about that. This ADR is about the **edit operations applied to a photo that is staying** — the stack of DoF/stroke/removal/style ops. The two are orthogonal: shred-undo decides "is this photo on the table"; edit-undo decides "what does the photo on the table look like". They should remain distinct surfaces.

## 2. Decision drivers

- **One mental model beats three.** "Undo steps back the last thing you did, whatever tool did it" is the model every user already has from every editor they have ever touched. Per-tool undo violates it.
- **The architecture already is an op-list.** We render original + ops non-destructively today. A cross-tool undo stack is the honest name for what the data already is, not a new subsystem bolted on.
- **The leak boundary is the honest commit point.** Develop (burn) is the one irreversible act in the whole product — the photo leaves for Apple Photos and, from there, iCloud; it is unreachable afterward ("develop is the leak boundary", team memory; [ADR-0005](0005-capture-on-disk-posture.md), [ADR-0034](0034-video-and-live-photo-async-pocket-render.md) §2.5). An undo stack that lives entirely *below* that boundary — everything before a burn is undoable, nothing after — is not a limitation to apologise for; it is the privacy posture stated as an interaction. We should frame it that way, not undersell it.
- **Some ops are cheap to replay, some are not.** Toggling DoF or switching a style is a fast GPU re-derive. Re-running LaMa inpaint (person removal — the on-device ML fill, benched on row J) per undo step would be slow. A pure replay-everything model is elegant but would make undo laggy exactly where the user most wants it instant. This is the central engineering tension the design must resolve (see [§5.1](#51-re-derivation-vs-snapshots--checkpointing)).
- **Framework-first.** Undo/redo is a solved shape; we should lean on `UndoManager` / a small explicit command stack rather than hand-roll bespoke machinery (repo rule: never reinvent what the framework provides). The novelty here is the *checkpoint cache* and the *burn-collapses-history* semantics, not the stack itself.

## 3. The model

A photo's edit state is:

> **the encrypted original** (held in the ADR-0005 pocket, untouched) **+ an ordered, reversible list of edit operations.**

The visible picture is that op-list re-derived over the original. Every user edit action, from **any** tool, appends one operation to **one** ordered per-photo history:

- `DoF(on/off, params)` — depth-of-field toggle and its parameters
- `FocusStroke(mask)` — a keep-sharp brush stroke
- `BlurStroke(mask)` — a soften brush stroke
- `Removal(personRef)` — erase a stranger via inpainting
- `Style(styleId)` — a stranger-obscuring style change
- `LensTweak(clickId, …)` — a per-photo-per-Click destination-lens override

**Undo walks that one list**, regardless of which tool produced each entry. Forward *redo* is deferred ([§5.6](#56-redo--undo-only-to-start)). The worked example that motivates the whole ADR:

> Blur on → brush someone out of the blur → remove a *different* person → **undo, undo, undo** steps back through all three, in reverse order, across three different tools.

**Burn = develop = the leak boundary.** Committing ("burn the photo") bakes the current re-derived result into the final bytes, writes them to Apple Photos, writes the [ADR-0014](0014-unified-photo-provenance.md) provenance stamp, crypto-shreds the encrypted original (per [ADR-0005](0005-capture-on-disk-posture.md) / [ADR-0034](0034-video-and-live-photo-async-pocket-render.md) §2.4), and **collapses / clears the history**. Nothing before a burn is undoable, because it has left for Apple Photos and is irretrievable — the app cannot reach into iCloud and un-bake a photo. The entire undo stack therefore lives in the **pre-develop editing space**, the only place where everything is still re-derivable from the untouched original. After burn there is no history to walk: the op-list is gone with the original it was derived over.

This is the same one-way boundary the product already draws everywhere; the undo stack simply makes "everything up to the boundary is reversible, nothing past it is" a first-class, visible property of the edit surface.

## 4. What this retires

With Carl's approval (2026-07-09), the unified stack **replaces** the per-tool undos rather than sitting alongside them:

- The person-removal **10-second countdown** is retired. Removal becomes just another op on the stack; you take it back with undo, for as long as the photo is pre-burn — not for ten seconds. (No more racing a timer.)
- The depth-of-field **cancel-to-last-applied** path is retired. DoF on/off is an op; stepping it back is undo.
- Style **audition-and-keep** stays as the *forward* interaction (tap leaves to audition live), but "keep the last one" is now backed by real history — you can step back to the previous style, not just forward to a new one.

The result: **always-on undo up to burn**, one behaviour, instead of three tool-specific ones.

## 5. Decisions (signed off 2026-07-09)

Carl accepted the recommended package on **2026-07-09**. Each subsection records the tension, the options that were considered, the recommendation, and the **signed decision**.

### Sign-off package (verbatim)

```
ADR-0035 sign-off:
5.1 → C hybrid checkpoints
5.2 → per-photo
5.3 → two-level model as written
5.4 → C persist op-list (not checkpoints)
5.5 → no provenance change
5.6 → A undo-only (redo later if missed)
+ PROTOCOL.md §8 op-list field approved
```

### 5.1 Re-derivation vs snapshots / checkpointing

**Tension.** Pure op-replay (re-derive the whole picture from the original on every undo) is the cleanest model, but some ops are expensive to replay — re-running LaMa inpaint per undo step would visibly lag. Snapshotting every step (cache the full image after each op) is instant to undo but costs memory.

**Options.** (A) Pure replay — elegant, but slow undo across an ML op. (B) Snapshot every step — fast, memory-heavy, and most snapshots are of cheap ops that did not need one. (C) **Hybrid: replay the cheap ops, checkpoint the expensive ones.**

**Recommendation: (C) a selective checkpoint cache.** Cheap, deterministic ops (DoF toggle, style change, strokes composited on the GPU) are re-derived on the fly — no snapshot. Expensive ops — today that means **person removal / inpaint** — write a **checkpoint**: the post-op image is cached so stepping to or past that op is instant, and the ML model is never re-inferred just to redraw a preview. Undo to a point re-derives from the nearest checkpoint at or below it, then replays the cheap ops above it. The cache is keyed by op and evictable under memory pressure (a genuinely evicted checkpoint falls back to re-running its op — correct, just slower). This keeps the memory cost proportional to the *number of expensive edits* (usually one or two removals), not to the length of the whole history, and keeps undo instant where users expect it.

**Decision (2026-07-09): (C) hybrid checkpoints.** Accepted as recommended.

### 5.2 Scope of the history

**Recommendation: per-photo, confirmed.** Each photo on the Light Table owns its own independent edit history. There is no cross-photo / batch-level undo stack in v1 (a Mode B batch is N photos each with its own history). Per-photo matches the mental model ("undo affects the photo I am looking at") and keeps the checkpoint cache bounded per item. Stated, not merely assumed.

**Decision (2026-07-09): per-photo.** Accepted as recommended.

### 5.3 Where undo and Burn live in the UI — the two-level model

**Constraint (just agreed).** Per the tool-toolbar convention, a tool's own commit/discard controls live in *that tool's* sub-menu toolbar; the unified, whole-photo stack must not collide with them. Carl confirmed the resolution on 2026-07-09: a **two-level model** that keeps tool-local commit and photo-level history on visibly different surfaces. Making the **tool-level-vs-photo-level split explicit is the key clarity of this design** — commit happens inside the tool, history is walked on the photo's main pill, and develop is the one-way gate.

**Tool level — Apply / Cancel, inside each tool's own sub-menu toolbar.** Every edit tool (DoF, Focus / Blur strokes, removal, styles, lenses) carries its own **Apply** and **Cancel** in its own toolbar:

- **Apply** commits the in-progress tool interaction, and is the *only* action that **pushes one op onto the photo's undo stack**. One Applied tool-action = exactly one undo-stack entry.
- **Cancel** discards the in-progress, uncommitted work *before it ever reaches the stack* — a cancelled stroke or an abandoned DoF adjustment never becomes history.

So the stack holds only **deliberately-committed** ops, never half-finished or abandoned ones. That is what the two-level split buys: the tool level decides *whether an edit becomes an op at all*; the photo level acts on *the ops that already exist*.

**Photo level — Undo and Burn, persistent on the main Action Toolbar (the floating pill).** These act on the whole photo's cross-tool history, not on any single tool:

- **Undo** is a **permanent, contextual button on the main pill** — never buried inside a tool's sub-menu. Its confirmed behaviour:
  - **Hidden while the stack is empty.** There is nothing to take back, so the button does not appear.
  - **Shown the moment stack depth > 0**, carrying a **badge equal to the number of Applied ops on the stack** (the stack depth).
  - **Pressed → one physical undo:** it steps back the single most-recent op *and* decrements the badge by one. At depth 0 the button disappears again.
  - The badge is therefore a literal, honest readout of "how many committed edits are still reversible" — a single decrementing counter, nothing more.
- **Burn** is the **develop** action, presented as the deliberate, guarded commit it already is — consistent with "develop is the leak boundary" and the existing guard on bulk develop-all. Burn reads as the weighty, irreversible act (it shreds the original and clears history); the Undo button reads as the light, always-available step-back. They are visually and semantically different tiers and must not sit in the same cluster.

The exact glyphs, badge styling, placement in both orientations, and whether the Undo button ever expands into a scrubbable history are follow-on UI questions, not architecture. Forward *redo* is deferred — see [§5.6](#56-redo--undo-only-to-start).

**Decision (2026-07-09): two-level model as written.** Accepted as recommended. (Note: Phase 2 builds the stack + Undo + burn-collapse foundation; the full tool-level Apply/Cancel-in-toolbar rebuild is Phase 3.)

### 5.4 Persistence of the history across relaunch

**Tension.** Does the pre-burn edit history survive the app being killed and relaunched, or is it session-only (lost on relaunch, photo reverts to its last auto-rendered state)?

**Options.** (A) **Session-only** — simplest; but a user who edited five photos, got a phone call, and came back to a cold-launched app would lose their in-progress edits, which is surprising given the photo *itself* survives (the pocket item is durable, [ADR-0008](0008-pocket-metadata-per-item-sidecars.md) / [ADR-0034](0034-video-and-live-photo-async-pocket-render.md)). (B) **Persist the whole history** including checkpoints — durable, but the ML checkpoints are large to persist per item. (C) **Persist the op-list; re-derive on relaunch.**

**Recommendation: (C).** The op-list is tiny (a handful of ops, each a small struct / mask reference) and should be persisted as part of the item's encrypted sidecar set, exactly where the pocket already keeps per-item metadata ([ADR-0008](0008-pocket-metadata-per-item-sidecars.md)) — so re-opening the photo after a relaunch restores the full undo stack. The **checkpoint cache is *not* persisted** (it is a runtime accelerator); on relaunch the nearest-needed checkpoint is rebuilt lazily by replaying up to it once. This gives durable, honest undo (the history is real and survives) at near-zero extra storage, paying the one-time replay cost only if the user actually undoes across an ML op after a cold launch. The masks a stroke/removal references are already on-device; persisting the op that points at them is cheap. (This must be reflected in `PROTOCOL.md` §8's per-item sidecar description before it ships, since it adds a field to what the pocket stores — no new key material, same per-file protection.)

**Decision (2026-07-09): (C) persist op-list (not checkpoints).** Accepted as recommended. `PROTOCOL.md` §8 op-list field approved with this package.

### 5.5 Interaction with the provenance stamp / develop

**Recommendation: no change to the provenance contract.** Burn *is* develop, and the [ADR-0014](0014-unified-photo-provenance.md) provenance stamp is already written at develop, with kept/obscured counts **recomputed at develop** and the applied styles/options recorded ([obscure-styles design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) §10.1). The undo stack changes only *when the final op-list is fixed* — it is fixed at the moment of burn, which is exactly when provenance is already written. So provenance reads the burned result (the op-list as it stood at burn) and stamps it as it always has. The stack introduces **no new provenance surface, no new stored data-flow, no ledger** — provenance stays the identity-free, on-device-only marker it is. The only thing to confirm in copy is that provenance describes the *burned* photo (post-undo, as committed), which is already true by construction.

**Decision (2026-07-09): no provenance change.** Accepted as recommended.

### 5.6 Redo — undo-only to start

**Tension.** The founder's confirmed interface is a **pure-undo counter**: a single Undo button whose badge is the stack depth and decrements by one on each press ([§5.3](#53-where-undo-and-burn-live-in-the-ui--the-two-level-model)). A **redo** (stepping *forward* again after an undo) does not fit a single decrementing count cleanly — the moment redo exists, the number on the button stops being a plain tally of reversible edits and becomes a *position* in a two-way history, which is a heavier mental model and a second control on an already-busy pill.

**Options.** (A) **Undo-only to start** — ship the pure decrementing-counter model exactly as confirmed, no redo. (B) **Undo + redo from day one** — a two-way stack with a forward control, which breaks the single-count readout and adds a second history button.

**Recommendation: (A) undo-only to start.** Keep the single-count model exact — it is what Carl confirmed, and it is honest and legible. Redo is a strict superset that can be added later at low cost (the ordered op-list already supports walking forward; only the UI and the badge's semantics would need to change), so deferring it forecloses nothing. Add redo **only if it turns out to be missed** in real use, not pre-emptively. Until then the pill carries exactly one history control — Undo — not two.

**Decision (2026-07-09): (A) undo-only (redo later if missed).** Accepted as recommended.

## 6. Consequences

- **One undo model, three tools retired.** The removal countdown, DoF cancel-to-last-applied, and style keep-last are replaced by a single cross-tool undo up to burn ([§4](#4-what-this-retires)), surfaced as a permanent badge-counting Undo button on the main pill ([§5.3](#53-where-undo-and-burn-live-in-the-ui--the-two-level-model); redo deferred, [§5.6](#56-redo--undo-only-to-start)). Net simplification of the edit surface, and the removal timer's "race the clock" UX pressure is gone.
- **A new per-photo edit-history subsystem** exists on the Light Table: an ordered op-list (persisted, [§5.4](#54-persistence-of-the-history-across-relaunch)) plus a runtime checkpoint cache for expensive ops ([§5.1](#51-re-derivation-vs-snapshots--checkpointing)). It should be built on the framework's undo primitives where possible, not hand-rolled.
- **Burn gains an explicit "collapse history" step.** Develop already shreds the original and writes provenance; it now *additionally* clears the op-list and drops the checkpoint cache for that item. Post-burn, the photo has no editable history — correct, because its source is gone.
- **`PROTOCOL.md` §8 gains a field.** The per-item sidecar description must record that a durable op-list is stored alongside the encrypted original (no new key material; same `NSFileProtectionComplete` + per-file key). Protocol-spec-first: that update lands before Phase 2 implementation.
- **No change to the provenance contract** ([ADR-0014](0014-unified-photo-provenance.md)) or the leak boundary ([ADR-0005](0005-capture-on-disk-posture.md)). Burn is still the one-way develop gate; the stack lives entirely below it.
- **Honest framing owed in copy** (per "the triggering feature ships its own brand and protocol updates"): the public and in-app copy should state that edits are freely reversible right up until you develop, and that developing is final because the photo leaves the device — the undo stack is the privacy posture made tangible, and the copy should say so plainly rather than hide it.
- **Video / Live Photo:** the same model extends to moving-image items (they already render-then-develop, [ADR-0034](0034-video-and-live-photo-async-pocket-render.md)), but their op set and checkpoint costs differ (a per-clip render is far heavier than a still re-derive). v1 scope is **stills**; extending the stack to video is a named follow-on, not assumed here.

## 7. Relates to

- [ADR-0005](0005-capture-on-disk-posture.md) — no recoverable cleartext original; the encrypted pocket the op-list is re-derived over, and the crypto-shred on develop.
- [ADR-0034](0034-video-and-live-photo-async-pocket-render.md) — "undo is pre-develop only" (§2.5); render-then-develop; original retained for Light-Table dwell, shredded on develop. This ADR generalises §2.5's pre-develop-undo into an explicit cross-tool stack.
- [ADR-0008](0008-pocket-metadata-per-item-sidecars.md) — the per-item sidecar store where the persisted op-list lives.
- [ADR-0014](0014-unified-photo-provenance.md) — the identity-free provenance stamp written at develop; unchanged by this ADR.
- [Obscure-styles and destination-lenses design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) — the edit tools (DoF, removal, styles, lenses) whose per-tool undo this unifies; §6.4's "lossless up to the leak boundary" is the property this ADR names.
- The person-removal work on `feature/remove_people` (wave-board row J) — where the retired 10-second countdown lives today.
- myclick-protocol `PROTOCOL.md` §8 — the normative source-original lifecycle; gains the persisted-op-list field (approved with this sign-off).
