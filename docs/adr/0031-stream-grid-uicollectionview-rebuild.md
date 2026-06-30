# ADR 0031 — Stream grid rebuild: a UICollectionView engine fed by our own E2EE supply, continuous zoom, gap-clustering, and the column-step re-pack

*Status: ACCEPTED (founder decisions across 2026-06-30 → 2026-07-01; built behind a dev flag on `feat/stream-collectionview-grid` over `integ/stream-wave-2`, UNMERGED at the time of writing — build 1061). This records the decision to rebuild the Stream photo grid from the bespoke **eager SwiftUI** grid onto a **UICollectionView engine** (wrapped for SwiftUI via `UIViewRepresentable`), and the four model decisions that rode with it: (1) the grid is fed by **our own E2EE supply, not PhotoKit** — a load-bearing privacy boundary; (2) **continuous zoom** with **gap-based adaptive clustering** replaces the fixed time-rung buckets; (3) a **2-up crop-relax** (square at ≥3 columns, true-aspect masonry at ≤2) keyed on a new local `displayAspect`; and (4) the **column-count transition** is a `round()`/midpoint-anchored **re-pack**, after a truly continuous per-cell blend between N and N+1 columns was proven **geometrically impossible** with uniform non-overlapping square tiles. This is a view-layer + on-device-display-record change; it adds one local, server-blind field (`displayAspect`) and one local grouping model (gap clusters), so it does **not** touch [PROTOCOL.md](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) — both new artefacts are on-device-only review-UX state, the same privacy class as `displayOrder` / `seen` / `viewTime`. Relates to [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) (the Stream and Light Table), [ADR-0021](0021-smart-pocket-persistent-local-replica.md) (the persistent display-cache record `displayAspect` rides on), [ADR-0022](0022-timeline-spine-viewtime-heatmap.md) (the Spine, whose zoom ladder this supersedes), and the framework-first rule the saga spawned.*

## Table of contents

