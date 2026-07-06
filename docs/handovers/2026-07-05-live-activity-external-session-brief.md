# Live Activity — External Session Brief

## Table of Contents

- [Purpose](#purpose)
- [Product summary](#product-summary)
- [Architecture](#architecture)
- [Current device state](#current-device-state)
- [What's working (Carl confirmed)](#whats-working-carl-confirmed)
- [Open issues (priority order)](#open-issues-priority-order)
- [Known root causes already found](#known-root-causes-already-found)
- [Evidence to gather first](#evidence-to-gather-first)
- [Key file map](#key-file-map)
- [Git workflow](#git-workflow)
- [Testing](#testing)
- [Reporting back to parent agent (REQUIRED FORMAT)](#reporting-back-to-parent-agent-required-format)
- [Out of scope](#out-of-scope)

## Purpose

This brief is for an **external Claude session** (separate chat / worktree) that picks up **Live Activity (Flavor C) trigger reliability and polish**. The **parent coordinator agent** in the main stacking session owns Carl feedback, device installs, and wave-board updates — you own investigation, fixes, edge redeploys, and evidence.

**Your mandate:** make Flavor C **reliably appear and update on a locked phone** during a 3+ photo burst, then verify unlock collage, Dynamic Island order, and Flavor A suppression. Do not guess — gather staging evidence first.

**Upstream context:** [2026-07-04-app-notifications-foundation-handover.md](./2026-07-04-app-notifications-foundation-handover.md) (full foundation slice). This doc is the **active LA regression + polish** slice only.

## Product summary

Stream notifications follow **ADR-0029** (three flavors for the same Stream poke):

| Flavor | Surface | When | Payload |
| --- | --- | --- | --- |
| **A** | Lock Screen / banner | Every Stream poke (mutable-content NSE thumbnail) | Signed URL + metadata; NSE assembles thumb on device |
| **B** | In-app Stream grid | App foreground / background | Same poke; client reloads Stream without opening manually |
| **C** | Live Activity tile + Dynamic Island | Burst **≥ 3 photos in 5 minutes** per Click | **Opaque count only** on server; thumbs from App Group cache on device |

**Flavor C locked vs unlocked (workshop-locked spec):**

- **Device locked:** Click name (when locally cached) + photo count + bundled myClick app icon. **No thumbnails.** Remote push-to-start may show **"Photos arriving"** until unlock — Secure Enclave / keychain unavailable to the extension while locked; no server-side name in LA payload (privacy by design).
- **Device unlocked:** 2×2 collage of last four obscured thumbs (newest top-left), name/count overlay, "Live" badge. Dynamic Island expanded strip: up to four thumbs, **left = newest**.

Visual spec: [docs/mockups/live-activity-flavor-c-spec.html](../mockups/live-activity-flavor-c-spec.html).

**Flavor A suppression rule (Carl 2026-07-05):** when `send-stream-notifications` will deliver a Live Activity push for a poke (`recent_count >= 3` + registered LA token targets), **skip the redundant Flavor A alert** for that delivery. Flavor A still sends for sub-burst pokes (count 1–2) and as fallback if Live Activity APNs fail after suppression. Server logic: `shouldSuppressStreamPokeForLiveActivity` + session peek before send.

## Architecture

```mermaid
flowchart LR
  subgraph server [Staging Supabase]
    Cron[cron / claim_stream_notification_deliveries]
    Edge[send-stream-notifications]
    Tokens[(live_activity_push_token)]
    Session[(live_activity_push_session)]
  end
  subgraph apns [APNs sandbox]
    LA[Live Activity push]
    NSE[Flavor A mutable-content]
  end
  subgraph device [Recipient iPhone]
    App[MyClick app]
    Ext[StreamLiveActivityExtension]
    NSEExt[NotificationServiceExtension]
    AG[App Group cache]
  end
  Cron --> Edge
  Edge --> Tokens
  Edge --> Session
  Edge --> LA
  Edge --> NSE
  LA --> Ext
  NSE --> NSEExt
  App --> AG
  NSEExt --> AG
  Ext --> AG
  App -->|upsert_live_activity_push_token| Tokens
```

**Server — opaque pushes only**

- `send-stream-notifications` claims Stream delivery rows, mints signed URLs for Flavor A, routes Flavor C via `buildLiveActivitySendAttempts` (primary routing + **push-to-start fallback** when stale update token would block the tile).
- Live Activity APNs payload carries **photo count + event** (`start` / `update`); no Click name, no blob ids, no images.
- Dispatch summary includes `liveActivitySkipReasons` — always read this after a test burst.

**Client — App Group caches (ADR-0030)**

- `StreamDisplayCacheStore` — obscured JPEG thumbs for NSE and LA collage.
- `LiveActivityRecentBlobCache` — `live-activity-recent-blob-ids.json`, newest-first blob order persisted while locked.
- `LiveActivityClickNameCache` — Click display name for locked tile when locally resolved.

**Token model (migration 0068 + 0071 hygiene)**

- **`push_to_start`** — one per device/account; used to light the tile when app is killed or no activity exists.
- **`update`** — per Click activity; used for in-window count ticks. Stale rows caused build **1317** regression (see root-cause table).
- Client: `LiveActivityTokenRegistrar` + `StreamLiveActivityManager` observers register tokens via `upsert_live_activity_push_token` RPC only.

**NSE vs Live Activity extension**

- **NSE** (`NotificationServiceExtension/`) — Flavor A only; downloads/decrypts thumb for banner.
- **LA extension** (`StreamLiveActivityExtension/`) — ActivityKit widget; reads App Group JPEGs when unlocked; never receives photo bytes from server.

## Current device state

| Item | Value |
| --- | --- |
| Worktree | `/Users/chm/dev/wt_appnotifications` |
| Feature branch | `feat/app-notifications-foundation` |
| Integration branch | `integ/light-table-wave-july` |
| Integration tip | `14a74d3a` (merge of `ea432d91`) |
| **Build number (CFBundleVersion)** | **1321** (`git rev-list --count` on integ tip) |
| Staging Supabase | `gjwsgizrruxhviuffhqj` |
| iOS bundle (dev) | `camera.myclick.ios.dev` — sandbox APNs |
| Migrations through | `0068` (LA tokens), `0071` (burst token hygiene) |

**Carl's test phones (both paired):**

| Label | Model | UDID |
| --- | --- | --- |
| **iPhone CHM** | iPhone 17 Pro | `00008150-001A31D40E88401C` |
| **iPhone CHM 2** | iPhone 12 mini | `00008101-001210312160001E` |

Typical A/B setup: one phone publishes Stream photos, the other receives (locked). Dynamic Island tests need **iPhone CHM** (17 Pro). **Do not install to either phone without explicit Carl approval in the parent session.**

## What's working (Carl confirmed)

Status is **intermittent** — treat nothing as fully closed until Carl re-signs on build **1321+**.

| Area | Last confirmed | Notes |
| --- | --- | --- |
| Flavor C tile on burst | Build **1260** | Tile appeared + count updated on locked phone |
| Flavor C visual polish | Build **1264** | 2×2 collage, island strip spec |
| Unlock collage + newest-first | Build **1313** | Carl confirmed; **regressed** on later builds for LA trigger (server-side), not necessarily collage client code |
| Flavor A suppression | Build **1287+** | Redundant banners below LA tile — fixed server-side; pending retest on 1321 |
| Approval / H5 Stream / Flavor B | Builds 1200–1250 | Foundation slice — do not reopen unless regression |

**Regression narrative:** build **1313** polish felt good on device; by **1317** Carl saw **Flavor A only, no Live Activity tile**. Build **1318** / **1321** server fixes (`ea432d91`) target stale update-token routing + push-to-start fallback. **Carl retest on 1321 is pending / may still fail** — that is the critical open item.

## Open issues (priority order)

1. **CRITICAL — Live Activity not triggering** — locked recipient, 3+ publishes in 5 min: sometimes **no tile**, only Flavor A (or nothing). Suspect server routing, missing/stale tokens, or edge not redeployed after `ea432d91`. Must prove with `liveActivitySkipReasons` + token table before client changes.

2. **Unlock collage timing** — after push-to-start while locked, unlock should show 2×2 collage within **~1 s**. Build **1313** fix (`f3270a74`); may still fail when app was background-suspended or blob cache cold.

3. **Dynamic Island newest-first** — expanded strip left = newest. Partially fixed **1313** / **1317** (`makeContentState` + persisted blob order). Retest when LA trigger is stable.

4. **Locked tile app icon** — bundled `BrandIcon` / `BrandIcon-Dev` in extension assets. Partially fixed **1287** (`683c6b49`, `af46c15c`). Dev build stamps git count on icon via `ios/scripts/generate-dev-icon-badge.sh`.

5. **Redundant Flavor A during burst** — should be one LA tile only. Server suppression @ **1284+**; retest tied to issue #1.

6. **Locked Click name "Photos arriving"** — **by design** on remote push-to-start until unlock (not a bug unless local path also fails after unlock).

7. **Count tick while locked** — 4th+ photo should increment tile without opening app (`b9ab1d08`, remote update path).

## Known root causes already found

Do not re-litigate these without new evidence contradicting them.

| Symptom | Root cause (plain English) | Fix commit(s) |
| --- | --- | --- |
| LA tile missing @ 1317; Flavor A only | Stale **update** token routed in-window LA to dead APNs token; server fell back to Flavor A with **no push-to-start retry** | `ea432d91`, builds on `9ac2f4a8` / `1173addc` |
| Flavor A suppressed but no LA (session drift) | `live_activity_push_session` advanced **before** LA APNs success; suppression peek thought LA would fire | `1d7aceab` (peek session + registrar on init) |
| Count stuck after push-to-start | Remote start used update path without valid update token | `03381cb1`, `b9ab1d08` |
| Duplicate LA tiles on lock screen | Multiple push-to-start activities for same Click | `926d4dc4` |
| photoCount wrong while locked | Client did not adopt push-started activity; server cleared stale update tokens at burst start | `b9ab1d08`, migration `0071` |
| Unlock collage slow / wrong order | Blob order lost while locked; JPEG fetch deferred | `f3270a74` (App Group JSON + unlock fast-path) |
| Ghost fourth collage cell | Widget layout counted empty slot | `989e6930` |
| Gray / missing app icon on tile | Extension loaded wrong asset scale / bundle | `683c6b49`, `af46c15c`, `398eb97e` |
| Redundant Flavor A below LA tile | Batch sent Flavor A before LA; no burst-window suppression | `af46c15c`, `e424be07` |
| In-window retest at count 3 skipped push-to-start | Session said "update" but activity dead | `9ac2f4a8` |

## Evidence to gather first

**Do not ship a fix based on code reading alone.** Run these on staging **before** changing logic.

### 1. Live Activity tokens for recipient

Replace `<account_uuid>` and `<click_uuid>` from the test Click / Carl's receiver account.

```sql
select token_role, click_id, left(token_hex, 12) || '…' as token_prefix,
       activity_id, last_seen_at, updated_at
from live_activity_push_token
where account_id = '<account_uuid>'
order by token_role, last_seen_at desc;
```

Expect: at least one `push_to_start` row for dev bundle; `update` rows per active Click (newest `last_seen_at` wins).

### 2. Burst session window

```sql
select click_id, last_poked_at, updated_at
from live_activity_push_session
where account_id = '<account_uuid>'
  and click_id = '<click_uuid>';
```

Compare `last_poked_at` to publish timestamps — gap > 15 min ⇒ next poke should `start`, not `update`.

### 3. Recent Stream deliveries (claimed rows)

```sql
select id, click_id, recent_count, status, created_at, sent_at, last_error
from stream_notification_delivery
where target_account_id = '<account_uuid>'
order by created_at desc
limit 20;
```

### 4. Edge function logs (`send-stream-notifications`)

After a repro burst, inspect the function response / logs for:

- `liveActivitySent`, `liveActivityFailed`, `liveActivitySkipped`
- **`liveActivitySkipReasons`** keys: `no_tokens_registered`, `token_list_error`, `missing_target_account`, `apns_*`, etc.
- Lines like `live activity skipped for …: no push-to-start or update tokens registered`

Redeploy if code changed but logs show old behavior:

```bash
cd supabase && supabase functions deploy send-stream-notifications --project-ref gjwsgizrruxhviuffhqj
```

### 5. Client token registration (Xcode console)

Filter **`live-activity`** / **`LiveActivityTokenRegistrar`** on recipient device after sign-in + opening app once. Confirm `upsert_live_activity_push_token` succeeds (no RPC error in app logs).

### 6. APNs 410 / BadDeviceToken

If logs show invalid token purge, re-open app on recipient to re-register push-to-start.

## Key file map

### Server

| Path | Role |
| --- | --- |
| `supabase/functions/send-stream-notifications/index.ts` | Dispatcher; LA attempts, suppression, skip reasons |
| `supabase/functions/_shared/app-notifications-core.mjs` | `buildLiveActivitySendAttempts`, `shouldSuppressStreamPokeForLiveActivity`, `peekLiveActivityPushEvent` |
| `supabase/functions/_shared/app-notifications-core.test.mjs` | Unit tests — run before deploy |
| `supabase/migrations/0068_live_activity_push_tokens.sql` | Token table + RPCs |
| `supabase/migrations/0071_live_activity_token_burst_hygiene.sql` | Stale update token purge on burst start |

### iOS — app

| Path | Role |
| --- | --- |
| `ios/MyClick/Notifications/StreamLiveActivityManager.swift` | Start/update/end LA; blob order; unlock handler |
| `ios/MyClick/Notifications/LiveActivityTokenRegistrar.swift` | push-to-start + update token RPC |
| `ios/MyClick/Notifications/AppNotificationRegistrar.swift` | Standard APNs device token |
| `ios/MyClick/StreamingUI/Stream/StreamDisplayCacheStore.swift` | Obscured thumb cache for collage/NSE |
| `ios/NotificationCryptoKit/.../LiveActivityRecentBlobCache.swift` | Persisted newest-first blob ids |
| `ios/Shared/StreamLiveActivityAttributes.swift` | ActivityKit content state shape |
| `ios/MyClick/BuildInfo.swift` | Generated build stamp (git commit count) |

### iOS — extensions

| Path | Role |
| --- | --- |
| `ios/StreamLiveActivityExtension/StreamLiveActivityWidget.swift` | Lock Screen + Island UI |
| `ios/StreamLiveActivityExtension/Assets.xcassets/` | `BrandIcon`, `BrandIcon-Dev` |
| `ios/NotificationServiceExtension/NotificationService.swift` | Flavor A NSE thumbnails |

### Docs / QA

| Path | Role |
| --- | --- |
| `docs/test-scripts/2026-07-05-live-activity-flavor-c.md` | Device sign-off checklist |
| `docs/mockups/live-activity-flavor-c-spec.html` | Locked visual spec |
| `docs/handovers/2026-07-04-app-notifications-foundation-handover.md` | Full foundation context |

## Git workflow

1. Branch from **`feat/app-notifications-foundation`** (or continue on it in worktree `/Users/chm/dev/wt_appnotifications`).
2. Implement + unit-test server changes (`node --test supabase/functions/_shared/app-notifications-core.test.mjs`).
3. Merge to **`integ/light-table-wave-july`** only when parent/Carl asks — **do not merge integ yourself** unless instructed.
4. **Redeploy** `send-stream-notifications` to staging after any `_shared` or index change.
5. **Device install:** parent session runs `homefit-ship-to-phone` equivalent for myClick — **ask Carl via parent**; never self-install.
6. **Build stamp:** `CFBundleVersion` = `git rev-list --count HEAD` at build time via `ios/scripts/generate-build-info.sh`. After commit, note new build number for Carl (e.g. **1322+**).
7. Commit docs on feature branch (this brief) or direct to `main` per project rules for handovers — follow parent instruction.

## Testing

**Primary script:** [docs/test-scripts/2026-07-05-live-activity-flavor-c.md](../test-scripts/2026-07-05-live-activity-flavor-c.md)

**Carl retest minimum (after your fix + deploy + install):**

1. Recipient: build **1321+** visible in app; Live Activities enabled in iOS Settings.
2. Lock recipient phone; publisher posts **3 photos within 5 minutes** to shared Click.
3. **Pass:** one Live Activity tile, count visible, dev app icon on locked tile; **no** Flavor A banners below.
4. Publish 4th photo — count increments without opening app.
5. Unlock — collage within ~1 s; lock again — collage hides.
6. (17 Pro) Island expanded — newest thumb leftmost.
7. Tap tile — opens Stream deep link.

Simulator: compile-only smoke; **Live Activity sign-off requires physical device.**

## Reporting back to parent agent (REQUIRED FORMAT)

Every response to the **parent coordinator agent** must use this structure. The parent forwards summaries to Carl; do not prose-wall without the headers.

```
STATUS: BLOCKED | INVESTIGATING | FIX READY | DEPLOYED | NEED CARL

EVIDENCE:
- (SQL result summary, e.g. "2 push_to_start, 1 update token last_seen 2026-07-05T…")
- (Edge log line or liveActivitySkipReasons JSON)
- (Git SHAs deployed / built)

ROOT CAUSE:
One paragraph plain English — what actually failed and why.

CHANGES:
- path/to/file — what changed
- commit: <sha> <subject>

BUILD: <number or "not deployed">

CARL RETEST:
1. …
2. …

ASK PARENT: (only if blocked on Carl decision, device install permission, or product call)
```

**Rules:**

- Start with **`STATUS:`** exactly as above.
- **`EVIDENCE:`** must cite real query/log output — not assumptions.
- Do **not** claim DEPLOYED without edge redeploy + (if needed) device build number.
- Do **not** merge to integ or install to Carl's phones without parent/Carl approval.
- If issue status changes, note which section of **this handover** or [2026-07-04 foundation handover](./2026-07-04-app-notifications-foundation-handover.md) should be updated.
- If you need Carl to choose between product options, use **`STATUS: NEED CARL`** and put the decision in **`ASK PARENT:`**.

## Out of scope

- **H10–H19** offline resilience — separate slice ([2026-07-05-clicks-hub-offline-resilience-investigation.md](./2026-07-05-clicks-hub-offline-resilience-investigation.md)).
- **Production APNs** — staging sandbox only (`environment = sandbox`, dev bundle).
- **Banner coalesce polish** — deferred; burst suppression is the current bar.
- **Photographer "go live" control**, server-driven end push, per-Click mute UI, Mode B import progress copy — ADR-0029 foundation gaps.
- **Approval-lane APNs (H1–H4, H9)** and **Flavor B** — merged and passing; only touch on regression.
