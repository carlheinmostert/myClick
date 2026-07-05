# App Notifications Foundation Handover

## Table of Contents

- [Context](#context)
- [What was built](#what-was-built)
- [Staging setup](#staging-setup)
- [Device test results](#device-test-results)
- [Files and commits](#files-and-commits)
- [Wave board status](#wave-board-status)
- [Open next](#open-next)
- [Skills for next session](#skills-for-next-session)

## Context

- **Worktree:** `/Users/chm/dev/wt_appnotifications`
- **Branch:** `feat/app-notifications-foundation` (points at `b2919cea`, same as `origin/integ/light-table-wave-july`)
- **Integration:** approval + outcome APNs foundation **merged and landed** on `integ/light-table-wave-july` at **`b2919cea`** (fast-forward from `fix/default-profile-name-from-email`)
- **Device build:** **1200** (`b2919cea`) — Carl signed off 2026-07-04
- **Issue:** [#609](https://github.com/carlheinmostert/myClick/issues/609) closed (default profile name from email rode the same merge)
- **Docs:** wave board row H updated on `docs/git-pr-integration-workflow` (commit `a6385d25`); APNs specs live on that docs branch — see references below

This handover covers the **approval-required + request-outcome APNs lane only**. Stream/live-photo rich pushes (Notification Service Extension, group-key cache, ADR-0030 bridge) are **not** built yet — that is the next slice on the same feature branch.

## What was built

**iOS (approval lane)**

- APNs permission + device-token registration after authenticated session (`AppNotificationRegistrar`)
- Token upsert via enumerated `upsert_push_token` RPC (no direct table access)
- `AppDelegate` + `UNUserNotificationCenterDelegate`: foreground banners for approval pushes (`willPresent`), tap routing via `ApprovalDeepLink`
- Deep-link destinations for admin approval screens and requester outcome screens
- APNs entitlement configured on app target

**Server / edge**

- Migration **0062** — `push_tokens` table + `upsert_push_token` RPC
- Migration **0063** — approval notification delivery queue + `claim_approval_notification_deliveries` service RPC + Edge Function `send-approval-notifications`
- Migration **0064** — request-outcome notification enqueue on approve/reject paths
- Shared APNs sender (`supabase/functions/_shared/app-notifications.ts`) — content-free payloads, sandbox/prod routing from secrets
- pgTAP tests for 0062–0064

**Explicitly not in this slice**

- Stream photo publish → rich APNs poke → Notification Service Extension assembly (wave board **H5**, ADR-0029/0030)
**Explicitly not in this slice (was)**

- Live Activity / in-app live arrival tiles — **Flavor B done** (`4ee40c69`); **Flavor C foundation started** 2026-07-05 (see test script `2026-07-05-live-activity-flavor-c.md`)

## Staging setup

| Item | Value |
| --- | --- |
| Supabase project | `gjwsgizrruxhviuffhqj` (staging branch) |
| Migrations applied | `0062_push_tokens_foundation`, `0063_approval_notification_delivery`, `0064_request_outcome_notifications` |
| Edge Function | `send-approval-notifications` — deployed |
| Cron | `send-approval-notifications-every-minute` (claims queue + invokes Edge Function) |
| Edge secrets | `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_PRIVATE_KEY_P8` (`.p8` PEM; `\n` escapes accepted) |
| iOS bundle (dev) | `camera.myclick.ios.dev` — sandbox APNs environment |

Redeploy edge function after shared-module changes:

```bash
cd supabase && supabase functions deploy send-approval-notifications --project-ref gjwsgizrruxhviuffhqj
```

## Device test results

All **approval-lane** checks **Pass** on build **1200** (`b2919cea`), 2026-07-04:

| Check | Result |
| --- | --- |
| Admin receives approval-required push | Pass |
| Requester receives outcome push after admin approve/reject | Pass |
| Foreground banner visible while app open (`willPresent`) | Pass |
| Tap deep links open correct in-app screen (no notification actions) | Pass |
| Default profile name from email prefix (#609) | Pass |

Wave board row **H**: **H1–H4, H6–H8 Pass** (build 1200); **H9 Pass** (build 1223 @ `bd552a15`, 2026-07-05 — inviter approval path, migrations 0066+0067); **H5 Pass** (build 1250 @ `e385b978`, 2026-07-05 — tap-through prefetch + NSE thumbnail path; Carl confirmed click-through fast with minimal delay).

## Files and commits

**Specs (docs branch `docs/git-pr-integration-workflow`, not in this worktree):**

- `docs/myclick-live-notifications.md` — live notifications + approval lane amendment
- `docs/adr/0029-live-photo-notifications-stream.md` — APNs foundation ADR (Stream + approval)
- `docs/adr/0030-notification-crypto-bridge-cached-group-key.md` — NSE group-key cache (next slice)
- `docs/engineering/integration-wave-board.json` — row **H**

**Implementation commits on integ (`b2919cea` tip):**

| SHA | Summary |
| --- | --- |
| `48de36cb` | App notification approval foundation (iOS registrar, deep links, 0062) |
| `5d94ef38` | Approval notification APNs delivery path |
| `b862e633` | Harden approval notification dispatcher |
| `7820a83e` | Configure APNs entitlement |
| `33bc9dd4` | Request-outcome APNs for approve/reject |
| `b2919cea` | Foreground approval banners (`willPresent`) |
| `ab124368` | Default profile name from email (#609) |

**Key paths in this worktree:**

- `ios/MyClick/Notifications/` — registrar, deep links, destination views
- `ios/MyClick/MyClickApp.swift` — `AppDelegate` APNs hooks
- `ios/MyClick/Backend/ApiClient.swift` — `upsert_push_token`
- `supabase/migrations/0062_*.sql` … `0064_*.sql`
- `supabase/functions/send-approval-notifications/`
- `supabase/functions/_shared/app-notifications.ts`

## Wave board status

Row **H** (`feat/app-notifications-foundation`) on wave board:

- **intoInteg:** Merged @ `b2919cea`
- **onDeviceBuild:** On phone (build 1200)
- **H1–H4, H6–H8:** Pass
- **H5:** Pass — Stream/live photo NSE path (build 1250 @ `e385b978`, 2026-07-05)

Docs commit: `a6385d25` on `docs/git-pr-integration-workflow`.

## Open next

**2026-07-05 device retest (build 1223 @ `bd552a15`):** Inviter approval path **Pass** — hub share non-admin inviter receives approval-required push when invitee joins; tap routes to inviter pending-approval surface (migrations 0066+0067 + iOS). H1–H4, H6–H8 remain Pass from build 1200.

**2026-07-05 H5 tap-through retest (build 1250 @ `e385b978`):** **Pass** — Carl confirmed click-through works fast with minimal delay. Tap-through prefetch + NSE thumbnail path verified (includes grid refresh build 1249, warm-cache hardening). Row H Stream slice device-complete pending H10–H19 offline-resilience tests only.

**2026-07-05 Flavor C foundation (Live Activity):** Started on `feat/app-notifications-foundation` — ActivityKit widget extension, local start/update on Stream poke (burst >= 3), push-to-start + update token RPC (`0068`), server liveactivity push alongside stream poke. Device sign-off pending; see `docs/test-scripts/2026-07-05-live-activity-flavor-c.md`.

**Continue on `feat/app-notifications-foundation` in `/Users/chm/dev/wt_appnotifications`.**

### Stream tap optimization (2026-07-05)

**Problem:** NSE decrypts one blob for the Lock Screen thumbnail into a separate App Group cache; Stream grid reads `StreamDisplayCacheStore` in Application Support. Tap opened Stream before that cache was populated — spinner on the new photo.

**Fix (Option A + B) — updated 2026-07-05 after build 1244 retest:**

- **Option A — parallel prefetch:** On Stream poke delivery, the main app downloads/decrypts the poke blob into `StreamDisplayCacheStore` — foreground (`willPresent`) and **on notification tap** (await prefetch before routing to Stream). Background wake via `content-available` was **removed** — it conflicted with `mutable-content` and broke NSE thumbnails (text-only pokes).
- **Option B — deep link priority:** `StreamDeepLink` carries optional `blob_id`; tap routes call `StreamViewModel.prioritizeDisplayBlob` at `.userInitiated` before feed reload.
- **Cold-launch tap:** `StreamPokePrefetcher.prefetchFromPush` waits up to ~10s for crypto bootstrap before decrypting.
- **Dedup:** App Group in-flight manifest avoids duplicate app-side prefetches; display-cache presence skips re-download.
- **Server:** `buildStreamPokePayload` adds `deep_link` with `blob_id` only (no `content-available`). **Redeploy `send-stream-notifications` to staging** after this fix.

**Build 1244 retest (2026-07-05):** Two failures on `b8be6b4e` — (1) text-only poke, NSE thumbnail missing; (2) tap-through spinner despite prefetch. Root cause: `content-available: 1` on the alert payload suppressed NSE; tap prefetch ran before crypto bootstrap on cold launch. Fixed @ **`20b0be54`** build **1245**.

**Build 1250 retest (2026-07-05):** **Pass** @ **`e385b978`** — tap-through prefetch + NSE thumbnail path verified; Carl confirmed click-through fast with minimal delay (includes grid refresh build 1249, warm-cache hardening).

**Key paths:** `ios/MyClick/Notifications/StreamPokePrefetcher.swift`, `StreamDeepLink.swift`, `MyClickApp.swift` (`AppDelegate`), `StreamViewModel.swift`, `supabase/functions/_shared/app-notifications-core.mjs`.

The approval foundation is merged to integ; the feature branch now tracks integ tip so the next session can branch work from the same SHA without re-merging.

**H5 Stream/live photo notifications — device Pass (build 1250).** Row H approval + Stream push slice complete on device. **Next:** H10–H19 offline-resilience tests (Clicks Hub snapshot); do **not** reopen approval-lane or H5 Stream work unless device regression appears.

## Skills for next session

| Skill | When |
| --- | --- |
| `wave-board` | Update row H when H5 passes or device feedback arrives |
| `homefit-ship-to-phone` / `homefit-install-device` | Device install only after Carl approves per-session |
| `manage-issues-intake` | Park scope expansions (e.g. drill-down badge spec) without derailing Stream slice |
| `verification-before-completion` | Before marking H5 pass — end-to-end Stream publish on two devices |
| Protocol-spec-first | Update ADR-0029/0030 + `PROTOCOL.md` before NSE/cache implementation |

**Convention:** Handovers live under `docs/handovers/` and are **not** added to `docs/library/library.json`.
