# Clicks Hub offline resilience — architecture investigation

## Table of Contents

- [1. The problem in plain English](#1-the-problem-in-plain-english)
- [2. Current state](#2-current-state)
  - [2.1 How the Hub loads today](#21-how-the-hub-loads-today)
  - [2.2 What is cached locally today](#22-what-is-cached-locally-today)
  - [2.3 Cold launch / flaky network behaviour](#23-cold-launch--flaky-network-behaviour)
  - [2.4 Aggregated objects the Hub needs](#24-aggregated-objects-the-hub-needs)
  - [2.5 Mode A capture dependency on fresh server fetch](#25-mode-a-capture-dependency-on-fresh-server-fetch)
- [3. Server and data model](#3-server-and-data-model)
  - [3.1 RPCs in the hot path](#31-rpcs-in-the-hot-path)
  - [3.2 Version / staleness fields today](#32-version--staleness-fields-today)
  - [3.3 RLS / auth offline](#33-rls--auth-offline)
- [4. Crypto constraints](#4-crypto-constraints)
  - [4.1 Must be local for capture to work offline](#41-must-be-local-for-capture-to-work-offline)
  - [4.2 Can be stale for 24h vs must be fresh](#42-can-be-stale-for-24h-vs-must-be-fresh)
- [5. Prior art in this repo](#5-prior-art-in-this-repo)
- [6. Proposed architecture](#6-proposed-architecture)
  - [6.1 Local store choice](#61-local-store-choice)
  - [6.2 Snapshot schema (v1)](#62-snapshot-schema-v1)
  - [6.3 Version-based sync protocol](#63-version-based-sync-protocol)
  - [6.4 Launch path](#64-launch-path)
  - [6.5 TTL / 24h tolerance](#65-ttl--24h-tolerance)
  - [6.6 Migration from current code](#66-migration-from-current-code)
- [7. Options table](#7-options-table)
- [8. Implementation slices](#8-implementation-slices)
- [9. Risks and honest limits](#9-risks-and-honest-limits)
- [10. Technical appendix](#10-technical-appendix)

**Worktree:** `/Users/chm/dev/wt_appnotifications`  
**Branch:** `feat/app-notifications-foundation`  
**Date:** 2026-07-05  
**Type:** Investigation only — no implementation in this handover.

---

## 1. The problem in plain English

Parents and school photographers open myClick in places with no signal or terrible 3G. They need to see their Clicks and take photos. Today, a cold launch without connectivity can leave them with a blank hub and a camera that treats everyone as a stranger — technically "safe," but unusable.

We need the opposite posture for availability: **never block capture because the network is slow**, while still **fail-closed for people we cannot recognise** (blur strangers, don't show cleartext we shouldn't).

The bar Carl set:

- Cache Clicks **entirely** — all aggregated objects needed for hub + capture context.
- Tolerate offline **≥ 24 hours**.
- On connectivity: **version-based synchronization** that refreshes cache and resets the tolerance window.
- Poor 3G on launch must **not** block photo capture.

---

## 2. Current state

### 2.1 How the Hub loads today

Flow:

1. `MyClicksHubView` owns `ClicksListModel` and calls `reload()` on appear, foreground, and account switch.
2. `ClicksListModel.load()` delegates to `ClickNameCache.shared.load()` → `ApiClient.listMyClicks()` (`list_my_clicks` RPC).
3. Names decrypt on-device via `CryptoCore.openClickName` (group key required).
4. Hub grouping uses live data from `ViewfinderModel`: `clickPlacements`, `contributingClicks`, mute set, and `ActionableCountsModel` for owed badges.

**Session-only optimisation:** If `ClickNameCache.shared.rows` is warm from the same app session, `ClicksListModel` init hydrates synchronously so the sheet isn't blank for ~1s. That does **not** survive process death.

**Fail-soft on blip (same session):** `ClickNameCache.load()` keeps last-good `rows` + `resolvedNames` on RPC failure and sets `lastLoadFailed`. Hub shows "Couldn't refresh… Pull to try again."

**Cold launch offline:** Cache is empty → hub is empty until network returns (or until launch provisioning + `refreshRoster` succeed).

### 2.2 What is cached locally today

| Store | Medium | Survives relaunch? | Used for Hub/Capture? |
|-------|--------|-------------------|----------------------|
| `ClickNameCache` | In-memory | **No** | Hub names + row list |
| `ServerBackedNameSource` | In-memory | No | Viewfinder person labels |
| `ActionableCountsModel` | In-memory + stale flag | No (counts lost; pattern is good) | Hub badges |
| `AppSettings` home Click ID | UserDefaults | Yes | Provisioning idempotency only |
| Pending Click names (invite) | UserDefaults | Yes | Pending hub rows |
| `RosterStore` | Encrypted file (`roster.json`) | Yes | Local enrolment; **not** server recognition roster |
| Identity + vault keys | Keychain | Yes | Decrypt |
| Group key wraps | **Fetched from server each decrypt** | No local snapshot | Required for roster/name decrypt |
| Roster ciphertext | **Fetched from server each decrypt** | No local snapshot | Required for recognition |
| `NotifCache` | App Group JSON | Yes | NSE only (wrapped group keys) |
| `StreamDisplayCacheStore` | Encrypted Application Support | Yes | Stream feed, not Clicks Hub |

**There is no persisted "Clicks Hub bundle."**

### 2.3 Cold launch / flaky network behaviour

**Launch sequence** (`MyClickApp.swift`):

1. Restore auth session from Keychain (works offline if previously signed in).
2. `refreshAndProvision()` — can fail offline at provisioning RPCs; gate shows retry.
3. `viewfinder.refreshRoster()` — triggers full recognition path.

**`ViewfinderModel.init`** also fires `refreshRoster()` immediately — often before crypto bootstrap completes → first pass may fail-closed, then self-heal after launch task.

**Recognition union** (`BackendRosterProvider.currentRoster()`):

1. `listMyClicks()` — **on failure → `.empty(.decryptFailed)` → empty roster, everyone obscured**
2. `listMyPremises()` — **on failure → fail-closed: no Click applicable**
3. Per applicable Click: `fetchMyGroupKeyWraps` + `fetchRosterCiphertext` + decrypt

**Slow 3G:** Hub may show loading/spinner; camera blocked indirectly because roster stays empty until RPCs complete. Bounded cold-start retry exists for **decrypt shortfall** (key not yet unwrapped), not for **membership/premises RPC failure**.

### 2.4 Aggregated objects the Hub needs

Per active/pending Click (from `MyClickRow`):

- `clickID`, encrypted name + backfill fields, `category`, `canCapture`, `isAdmin`, `state`, `memberCount`
- `streamingEnabled`, `streamTtlDays`
- `recognisedTotal` (M), `myRecognised` (N) — server-blind counts

Derived on device (from same refresh pass):

- `clickPlacements` — geo grouping (Everywhere / place sections / Unavailable)
- Resolved display names (`ClickNameCache.resolvedNames`)
- Session mute set (`ViewfinderModel.mutedClickIDs`) — memory only
- `ActionableCountsModel.totalByClick` — admin owed badges

Detail screens (not required for hub list paint, required for full offline hub UX):

- `list_click_members`, `list_click_recognised_people`, invite/share flows

Capture context additionally needs:

- Premises polygons (`list_my_premises`)
- Group key wraps + roster ciphertext per applicable Click
- Device location for premises gating (never sent to server)

### 2.5 Mode A capture dependency on fresh server fetch

**Yes — entirely.** Recognition templates are never read from local `RosterStore`. Every `refreshRoster()` recomputes from live RPCs. Offline or slow network → empty or partial union → fail-closed obscuring.

Family Click is usually "always applicable" (no premises), but if `listMyClicks` fails, even family faces are obscured.

---

## 3. Server and data model

### 3.1 RPCs in the hot path

| RPC | Role |
|-----|------|
| `list_my_clicks()` | Hub list + membership flags + streaming + face counts |
| `list_my_premises()` | Premises-scoped recognition + hub placement |
| `fetch_roster_ciphertext(click_id)` | Encrypted embeddings per Click |
| `fetch_my_group_key_wraps(click_id)` | Unwrap group keys locally |
| `fetch_my_group_key_vault_wraps(click_id)` | Identity-loss recovery |
| `fetch_my_persons()` | Person display names (viewfinder labels) |
| `my_actionable_counts()` | Hub owed badges |

### 3.2 Version / staleness fields today

- `group_key_version` table: `(id, click_id, version int)` — current version on `click.group_key_version_id`
- `publish_stream_blob` expects `p_expected_group_key_version_id` — optimistic concurrency ("re-sync and re-wrap")
- `membership.member_name_version` — name ciphertext binding
- Per-row `updated_at` on some delivery tables — **no account-level hub revision or sync cursor**

**Gap:** No single stamp meaning "this account's Clicks hub bundle changed." Client cannot do cheap "unchanged since last fetch."

### 3.3 RLS / auth offline

- Supabase auth session persists in Keychain via supabase-swift — JWT refresh needs network eventually.
- RPCs require `authenticated`; expired JWT offline → reads fail even if data were cached.
- **Implication:** snapshot must work with last-known JWT until refresh fails; long offline (>JWT lifetime) may need re-auth before sync, but **cached capture should still work within tolerance** if crypto keys are local.

---

## 4. Crypto constraints

### 4.1 Must be local for capture to work offline

- Secure Enclave identity private key (Keychain)
- Vault key (Keychain / iCloud escrow)
- At least one held **group key** per applicable Click (from cached wraps)
- **Roster ciphertext** for those Clicks (server blobs, cacheable)
- **Premises** polygons (plaintext v1 on server — cacheable)
- **Membership flags** (`can_capture`, `state`)

### 4.2 Can be stale for 24h vs must be fresh

| Data | 24h stale OK? | Notes |
|------|---------------|-------|
| Click list + membership | Mostly yes | Revocation/removal is forward-only — stale = privacy risk for removed members' faces still recognised |
| Group key version | Risky if rotated | Old key may still decrypt old roster rows; new opt-ins after rotation invisible until sync |
| Roster ciphertext | Mostly yes | Same revocation caveat |
| Premises polygons | Yes | Wrong fence → wrong scope; fail-closed prefers out-of-premises |
| Owed approval counts | Yes (grey badge) | Already have `isStale` pattern |
| Admin actions (admit/remove/rotate) | **No** | Must require fresh server confirmation |

**Product stance:** 24h offline capture uses **last-known recognition universe** with visible stale indicator. Fail-closed bias: if a Click's key/roster can't be opened, drop that Click from union (don't leak), don't block other Clicks.

**Do not** block shutter entirely when snapshot is stale — contradicts current `listMyClicks` failure path.

---

## 5. Prior art in this repo

- **`ActionableCountsModel`** — stale-while-revalidate, `isStale`, never false zero offline (`ios/MyClick/Clicks/ActionableCountsModel.swift`)
- **`ClickNameCache`** — fail-soft same-session (`ios/MyClick/Clicks/ClickNameCache.swift`)
- **`AccountProvisioner`** — offline fallback to `HomeClickStore` UserDefaults stamp when `list_my_clicks` unavailable
- **`NotifCache`** — JSON file, `schemaVersion`, atomic write, `NSFileProtectionComplete`, backup exclusion (`ios/NotificationCryptoKit/Sources/NotificationCryptoKit/NotifCache.swift`)
- **`RosterStore`** — encrypted Application Support file (`ios/MyClick/Store/RosterStore.swift`)
- **`StreamDisplayCacheStore`** — encrypted cache with TTL, reconcile, size cap (`ios/MyClick/StreamingUI/Stream/StreamDisplayCacheStore.swift`)
- **`RosterStore` TODO** — "when multi-account / Click sync lands…" (`ios/MyClick/Store/RosterStore.swift:342`)

**homefit/TrainMe:** No offline sync patterns grepable in this repo's docs; myClick ADRs here cover fail-closed capture (`docs/v1-ux-spec.md`), on-device first (`CLAUDE.md`), person deletion purge (`docs/adr/0023-person-deletion-purges-server.md`).

---

## 6. Proposed architecture

### 6.1 Local store choice

**Recommended: encrypted file-backed snapshot bundle per account.**

**Not SwiftData/CoreData** for v1: we need explicit encrypted blobs, backup exclusion, and crypto-shred — same posture as roster/pocket/display cache. SwiftData adds ORM weight without helping E2EE discipline.

**Shape:** `ClicksHubSnapshotStore` per account at  
`<ApplicationSupport>/clicks-hub/<accountID>/snapshot.enc`  
(JSON payload sealed with AES-GCM under device-bound Keychain key — mirror `RosterStore` / `NotifCache`).

### 6.2 Snapshot schema (v1)

```text
ClicksHubSnapshot {
  schemaVersion: Int
  accountID: UUID
  fetchedAt: Date
  serverRevision: String          // opaque stamp from server RPC
  validUntil: Date                 // fetchedAt + 24h on successful sync

  clicks: [MyClickRow]             // list_my_clicks payload
  resolvedClickNames: [UUID: String]
  premises: [PremisesRow]
  actionableCounts: [UUID: Int]

  perClickCapture: {
    clickID: {
      groupKeyWraps: [...]          // opaque base64 rows
      rosterCiphertext: [...]       // opaque rows
      heldGroupKeyVersionID: UUID
    }
  }

  personNames: [UUID: String]      // optional, from fetch_my_persons
}
```

Persist **ciphertext as received** — no server plaintext names at rest except already-decrypted display strings (same as today in memory).

### 6.3 Version-based sync protocol

**New server RPC (protocol-first):**

```sql
-- Returns monotonic revision + optional delta hints
get_my_clicks_hub_revision() → { revision: text, changed_at: timestamptz }

-- Full bundle refresh (existing RPCs composed server-side OR client batches)
-- Option A (client batch, smaller migration): client compares revision, refetches all hot RPCs
-- Option B (single RPC): get_my_clicks_hub_snapshot() → JSON blob of encrypted fields
```

**Client cursor:** store `serverRevision` + `fetchedAt` in snapshot.

**Sync algorithm:**

1. Read local snapshot → instant Hub + capture path.
2. Background: call `get_my_clicks_hub_revision()`.
3. If revision unchanged → reset `validUntil`, clear stale flags, done.
4. If changed → full refresh of bundle (v1); later per-Click delta by `group_key_version`.
5. On success: replace snapshot atomically, reset 24h window.

**Conflict rules:** Server wins. Client never merges membership administratively offline. Optimistic UI only for mute (session) and count decrement (already exists).

### 6.4 Launch path

```text
Cold launch
  → Auth restore (Keychain)
  → Load ClicksHubSnapshot from disk (sync, main thread OK — small JSON)
  → Hydrate ClickNameCache + BackendRosterProvider "cached mode"
  → Paint Hub immediately (stale badge if past validUntil or last sync failed)
  → Camera uses cached union (non-blocking)
  → Parallel background sync (does not gate shutter)
  → On sync success: swap snapshot, refreshRoster(), clear stale
```

**Stale indicators:** Hub banner + viewfinder chip ("Clicks list last updated …") — founder voice, honest.

### 6.5 TTL / 24h tolerance

| State | Hub | Capture |
|-------|-----|---------|
| Fresh (<24h, sync OK) | Normal | Normal union |
| Stale (24h+, no sync) | Full list + stale badge | Last-known union; prefer over-blur |
| Expired + empty cache | Empty + "Connect to load Clicks" | Family-only emergency? **Recommend:** if home Click in Keychain stamp + local roster exists, allow family-only capture; else fail-closed |
| Sync in progress | Show cached | **Never block shutter** |

**Never** silently approve revocations offline. **Do** allow photos with stale recognition — with copy that forward-only revocation applies on next sync.

### 6.6 Migration from current code

Key code touchpoints:

- `ClickNameCache` — load/save through snapshot store
- `BackendRosterProvider` — `CachedMembershipListing` / `CachedPremisesListing` fallback
- `ViewfinderModel.refreshRoster()` — local-first, don't fail-closed on transport if valid snapshot
- New `ClicksHubSyncCoordinator` invoked from `MyClickApp` launch + foreground

See implementation slices below.

---

## 7. Options table

| Option | Local store | Sync | Pros | Cons | Verdict |
|--------|-------------|------|------|------|---------|
| **A** | Encrypted JSON snapshot | Revision stamp + client batch RPCs | Matches NotifCache/RosterStore; minimal deps; auditable | Larger client orchestration | **Recommended** |
| B | SQLite + SQLCipher | Same | Query per-Click deltas later | New dependency; more schema migration pain | Phase 2 if bundle size hurts |
| C | SwiftData | CloudKit-ready | Apple-native | Wrong privacy posture; harder crypto-shred | Not recommended |
| D | In-memory only (status quo + longer session) | None | Zero work | Fails cold offline requirement | Rejected |
| E | Single mega-RPC `get_hub_snapshot` | Server-composed blob | One round-trip on 3G | Big migration; server owns composition | Good v2 after A proves shape |

---

## 8. Implementation slices

1. **Snapshot store skeleton** — encrypt/write/read; unit tests; no behaviour change.
2. **Persist `list_my_clicks` + resolved names** — Hub cold start offline list (names need cached wraps or family fixed string).
3. **Persist premises** — Hub placements offline (location still needed for "Here").
4. **Persist group wraps + roster ciphertext per Click** — enable offline capture for cached Clicks.
5. **BackendRosterProvider local-first** — transport failure uses snapshot within TTL; changes fail-closed from "everyone obscured" to "union from cache."
6. **Server `get_my_clicks_hub_revision` RPC** — protocol doc + migration.
7. **Sync coordinator + stale UI** — foreground/launch background sync; `ActionableCountsModel`-style stale badges extended Hub-wide.
8. **Detail-screen caches** — members/recognised people lazy per-Click (optional for v1 hub list).
9. **Hard expiry policy + copy** — 24h banner; admin RPCs gated on fresh sync.

---

## 9. Risks and honest limits

- **Forward-only revocation:** Offline user may still recognise someone removed yesterday until sync — state plainly in UI; acceptable tradeoff vs blocking capture.
- **Key rotation while offline:** New members invisible; removed member might still match — sync heals.
- **JWT expiry:** Long offline may lose sync but cached crypto still works until tolerance expires.
- **Premises without GPS fix:** Still fail-closed per premises-gated Clicks (unchanged).
- **Bundle size:** Large schools — monitor; may need per-Click lazy load in slice 8.
- **Protocol change:** Revision RPC + snapshot contract needs `PROTOCOL.md` / data-model update before implementation (project rule).

---

## 10. Technical appendix

| Concern | Primary files |
|---------|---------------|
| Hub view | `ios/MyClick/Clicks/MyClicksHubView.swift` |
| List model | `ios/MyClick/Clicks/ClicksListModel.swift` |
| Name cache | `ios/MyClick/Clicks/ClickNameCache.swift` |
| API client | `ios/MyClick/Backend/ApiClient.swift` |
| Row types | `ios/MyClick/Backend/ApiTypes.swift` (`MyClickRow`, `PremisesRow`) |
| Recognition union | `ios/MyClick/Backend/BackendRosterProvider.swift` |
| Viewfinder refresh | `ios/MyClick/Viewfinder/ViewfinderModel.swift` |
| Launch | `ios/MyClick/MyClickApp.swift` |
| Owed counts stale pattern | `ios/MyClick/Clicks/ActionableCountsModel.swift` |
| Group keys | `ios/MyClick/Crypto/GroupKeyService.swift`, `StoragePort.swift` |
| Notif cache pattern | `ios/NotificationCryptoKit/Sources/NotificationCryptoKit/NotifCache.swift` |
| Encrypted cache pattern | `ios/MyClick/StreamingUI/Stream/StreamDisplayCacheStore.swift` |
| Local roster store | `ios/MyClick/Store/RosterStore.swift` |
| RPC definitions | `supabase/migrations/0016_clicks_read_and_durable_invite.sql`, `0021_list_my_premises.sql`, `0059_list_my_clicks_recognised_counts.sql` |
| Data model | `docs/data-model.md` §7 |
