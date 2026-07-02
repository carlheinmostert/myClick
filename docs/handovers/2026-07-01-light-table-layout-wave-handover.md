# Handover — Light Table layout wave (2026-07-01)

*Build line: `feat/light-table-layout-ratios`. Supersedes the F5 `stripLiftForStreams` approach for vertical layout — see [light-table-layout-spec.md](../light-table-layout-spec.md).*

## Table of contents

- [Context](#context)
- [Consolidated issue list](#consolidated-issue-list)
- [Device-verify results (build 1115, 2026-07-01 evening)](#device-verify-results-build-1115-2026-07-01-evening)
- [Device-verify results (build 1128, 2026-07-02 morning)](#device-verify-results-build-1128-2026-07-02-morning)
- [New items raised this session](#new-items-raised-this-session)
- [Architecture decision — ADR 0032](#architecture-decision--adr-0032)
- [Owed by Carl](#owed-by-carl)
- [Branch + next steps](#branch--next-steps)

## Context

Device-feedback build **1104** carried the overnight merge wave (A+B+C) plus the locked five-band layout (7/2/51/2/38, B1=b1) and the Streams UI internal split (header 16% + two equal halves). Carl device-tested build 1104 against the layout mockup; the outer bands read correctly but the **Streams UI internals** did not — animation and click polls were not landing 50/50, and click polls were a single clipped horizontal row.

**Fix landed same day (still build 1104 commit count, uncommitted on branch):** `PublishBandRack` pinned to exact `bandHeight`; click polls use a **column-major grid** (up to 3 rows per column, horizontal scroll for additional columns). Carl confirmed the fix on device; **4+ destination horizontal scroll** not yet exercised.

### Build progression (2026-07-01)

- **Build 1112** (branch tip `be3e2065`) — LT-2 committed (`1a41f6c1`) + 5 in-wave fixes merged clean: F9/F9b (`f8e89c2e`, shared `ClickNameCache`), F6 + LT-3 part 1 (`7f6eac9c`), F15 (`6154d0bb`), F10 (`d690afb1`). 1972 unit tests pass. Installed on Carl's iPhone 17 Pro (OS 26.5.1).
- **Build 1113** (`129a208e`) — F9b debug instrumentation. **Crashed on launch** ("signing you in" → close): `F9bDebugLog` passed Swift tuples to `JSONSerialization`, which throws an uncatchable `NSException`.
- **Build 1114** (`d4cccfc3`) — crash fix (tuples → `[[String:String]]` dicts + `isValidJSONObject` guard). F9b debug logs flowing. Confirmed F9b still failing on device — "F14BDCBC" raw-id chip on the first photo only; other photos resolve correctly. **Root cause H3 confirmed (behavioural + indirect log):** the photo's frozen `contributingClickIDs` (ADR-0014) includes a Click Carl has since left; `ClickNameCache` only loads current membership (`list_my_clicks`), so the id doesn't resolve → raw 8-char prefix fallback. Cache-side logs showed F14BDCBC absent from all 5-id `rowsFetched` payloads. Chip-path logs missing (instrumentation was on camera/ring-nav surfaces, not the Light Table chip path) — H3 accepted on behavioural + indirect evidence.
- **Build 1115** (`063a6166`) — F9b **drop-the-band fix**: `LightTablePublishModel.validBands` now filters `frame.contributingClickIDs` to current-membership ids; a left Click's band simply doesn't render (fail-closed, no raw-id fallback). F9b instrumentation removed cleanly. 1972 tests pass. **Carl device-verified: F9b PASS, F15 PASS.** F6 FAIL, LT-3 FAIL, F10 almost (label needs hyphen).
- **Build 1116** — publish-failure debug instrumentation (separate worktree `debug/school-click-publish-failure`, off the F9b fix tip). **Publish failure RESOLVED via data fix (streaming enabled on the Click) — see #11.** Instrumentation can be cleaned up later. **Note: 1116 does NOT carry the F9b drop-the-band fix or the red-icon popup** — branched before those landed.
- **Build 1131** (branch tip `b31f389a` on `feat/light-table-layout-ratios`) — LT-3 publish-picker fix (`7232c473`, equivalent to `834fb8fc`) + #12 red-icon tap fix (`b31f389a`). F6/LT-3 instrumentation kept. **Installed on iPhone CHM** (`camera.myclick.ios.dev`, viewfinder build **1131**). Awaiting Carl device verify for LT-3 + #12.

### LT-3 root cause + fix (`834fb8fc`)

**Root cause:** Phase-2 publish-failure fix filtered `validBands` to `streaming_enabled=true` only. The server defaults `streaming_enabled=false` (migration 0052). Freshly-created Clicks therefore appeared in Hub ("here" via geo) but were silently dropped from the Light Table publish picker. Prior LT-3 union/decrypt fixes were real but insufficient — the streaming filter was the remaining gate.

**Fix (`834fb8fc`):**
1. `validBands` shows all frame-contributing bands (membership + family filter only).
2. Arming blocked when streaming off — dimmed chips in `PublishBandRack`, flash "Turn on streaming for this Click first".
3. Auto-enables streaming on peer/school Click create (`AccountProvisioner`).

**Carl verify notes:** Existing Clicks need streaming toggled ON once per Click (Hub → Click settings). OR capture a new photo after the fix so ADR-0014 frozen provenance includes the Click. Old photos without the Click in `contributingClickIDs` will not show that band regardless.

### Branches / worktrees in play

| Branch | Worktree | Tip | Contents |
|---|---|---|---|
| `feat/light-table-layout-ratios` | `lt-layout-code` | `3d6c2034` | Overnight integration complete — all wave items + F6/LT-3 fixes + F10 + LT-2b + Phase 2 publish + red-icon + F11b + F14. Build 1128 on device. |
| `feat/track5-f11b` | `myclick-track5-f11b` | `ff7ea8c6` | F11b animated matrix glyph. Not yet merged to layout branch. |
| `feat/track6-f14` | `myclick-track6-f14` | `e94778c5` | F14 peanut handles all surfaces. Not yet merged. |
| `feat/red-icon-error-popup` | `myclick-feat-red-icon-popup` | `4947623d` | Red-icon tap → error popup (off `063a6166`). Merge to layout branch dispatched. |
| `debug/school-click-publish-failure` | `myclick-debug-school-publish` | (build 1116) | Publish-path instrumentation for the school-Click failure investigation. **RESOLVED — root cause found (data fix); instrumentation can be cleaned up later.** Not merged. |
| `fix/cfbundleversion-tracks-current-project-version` | `myclick-fix-cfbundleversion` | `b564390c` | `CFBundleVersion` reads `$(CURRENT_PROJECT_VERSION)`. Off `staging`. Not yet merged to staging. |
| `docs/adr-click-store` | `myclick-adr-click-store` | `ce6cd1cf` | ADR 0032 (Accepted 2026-07-01). Off `main`. Not yet merged. |

## Consolidated issue list

| ID | Issue | Net effect | Build | Device status |
|---|---|---|---|---|
| **C** | Landscape camera Model B | Shutter anchored to physical bottom; preview upright both landscapes | 1104 | **Pass** — Carl 2026-07-01 |
| **F1** | Full-screen Heart safe-area | Heart clears Dynamic Island inset | merged PR #556 | **Pass** — Carl re-confirmed 2026-07-01 |
| **F5** | Publish dead gap (old lift) | **Superseded** by five-band layout spec | 1104 | Superseded — see LT-1 |
| **F6** | Create/enrol Done-to-root + auto-focus | Done should pop hub to root; create/enrol name auto-focuses | 1128 | **Partial pass — Carl device-verified 2026-07-02 morning.** Create Click path: Done + auto-focus **work**. Create place (within Click): auto-focus **works**, Done button **missing**. Same F6-H1 root cause flagged (`PremisesEditorView` env propagation) — dedicated investigation dispatched. Prior fail on 1115: Done button `isAvailable:false` + auto-focus `focusedAfterRaise:false`. |
| **F7** | Auto-track debug HUD | Removed from Stream | 1104 | **Pass** — Carl 2026-07-01 |
| **F8** | Frosted-backdrop text global grey | No chip, `.secondary` text | 1104 | **Pass** — Carl 2026-07-01 |
| **F9** | Hub blank names | Equatable + decrypt timing; no hub retry on cold-start | 1112 | **Pass — Carl device-verified 2026-07-01**. Shared `ClickNameCache` resolver; reloads on `refreshRoster()` (cold-start self-heal) + Click create/rename. |
| **F9b** | Light Table stream chip raw ID | Band names lookup live union only, not frame IDs | 1115 | **Pass — Carl device-verified 2026-07-01 evening** (drop-the-band). Root cause was H3: a photo's frozen `contributingClickIDs` included a Click Carl had left; cache only loads current membership. Fix `063a6166`: `validBands` filters to current-membership ids — left Click's band doesn't render. Long-term proper fix is ADR 0032 (tombstones for the provenance report). |
| **F10** | Streaming opt-in checklist + label | Recognition must not auto-enable streaming; checklist expanded on recognize opt-in; label "Opt-in" not "Stream" | 1128 | **Pass — Carl device-verified 2026-07-02** (build 1128). Label reads "Opt-in" (hyphenated). Server-side stale-`distribute` filed as [#559](https://github.com/carlheinmostert/myClick/issues/559). |
| **F11** | Matrix-waterfall Stream glyph | Custom monochrome matrix icon on Stream tab | 1104 | **Pass** — Carl 2026-07-01 |
| **F11b** | Animated matrix Stream glyph | Nav glyph: white matrix strokes stream downward, recycle from top | 1128 | **Pass — Carl device-verified 2026-07-02** (build 1128). Animated matrix Stream glyph streams downward and recycles from top. |
| **F12** | Signed-out card flash on restore | Gate suppresses soft-gate card | 1104 | **Pass** — Carl 2026-07-01 |
| **F13** | Light Table icon | Dropped — keep stacked photos icon | — | Dropped |
| **F14** | Peanut handles all surfaces | 60pt handles on Camera, Light Table, AND Streaming (both edges) | `e94778c5` | **Fix implemented, NOT in any device build** — branch `feat/track6-f14`. Awaiting merge + device verify (60pt handle on all surfaces + WRAP-mid-drag camera reveal + LT edge-drag vs filmstrip paging gesture priority). |
| **F15** | 3 depth dots + level semantics | L1=strip+streams; L2=double-tap fit; L3=pinch beyond; PillNavDepth breadcrumb | 1115 | **Pass — Carl device-verified 2026-07-01 evening**. Rewired `LoupeZoomLevel`→`PillNavDepth`; `DepthBreadcrumbView` fills dots up to current depth. |
| **F16** | Remove ⏻ off button | Surface tabs are in/out | 1104 | **Pass** — Carl 2026-07-01 |
| **F17** | Mode B import posture | Design-as-specced (ADR-0026) — Carl chose **B** | — | **Decided 2026-07-01** — B. ADR-0026 Accepted. Implementation is an engineering todo (Mode B batch lifecycle), not part of this wave. |
| **F18** | Dark frost streaming section | Dark rack + palette ink text | 1104 | **Pass** — Carl 2026-07-01 |
| **F19** | Portrait-lock Stream + Light Table | `OrientationGate` + AppDelegate | 1104 | **Pass** — Carl 2026-07-01 |
| **LT-1** | Five-band layout 7/2/51/2/38 | B1=b1 closes dead gap; Streams UI ~38% | 1104 | **Pass** — Carl compared to mockup |
| **LT-2** | Streams UI 50/50 + click polls grid | Equal animation/polls halves; up to 3 rows/column | 1104+fix | **Pass + committed** `1a41f6c1` |
| **LT-2b** | Click polls wrap (4+ destinations) | Left-to-right, then wrap to new lines | — | **Spec decided 2026-07-01: row-major wrap** (left-to-right, then wrap to new lines) — supersedes the column-major build in LT-2. Still **blocked on LT-3** (can't verify on device until LT-3 fix lands). ALSO requires capturing NEW photos after the Clicks exist (ADR-0014 frozen provenance). |
| **LT-3** | New Clicks missing from Light Table Streaming Clicks picker | New Clicks appear in Hub but not in Light Table Streaming section; restart doesn't help | 1131 | **Fix landed — awaiting device verify (`834fb8fc`).** Root cause: Phase-2 `validBands` filtered out `streaming_enabled=false` Clicks; server defaults streaming off (migration 0052), so freshly-created Clicks vanished from the picker while Hub still showed them "here". Fix: show all frame-contributing bands; dim chips when streaming off; block arming with flash; auto-enable streaming on peer/school Click create. **Carl must toggle streaming ON on existing Clicks OR capture a new photo after fix** — ADR-0014 frozen stamp still applies to old photos. [#558](https://github.com/carlheinmostert/myClick/issues/558) |
| **#12** | Red-icon tap → error popup | Tap delivery-fail glyph surfaces failure reason via alert | 1131 | **Fix landed — awaiting device verify.** `b31f389a`: badge moved above drag gesture, alert hoisted, F14 edge inset. Build 1128 fail: icon visible but not tappable (F14 gesture conflict). |
| **W9** | Photographer request/approve | Needs second account | — | **Blocked** — multi-device, Carl later |

Feedback-wave items passed with no action (prior session): W4, W5, W7, W8, W11, W12, W13, W20.

## Device-verify results (build 1115, 2026-07-01 evening)

| # | Item | Issue | Result |
|---|---|---|---|
| 1 | Cold-start Hub shows Click names | F9 | ✅ Pass |
| 2 | F14BDCBC band no longer renders (drop-the-band) | F9b | ✅ Pass |
| 3 | Same chip in RingNav-hosted context | F9b | ✅ Pass (covered by #2) |
| 4 | Create/enrol name field auto-focuses + selects-all | F6 | ❌ Fail — root cause logged (auto-focus `focusedAfterRaise:false`); fix pending dispatch |
| 5 | Done pops Hub to root | F6 | ❌ Fail — **Done button is nowhere to be seen**; root cause logged (`isAvailable:false`); fix pending dispatch |
| 6 | New Clicks in Streaming picker without restart | LT-3 | ❌ Fail — root cause logged (`refreshRoster.unionResult` excludes new Click + `onCreated` fires twice); fix pending dispatch |
| 7 | Opt-in→out→re-recognise: no auto-enable, label "Opt-in" | F10 | ⚠️ Almost — label must be **"Opt-in"** (hyphenated), not "Opt in" |
| 8 | Depth dots L1/L2/L3 + breadcrumb | F15 | ✅ Pass |
| 9 | Click polls grid 3 rows/column | LT-2b | ❌ Blocked on LT-3 — spec decided (row-major wrap, supersedes column-major); needs new photos (ADR-0014) |
| 10 | 4+ destinations horizontal scroll | LT-2b | ❌ Blocked on LT-3 (spec decided: row-major wrap) |
| 11 | Publish to "New school Click" succeeds | NEW | ✅ Pass — resolved by enabling streaming on the Click (data fix). Root cause: `streaming_enabled=false` with `can_capture=true`; client mapped the 403 to a misleading "not a member". Phase 2 code fixes (error mapping + band filtering) dispatched. |
| 12 | Tap red delivery-fail icon → error popup | #12 | ⏳ In build 1128 — **fail on 2026-07-02** (see build 1128 verify section) |

## Device-verify results (build 1128, 2026-07-02 morning)

| # | Item | Issue | Result |
|---|---|---|---|
| 1 | Create Click: Done pops to root + name auto-focuses | F6 | ✅ Pass — Create Click path works (Done + auto-focus) |
| 2 | Create place (within Click): auto-focus + Done | F6 | ⚠️ Partial — auto-focus **works**, Done button **missing**. Investigation dispatched (`PremisesEditorView` env propagation; same F6-H1 root cause flagged but not fixed) |
| 3 | New Clicks in Hub + Light Table publish picker after restart | LT-3 | ❌ Fail — many new Clicks show **"here"** in Hub after restart; do **not** appear as publish targets. Prior `decryptedOKClickIDs` fix insufficient for publish path — investigation dispatched |
| 4 | Tap red delivery-fail icon → error popup | #12 | ❌ Fail — red icon **visible** but **not tappable**; no error popup. Investigation dispatched (possible F14 gesture conflict) |

## New items raised this session

- **Publish to "New school Click" — RESOLVED (data fix)** — root cause: `streaming_enabled=false` with `can_capture=true` on the Click; the publish RPC returned 403, which the client mapped to a misleading "not a member" error. Fix: enabled streaming on the Click (data fix). Phase 2 code fixes (proper 403 error mapping + band filtering so a non-streaming Click doesn't render as a publish target) dispatched on the layout branch. Build 1116 instrumentation can be cleaned up later.
- **Red-icon tap → error popup (#12)** — implemented on `feat/red-icon-error-popup` (`4947623d`), merged to layout branch for build 1128. Surfaces the actual failure reason (e.g. "group key out of date — re-sync") via a standard `.alert` matching the Light Table's existing pattern. The failure reason was previously discarded (only a boolean `.failed` flag); now plumbed through `LightTableFlowingGlyph.failureReason`. **Carl decided 2026-07-01:** drop the transient banner for the failed case — the popup is the durable surface. **Carl device-verified 2026-07-02 morning (build 1128): FAIL** — red icon visible but not tappable; no error popup (F14 gesture conflict). **Fix landed `b31f389a` (build 1131):** badge above drag gesture, alert hoisted, F14 edge inset — awaiting device verify.
- **#559 — server-side stale `distribute`** — filed. `opt_out_person` (migration 0007) doesn't clear `optin.distribute`; `opt_in_person` revive preserves stale `distribute=true`. The F10 client fix masks it for re-recognition; the server row stays stale for `LightTablePublishModel.swift:92` `distributeByClick` + future admin reports. Future sprint — data-flow contract change requiring PROTOCOL.md/ADR + migration.
- **#558 — LT-3** — filed; covered in-wave by the LT-3 part-1 fix attempt (which failed on device).
- **CFBundleVersion project-config fix** — `fix/cfbundleversion-tracks-current-project-version` (`b564390c`), off `staging`. `project.yml` `info.properties` now sets `CFBundleVersion: $(CURRENT_PROJECT_VERSION)` + `CFBundleShortVersionString: $(MARKETING_VERSION)`. Built bundle reads `623` (was `1`). 1082 tests pass. **Not yet merged to staging.** Pre-existing repo-hygiene issue flagged: `BuildInfo.swift` + `BuildNumber.xcconfig` are git-tracked despite "do not commit" headers — filed as an issue.

## Architecture decision — ADR 0032

**ADR 0032 — An eager, offline-first, single-source-of-truth client Click store** (Accepted 2026-07-01, on `docs/adr-click-store`, tip `ce6cd1cf`, off `main`). Carl's architectural direction, confirmed by the F9b H3 root cause: replace the five lazy per-surface Click loaders + `ClickNameCache` with one eager, offline-first store loaded once at session restore, kept current by **Supabase realtime push + foreground-event reconcile (never a timer — stated explicitly §2.2)**, with tombstones for left Clicks so historical photos + the provenance report still resolve.

**Carl's two resolved decisions (2026-07-01):**
1. **Tombstone retention** — shreds ONLY when a photo is **retention-removed** (not on "develop" — "developed" no longer means anything as a state; the repo already retired "develop" as a verb per `EncryptedPocketStore.swift:267`). The ADR specifies a retained Click-ref index + `PHPhotoLibrary` change observer to detect Apple-Photos removal (the repo has no post-switch-off Apple-Photos tracking today).
2. **Stale-indicator UX** — a **per-surface dot** (not banner / toast / none).

**§2.6 added (Carl's principle):** publish picker (action surface) = current-active-Clicks-only, drop-the-band for left Clicks — applies identically to Mode A Light Table streaming section AND Mode B import publish picker. Provenance report (audit surface) = all contributing Clicks with tombstones. The store exposes two views: `currentActiveClicks(forPhoto:)` + `allContributingClicks(forPhoto:)`. Edge case (c) — user still a member but lost `can_capture` — flagged open in §6 #3 for implementation.

**Accepted 2026-07-01.** Status flip committed separately. The 200-Click A14 cold-start decrypt cost still needs benchmarking before ship (§2.4).

## Owed by Carl

- **F6 create-place Done** — build 1128 partial pass: Create Click path works; create-place auto-focus works but Done missing. Dedicated investigation dispatched (`PremisesEditorView` env propagation / F6-H1). Await fix + re-verify.
- **LT-3 publish picker** — **Fix landed `834fb8fc` (build 1131).** Root cause: streaming filter hid non-streaming Clicks. Carl must enable streaming on existing Clicks OR capture new photo (ADR-0014). Awaiting device verify.
- **#12 red-icon popup** — **Fix landed `b31f389a` (build 1131).** Badge moved above drag gesture, alert hoisted, F14 edge inset. Build 1128 fail: icon visible, not tappable. Awaiting device verify.
- **LT-2b spec decision** — **Decided 2026-07-01: row-major wrap** (left-to-right, then wrap to new lines). The LT-2 layout spec doc updates with the code (triggering-feature-owns-its-spec rule). Still blocked on LT-3.
- **F10 label fix** — confirm "Opt-in" (hyphenated) is the final string; one-line text change. Not yet device-verified on build 1128.
- **ADR 0032** — **Accepted 2026-07-01** (status flip committed separately).
- **Red-icon popup double-signal** — **Decided 2026-07-01:** drop the transient banner for the failed case; popup is the durable surface.
- **#12 red-icon tap fix** — `b31f389a` on layout branch tip: badge above drag gesture, alert hoisted, F14 edge inset. Build 1131 dispatched for device verify.
- **CFBundleVersion merge** — Carl lifting the staging required check on `fix/cfbundleversion-tracks-current-project-version` (`b564390c`); re-push pending.
- **F17** — decided (B); implementation is an engineering todo outside this wave.
- **Repo-hygiene** — `BuildInfo.swift` + `BuildNumber.xcconfig` git-tracked despite "do not commit" headers. Issue filed.

## Branch + next steps

- **Main wave branch:** `feat/light-table-layout-ratios` (`lt-layout-code` worktree, tip `b31f389a`, LT-3 fix `834fb8fc`, build 1131). Device build dispatched for LT-3 + #12 verify.
- **Debug branch (merged):** `debug/f6-lt3-createflow` merged into layout branch at `3d6c2034` (F6 Done+auto-focus + LT-3 live union). Instrumentation kept on build 1128.
- **Debug branch (resolved):** `debug/school-click-publish-failure` (build 1116, instrumented). **Publish failure RESOLVED via data fix (streaming enabled on the Click).** Instrumentation can be cleaned up later — no longer the active investigation.
- **Unmerged doc/config branches:** `docs/adr-click-store` (`ce6cd1cf`, ADR 0032 Accepted 2026-07-01, off `main`); `fix/cfbundleversion-tracks-current-project-version` (`b564390c`, off `staging`).
- **Next session priorities:**
  1. **Await investigation fixes** for F6 create-place Done (`PremisesEditorView` env), LT-3 publish path (Hub "here" + empty picker), and #12 red-icon tap (F14 gesture conflict). Re-verify on next device build.
  2. Device verify remaining build-1128 items not yet exercised: F10 label, F11b, F14 peanut handles, LT-2b row-major (blocked on LT-3), Phase 2 publish fixes.
  3. Implement the eager Click store (ADR 0032, Accepted) on its own branch off `staging` — replaces `ClickNameCache` + per-surface loaders; benchmark the 200-Click A14 cold-start decrypt cost (§2.4) before ship.
- **Spec home:** [docs/light-table-layout-spec.md](../light-table-layout-spec.md) + [mockup](../mockups/light-table-layout-spec.html).