1. [Context](#1-context)
   - [1.1 The eager SwiftUI grid and why it hangs](#11-the-eager-swiftui-grid-and-why-it-hangs)
   - [1.2 The privacy boundary that rules out PhotoKit](#12-the-privacy-boundary-that-rules-out-photokit)
2. [Decision](#2-decision)
   - [2.1 Adopt the UICollectionView engine, not PhotoKit](#21-adopt-the-uicollectionview-engine-not-photokit)
   - [2.2 Our own E2EE supply feeds the engine](#22-our-own-e2ee-supply-feeds-the-engine)
   - [2.3 Continuous zoom and gap-based adaptive clustering](#23-continuous-zoom-and-gap-based-adaptive-clustering)
   - [2.4 The 2-up crop-relax and `displayAspect`](#24-the-2-up-crop-relax-and-displayaspect)
   - [2.5 The column-count transition: the impossibility, and the re-pack we accepted](#25-the-column-count-transition-the-impossibility-and-the-re-pack-we-accepted)
3. [Reuse versus replace](#3-reuse-versus-replace)
4. [Privacy posture](#4-privacy-posture)
5. [Consequences](#5-consequences)
6. [Open / deferred](#6-open--deferred)
7. [References](#7-references)

## 1. Context

### 1.1 The eager SwiftUI grid and why it hangs

The Stream's photo grid was, until this rebuild, a **bespoke, eager (non-lazy) SwiftUI** grid. Every photo in the feed was mounted at once. The eagerness was not an accident — it was added in build 1023 to fix a "photos go missing" drop bug, where a lazy container dropped cells that should have stayed mounted. Eager-mounting everything made the drop bug go away, but it traded one defect for a worse one.

At the 1-up Feed end of the zoom range, all roughly 62 large images composite **simultaneously**. That is a memory and GPU storm: every full-resolution layer is live at once, with nothing recycled. On device this **hangs and overheats the phone** — the symptom Carl reported on build 1046 device feedback. A bespoke eager grid cannot be the long-term engine for a feed that scales with how many photos a Click shares.

What we actually want is the Apple Photos feel: a grid you can pinch from a dense thumbnail wall down to a 1-up reading view, smooth and warm, that never melts the phone. That is exactly what `UICollectionView` is built for — cell recycling / virtualization (which kills the heat by keeping only on-screen cells live), prefetching, and interactive layout transitions for the zoom. This is the **framework-first** rule applied: do not hand-roll a virtualizing, prefetching, layout-transitioning grid when UIKit already ships one. (The whole saga is the canonical lesson behind that hard rule.)

### 1.2 The privacy boundary that rules out PhotoKit

There is one trap to avoid in "just use Apple's grid." The obvious Apple path for a photo grid is **PhotoKit** — `PHCachingImageManager` feeding cells from the Photos library. We **cannot** use it, and the reason is the product's whole privacy posture.

myClick's Stream photos are **E2EE blobs**. They never enter the Apple Photos library until the user deliberately **Develops** them (the explicit, out-of-boundary, irretrievable Apple Photos / iCloud step — the leak boundary the product gates on purpose). A photo sitting in the Stream is ciphertext on disk that only myClick can decrypt; PhotoKit has no asset to vend and `PHCachingImageManager`'s cache has nothing to serve. Reaching for PhotoKit here would either be a no-op (no assets exist) or, worse, would imply pushing decrypted children into the Photos library to make the cache work — exactly the leak we refuse.

So the decision splits cleanly: **adopt Apple's grid *engine*, reject Apple's photo *supply*.** The engine (UICollectionView's recycling/layout) is generic and privacy-neutral; the supply (where the pixels come from) must stay ours.

## 2. Decision

### 2.1 Adopt the UICollectionView engine, not PhotoKit

Rebuild the Stream grid on `UICollectionView`, wrapped for SwiftUI via `UIViewRepresentable`, replacing the bespoke eager SwiftUI grid. We take cell recycling/virtualization, prefetching, and interactive layout transitions from the framework. We do **not** take PhotoKit / `PHCachingImageManager` — see [§2.2](#22-our-own-e2ee-supply-feeds-the-engine). The rebuild is built behind a developer flag (`streamUseCollectionViewGrid`, Settings → Developer "Stream grid (UICollectionView)") so the old eager grid stays the default until the re-host is complete and verified, at which point the flag flips default-on and the old path is retired.

### 2.2 Our own E2EE supply feeds the engine

The cells are fed by **our own supply pipeline**, never PhotoKit: **decrypt → downsample to 1024 px → cache**. One downsampled bitmap per photo is cached; the **continuous zoom is the GPU rescaling that one cached bitmap**, not a cache-per-zoom-level. This keeps the memory footprint bounded (a thumbnail-grade bitmap per visible cell, recycled off-screen) and keeps the decrypt path entirely inside myClick's encrypted boundary — the engine sees only bitmaps we chose to hand it, decrypted on-device from blobs we were authorised to open. The full-resolution decrypt is reserved for the developed / full-screen path, not the grid.

### 2.3 Continuous zoom and gap-based adaptive clustering

Two coupled changes replace the old fixed-time-rung model wholesale.

**Continuous zoom.** The pinch no longer snaps to a fixed ladder of rungs. The grid size **rests where the fingers leave it** — a continuous scale, not a stepped one. (This supersedes the snap-to-rung ladder recorded in [ADR-0022](0022-timeline-spine-viewtime-heatmap.md); the Spine readers that consumed the old discrete granularity are preserved byte-identically — see [§2.5](#25-the-column-count-transition-the-impossibility-and-the-re-pack-we-accepted).)

**Gap-based adaptive clustering.** Grouping is now driven by the **gaps between photos in time**, not by fixed time buckets. A new `StreamGapCluster` model walks the feed in time order and breaks a cluster wherever the inter-photo gap is large relative to the local rhythm — a **rolling-median break** (tunables in `StreamClusterTuning`: `breakMultiplier`, `absoluteFloor`, `coldStartMultiplier`, `medianWindow`). The effect is that a **burst** of photos taken seconds apart collapses into **one cluster** with an honest "span · N photos" header, while sparse, spread-out photos flow as themselves. Crucially, clustering is **decoupled from zoom** — the cluster structure is a property of *when the photos were taken*, computed once from the data, not a function of how far the user has pinched. Zoom changes how big the cells are and how many columns; it does not redraw the cluster boundaries. Carl validated the model on real data ("all tests pass").

### 2.4 The 2-up crop-relax and `displayAspect`

At dense zoom levels, uniform square tiles read best (a clean thumbnail wall). At loose zoom levels, square-cropping a portrait or landscape photo throws away too much and feels wrong — you want to see the *whole* photo. So the grid **relaxes the crop** below a column threshold:

- **≥ 3 columns:** cells are **1:1 square** (cropped to fill).
- **≤ 2 columns** (the 2-up masonry case and the 1-up Feed): cells render at **true aspect** (masonry — variable height, the whole photo shown).

The threshold is **2-up** — Carl's pick. To lay out true-aspect masonry, the grid needs each photo's aspect ratio. That is computed at **first decrypt** and **persisted** in the encrypted on-device display-cache record as a new field, **`displayAspect`**. It is **server-blind** — exactly like the heart / `favourite` flag: it lives only on the device, is never synced, never sent to the relay, and is never written into a developed photo's EXIF/XMP. It is documented in the data model and **not** in PROTOCOL.md, for the same reason `displayOrder` / `seen` / `viewTime` are not. (See [data-model.md §9.4](../data-model.md) and [§4](#4-privacy-posture) below.)

### 2.5 The column-count transition: the impossibility, and the re-pack we accepted

The hard part of a continuous-zoom grid is what happens to the **number of columns** as you pinch. The ideal is the Apple Photos feel: as the grid grows, columns reduce seamlessly with no visible "snap."

The first instinct was a **truly continuous per-cell blend** between the N-column arrangement and the (N+1)-column arrangement — lerp each cell's frame from its slot in one layout to its slot in the other as the fractional column count crosses between N and N+1. **This is geometrically impossible** with uniform, non-overlapping **square** tiles, and we proved it both ways:

- **Numerically:** a fractional column count of fixed square cells cannot fill a fixed width without either overlap or overflow. Interpolating the two integer layouts produces **~75–80% cell overlap** at the midpoint — the tiles stack on top of each other.
- **On the simulator:** the built blend visibly **stacks the tiles**, confirming the math.

The root cause is simple once seen: with N columns the cell edge length is `width / N`; with N+1 it is `width / (N+1)`. There is no single square size that tiles a fixed width into a *fractional* number of non-overlapping columns. A continuous blend of the two integer packings is therefore not a valid packing at any intermediate point.

**What shipped, and what Carl accepted (build 1061, "1 = pass"):** the column count **re-packs** rather than blends. The mechanism:

- **`round(continuousColumns)`** chooses the integer column count, flipping at the **midpoint** `c = K.5` rather than at a hard floor. The midpoint flip gives **natural hysteresis** — you have to pinch meaningfully past the halfway point to change column count, so it does not flicker on a tiny wobble.
- **Row-filling justified widths** plus a **continuous `cellSize` height ramp** — so *within* a fixed column count the cells grow/shrink continuously as you pinch; only the *count* steps.
- A **focal anchor** pivots the re-pack around the **photo under the fingers**, so the step reads as a local re-pack around what you are looking at, not a jarring global snap of the whole grid.
- It is **overlap-free by construction** (every layout is a valid integer packing).

A new fractional function `continuousColumns(feedWidth:rungPosition:)` was introduced; the existing `columns(...)` becomes its `floor()` so the Spine and other discrete-granularity readers stay **byte-identical**. The clobbered legacy animation (`0.22s UIView.animate` plus `animatedColumnReflowCount` / `lastReflowColumnCount`) was deleted.

**The one route to a seamless morph — named, not built.** The only mechanism that gives a *seamless* column morph is the **Apple Photos approach**: live **scale-transform the whole grid** during the pinch (a single affine transform, which is cheap and overlap-free because it is a uniform scale, not a re-layout), and **snap the column count on finger-lift**. That is a fundamentally different mechanism from re-laying-out cells mid-gesture, and it was **not built** — Carl accepted the midpoint-snap re-pack, so the scale-transform-then-snap morph is recorded here as the known upgrade path should he revisit it.

## 3. Reuse versus replace

**Reused (the model layer is sound):** `StreamViewModel`'s model logic — the selection set, peek / focus state, the `zoomScale → rung` mapping, clusters / bucketing, ViewTime, and the heart — is **reusable as-is**. The rebuild is a view-layer swap, not a model rewrite.

**Replaced (the view layer):** the eager grid view layer — `ClusterBlock`, `BigPhotoRow`, and the `StreamLayoutEstimate` render path — is replaced by the UICollectionView engine plus our supply pipeline. The peek / Focus gate and the select / drag interactions were re-hosted onto the new engine (build 1060).

## 4. Privacy posture

This rebuild adds **no server-visible data class and no protocol delta.** The two new artefacts are both on-device-only review-UX state:

- **`displayAspect`** — a per-photo aspect ratio, computed at first decrypt, persisted in the encrypted on-device `DisplayCacheRecord`. Server-blind by construction: never synced, never relayed, never written into a developed photo's EXIF/XMP, and **crypto-shredded with its record** on revocation / TTL expiry — identical lifecycle and privacy class to `viewTime` ([ADR-0022](0022-timeline-spine-viewtime-heatmap.md)) and `seen`. It exists only so the grid can lay out true-aspect masonry without re-reading the (possibly evicted) blob.
- **The gap-cluster grouping** (`StreamGapCluster`) — a derived, in-memory grouping of the local feed by capture-time gaps. It is computed from timestamps the device already holds; it persists nothing new beyond the cluster structure the UI needs, crosses no wire, and is a pure local projection.

Neither is a cryptographic construct nor a server-visible data flow, so — consistent with `displayOrder` / `seen` / `viewTime` — both are documented in [data-model.md](../data-model.md) and **PROTOCOL.md is unchanged**. The decrypt-downsample-cache supply pipeline ([§2.2](#22-our-own-e2ee-supply-feeds-the-engine)) keeps the engine on the *inside* of the encrypted boundary; the **Develop** step remains the only path out to Apple Photos, untouched by this rebuild.

## 5. Consequences

- **The heat / hang is gone.** Cell recycling means only on-screen cells composite, so the 1-up "62 large images at once" storm cannot occur. Device-confirmed "much better and super smooth," heat / hang gone (build 1053+).
- **A new on-device field (`displayAspect`)** rides on the existing display-cache record — a small data-model addition, same lifecycle as `viewTime`.
- **A new local grouping model (`StreamGapCluster`)** replaces fixed time-rung bucketing; bursts collapse to one section, sparse photos flow, decoupled from zoom.
- **Column transitions step, they do not morph** — a midpoint-anchored re-pack with a focal pivot, accepted by Carl in place of the (impossible) per-cell blend. The seamless scale-transform morph is a documented, unbuilt upgrade path.
- **Framework-first is now a hard rule.** This saga is its origin: do not hand-roll a virtualizing grid when UIKit ships one — but keep the *supply* ours when the framework's default supply (PhotoKit) would breach the privacy boundary.
- **The work is unmerged behind a flag.** Until the remaining re-host items (Spine + ViewTime heatmap, matrix backdrop, heart parity) land and the flag flips default-on, the old eager grid remains the shipping path.

## 6. Open / deferred

Carried at build 1061; these are the items between "accepted and proven" and "default-on":

- **Re-host the Spine + ViewTime heatmap** onto the new engine. The Spine fix folds the audit's eager-per-photo-rects into a single `Canvas`; the height estimate still assumes a square grid and must learn the masonry zone.
- **Matrix backdrop** behind peek (dark glyphs on the frosted-glass `Material` peek surface) and behind full-screen (light glyphs, as in the grid).
- **Verify heart + matrix parity** across the re-hosted surfaces.
- **Flip `streamUseCollectionViewGrid` default-on**, retire the old eager grid, remove the toggle, fix the stale caption.
- **Promote** `integ/stream-wave-2` + `feat/stream-collectionview-grid` → `staging` → `main`.
- **Deferred nits:** `warmEntireFeed` O(N²) invalidation storm; the FloatingToolPill countdown ring → one `withAnimation`; the `displayAspects` fingerprint recomputed map-wide per publish.
- **The seamless column morph** (Apple-Photos scale-transform-then-snap-on-lift) remains unbuilt — only revisited if Carl wants the morph over the accepted midpoint-snap.

## 7. References

- `ios/MyClick/StreamingUI/Stream/StreamGapCluster.swift` — the gap-based adaptive clustering model (`StreamClusterTuning`: `breakMultiplier` / `absoluteFloor` / `coldStartMultiplier` / `medianWindow`).
- `StreamDisplayCacheStore.swift` — the `DisplayCacheRecord` that gains `displayAspect`.
- `feat/stream-collectionview-grid` over `integ/stream-wave-2`, commit `5b9e3c7a` (build 1061, pushed, UNMERGED) — the column-step re-pack; `continuousColumns(feedWidth:rungPosition:)` and `columns(...) = floor(continuousColumns)`.
- [data-model.md §9.4](../data-model.md) — `displayAspect` and the gap-cluster grouping model.
- [ADR-0022 — Timeline Spine: ViewTime attention heatmap + scrub-to-scroll](0022-timeline-spine-viewtime-heatmap.md) — the snap-to-rung zoom ladder this supersedes with continuous zoom; the display-cache record `displayAspect` shares with `viewTime`.
- [ADR-0021 — Smart pocket: persistent local replica](0021-smart-pocket-persistent-local-replica.md) — the persistent `DisplayCacheRecord` `displayAspect` rides on.
- [ADR-0016 — Streaming relay distribution and Light Table publish](0016-streaming-relay-distribution-and-light-table-publish.md) — the Stream and its surfaces; Develop as the out-of-boundary leak step.
- `docs/diagrams/stream-grid-architecture.html` — the current-vs-proposed grid architecture diagram (Library slug `docs-diagrams-stream-grid-architecture-html`).
- [PROTOCOL.md](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) — unchanged by this ADR (`displayAspect` and gap clusters are local-only review state, not part of the protocol).
