# Light Table STREAMS panel — fit to content

> The STREAMS panel stops being a fixed slab of glass and starts sizing itself to what it actually has to say. Its default set becomes the **live Clicks plus this photo's candidates**, sized to fit; the full roster moves behind a second stop reached by one handle on the panel's top edge. The freed glass becomes room — the filmstrip does not grow into it, and the reason it must not is recorded here for the first time. Founder-approved; every decision below is settled, not open. This spec sits under [ADR-0028](../adr/0028-light-table-publish-consolidated-streaming-line.md) (the publish model) and inside the band math of the [Light Table layout spec](../light-table-layout-spec.md).
>
> **Amended 2026-07-26 — the code-sites table pointed at dead code. `LightTableBands.streamsTop` and `.streamsHeight` are declared but never read at runtime; the panel's real height is computed inside `PublishBandRackMount` from the strip's *rendered* bottom, and there is a second construction site the table omitted. [Section 2](#2-the-problem--one-height-and-the-whole-roster) and the `LightTableBands` row of [section 13](#13-code-sites-a-future-implementer-will-touch) are superseded as implementation instructions and are preserved below as history — see [section 16](#16-amendment-2026-07-26--the-panels-ceiling-comes-from-the-rendered-strip-bottom-not-from-lighttablebands). Every design decision in this spec stands unchanged. A fourth [open question](#14-open-questions) was added the same day: the lane block is a term in the frozen height, so lanes can squeeze armed chips to zero — that one needs the founder.**

## Table of contents

1. [What this settles](#what-this-settles)
2. [The problem — one height, and the whole roster](#the-problem--one-height-and-the-whole-roster) *(the `streamsTop` attribution is superseded — see §16)*
3. [The freed glass stays empty — the filmstrip sliver is the affordance](#the-freed-glass-stays-empty--the-filmstrip-sliver-is-the-affordance)
4. [The default set — live Clicks plus this photo's candidates](#the-default-set--live-clicks-plus-this-photos-candidates)
5. [Two stops, not three](#two-stops-not-three)
6. [One affordance, two inputs](#one-affordance-two-inputs)
7. [The height model](#the-height-model)
8. [Breathing is a signal, not a defect](#breathing-is-a-signal-not-a-defect)
9. [Not sticky — expansion collapses when you page](#not-sticky--expansion-collapses-when-you-page)
10. [The nothing-live empty state](#the-nothing-live-empty-state)
11. [Feel values get a variant flipper](#feel-values-get-a-variant-flipper)
12. [What does not change](#what-does-not-change)
13. [Code sites a future implementer will touch](#code-sites-a-future-implementer-will-touch) *(the `LightTableBands` row is superseded — see §16)*
14. [Open questions](#open-questions)
15. [Provenance](#provenance)
16. [Amendment 2026-07-26 — the panel's ceiling comes from the rendered strip bottom, not from `LightTableBands`](#16-amendment-2026-07-26--the-panels-ceiling-comes-from-the-rendered-strip-bottom-not-from-lighttablebands)

---

## What this settles

The Light Table is where a photographer judges a render before it leaves the device. Everything on that surface competes for the photographer's attention with the one thing that matters — the picture. The STREAMS panel currently takes a third of the glass and holds it whether or not it has anything to say, which makes it the largest single source of visual distraction on the surface.

This spec settles how the panel earns its height. It defines **one height model** (what the panel is allowed to be tall for), **two stops** (a fit-to-content default and the full roster), and **one affordance** (a handle on the moving edge that both taps and drags). It also records the constraint that governs where the freed glass goes — the filmstrip does not take it, and the reason is a founder rationale that has never been written down anywhere, including in the code.

The goal is minimum visual distraction on the Light Table, subject to one hard safety constraint: a photographer must always be able to see every destination a flick would publish into.

## The problem — one height, and the whole roster

Two things are wrong, and they compound.

**The panel has one height, not a maximum height.** In today's layout the panel's top edge is a fixed anchor — `LightTableBands.streamsTop`, the filmstrip's rendered bottom plus the 2 percent `gapBelow` — and the panel fills from there to the true glass bottom. That is roughly 33 percent of the glass on a 874pt screen. Nothing about that number is a cap that could be relaxed when the panel has less to show: it is the only height the panel has. A panel with two chips in it is exactly as tall as a panel with twenty.

**The panel lists everything.** `validBands(for:)` returns every streaming-enabled destination Click (minus the family Click) plus My Photos, ordered live-first then by coverage. A photographer in a school Click with a long roster of destinations gets a large panel, permanently, most of whose rows are irrelevant to the photo in front of them.

Together those mean the surface's largest non-photo element is sized by the account's roster rather than by the decision in front of the user.

**Amended 2026-07-26 — the anchor is real, the symbol named for it is not (see [§16](#16-amendment-2026-07-26--the-panels-ceiling-comes-from-the-rendered-strip-bottom-not-from-lighttablebands)).** The observation above is correct in substance: the panel does have one height, that height is the filmstrip's bottom plus the 2 percent `gapBelow` filled down to the true glass bottom, and it is not a cap. Only the **attribution** is wrong. `LightTableBands.streamsTop` is dead code — it is declared and never read — so it is not the anchor the panel is placed against. The anchor is computed live in `PublishBandRackMount` from the strip's *rendered* bottom. Nothing about the problem this spec solves changes; the sentence is preserved as written because the diagnosis stands.

## The freed glass stays empty — the filmstrip sliver is the affordance

**When the panel shrinks, the space it gives back stays empty. The filmstrip does not grow into it, and the photo does not get bigger.** This is a hard constraint on this change and on all future Light Table layout work.

The reason is a founder rationale that exists nowhere in the code today, which is the single most important thing this document records:

> The filmstrip's pinned 444pt height is calibrated so that a **sliver of the previous and the next photo stays visible** at the strip's edges. That sliver is the only visual cue telling the user the strip scrolls. Grow the strip and the slivers are the first thing eaten — the strip fills with one photo, the neighbours disappear, and the affordance that says "there are more photos, swipe" goes with them.

So 444pt is not a number waiting to be optimised. It is a scroll affordance expressed as a height. Any future proposal to "use the space better" by enlarging the plate has to answer this constraint first, and the answer cannot be "the user will figure it out" — the sliver *is* how they figure it out.

Freed glass therefore reads as breathing room around the picture, which is the point: the change is a distraction-reduction change, not a real-estate-reallocation change.

## The default set — live Clicks plus this photo's candidates

The panel's **small stop** shows:

1. **Live (armed) destinations** — every Click currently armed, plus My Photos when it is armed.
2. **Candidates** — any un-armed Click for which this photo has recognised faces. This is exactly today's `isCandidate` predicate: not My Photos, not armed, and `coverage(of:in:) > 0`.
3. **My Photos**, positioned by today's ordering rules — promoted to the front when armed, and otherwise sitting after the Click rows.

Ordering within the set is unchanged: live first, then non-live by coverage descending, with My Photos last when it is not armed.

**Candidates are part of the default set, not an opt-in mode.** This was considered as a toggle and rejected. The green coverage count on an un-armed chip is the app telling the photographer *this photo has faces for a Click you have not switched on*. That nudge is the reason the panel earns its place on the glass at all. Making candidates a mode would switch that nudge off for exactly the person who needs it — someone sitting in a live-only view, who by definition is not looking for Clicks they have not armed. A signal that only fires when you go looking for it is not a signal.

Everything else — every streaming-enabled Click with no faces in this photo and no arm on it — is not in the default set. It is one tap away at the expanded stop.

## Two stops, not three

There are exactly two stops.

| Stop | Contents | Height |
|---|---|---|
| **Small** (default) | Live destinations, this photo's candidates, and My Photos | Derived from content, clamped to the expanded height |
| **Expanded** | The full roster — today's `validBands(for:)` set, unchanged | Today's panel height, unchanged |

No intermediate stops. A third **live-only** stop was considered — strictly the armed set, with candidates hidden — and rejected for the reason in the section above: live-only is precisely the view in which a candidate nudge has value, so a stop that suppresses it removes the panel's reason for existing while making it smaller. Smaller and useless is not an improvement over larger and useful.

The expanded stop is today's behaviour in full, including its internal scrolling. Nothing about the full roster changes; it simply stops being the default.

## One affordance, two inputs

**One handle, on the panel's TOP edge.** The panel is anchored at the glass bottom, so the top edge is the edge that moves — the handle rides the moving edge, where the change happens, rather than sitting on a static edge and describing motion elsewhere.

The handle takes two inputs and they mean the same thing:

- **Tap** toggles between the two stops.
- **Drag** moves the edge live and **snaps** to the nearer of the two stops on release. The edge never rests between stops. Drag is a faster route to a stop, not a continuous resize.

**The handle is the single source of truth for which stop is active.** There is no second control, no settings toggle, and no state the drag can reach that the tap cannot.

The label is **asymmetric by design**:

- **Collapsed**, it names the size of what is hidden — for example `6 more`.
- **Expanded**, it names the way out — `Show fewer`.

The asymmetry is deliberate and should not be "fixed" into a symmetric pair. Collapsed, the user's question is *what am I missing?* and a count answers it. Expanded, the user can see everything already; their only remaining question is *how do I get out of this?* A count would be redundant there, and "Show fewer" is the shorter read.

The handle is present in every state, including the empty states below.

## The height model

There is **one** height model, and it composes the two independent things that make the panel taller. Lanes and chips must not be allowed to fight: they are two terms in one sum, resolved once, not two subsystems each adjusting the panel.

### The composition

```
panelHeight(smallStop) = header
                       + laneBlock
                       + noteBlock
                       + chipBlock
                       + handle
```

- **header** — the STREAMS label row. Today it is `headerShare` (16 percent) *of the band height*, which cannot survive a variable band: a proportional header on a small panel shrinks the label. **The header pins to a fixed point height** — the height it renders at today (about 46pt on a 874pt glass) — at both stops.
- **laneBlock** — the publish lanes. Zero when no publish is in flight; otherwise `n` lanes at `PublishMetrics.laneHeight` (38pt) with `laneSpacing` (4pt) between them, plus the existing 6pt top and 4pt bottom padding, for `n` in 1...3.
- **noteBlock** — the empty-state note row when one is showing (see [the nothing-live empty state](#the-nothing-live-empty-state)); zero otherwise.
- **chipBlock** — whole chip rows. `rows * PublishMetrics.chipHeight` (44pt) plus `rowSpacing` (6pt) between rows plus the existing vertical padding. `rows` is the row-major wrap of the default set at the current width.
- **handle** — the handle's own strip on the top edge.

The expanded stop keeps today's height verbatim: filmstrip bottom plus `gapBelow`, filled to the glass bottom.

### No fully-collapsed state — hard constraint

**There is no state in which the panel hides an armed destination.** This is a correctness constraint, not a layout preference.

Flick-to-publish sends a photo into the armed streams. Develop is the leak boundary — once a photo reaches Apple Photos or a Click stream it is gone in the sense that matters. If the armed set could be hidden behind a collapsed panel, a photographer could flick a photo into a Click they cannot currently see, which is precisely the failure the per-photo flick gate exists to prevent.

Therefore **every armed destination is visible at the small stop**, always. That is the reason the small stop's height is *derived from its content* rather than being a smaller fixed number: a fixed small height would eventually have to clip an armed chip, and clipping an armed chip is not allowed.

### The ceiling

**The small stop never exceeds the expanded stop's height.** A group photo at a school shoot can legitimately produce a large candidate set, and a "fit to content" rule with no ceiling would make the panel *bigger* than it is today in exactly the situation where the photo most deserves the glass.

When the composed height exceeds today's panel height, the small stop **clamps to today's height and scrolls internally** — the same vertical scroll the panel already does with a long roster. Nothing new is invented for the overflow case; the existing behaviour is the overflow behaviour.

### No floor

**There is no minimum height beyond the content.** A floor was considered as jitter suppression and rejected: a floor suppresses precisely the change that carries information. If the panel is short because this photo has nothing to offer, that shortness is the message.

Jitter is not a real risk here anyway. Chips are a fixed 44pt (`PublishMetrics.chipHeight`), so the chip block quantises to whole rows for free — text rewrapping inside a chip cannot produce a half-row shimmy, because the row height does not depend on the text.

### Resize freeze — correctness, not feel

The panel **must not resize** while either of these is true:

1. **A publish drag is in flight.** The drag target would move under the user's finger mid-gesture. `PublishBandRack`'s header comment already records that drag-to-publish does not reflow during the drag; the candidate-driven resize is bound by the same rule.
2. **Stream lanes are active.** Lanes are the *second* independent source of height change: up to three lane rows appear at the top of the panel during a publish and push the chip block down. A candidate-driven resize firing while a lane is animating in is two things moving the same edge for two different reasons.

The freeze is a property of the composed height, not of either term. While frozen, the height model holds its last resolved value; on release it resolves once, to the current content, and animates there on the normal curve. It does not replay the changes it missed.

## Breathing is a signal, not a defect

The panel resizing as the photographer pages between photos is **intended behaviour**. It is the surface saying *the options changed for this picture*. A reviewer seeing it for the first time may read it as instability, and the correct response is not to damp it.

**Make the motion legible rather than small.** Two rules:

- **The edge eases softly.** A slow, confident ease reads as deliberate; a fast snap reads as a glitch. The edge is the thing carrying the message, so it gets the time.
- **An arriving candidate chip fades and settles into the space the edge just opened.** The edge opens first, then the chip arrives into it. Sequenced that way the read is *a new option arrived*; simultaneous, the read is *the layout moved*.

Both are feel values — see [Feel values get a variant flipper](#feel-values-get-a-variant-flipper) for how they get settled.

## Not sticky — expansion collapses when you page

**Expansion does not persist. Paging to the next photo returns the panel to the small stop.**

The outcome of expanding already survives, which is why the expansion itself does not need to: arming is durable. `ArmedClicksStore` persists the armed intent to `UserDefaults` across paging, across leaving and returning to the surface, and across the app being killed. A photographer who expands the panel to find a Click and arms it keeps that arm forever; what they do not keep is the tall panel they used to reach it.

Persisting the expansion would be actively harmful. Expanded is today's full-height panel, so a sticky expansion would drift the surface back to permanently-full-height for anyone who expanded it once — undoing the change on the first use of the feature it introduces.

Expansion does not persist across a page, a surface exit, or a relaunch. It is scoped to the photo in front of the user.

## The nothing-live empty state

Fit-to-content makes **"you have Clicks, none of them are armed"** a normal and common state — it is the state of every first run. Today's panel has no copy for it. The only empty state it handles is `isZeroClick`, which means something else entirely: no streaming Click destinations exist at all.

Two distinct states, two distinct messages:

| State | Condition | Copy |
|---|---|---|
| **Nothing live** | Streaming Clicks exist; none is armed | `Nothing live yet — choose a Click to stream into` |
| **Zero Click** | No streaming Click destinations exist (`isZeroClick`) | `No Click to publish into` |

The nothing-live copy is founder-approved and is not a placeholder. It is a nudge with a next action in it — *choose a Click* — which is the right thing to say to someone whose panel is showing them chips they have not switched on yet.

The existing zero-Click state is unchanged in copy and behaviour; it is a separate case and stays separate. It says nothing about choosing a Click because there is no Click to choose.

**The handle is present in both empty states.** The expanded stop still has something to show in the nothing-live case (the rest of the roster), and a handle that disappears in one state and reappears in another is a worse affordance than one that is always there.

## Feel values get a variant flipper

The resize curve and the chip arrival are **feel values**. Project law is that feel is device-only-truth and never goes through a build-to-iPhone-and-guess loop, and this exact surface has already burned two such cycles — the `GlazeTuning` comments in `PublishBandRack.swift` record the blur and dim values being guessed, shipped, rejected on glass, and re-guessed before they were finally dialled on device.

**Tune these on glass behind a variant flipper.** The established pattern is **Settings > Developer > Feel**, which is what eventually settled the glaze: it drives the real band, on the real Light Table, on a signed-in device. That is the reachable surface. (A sim rig was also built for the glaze and was never reached, because the simulator cannot sign in — so a rig is not a substitute for the Feel panel here.)

Two values go behind the flipper:

| Value | First cut — a starting point for tuning, not a settled number |
|---|---|
| Edge resize curve | `easeInOut`, around 0.28s — deliberately slower than the lane block's existing 0.22s, so the edge reads as deliberate rather than reactive |
| Candidate chip arrival | A fade of around 0.18s, starting about 0.06s after the edge begins to open, so the space exists before the chip lands in it |

**Both numbers above are starting points, explicitly.** They are here so the first build has something to render, not because they are right. Neither is settled until Carl has moved the slider on device, and neither should be quoted anywhere as a decided value.

## What does not change

Everything in this list is untouched by this spec. It is listed because a change that resizes the panel is exactly the kind of change that quietly redesigns the things inside it.

- **Chip anatomy and semantics.** The two-section chip — lens section plus LIVE section — is unchanged: `PublishMetrics.chipHeight` stays 44pt, `chipCorner` stays 12, the armed LIVE section keeps its red fill, and the static perimeter hairline stays static. The chip does not become smaller to help the panel become smaller.
- **The coverage colour rules (INV-2).** Green when this photo has recognised faces for the Click (firing even when the chip is unarmed), red when the chip is armed but this photo has zero faces (advisory — it still publishes), neutral grey otherwise. These are the only functional colours on the chip and they stay exactly as they are. The green count on an unarmed chip is the candidate signal this whole change is built around.
- **Arming stickiness and its durable store.** Arming stays sticky across paging (INV-1) and durable across launches via `ArmedClicksStore`. This spec changes what is *shown*, never what is *armed*.
- **The lens radio behaviour.** Tapping a chip's lens section still toggles the active lens as a radio, independent of arming.
- **No bulk publish.** Per ADR-0028 §2.6, there is no "Develop all" and no batch affordance. The per-photo South flick remains the only publish path and the deliberate per-photo review gate. Nothing about a resizable panel introduces a batch operation.
- **The header's STREAMS label.** The label and its caption stay. Only the header's *sizing rule* changes, from a share of the band to a fixed point height.
- **Ordering.** `validBands(for:)` ordering — live first, then coverage descending, My Photos last when unarmed — is the ordering at both stops.

## Code sites a future implementer will touch

Repo-relative paths, with the symbols that carry the change.

| Site | What it holds today | What this spec asks of it |
|---|---|---|
| `ios/MyClick/Review/LightTable/LightTableView.swift` — `LightTableBands` | `streamsTop` (filmstrip bottom + `gapBelow`) and `streamsHeight` (the rest of the glass) | `streamsHeight` becomes the **expanded-stop** height and the small stop's ceiling, rather than the only height *(**superseded 2026-07-26** — both properties are dead code and changing them does nothing; the ceiling lives in `PublishBandRackMount`. See [§16](#16-amendment-2026-07-26--the-panels-ceiling-comes-from-the-rendered-strip-bottom-not-from-lighttablebands).)* |
| `ios/MyClick/Review/LightTable/LightTableView.swift` — `PublishBandRackMount` | Measures the overlay's global top and fills from `streamsTopLocal` down to the true glass bottom (`refH`) | Must anchor the panel at the **glass bottom** and derive its height, so the **top** edge is the one that moves |
| `ios/MyClick/Review/LightTable/Publish/PublishBandRack.swift` — `PublishBandRack` | `bandHeight` is an input; `headerShare` is a fraction of it; the resize-freeze note lives in the type header | Host for the handle and the one composed height model; header moves to a fixed point height |
| `ios/MyClick/Review/LightTable/Publish/PublishBandRack.swift` — `UnifiedStreamsPanel` | Composes `lanesBlockHeight` with `StreamSelection` and animates on `lanesBlockHeight` | The single place where the lane term and the chip term compose into one height |
| `ios/MyClick/Review/LightTable/Publish/PublishBandRack.swift` — `StreamSelection` | Wraps all of `model.validBands(for:)` row-major inside a vertical `ScrollView` | Renders the **default set** at the small stop and the full roster at the expanded stop; keeps its internal scroll for the clamped case |
| `ios/MyClick/Review/LightTable/Publish/PublishBandRack.swift` — `PublishMetrics` | `chipHeight` 44, `chipCorner` 12, `laneHeight` 38, `laneSpacing` 4, `padH` 12 | The constants the height model computes from; unchanged in value |
| `ios/MyClick/Review/LightTable/Publish/PublishBandRack.swift` — `GlazeTuning` | The precedent for a feel value behind Settings > Developer > Feel | The pattern the two new feel values follow |
| `ios/MyClick/Review/LightTable/Publish/LightTablePublishModel.swift` — `isCandidate(_:frame:)` | Defined; **not currently called anywhere** | Becomes the load-bearing predicate for the default set |
| `ios/MyClick/Review/LightTable/Publish/LightTablePublishModel.swift` — `validBands(for:)`, `coverage(of:in:)`, `isZeroClick(_:)` | The roster, the per-photo face count, and the no-destinations state | `validBands` stays the expanded set; a derived default set is filtered from it; `isZeroClick` gains a sibling for the nothing-live case |
| `ios/MyClick/Review/LightTable/Publish/ArmedClicksStore.swift` | Durable armed intent in `UserDefaults` | Unchanged — it is the reason expansion does not need to persist |

**Amended 2026-07-26 — one row is superseded and one site is missing (see [§16](#16-amendment-2026-07-26--the-panels-ceiling-comes-from-the-rendered-strip-bottom-not-from-lighttablebands)).** The `LightTableBands` row above is preserved as history but must not be followed: `streamsTop` and `streamsHeight` are never read at runtime, so an implementer who changes them changes nothing. §16 carries the replacement row and adds the **second `PublishBandRack` construction site** — `TeleportSimRig.swift` — that this table omits. Every other row stands.

## Open questions

Four, and they are genuinely unresolved. Nothing in the normative sections above depends on them. *(The fourth was added 2026-07-26 alongside [§16](#16-amendment-2026-07-26--the-panels-ceiling-comes-from-the-rendered-strip-bottom-not-from-lighttablebands); the first three are as originally recorded.)*

- **The handle's collapsed label when the hidden count is zero.** With a large armed set and no un-armed Clicks left, the small stop and the expanded stop hold the same content. Whether the handle then reads `0 more`, hides its count, or is inert is not settled.
- **Whether the handle survives a resize freeze.** The panel cannot resize during a publish drag or while lanes are active. Whether the handle is visibly disabled during the freeze, or simply queues its stop change until the freeze lifts, is a feel question that should be answered on device alongside the curve.
- **Landscape.** The Light Table's band math is expressed as shares of screen height, and every number in the height model is a portrait number. Whether the ceiling still lands sensibly in landscape, where the whole panel is proportionally shorter, needs a device check before the ceiling is trusted there.
- **Does the panel's top edge GROW to make room for lanes, or do lanes squeeze the chips?** *(Added 2026-07-26. Needs Carl — deliberately not resolved here.)* [The height model](#the-height-model) says the resize freeze is "a property of the composed height, not of either term", and that while frozen the height model "holds its last resolved value". But the same section also makes the **lane block a term in that sum**. Those two statements collide. Today `UnifiedStreamsPanel` hands `StreamSelection` a chip area of `max(0, availableHeight - lanesBlockHeight - 6)` — the lanes are subtracted from a fixed panel, not added to a growing one. If the panel is frozen at a small stop of roughly 150pt and three publish lanes animate in at roughly 132pt, the chip area collapses toward zero and **the ARMED chips vanish for the duration of the publish** — which violates this spec's own [hard constraint](#no-fully-collapsed-state--hard-constraint) that no state may hide an armed destination, during the exact operation that constraint exists to protect. This never bites today only because the panel is a fixed ~288pt and simply has the room. Fit-to-content is what exposes it. **The question for Carl:** should the panel's top edge **grow** to make room for the lanes — armed chips stay put and stay visible, the panel gets taller for the length of the publish — or should it **hold its height** and let the lanes squeeze the chips? **Recommendation on record: grow.** The armed-chip visibility constraint is a correctness rule and the freeze is a feel rule, so where they conflict the correctness rule should win; growing also keeps the chips physically still under the thumb during the one moment the photographer is acting on them.

## Provenance

Founder-approved design, recorded 2026-07-26. Every decision in the normative sections is settled and is recorded here rather than proposed.

The founder rationale in [The freed glass stays empty](#the-freed-glass-stays-empty--the-filmstrip-sliver-is-the-affordance) — that the filmstrip's 444pt is calibrated to keep a sliver of the previous and next photo visible, and that the sliver is the scroll affordance — has not previously been recorded in the code or in any document. It is the main reason this spec exists as a written artifact rather than as a commit message, and it binds all future Light Table layout work, not only this change.

Related documents: [ADR-0028](../adr/0028-light-table-publish-consolidated-streaming-line.md) (the Light Table publish model, the per-photo flick as the review gate, and no bulk publish), the [Light Table layout spec](../light-table-layout-spec.md) (the five vertical bands and the 33 percent Streams share this panel lives in), the [Light Table and Stream overlay design](light-table-stream-overlay-spec.md) (the reserved-zone rule for everything drawn on the two photo surfaces), and [ADR-0016](../adr/0016-streaming-relay-distribution-and-light-table-publish.md) (the streaming relay and the publish verbs beneath all of it).

## 16. Amendment 2026-07-26 — the panel's ceiling comes from the rendered strip bottom, not from `LightTableBands`

*A factual correction to the [code-sites table](#code-sites-a-future-implementer-will-touch) and to the attribution in [the problem statement](#the-problem--one-height-and-the-whole-roster). **No design decision changes.** The two stops, the default set, the one height model, the no-fully-collapsed constraint, the ceiling rule, the no-floor rule, the resize freeze, and everything in [What does not change](#what-does-not-change) all stand exactly as written. What changes is which symbol an implementer is told to touch — the original instruction pointed at code that nothing reads. The superseded row is preserved in place as history.*

### 16.1 `LightTableBands.streamsTop` and `.streamsHeight` are dead code

Both properties are declared on the `LightTableBands` struct in `ios/MyClick/Review/LightTable/LightTableView.swift`, and **neither is read anywhere at runtime**. No whole-band `LightTableBands` value is ever materialised for the STREAMS panel.

The only constructor of a `LightTableBands`, `bands(for:)`, has exactly **one** caller — `stripLift(for:)` — and that caller reads exactly one property, `stripCentreY`, to work out how far the filmstrip is lifted above screen centre. Everything else on the struct, `streamsTop` and `streamsHeight` included, is unreferenced. The two static shares the panel genuinely depends on, `gapBelowShare` (b1, 2 percent) and `gapAboveShare` (B1, 7 percent), are read **directly off the type** in `LightTableView.body` and never through an instance.

`LightTableView.body` says so itself, in the comment that computes `refH`:

> the Streams rack derives its band from the strip's rendered bottom + `refH` directly (see `PublishBandRackMount`), so no whole-band `LightTableBands` value is materialised here

So the original instruction — *"`streamsHeight` becomes the expanded-stop height and the small stop's ceiling"* — asks for a change to a property nothing reads. An implementer who follows it produces a diff that compiles, reads sensibly in review, and has **no effect whatsoever on the rendered panel**. That is why this correction is recorded rather than left to be discovered at the keyboard.

### 16.2 Where the real height is computed

The panel's height is computed live, in `PublishBandRackMount` (same file), from the strip's **rendered** bottom:

```
rackHeight = max(0, refH - (boxMinY + streamsTopLocal))
```

- **`refH`** — the reference full-glass height, preferring the device-true `deviceScreenSize.height` over the locally measured `geo.size.height`. This is the true glass bottom in global screen-y.
- **`boxMinY`** — this overlay's own **measured** global top, read from a `GeometryReader` probe (`probe.frame(in: .global).minY`). It is measured rather than derived precisely because the simulator and the device disagree about safe-area insets.
- **`streamsTopLocal`** — the rack top in box-local y, computed in `body` as the strip's **rendered** bottom plus `refH * LightTableBands.gapBelowShare` (the b1 gap). It is threaded into the mount as a parameter.

So the panel's top edge tracks where the filmstrip *actually drew*, and its height is whatever reaches from there to the true glass bottom. Nothing stores it; nothing caps it; there is no band constant in the path.

**This is where the ceiling comes from.** `rackHeight` as computed above **is** the expanded-stop height and **is** the small stop's ceiling. The rule in [The ceiling](#the-ceiling) is unchanged — the small stop still clamps to today's panel height and scrolls internally on overflow — only its source is now named correctly.

### 16.3 The replacement code-site rows

These rows replace the superseded `LightTableBands` row in [§13](#code-sites-a-future-implementer-will-touch).

| Site | What it holds today | What this spec asks of it |
|---|---|---|
| `ios/MyClick/Review/LightTable/LightTableView.swift` — `PublishBandRackMount` | Computes `rackHeight = max(0, refH - (boxMinY + streamsTopLocal))` from the measured overlay top and the true glass bottom, then passes it to `PublishBandRack` as `bandHeight` | **This is the ceiling.** Keep this expression as the expanded-stop height and pass it as the clamp for the small stop; the panel's own composed height becomes the value actually rendered, `min(composed, rackHeight)`. Keep the panel anchored at the glass bottom so the **top** edge is the one that moves |
| `ios/MyClick/Review/LightTable/LightTableView.swift` — `LightTableBands` | `streamsTop` and `streamsHeight`, both **declared and never read**; `bands(for:)` is called only by `stripLift(for:)`, which reads only `stripCentreY`; `gapAboveShare` / `gapBelowShare` are read as statics straight off the type | **Nothing.** Do not route the new height through these properties — changing them has no runtime effect. They are dead weight on the struct, and a separate cleanup may delete them; that cleanup is not part of this spec |
| `ios/MyClick/Review/LightTable/TeleportSimRig.swift` (~line 115) | The **second** `PublishBandRack` construction site: passes a hard-coded `bandHeight: geo.size.height * 0.33` | Feed the rig the same composed height the real mount feeds, or it stops exercising the thing under test. Its adjacent comment — that 33 percent makes the rack "split into header + two halves exactly as it does in the real Light Table" — is **itself stale**: the rack is header + lane block + note block + chip block per [The height model](#the-height-model), and there are no "two halves". Fix the comment with the code |

### 16.4 There are two `PublishBandRack` construction sites, not one

`PublishBandRack` is constructed in **two** places, and [§13](#code-sites-a-future-implementer-will-touch) named only the first:

1. **`PublishBandRackMount`** in `LightTableView.swift` — the real Light Table, height measured as above.
2. **`TeleportSimRig`** in `ios/MyClick/Review/LightTable/TeleportSimRig.swift` (~line 115) — the teleport rig, height hard-coded to `geo.size.height * 0.33`.

A change that makes the panel's height content-derived has to touch both, or the rig silently keeps rendering the old fixed-slab behaviour and stops being evidence about the shipped surface. The rig's 33 percent is a stand-in for today's band share; once the height is composed, that number no longer stands for anything.
