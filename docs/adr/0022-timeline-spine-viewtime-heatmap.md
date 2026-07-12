# ADR 0022 — Timeline Spine: ViewTime attention heatmap + scrub-to-scroll

*Status: ACCEPTED (founder-approved 2026-06-29; proposed 2026-06-28). This records the agreed design for the Timeline Spine — the vertical scrubber down the left edge of the Stream — built across slices A–D and merged to staging via [PR #518](https://github.com/carlheinmostert/myClick/pull/518) (issue #508). It redefines the Spine from an inert binary seen/unseen strip with a dead drag handle into two real things at once: a **ViewTime attention heatmap** (where did my attention go?) and a **true scrollbar** (drag the thumb, the feed scrolls). The attention data it draws on — ViewTime — is behavioural data and is therefore **on-device only, server-invisible by construction**, the same posture as the existing seen-map; it never syncs and never enters a developed photo's metadata, so it does not touch [PROTOCOL.md](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md). Relates to [ADR-0021](0021-smart-pocket-persistent-local-replica.md) (the smart pocket / persistent display-cache record this field rides on), [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) (the Stream and Light Table), and [ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md) (on-device store lanes).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 Orientation](#21-orientation)
   - [2.2 Heatmap is ViewTime, not seen/unseen](#22-heatmap-is-viewtime-not-seenunseen)
   - [2.3 Relative scaling](#23-relative-scaling)
   - [2.4 Zoomed-out buckets average their ViewTime](#24-zoomed-out-buckets-average-their-viewtime)
   - [2.5 The handle is a true scrollbar thumb](#25-the-handle-is-a-true-scrollbar-thumb)
   - [2.6 ViewTime: definition and accrual](#26-viewtime-definition-and-accrual)
3. [Privacy posture](#3-privacy-posture)
4. [Storage](#4-storage)
5. [Implementation mapping (reuse vs new)](#5-implementation-mapping-reuse-vs-new)
6. [Consequences](#6-consequences)
7. [Open / deferred](#7-open--deferred)
   - [Implemented (build 1017)](#implemented-build-1017)
8. [References](#8-references)

## 1. Context

The Timeline Spine is the roughly 46pt vertical scrubber running down the **left edge** of the Stream UI. It lives in `ios/MyClick/StreamingUI/Stream/TimelineSpine.swift` and is mounted at `StreamView.swift:40`.

As it stands today it does two things, and neither of them works the way a scrubber should:

- It renders a per-photo heatmap, but the heatmap is driven by a **binary seen/unseen flag** — unseen photos render bright. So the strip tells you which photos you have not opened yet, and nothing else. It is a checklist, not an attention map.
- It draws a draggable handle, but the drag is **unwired**. Dragging the handle updates a `scrollFraction` value, but nothing reads `scrollFraction` to move the feed — there is no `ScrollViewReader` and no `scrollTo` anywhere in the path. So the handle moves under your finger and the feed sits still. It is a dead wire.

The net effect is a control that neither scrolls nor shows where your attention went. This ADR redefines it per the founder's spec so that it does both.

## 2. Decision

The locked design has six parts.

### 2.1 Orientation

Top of the Spine is **Now** (the newest photo). Bottom is the **oldest**. Time runs downward into the past, matching the way the feed itself reads.

### 2.2 Heatmap is ViewTime, not seen/unseen

The heatmap stops being a binary seen/unseen strip and becomes a **ViewTime map** — a picture of where your attention actually went.

It uses a single hue: **blue**. A photo you have never looked at is **black**. The more you have viewed a photo, the **brighter blue** it glows. Because the Stream UI is dark, the unseen photos recede into the background and the viewed ones light up — attention literally glows on the strip, and the never-seen stretches fall away. It answers "where did my attention go?" at a glance.

### 2.3 Relative scaling

The colour scale is **relative to the user's own stream**, not absolute. The single most-viewed photo in *your* stream maps to **full blue**, and every other photo is scaled against it. There is no global "5 seconds = this shade" constant; the brightest thing on your strip is always your own most-looked-at photo, whatever the absolute number happens to be.

### 2.4 Zoomed-out buckets average their ViewTime

When the Stream is zoomed out far enough that several photos collapse onto a single timeline row, that row projects **one combined mark**, and that mark is the **average ViewTime** of the photos it covers — one ViewTime shadow for the bucket. Averaging (not summing, not max) keeps the relative scale honest as you zoom: a row of mostly-unseen photos with one heavily-viewed one reads as a dim row, not a bright one.

### 2.5 The handle is a true scrollbar thumb

The handle becomes a real scrollbar thumb, with two properties:

- **Its height is proportional.** The thumb's height is `(visible window / total span)` at the current zoom level — exactly like a native scrollbar. Zoom in (the visible window is a small slice of the span) and the thumb is short; zoom out (you can see most of the span at once) and the thumb is tall. Its height tells you how much of the timeline you are currently looking at.
- **Dragging it scrolls the feed.** This is the dead-wire fix. The feed gets wrapped in a `ScrollViewReader`, and the drag drives `scrollTo` so the feed actually moves as you drag the thumb.

The existing feed-to-handle position tracking stays — when you scroll the feed by hand, the thumb still follows. The one addition is a **guard** so that an active drag and the auto-tracking do not fight each other: while the user is dragging the thumb, the feed-driven update to the thumb position is suppressed, and vice versa.

### 2.6 ViewTime: definition and accrual

**ViewTime** is a per-photo duration measured in **seconds** (a `Double`).

It accrues under three conditions, all of which must hold at once:

- the Stream is **on-screen**, and
- the app is **active** (foregrounded), and
- the device is **unlocked**.

The moment any of those stops being true — the app backgrounds, the device locks, or the user leaves the Stream — accrual **pauses instantly**. There is no trickle of ViewTime while the phone is in a pocket or the user is somewhere else in the app.

Each real second of eligible time is **split across the photos on screen by their share of screen area**. A photo filling the whole screen earns the full second (1.0/sec). One of seven photos tiled on screen earns roughly a seventh of a second. A photo that is only half scrolled into view earns by its **visible area**. The consequence is intuitive: a smaller photo has to stay open longer to accumulate the same ViewTime as a large one, so ViewTime tracks how much of your attention a photo genuinely held, not merely whether it crossed the screen.

Implementation is a **gated, low-frequency sampler**. Seconds-granularity does not need a high tick rate — roughly **1 Hz is ample**. On each tick (only while the three gating conditions hold), the sampler measures each on-screen photo's visible area share and accrues that fraction of the elapsed interval into an in-memory accumulator, flushing to the on-device store **periodically** rather than on every tick.

## 3. Privacy posture

This part is load-bearing — privacy is the product.

ViewTime is **behavioural / attention data**: it describes how a specific person looked at specific photos. That makes it exactly the kind of data we promise never to leak. So:

- It is **on-device only**, server-invisible **by construction** — the same posture as the existing on-device seen-map, which [PROTOCOL.md](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) already treats as local review state and **not** part of the protocol.
- It is **never synced to the server**. There is no upload path, no RPC, no aggregate.
- It is **never written into a developed photo's EXIF/XMP**. Baking a viewer's attention data into a photo would push the user's viewing habits straight into Apple Photos and iCloud — precisely the leak we refuse. The provenance stamp ([ADR-0014](0014-unified-photo-provenance.md)) stays identity-free and ViewTime-free.

Because ViewTime never crosses the device boundary and never enters the cryptographic or data-flow contract, this ADR **does not touch PROTOCOL.md**. There is no protocol delta to land. (Contrast the smart-pocket work in ADR-0021, which *does* change what is stored and shared and therefore owes a PROTOCOL delta — ViewTime is the opposite: a purely local, never-shared signal.)

## 4. Storage

ViewTime is persisted as a new per-photo field, `viewTime: Double` (seconds), on the **on-device display-cache record** — the same `DisplayCacheRecord` that the smart-pocket persistence work ([ADR-0021](0021-smart-pocket-persistent-local-replica.md)) extends. It is on-device only and shares that record's lifecycle: it is crypto-shredded with the record when the photo is revoked or evicted.

The data-model doc's on-device-store section should note the new `viewTime` field. The parent will handle the `data-model.md` update when this is implemented; this ADR records the decision so the data-model change has a documented origin.

## 5. Implementation mapping (reuse vs new)

**Reused, unchanged:**

- the `TimelineSpine` view structure;
- the `scrollFraction` binding (now actually read);
- the per-photo display-cache record (gains one field).

**New:**

1. **The ViewTime engine** — a gated, low-frequency, area-weighted sampler that accrues seconds per photo by visible-area share while the Stream is on-screen, active, and unlocked.
2. **The `viewTime` per-photo field** on the display-cache record.
3. **The black-to-blue relative colour ramp** plus **average-per-bucket aggregation** for zoomed-out rows.
4. **The `ScrollViewReader` scroll wire** plus the **viewport-proportional thumb** — the dead-wire fix that makes the handle actually scroll, with the drag-vs-auto-track guard.

## 6. Consequences

- A **new on-device subsystem** (the sampler) with a **battery consideration**. Mitigated by the ~1 Hz gating and the hard pause on background / lock / leaving the Stream — the sampler is idle whenever the user is not actively looking at the Stream.
- A **new per-photo on-device field** (`viewTime`), a small data-model addition on an existing record.
- The Spine becomes **genuinely useful** — a scrubber you can drag to move the feed and an attention map that shows where you spent your looking — instead of an inert seen/unseen indicator with a handle that does nothing.

## 7. Open / deferred

These were the implementation-time tunables left to settle when the work was built. They are now settled — see [Implemented (build 1017)](#implemented-build-1017) below.

- **Sampler cadence** (default ~1 Hz) and the **in-memory-to-disk flush cadence**.
- **Visual treatment** of the rectangle / thumb, and the **colour-ramp gamma** for the black-to-blue scale — to be tuned on-device, where the dark UI and the real photo set decide what reads well.

### Implemented (build 1017)

Slices A–D plus a follow-up live-refresh wave (branch `feat/stream-viewtime-live-and-refresh`) shipped. The concrete settled facts, all touching only `ios/MyClick/StreamingUI/Stream` + tests (no migration, RPC, edge function, or PROTOCOL change). Cross-references [data-model.md §9.3](../data-model.md#93-viewtime-the-spines-richer-heatmap-quantity-adr-0022).

- **Repaint cadence (live).** The heatmap and the new per-photo label repaint **live, every ~1 s** — `ViewTimeSampler.defaultTickInterval = 1.0s`, with `onTick -> refreshViewTimes` on every accruing tick, in-memory only. This settles the earlier ~10s-lag question in favour of live repaint. Disk persistence stays **decoupled at ~10 s** (`defaultFlushEvery = 10` ticks). The two cadences are deliberately separate — 1 Hz for feel, ~10 s for battery — and a post-flush `onTick` avoids a transient double-count.
- **Per-photo live ViewTime label (production).** A production feature in **all builds**: every feed photo shows its accumulated ViewTime beside the source-Click label, formatted `String(format: "%.1fs", …)` (e.g. "12.4s"), monospaced digits. It reads persisted seconds plus the live accumulator — the same number the Spine uses.
- **Continuous zoom ladder.** The old four fixed steps are replaced by a **continuous pinch scale that snaps to a friendly-unit ladder**: `BucketLadder.rungs` = Feed (per-photo), 1m, 2m, 5m, 10m, 15m, 30m, 1h, 2h, 6h, 12h, 1d, 1wk — 13 rungs, seconds `[0, 60, 120, 300, 600, 900, 1800, 3600, 7200, 21600, 43200, 86400, 604800]`. The continuous scale runs `minScale 1.0` (Feed) to `maxScale 4096` (2^12 — roughly one doubling per rung).
- **ViewTime ↔ zoom coherence.** The heatmap re-buckets and re-normalises live as you pinch (`spineMarks` / `spinePeak` / `bucketAverage` read the continuous granularity). A zoomed-out bucket's dwell **splits evenly across its member photos** — each gets `blockShare / N` — and at Feed level (N = 1) a single photo keeps full per-photo credit. This also closed the old "no glow when zoomed out" gap.
- **Wrapped bucket grid.** A zoomed-out time-bucket flows its photos into a downward adaptive grid (`LazyVGrid`, ~76pt cells) so none run off-screen. The bucket's spine mark height is proportional to the **rendered block height** — a 14-photo / 4-row bucket reads ~3.5x a 1-photo mark, *not* 14x — so marks stay aligned with their blocks.
- **Heatmap colour (the §7 tunable, settled on-device).** Gamma **0.7**; black-to-blue stops `r = 0.05*shaped`, `g = 0.35*shaped`, `b = 0.30 + 0.70*shaped` (intensity 0 = pure black; intensity 1 = luminous blue). The glow shadow appears only above 0.4 of peak. Inbound-only — the outbound strip keeps its monochrome soonest-to-expire treatment.
- **Dev-only reset.** A double-tap on the spine thumb zeroes all ViewTime (memory + disk). It is compiled in under `#if DEBUG` only, so it is absent from production / TestFlight builds.

**2026-07-12 — ViewTime accrual now applies area-weighted at ALL zoom levels** (the zoomed grid earns per-bucket area-weighted ViewTime), reverting an interim 1-up-only cap. Implemented on `feat/rats-and-mice`.

## 8. References

- `ios/MyClick/StreamingUI/Stream/TimelineSpine.swift` — the Spine view (binary heatmap + dead drag handle today).
- `ios/MyClick/StreamingUI/Stream/StreamView.swift:40` — where the Spine is mounted.
- [ADR-0021 — Smart pocket: persistent local replica](0021-smart-pocket-persistent-local-replica.md) — the persistent display-cache record `viewTime` rides on.
- [ADR-0016 — Streaming relay distribution and Light Table publish](0016-streaming-relay-distribution-and-light-table-publish.md) — the Stream and its surfaces.
- [ADR-0006 — On-device encrypted store lanes and persistence](0006-on-device-encrypted-store-lanes-and-persistence.md) — the on-device store lanes.
- [ADR-0014 — Unified photo provenance](0014-unified-photo-provenance.md) — the identity-free stamp ViewTime is deliberately kept out of.
- [PROTOCOL.md](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) — unchanged by this ADR (ViewTime is local-only review state, not part of the protocol).
