# ADR 0032 — An eager, offline-first, single-source-of-truth client Click store

*Status: Proposed (2026-07-01, drafted for Carl's review). Replaces the current lazy, per-surface Click loading (`ClicksListModel`, the viewfinder live union, the Light Table publish resolver, the ring-nav resolver, the `ClickNameCache`) with one client store that is eagerly loaded at session restore, persisted encrypted-at-rest on device, and kept current through Supabase realtime subscriptions plus a foreground-event reconcile — never a polling timer. Adds tombstones for left Clicks so historical photos whose frozen `contributingClickIDs` reference a Click the user has since left still resolve to a name. No new persisted artifact class, no new key material, no `PROTOCOL.md` change — a client-architecture change only. Triggered by the F9b regression on device (build 1113 instrumented debug), but framed as the architecture decision it points to, not as a bug fix.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 One eager, offline-first Click store, the single source of truth](#21-one-eager-offline-first-click-store-the-single-source-of-truth)
   - [2.2 On-device update policy — realtime and event-driven, not timer-polling](#22-on-device-update-policy--realtime-and-event-driven-not-timer-polling)
   - [2.3 Tombstones for left Clicks (historical photo resolution)](#23-tombstones-for-left-clicks-historical-photo-resolution)
   - [2.4 Cold-start and first-launch behaviour](#24-cold-start-and-first-launch-behaviour)
   - [2.5 What does not change — no-op on the crypto and data-flow contract](#25-what-does-not-change--no-op-on-the-crypto-and-data-flow-contract)
3. [Consequences](#3-consequences)
4. [Affected artifacts](#4-affected-artifacts)
5. [Relates to](#5-relates-to)
6. [Open design questions for Carl](#6-open-design-questions-for-carl)

## 1. Context

The Click is the core domain primitive of myClick (CLAUDE.md, founding brief §3): a private circle of people who consent to recognise each other's children at specified premises. An account is a member of one or many Clicks; every Click-dependent surface — the Hub list, the viewfinder chip and live recognition union, the Light Table publish context, the ring-nav shell, the provenance report — needs to resolve a Click id to its decrypted name and its role/roster state.

Today the app loads Clicks **lazily, per surface**. `ClicksListModel` loads the account's current memberships for the Hub list; `ViewfinderModel` recomputes the live recognition union from current memberships filtered by active premises; `LightTablePublishContext` and `RingNavShell` each carry a `liveClickName` closure that resolves a Click id through `ClickNameCache`; the `ClickNameCache` itself only loads the account's **current** membership via `api.listMyClicks()`. Five surfaces, five piecemeal loaders, one shared cache that knows only about current memberships.

This factoring has two structural defects that surfaced as real bugs:

- **The cache only knows current membership.** A photo's frozen `contributingClickIDs` (set at capture per [ADR-0014](0014-unified-photo-provenance.md)) can reference a Click the user has since left or that has since been removed. That Click id is not in the account's current membership, so `ClickNameCache` returns nil and the chip falls back to a raw 8-char UUID prefix. The Hub shows all current-membership Clicks correctly; historical photos referencing left Clicks do not resolve.
- **Five surfaces, five loaders, one truth.** Each surface independently fetches and resolves, so the surfaces disagree at the margins (a Click renamed server-side mid-session appears under its old name on one surface and its new name on another until each re-fetches), and the resolver closures are duplicated wherever a Click id meets a label.

During the Light Table layout wave device verify (2026-07-01), **F9b regressed on device** despite passing in the simulator. The instrumented debug build (build 1113) narrowed the leading root cause to the cache defect above (debug hypothesis H3): a photo in the Light Table referenced a Click the user had left, the cache returned nil for that id, and the chip fell back to the raw UUID prefix. The sibling fallback at `SupabaseStreamRelayApiClient.swift:183` (raw-prefix when a name is missing) is the same class of defect surfacing in a second place. F9b's immediate fix is a bug fix; the architecture it points at is the subject of this ADR.

Carl's stated direction (2026-07-01): Clicks are the core domain primitive; the app should hold **one offline-first eager store of the full Click dataset**, with server changes resolving into the store, rather than lazy per-surface loading. Reliability is worth more than the ~0.5s warm-launch cost of loading the store once. And explicitly: **"we can't just pull everything on a timer"** — the update mechanism must be push and event-driven, not a fixed-interval poll.

## 2. Decision

### 2.1 One eager, offline-first Click store, the single source of truth

**One client store, the `ClickStore`, is the single source of truth for Click data on the device.** It is loaded eagerly at session restore and holds the **full** set of Clicks the account is a member of — decrypted names, roles (`is_biometrically_enrolled`, `can_capture`, `is_admin`), premises, roster states, and group-key state. Any Click id the app encounters can be resolved to its name **synchronously**, because the store is already warm.

- **All surfaces read from the store only.** No per-surface `ClicksListModel.load()`, no viewfinder-only live union, no Light Table / ring-nav resolver closures that bypass the store, no `ClickNameCache`. The Hub list, the viewfinder recognition union, the Light Table publish context, the ring-nav shell, and the provenance report all read from `ClickStore`.
- **The store is persisted encrypted-at-rest on device.** It uses the same Enclave-key protection `ClicksListModel` uses today for decrypted names — **no new key material, no new persisted artifact class**. Warm launch reads the persisted store from disk and decrypts names in parallel; cold-first-launch (no persisted store) fetches from the server. The store is a client-side cache, not a new sealed artifact.
- **The store is the resolution path for frozen Click ids.** A photo's `contributingClickIDs` ([ADR-0014](0014-unified-photo-provenance.md)) resolves through the store, including ids for Clicks the user has since left — via the tombstone mechanism in §2.3, not via a fallback to a raw UUID prefix. The `SupabaseStreamRelayApiClient.swift:183` raw-prefix fallback is removed; the store either resolves a name or — for an id the store genuinely has no record of — fails loud (a clearly marked "unknown Click" state), never a silent raw-prefix chip.

### 2.2 On-device update policy — realtime and event-driven, not timer-polling

The store is kept current by **push, plus event-triggered reconcile** — never by a polling timer. Carl's explicit constraint: "we can't just pull everything on a timer." This is the no-silent-fallbacks / fail-loud discipline applied to cache consistency: a stale cache is not papered over by a background refresh loop, it is corrected by an explicit event.

- **Supabase realtime subscriptions on the Click membership tables** (whatever `list_my_clicks` reads from). Server-side changes — membership add or remove, role change, Click rename, premises change, roster change, group-key rotation — push a row-level change event to the client, which applies the change to the store. This is the primary update path while the app is foregrounded and connected.
- **Reconcile-on-foreground as a backstop.** On app foreground / scene-active, the store does **one** reconcile fetch (a single `list_my_clicks` round-trip, not a timer) to catch any changes missed while backgrounded — realtime subscriptions disconnect when the app is backgrounded, so a foreground event is the natural moment to reconcile. This is **event-driven** (the foreground event), not timer-driven.
- **Reconcile on group-key rotation specifically.** A membership change rotates the group key (Signal-style ratchet per CLAUDE.md). When the store receives the rotation notification (via the realtime event for the membership change, or the foreground reconcile), it re-decrypts the names that changed under the new key. Names are never served stale-under-old-key.
- **NO polling timer.** The store does **not** poll on a fixed interval. Updates are push (Supabase realtime) + event-triggered reconcile (foreground, group-key rotation). This is stated explicitly so a future "let's just add a 30-second refresh" does not creep back in: a timer is the wrong shape — it refreshes when nothing changed and misses changes when it is between ticks, and it hides stale-state behind a steady drip instead of correcting it on a real event.
- **Offline / realtime disconnect behaviour.** When realtime is disconnected (network loss, background), the store serves the last-known state — **offline-first**. Surfaces show a stale indicator if appropriate (see §6). On reconnect or foreground, the realtime subscription re-establishes and the foreground reconcile runs, bringing the store back to current. The store never blocks the UI on a network round-trip; it serves what it has and reconciles in the background.

### 2.3 Tombstones for left Clicks (historical photo resolution)

A photo's frozen `contributingClickIDs` ([ADR-0014](0014-unified-photo-provenance.md)) can reference a Click the user has since left or that has since been removed. The store must still resolve that id to a name, or historical photos lose their chip and the provenance report loses its Click label. The store therefore keeps a **tombstone** for left Clicks: the Click id and its last-known decrypted name, retained past the membership's end.

- **Tombstones are retained only for Clicks referenced by photos the user still holds.** A Click the user left and that no remaining photo references is not tombstoned — its name is dropped from the store at membership end. Tombstone retention is driven by **actual photo holdings**, not an indefinite or time-windowed keep, so the store does not accumulate names for Clicks the user has no remaining evidence of.
- **Tombstone retention is tied to [ADR-0008](0008-pocket-metadata-per-item-sidecars.md)'s per-item sidecar journal.** The pocket sidecar already records each photo's frozen `contributingClickIDs` (per ADR-0014). The store derives "which Clicks are still referenced" by enumerating the sidecars; when the last photo referencing a tombstoned Click is deleted or developed-out (switch-off commit per ADR-0006 / ADR-0008), the tombstone is crypto-shredded. This keeps tombstone retention bounded by the same per-item lifecycle the pocket already governs, with no new retention clock.
- **Tombstones hold the name only, no live state.** A tombstone is not a shadow Click: it carries the id and the last-known name, not roles, roster, premises, or group-key state. A left Click is not a Click the user can act on; its tombstone exists solely so historical photos still resolve to a human-readable label. The provenance report annotates a tombstoned Click as "left" honestly, rather than presenting it as a live membership.
- **This is the design decision that fixes F9b's root cause (H3) properly.** The F9b regression was a left-Click name failing to resolve in the Light Table chip. The tombstone mechanism means the store resolves it from retained last-known name, driven by the pocket sidecar's record that the photo still references it — not by a fallback to a raw UUID prefix.

### 2.4 Cold-start and first-launch behaviour

- **First-ever launch (no persisted store).** The store fetches from the server. Click-dependent UI is gated on a store-ready signal with a brief loading state — **not** a blank screen that looks broken, and **not** a UI that pretends to have Click data it does not yet have. The gate is short on a warm connection; the loading state is the honest "loading your Clicks" affordance.
- **Cold-start with a persisted store (warm launch).** The store reads its encrypted-at-rest file from disk, decrypts names **in parallel**, and serves warm. The ~0.5s launch cost Carl accepted is this path: read ciphertext, parallel decrypt, serve. Surfaces that can render without Click names (the camera surface, the filmstrip) render immediately; surfaces that need names (the Hub, the Light Table chip, the provenance report) wait on the store-ready signal, which is the same gate as first-launch.
- **Offline cold-start.** The store serves the persisted ciphertext-decrypted state from the last successful reconcile. Surfaces show last-known state and a stale indicator if realtime cannot connect. The user can still browse, review, and develop photos against the last-known Click context; the store reconciles on reconnect/foreground.
- **Decrypt cost on the device floor needs benchmarking.** A 200-Click school account is the upper bound we should measure: 200 decrypted names (and the accompanying role/roster/premises state) on an **iPhone 12 (A14)**, cold-start, parallel decrypt. This ADR calls out that this needs a measured number before the store ships, with **parallel decrypt + store-ready gating** as the mitigation regardless of the number — the gate is what keeps the cold-start cost off the user's experience even if the decrypt is slower than expected on the A14 floor.

### 2.5 What does not change — no-op on the crypto and data-flow contract

**This is a client-architecture change. It is recorded explicitly as a no-op on the cryptographic and data-flow contract.**

- **Click names remain E2EE.** The same Enclave keys, the same wrapping, the same escrow posture as today. The store holds names **decrypted in-memory** and **encrypted-at-rest on device** — the same protection model `ClicksListModel` uses today for its decrypted names, just eagerly and once instead of lazily and per-surface. No new key material is introduced.
- **No new persisted artifact class.** The store is a **client-side cache**, not a new sealed artifact in the sense of ADR-0007 or ADR-0008. The encrypted-at-rest file is the cache's own persistence, under the existing device store key, `NSFileProtectionComplete`, excluded from backup — the same posture as the on-device encrypted store lanes ([ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md)). It is not a new artifact the protocol has to describe.
- **`PROTOCOL.md` is unchanged.** No new server data-flow, no new RPC, no new sealed artifact, no new key. The server already serves `list_my_clicks`; the realtime subscription reads the same tables the RPC reads; the tombstone is a client-side retention decision over data the client already held. The protocol describes the data-flow contract; this ADR changes how the client holds and refreshes its copy, not the contract itself.
- **The "what we store" page is unchanged.** We already store Click memberships and decrypted names on device (the current `ClicksListModel` does). This ADR changes how the client organises that storage — eagerly, once, in one store — not what is stored. No new line on the public posture page.
- **Per CLAUDE.md "Protocol spec first, code second" — this ADR lands before implementation.** Status is **Proposed**; Carl marks it Accepted after review, and implementation follows. No `ClickStore.swift` is written before this ADR is accepted.

## 3. Consequences

- **(+)** F9b's tombstone gap is fixed properly: left-Click names resolve for historical photos, driven by the pocket sidecar's record of which photos reference which Clicks, not by a raw-UUID-prefix fallback.
- **(+)** All Click-dependent surfaces get synchronous name resolution from a single consistent view. A Click renamed server-side mid-session is updated once in the store via realtime, and every surface reads the new name on its next read — no per-surface re-fetch, no inter-surface disagreement.
- **(+)** The `ClickNameCache`, `ClicksListModel`'s independent load path, the viewfinder live-union-only resolver, the Light Table and ring-nav `liveClickName` closures, and the `SupabaseStreamRelayApiClient.swift:183` raw-prefix fallback all become obsolete and are deleted in the implementation refactor — five piecemeal loaders collapse into one store.
- **(+)** Offline-first: the app is usable on cold-start with no network, against the last-known Click context, instead of degenerating to blank chips or raw UUIDs when a per-surface lazy load fails.
- **(−)** ~0.5s warm-launch cost to read and decrypt the persisted store, accepted by Carl. Cold-first-launch plus a 200-Click decrypt on the A14 device floor needs benchmarking before ship; parallel decrypt + store-ready gating is the mitigation.
- **(−)** Realtime subscription plumbing plus foreground-reconcile is new client complexity: subscription lifecycle, reconnect, the reconcile fetch, the group-key rotation re-decrypt path. Worth it for the consistency and the no-timer discipline, but it is real new code in `ClickStore+Realtime.swift`.

## 4. Affected artifacts

**New (implementation, after this ADR is accepted):**

- `ClickStore.swift` — the store: the in-memory Click dataset, the synchronous id-to-name resolution, the read API every surface binds to.
- `ClickStore+Realtime.swift` — the Supabase realtime subscription on the Click membership tables, the foreground-event reconcile fetch, the group-key-rotation re-decrypt path, the offline / reconnect / stale-indicator logic.
- `ClickStore+Persistence.swift` — the encrypted-at-rest persist/load (under the existing device store key), the parallel-decrypt warm-launch path, the store-ready gate.
- `ClickTombstone.swift` — left-Click name retention, driven by ADR-0008's per-item sidecar journal for "which photos reference which Clicks"; crypto-shred when the last referencing photo is deleted or developed-out.

**Replaced / obsoleted (deleted in the implementation refactor):**

- `ClickNameCache.swift` — superseded by the store.
- `ClicksListModel`'s independent load path — reads from the store instead of fetching directly.
- `ViewfinderModel`'s live-union-only resolver — computes the union from the store, not from a per-surface fetch.
- `LightTablePublishContext.liveClickName` closure — resolves through the store.
- `RingNavShell.liveClickName` closure — resolves through the store.
- `SupabaseStreamRelayApiClient.swift:183` raw-prefix fallback — sibling bug flagged in the F9b debug; removed in favour of store resolution or a fail-loud "unknown Click" state.

**Unchanged:**

- No `PROTOCOL.md` change, no `data-model.md` change, no ADR-0014 change. The frozen `contributingClickIDs` field stays exactly as specified; the store just resolves it — including for left Clicks, via tombstones — instead of the current cache that only knows current membership.

## 5. Relates to

- **[ADR-0008](0008-pocket-metadata-per-item-sidecars.md)** — the per-item sealed-sidecar journal that records each photo's frozen `contributingClickIDs`; this ADR's tombstone retention is driven by enumerating those sidecars, so tombstone lifetime is bounded by actual photo holdings, not an indefinite keep.
- **[ADR-0014](0014-unified-photo-provenance.md)** — the identity-free provenance stamp and its frozen `contributingClickIDs` field; this ADR's store is the resolution path for those ids, including ids for Clicks the user has since left (via tombstones). The stamp itself is unchanged.
- **[ADR-0007](0007-encrypted-face-crop-sidecar.md)** — the Enclave-key per-file protection model the store reuses for its encrypted-at-rest persistence; no new key material.
- **[ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md)** — the on-device encrypted store lanes and `NSFileProtectionComplete` + excluded-from-backup posture the store's persistence file adopts; the store is a client cache alongside the lanes, not a new lane.
- **CLAUDE.md** — Click as the universal domain primitive; "no silent fallbacks / fail-closed"; "Protocol spec first, code second" (this ADR lands before implementation); the Signal-style group ratchet whose rotations the store re-decrypts under.

## 6. Open design questions for Carl

Two points this ADR leaves open for Carl to decide at acceptance:

1. **Tombstone retention beyond the pocket.** §2.3 ties tombstone retention to ADR-0008's pocket sidecar — i.e. tombstones live as long as the user holds a *pocket* photo referencing the Click. Once a photo is switch-off-committed to Apple Photos, the pocket sidecar is crypto-shredded, so the tombstone would be too — and a developed photo in Apple Photos that the user later re-opens in the provenance report would lose its Click name. Carl to decide: do we keep tombstones for developed (in-Photos) photos too, and if so what bounds that retention (a separate "developed-Clicks" set, a time window, or accept that developed-out photos lose the name)? The pocket-bounded default is the data-minimisation-favouring choice; a developed-photo retention is the provenance-report-favouring choice.
2. **Stale-indicator UX.** §2.2 specifies the store serves last-known state when realtime is disconnected, with "a stale indicator if appropriate." Carl to decide what "if appropriate" means concretely: a persistent banner while offline, a per-surface dot, a one-time toast on reconnect, or no visible indicator at all (last-known silently served, reconciled on reconnect). The no-silent-fallbacks ground rule leans toward *visible*, but the exact affordance is a UX call.
