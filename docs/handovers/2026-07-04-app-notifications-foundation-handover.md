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
- **Branch:** `feat/app-notifications-foundation` — merged to **`integ/light-table-wave-july`** 2026-07-05
- **Integration tip:** `9ac2f4a8` (after merge of full notifications foundation slice)
- **Device build:** **1318+** — Live Activity dispatch fallback (push-to-start retry + stale token purge) @ 2026-07-05
- **Prior build:** **1313** — Live Activity unlock speed + newest-first collage/Island polish (client-only; LA trigger regression was server-side, not this commit)
- **Prior build:** **1264** — Flavor C visual polish (2×2 collage, island strip, rolling last-4 thumbs)
- **Issue:** [#609](https://github.com/carlheinmostert/myClick/issues/609) closed (default profile name from email rode an earlier merge)
- **Docs:** wave board row H updated on `docs/git-pr-integration-workflow`; APNs specs live on that docs branch

This handover covers the **full notifications foundation slice**: approval + outcome APNs, Stream/live-photo rich pushes (NSE), Flavor B in-app live reload, and Flavor C Live Activity foundation. **H10–H19 offline-resilience tests remain open** on a follow-on slice.

## What was built

**iOS (approval lane)**

- APNs permission + device-token registration after authenticated session (`AppNotificationRegistrar`)
- Token upsert via enumerated `upsert_push_token` RPC (no direct table access)
- `AppDelegate` + `UNUserNotificationCenterDelegate`: foreground banners for approval pushes (`willPresent`), tap routing via `ApprovalDeepLink`
- Deep-link destinations for admin approval screens and requester outcome screens
- APNs entitlement configured on app target

**iOS (Stream / NSE lane — H5)**

- Notification Service Extension for on-device thumbnail assembly from encrypted poke material
- NSE group-key cache bridge (ADR-0030); warm-cache hardening + synchronous write on unwrap
- Stream poke prefetch into `StreamDisplayCacheStore` on tap + foreground delivery
- Stream grid pull-to-refresh; deep-link priority via `StreamDeepLink.blob_id`

**iOS (Flavor B — ADR-0029)**

- Stream poke wires to in-app live feed reload (`StreamViewModel`) without manual Stream open

**iOS (Flavor C — ADR-0029 foundation)**

- ActivityKit Live Activity extension + client manager
- Local start/update on Stream poke (burst >= 3); push-to-start + update token RPC (`0068`)
- Live Activity push alongside stream poke; locked-phone duplicate-tile + count-update fixes through build 1260
- **Flavor A suppression during Flavor C burst (Carl 2026-07-05, build 1269):** when `send-stream-notifications` will deliver a Live Activity push for a poke (`recent_count >= 3` + registered token targets), skip the redundant Flavor A mutable-content alert for that delivery. Flavor A still sends for sub-burst pokes (count 1–2) and as fallback if Live Activity APNs fail after suppression.
- **Locked tile app icon (build 1266+):** Lock Screen tile (device locked) shows bundled myClick app icon via `StreamLiveActivityExtension/Assets.xcassets` (`BrandIcon` / `BrandIcon-Dev` imagesets) — not the generic SF Symbol. Dynamic Island compact/expanded use the same asset for consistency. **Dev badge (build 1271+):** Debug `.dev` installs stamp **CFBundleVersion** (git commit count) on the home-screen icon and Live Activity brand icon — red banner, same style as the old "DEV" text. Generated at build time by `ios/scripts/generate-dev-icon-badge.sh`; iOS may cache the home-screen icon until reinstall.

**Server / edge**

- Migration **0062** — `push_tokens` table + `upsert_push_token` RPC
- Migration **0063** — approval notification delivery queue + Edge Function `send-approval-notifications`
- Migration **0064** — request-outcome notification enqueue on approve/reject paths
- Migrations **0066+0067** — inviter approval path (hub share non-admin inviter)
- Migration **0068** — live activity push tokens + `upsert_live_activity_push_token` RPC
- Shared APNs sender (`supabase/functions/_shared/app-notifications.ts` / `app-notifications-core.mjs`)
- Live Activity push routing in `send-stream-notifications` (update-token path + push-to-start retest fix @ `9ac2f4a8`)
- pgTAP tests for 0062–0064

## Staging setup

| Item | Value |
| --- | --- |
| Supabase project | `gjwsgizrruxhviuffhqj` (staging branch) |
| Migrations applied | `0062`–`0064`, `0066`, `0067`, `0068` |
| Edge Functions | `send-approval-notifications`, `send-stream-notifications` — redeploy after shared-module changes |
| Cron | `send-approval-notifications-every-minute` |
| Edge secrets | `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_PRIVATE_KEY_P8` |
| iOS bundle (dev) | `camera.myclick.ios.dev` — sandbox APNs environment |

Redeploy edge functions after shared-module changes:

```bash
cd supabase && supabase functions deploy send-approval-notifications --project-ref gjwsgizrruxhviuffhqj
cd supabase && supabase functions deploy send-stream-notifications --project-ref gjwsgizrruxhviuffhqj
```

## Device test results

| Check | Result | Build |
| --- | --- | --- |
| Admin approval-required push | Pass | 1200 |
| Requester outcome push | Pass | 1200 |
| Foreground banner (`willPresent`) | Pass | 1200 |
| Tap deep links (no notification actions) | Pass | 1200 |
| Inviter approval path (H9) | Pass | 1223 |
| H5 Stream poke + NSE thumbnail + tap-through | Pass | 1250 |
| Flavor B in-app live reload | Pass (built) | 4ee40c69 |
| Flavor C Live Activity tile + count update | Pass | 1260 |
| Flavor C visual polish (collage + island strip) | Pass | 1264 |
| Flavor C + redundant Flavor A on locked LS | Fail @ 1269 — fixed server-side same day | 1269 |
| Flavor A suppressed during Live Activity burst | Pending retest — server deployed, client unchanged | 1269 |

Carl confirmed build **1260**: Live Activity tile appears on burst and count updates on locked phone. Build **1264** ships the workshop-locked Flavor C UI spec. Build **1269** retest found **redundant Flavor A stream alerts** grouped below the Live Activity tile on a locked Lock Screen (tile OK; individual "New photos — N new" NSE notifications not wanted during an active burst). **Product decision:** suppress Flavor A for the same Click+burst window when Flavor C Live Activity is active. **Locked tile title "Photos arriving":** push-to-start sends opaque `clickName: ""` by design; the widget tries `StreamLiveActivityNameResolver` from App Group cache, but Secure Enclave / keychain access is unavailable to the extension while the device is locked, so the generic title is expected on remote push-to-start until unlock (local path resolves the Click name on-device).

## Files and commits

**Implementation commits (feat → integ merge tip `9ac2f4a8`):**

| SHA | Summary |
| --- | --- |
| `48de36cb` … `b2919cea` | Approval + outcome APNs foundation |
| `4ee40c69` | Flavor B — Stream poke → live in-app feed reload |
| `0e04745a` | ActivityKit Live Activity extension + client manager |
| `2749cb79` | Live Activity push tokens + server update path (0068) |
| `20b0be54` | Restore NSE thumbnails + tap prefetch |
| `e385b978` | NSE warm-cache hardening |
| `03381cb1` | Fix Live Activity count stuck after push-to-start |
| `926d4dc4` | Fix locked-phone duplicate Live Activity tiles |
| `1173addc` | Restore push-to-start after update-token routing regression |
| `9ac2f4a8` | Force push-to-start on in-window retest at count 3 |

**Key paths:**

- `ios/MyClick/Notifications/` — registrar, deep links, Stream prefetch, Live Activity manager
- `ios/StreamLiveActivityExtension/` — ActivityKit widget
- `supabase/migrations/0062_*.sql` … `0068_*.sql`
- `supabase/functions/send-stream-notifications/`, `send-approval-notifications/`

## Wave board status

Row **H** (`feat/app-notifications-foundation`):

- **intoInteg:** Merged @ `9ac2f4a8`
- **H1–H9, H20, H21:** Pass (foundation slice device-complete)
- **H5:** Pass — build 1250 @ `e385b978`
- **H20 (Flavor B):** Pass — built @ `4ee40c69`
- **H21 (Flavor C):** Pass — build 1260 @ `9ac2f4a8`
- **H10–H19:** Pending — offline-resilience follow-on

## Open next

**Foundation slice merged and device-complete.** Do not reopen approval-lane, H5 Stream, Flavor B, or Flavor C work unless device regression appears.

**Polish (2026-07-05 — visual spec implemented @ build 1264):**

- Flavor C Live Activity UI per `docs/mockups/live-activity-flavor-c-spec.html` — **locked: Click name + count + app icon** (bundled extension asset; dev icon in debug builds), unlocked 2×2 collage, island compact/expanded with same app icon, rolling last-4 local thumbs
- ~~Locked tile gray app-icon placeholder~~ — **fixed @ build 1287** — extension `@3x` asset slots + explicit `UIImage(named:in:)` from appex bundle + `MYCLICK_DEVELOPER` on extension target
- ~~Unlock collage missing after push-to-start~~ — **fixed @ build 1287** — `fetchAndStoreRecentThumbnails` on unlock (list_stream + display-cache fallback)
- ~~Unlock collage slow / never after background suspend~~ — **fix @ build 1313** — App Group `live-activity-recent-blob-ids.json` persists poke order while locked; unlock fast-path pushes ids to widget before JPEG fetch; `beginBackgroundTask` + high-priority unlock handler
- ~~Dynamic Island strip not newest-first~~ — **fix @ build 1313** — `makeContentState` no longer drops newest id when JPEG still loading; remote LA pushes that cleared `recentBlobIDs` restored from persisted cache on poke/unlock
- ~~Redundant Flavor A alerts during Flavor C burst~~ — **fixed @ build 1287** — batch ordering (count desc), active burst-window suppression, in-batch coalescing (`shouldSuppressStreamPokeForLiveActivity` + `live_activity_push_session` peek)
- ~~Live Activity tile missing @ build 1317 (Flavor A only)~~ — **fixed @ build 1318** — root cause: stale per-activity update token routed in-window LA to dead APNs token; server fell back to Flavor A with no push-to-start retry. Also confirmed staging needed redeploy of `1d7aceab` peek-session fix (session must advance only after LA APNs success). Fix: `buildLiveActivitySendAttempts` push-to-start fallback + purge invalid tokens on 410 + dispatch summary `liveActivitySkipReasons`.
- Locked push-to-start Click name on tile — **by design** until unlock (see device test results); no server-side name in Live Activity payload
- Per-Click notification mute UI (ADR-0029 gap)
- Photographer "go live" control + server-driven end push (foundation gaps documented in test script)

**Offline resilience (H10–H19):** separate slice — see `docs/handovers/2026-07-05-clicks-hub-offline-resilience-investigation.md`.

**Merge note:** integ also carries streaming prefs move from parallel work — no conflict on notifications paths; verify streaming dev entry still works after merge if needed.

## Skills for next session

| Skill | When |
| --- | --- |
| `wave-board` | Update row H if device feedback arrives |
| `homefit-ship-to-phone` / `homefit-install-device` | Device install only after Carl approves per-session |
| `manage-issues-intake` | Park scope expansions without derailing polish slice |
| Protocol-spec-first | Update ADR-0029/0030 before visual-spec changes that affect payload contracts |

**Convention:** Handovers live under `docs/handovers/` and are **not** added to `docs/library/library.json`.
