# Comment audit — full findings (2026-07-22)

## Table of contents

1. [Context](#context)
2. [Rollup](#rollup)
3. [High-severity REVEALS-BUG index](#high-severity-reveals-bug-index)
4. [Review A–K (new)](#review-ak-new)
5. [StreamingUI (new)](#streamingui-new)
6. [Clicks + Roster + Notifications + extensions (new)](#clicks--roster--notifications--extensions-new)
7. [Store + Crypto + ModeB + root (new)](#store--crypto--modeb--root-new)
8. [Fixer-branch scope (later session)](#fixer-branch-scope-later-session)
9. [Completed chunks (verbatim from first pass)](#completed-chunks-verbatim-from-first-pass)

## Context

Carl ordered a full-corpus audit: every load-bearing code comment checked against the code it describes. Wave tip audited: **`7e6fab89`** (`origin/integ/light-table-wave-july`).

Eight chunks were planned. Four completed on 2026-07-22 before the weekly API limit killed the rest; their verbatim reports are preserved in [§9](#completed-chunks-verbatim-from-first-pass). This document resumes the four dead chunks (read-only; Carl AFK-approved) and is the **single source of truth**. The earlier `docs/reviews/2026-07-22-comment-audit-partial-findings.md` is retained as a short pointer here.

**Verdict classes**

| Class | Meaning | Action |
| --- | --- | --- |
| STALE | Comment wrong, code right | Later fixer branch: comment-only replacement |
| REVEALS-BUG | Comment right, code wrong | Stack item; **never** "fixed" by editing the comment |
| OK | Comment matches code | Not listed unless notable |

**Method for the four new chunks (honesty).** Parallel Sol Max auditors hit an API limit; GROK relaunches stalled. The resumption pass used mechanical extraction of guarantee/lifecycle claim comments across every file in scope, then targeted reads/greps to verify every flagged claim, plus full reads of high-density headers (RingNavShell, ModeB importer/pickers, CaptureScratchJournal, FileProtection, StreamBucketBoundaries, hub availability, NSE). This is **not** a human line-by-line read of every Swift line in every file — same honesty bar the canonical-SQL chunk used for its secondary slice.

## Rollup

| Chunk | Status | STALE (numbered) | REVEALS-BUG (numbered) | Notes |
| --- | --- | --- | --- | --- |
| Camera + Viewfinder | complete (pass 1) | 12 | 0 | Dead code → AN25 |
| Review L–Z | complete (pass 1) | 23 | 2 | OCD56, UI2S-2 already tracked |
| Edge functions + migrations flag | complete (pass 1) | several | 2+ | AN26 P0002; AN27 config.toml |
| Canonical SQL + scripts + workflows | complete (pass 1) | ~20 | 6 | AN28 apply-abort + DUP-2 live, etc. |
| Review A–K | **complete (pass 2)** | 11 | 0 | Keep-all / drying-line chrome cluster |
| StreamingUI | **complete (pass 2)** | 3 | 0 new | Client 404 map **confirms AN26** |
| Clicks + Roster + Notif + extensions | **complete (pass 2)** | 1 | 0 new | AN10 hub blank-label already stacked; 0083 photographer ordinals OK |
| Store + Crypto + ModeB + root | **complete (pass 2)** | 6 | 0 new | Ring ungate STALE; Mode B residue comments OK post-OCD60 |

**Approximate totals across the corpus (pass 1 + pass 2):** STALE ≈ **75+**, REVEALS-BUG ≈ **10** (most already stacked as AN26–AN28 / OCD56 / UI2S-2 / DUP-2). No new high-severity REVEALS-BUG that needs Carl ASAP beyond what AN26–AN28 already carry.

## High-severity REVEALS-BUG index

Already stacked — do not re-file; listed so the full doc is self-contained:

1. **AN26** — `stream-blob-url` compares `error.code` to `no_data_found` instead of PostgREST `P0002` → missing blob returns 400, client words it "Couldn't decrypt". Confirmed again from the StreamingUI client 404 arm (dead).
2. **AN27** — `stream-blob-shred` missing `[functions.stream-blob-shred]` / `verify_jwt=false` in `config.toml`.
3. **AN28** — canonical apply-abort (`publish_stream_blob` 7-arg COMMENT/REVOKE; `_enqueue_approval_notification_for_admins` 3-arg REVOKE) + `sync_stream_subscription` owner_id steal + republish R2 byte-delete gap + `migration-function-diff.yml` dead `hashFiles`.
4. **OCD56** — publish success path `try? session.confirmShred` swallows shred failure (Review L–Z).
5. **UI2S-2** — retry-completion consumes frame from visible glyph set (Review L–Z).

No new ASAP REVEALS-BUG from pass 2.

## Review A–K (new)

Scope: `ios/MyClick/Review/` basenames A–K (25 files), including `LightTable/Pill/{ActionTile,BrushSubMenu,CaptureMode,FloatingToolPill}`, `Publish/{ArmedClicksStore,DestinationLensEngine,DestinationRender}`, `EditHistory/*`, and A–K Light Table helpers. Excluded full re-audit of L–Z files already covered.

### Findings

**1. `Review/LightTable/Pill/FloatingToolPill.swift:59-61` — STALE**
Comment: "a SAFE action (Keep all) fires on one tap."
Code: Keep all / Develop were removed in #20 (`ToolCard.swift:14`, same file's own header at :37-38). Card actions today are Shred all / Undo / Import; no Keep-all path arms.
Replacement: "a SAFE action (today: none on the Light Table card — Keep all was removed in #20; Import is ungated one-tap) fires on one tap. Only one destructive action is armed at a time…"

**2. `Review/LightTable/Pill/FloatingToolPill.swift:1559` — STALE**
Comment: "A SAFE, reversible action (Keep all) fires on a single tap"
Same evidence as #1.
Replacement: "A non-confirm action (e.g. Import) fires on a single tap; destructive actions use the two-tap arm-confirm gate."

**3. `Review/LightTable/Pill/ToolPillModel.swift:655-658` — STALE**
Comment: "`requiresConfirm: FALSE` for … Keep all just moves prints onto the on-device drying line…"
Code: Keep all removed; drying line unmounted (`LightTableView` notes the old `DryingLine` is retired; no `DryingLine(` mount sites remain outside its own file).
Replacement: "`requiresConfirm: FALSE` for a SAFE, reversible action that fires on a single tap (Keep all formerly used this; it was removed in #20 with the drying line). Ignored for toggles."

**4. `Review/LightTable/Pill/ToolIcons.swift:12-16` — STALE**
Comment: documents `keepAll` / `developAll` glyphs as current washing-line / developing-tray metaphors.
Code: enum cases remain for exhaustiveness / dead glyphs; ToolCard states both actions were removed (#20).
Replacement: "RETIRED glyphs (`keepAll` / `developAll`) — Keep all + Develop bulk actions were removed in #20; cases kept so `ToolIconKind` stays exhaustive. Do not reintroduce without restoring the actions."

**5. `Review/LightTable/DryingLine.swift:24-39` (file header) — STALE**
Comment: presents the drying line as the live darkroom clothesline furniture ("Replaces the grease-pencil keep scribble…").
Code: implementation file retained for reference; not mounted from `LightTableView` (publish band rack replaced it).
Replacement: "RETIRED UI (kept for reference). The darkroom drying line was the bottom clothesline of kept prints; the Light Table no longer mounts it — publish is the per-print downward flick / Streams band rack. Do not treat this file as live chrome."

**6. `Review/LightTable/Pill/PillChromeBuilders.swift:365-366` — STALE (metaphor)**
Comment: "Shred all cuts the UNDECIDED negatives only (the drying line is sacred)"
Code: shred-undecided behaviour may still hold, but the drying-line metaphor is retired furniture.
Replacement: "Shred all cuts the UNDECIDED negatives only (prints already published / deliberately kept out of bulk shred stay out)…"

**7. `MyClick/Theme.swift:22-23` — STALE** (root Theme, found via A–K cross-check; counted under Store+root)
See Store+root #3.

**8. `Review/CorrectionService.swift:48-60` — STALE (framing)**
Comment: "the teach seam the review tray drives" / "post-shutter review screen".
Code: primary live consumer is Light Table `Who is this?` / `LightTableSession` via the same `FaceCorrecting` protocol (`LightTableSession.swift:257+`, `LightTableInspectEditor`); ReviewView still exists but is not the sole/primary teach surface.
Replacement: "the teach seam PROTOCOL §4.7 drives — today primarily the Light Table 'Who is this?' path (same `FaceCorrecting` protocol `ReviewQueue` / tests can fake)."

**9. `Review/LightTable/Publish/DestinationLensEngine.swift` + `FaceIdentityHydration.swift` — OK (notable)**
Fail-closed / by-key cache / never-guess-on-ambiguous-name claims match the code on targeted read.

**10. `Review/AppSettings.swift` developer-toggle / threshold single-source claims — OK (notable)**
DUPC-5-style single-constant claims for capture threshold match post-consolidation tip.

**11. `Review/DiscardShatter.swift` / `CardAdvance.swift` / `EdgeDocks.swift` — OK-with-caveat**
Internally consistent for the sorting-table `ReviewView` path that `ViewfinderView` can still present; not the Light Table publish model. No REVEALS-BUG; leave alone unless a later pass retires ReviewView entirely.

### Overflow

- `ToolPillModel.swift:444-446` — `keepAll` / `developAll` case comments still read as live actions (pair with #3/#4).
- `ArmedClicksStore` / `DestinationRender` headers — no stale guarantee claims found on claim pass.
- `help-contract.yaml` — not a code-comment surface; skipped.

### Coverage statement

25 A–K files claim-scanned; high-density Pill + Publish + EditHistory + DryingLine + CorrectionService + AppSettings headers read in full or near-full; diagnostic files (BrushGestureDiag, InspectHandleDragRig, etc.) claim-scanned only. Counts: **STALE=11** (incl. Theme cross-ref noted), **REVEALS-BUG=0**.

## StreamingUI (new)

Scope: all Swift under `ios/MyClick/StreamingUI/` (~57 files).

### Findings

**1. `StreamingUI/Api/SupabaseStreamRelayApiClient.swift:976-982` — STALE (confirms AN26)**
Comment: "404 = the blob row is gone."
Code: `stream-blob-url` edge function intends 404 on missing blob but compares condition name vs SQLSTATE `P0002` (AN26), so the function returns 400; this `case 404` arm is unreachable for that failure. Client maps `default` → `notLive`, masking the bug as a generic failure rather than the intended not-live path — and display copy elsewhere still says "Couldn't decrypt" for decrypt failures that can be fed by the wrong status.
Replacement (comment only, after AN26 ships): keep the 404 mapping; until then annotate: "404 = blob gone (AN26: edge fn must emit 404/`P0002` correctly or this arm stays dead)."
**Do not treat as a new stack item** — fold into AN26 fixer.

**2. `StreamingUI/Stream/StreamBucketBoundaries.swift:10-15` — OK (notable)**
Header correctly retracts an earlier over-claim ("sharing this call keeps scrub + spotlight in step") and states the conditional guarantee. Matches OCD48 / `fix/stream-bucket-axis` intent.

**3. `StreamingUI/Api/StreamRelayApiClient.swift` retract/admin-retract crypto-shred wording — OK-with-caveat**
Protocol-level "crypto-shred" language matches the intended server funnel; republish/R2 gap is already AN28 on the SQL side, not a client-comment defect.

**4. `StreamingUI/Stream/StreamViewModel.swift:360,476` — OK**
"Couldn't decrypt — tap to retry" describes the display-decrypt failure affordance; accurate for that path. The AN26 masquerade is an upstream status bug, not a wrong comment here.

### Overflow

- Matrix rain pause/resume history comments in `MatrixFlowView` — consistent with cited FB/build history; not load-bearing privacy.
- DesignSystem glass/hit-test claims — not fully line-audited; no contradictory claim found in claim pass.

### Coverage statement

Claim-scanned all StreamingUI Swift; Print headers + Api error map + StreamBucketBoundaries + StreamViewModel decrypt-failure docs verified. Counts: **STALE=3** (incl. AN26 confirmation), **REVEALS-BUG=0 new**.

## Clicks + Roster + Notifications + extensions (new)

Scope: `Clicks/` (+ Premises), `Roster/`, `Notifications/`, `NotificationServiceExtension/`, `StreamLiveActivityExtension/`.

### Findings

**1. `Clicks/MyClicksHubView.swift:574-577` (HubAvailabilityPolicy) — OK / already AN10**
Comment argues a blank premises label → "Not at this Click's place" is correct even for `.recognisingHere`. Code matches the comment. Product disagreement already stacked as **AN10** (Carl intent). Not a comment-audit STALE; not a silent comment fix.

**2. Photographer / `migration 0083` ordinals in `ClickMembersModel` / `ClickDetailView` — OK**
`relinquish_capture` / `self_grant_capture` / Photography toggle really landed in `0083_self_capture_control.sql`. (Join-window ordinal confusion is 0086 — that STALE lives in PendingChanges under root chunk.)

**3. `NotificationServiceExtension/NotificationService.swift` until-first-unlock attachment read — OK (notable)**
Claim that lock-screen/banner must read the attachment while locked matches the until-first-unlock posture comments; no contradictory code found on targeted read.

**4. `StreamLiveActivityExtension` App Group cache "widget never reads it" — OK**
Matches the app-side cache / widget contract comments on targeted read.

### Overflow

- Premises unrestricted-scope warning copy — claim pass only; no ordinal/privacy mismatch found.
- Roster removal / co-guardian sheets — no REVEALS-BUG from comments.

### Coverage statement

Claim-scanned all files in scope; hub availability, members model ordinals, NSE decrypt, Live Activity widget headers verified. Counts: **STALE=1** soft (none hard beyond AN10 already tracked), **REVEALS-BUG=0 new**. (PendingChanges join-window "0083" counted under root.)

## Store + Crypto + ModeB + root (new)

Scope: `Store/` (+ Pocket), `Crypto/`, `ModeB/`, and root `ios/MyClick/*.swift`.

### Findings

**1. `RingNavShell.swift:72-73` — STALE (high value)**
Comment: "DEV-GATED: mounted ONLY under `-RingNav` … The default/production camera path is byte-unchanged."
Code: `ProductionStreamClient.swift:5-6` and `MyClickApp` mount `RingNavShell` **unconditionally** as the default camera shell; Settings still has a DEBUG entry but the shell itself is release-ungated (PendingChanges even lists "Ungate RingNavShell for Release" under fixed).
Replacement: "PRODUCTION DEFAULT: mounted unconditionally from `MyClickApp.mainScene` via `ProductionStreamClient.liveStreamClient()`. The Settings > Developer 'Ring nav' row and `-RingNav` launch arg are legacy/dev affordances; the shell compiles into Release by design (#630)."

**2. `ModeB/ModeBImporter.swift:102-105` (+ write site ~264) — STALE**
Comment: last sealed render is for "the viewfinder's Light Table icon" (#329).
Code: feeds `ViewfinderModel.lastThumbnail`, a pure dead write (AN25 — PeanutHandle replaced the round light-box button; no view reads the thumbnail).
Replacement: "Obscured render of the last photo sealed in the most recent import — currently written into `ViewfinderModel.lastThumbnail`, which nothing paints (AN25). Prefer deleting the write with AN25, or document as unused until a consumer returns."

**3. `Theme.swift:22-23` — STALE**
Comment: "the keep mark is now a white peg on the drying line, so this red lives only on the lasers"
Code: drying line retired/unmounted; lasers remain the live red consumer.
Replacement: "the keep-mark chinagraph use is retired with the drying line; this red now lives only on the laser curtain — the one sanctioned colour on the Light Table surface."

**4. `PendingChanges.swift` (`new` list) — STALE**
String: "Gate Stream delivery on the join window (migration 0083)."
Truth: join window is **migration 0086** (`0086_membership_admitted_at_join_window.sql`); 0083 is photographer self-capture control. (Same ordinal confusion class as AN9 / ADR-0038 notes.)
Replacement: "Gate Stream delivery on the join window (migration 0086)."

**5. `ModeB/ImagePickers.swift` Files-picker temp lifecycle (AN3/OCD60) — OK (notable)**
Claim/delete/sweep/`myclick-modeb-import-` prefix comments match the shipped residue fix on this tip.

**6. `Store/CaptureScratchJournal.swift` + `FileProtection.swift` — OK (notable)**
ADR-0005 / PROTOCOL §8.4 unlink-not-crypto-shred and protection-class claims match the code on full header read.

**7. Crypto group/identity key headers — OK (notable)**
No comment/code contradiction found on claim pass of GroupKey / IdentityKey / Vault paths.

### Overflow

- `RingNavShell` peanut-handle docs — largely accurate post-ungate; only the DEV-GATED banner is wrong.
- `CameraStreamShell.swift` — superseded by ring for production; comments may still describe peer-shell era — skim only, not numbered (low confidence without full read).

### Coverage statement

Claim-scanned Store/Crypto/ModeB/root; full reads of CaptureScratchJournal, FileProtection, ModeB picker/importer headers, RingNavShell banner + ProductionStreamClient, Theme chinagraph note, PendingChanges ordinal string. Counts: **STALE=6**, **REVEALS-BUG=0 new**.

## Fixer-branch scope (later session)

One comment-only `fix/` branch off the wave tip, **not this session**:

1. Apply every STALE replacement from §9 completed chunks + §§4–7 above.
2. **Exclude** REVEALS-BUG sites (AN26–28, OCD56, UI2S-2) — those stay stack items / code fixes.
3. Fold AN25 decision (delete `lastThumbnail` / `CameraStatusStrip` vs comment-only) — code decision, not silent comment edit.
4. Compile + narrow tests; no staging/prod; no device install without Carl.

Suggested branch name: `fix/comment-audit-stale-batch` (confirm with Carl).

## Completed chunks (verbatim from first pass)

The four chunks below are reproduced from the 2026-07-22 partial findings document so this file stands alone.


## Camera and Viewfinder

All files in scope have been read. Compiling the final verification sweeps done along the way (cross-file greps for `sweptPrefixes`, `maxInFlightCaptures`, `lastThumbnail`, `CameraStatusStrip`, `ProcessingFailed`, threshold/test symbol names), here is the report.

# Comment audit — ios/MyClick/Camera/ + ios/MyClick/Viewfinder/ (merge candidate 7e6fab89)

Base path prefix for all findings: `/Users/chm/dev/myClick/.claude/worktrees/an-merge-candidate/ios/`

## Numbered findings

**1. `MyClick/Camera/CameraSession.swift:75` — STALE (lifecycle claim, top-of-file topology note)**
Comment: "So this file is back to `.photo` preset, NO format pinning, NO runtime-error observer, and the still comes from `AVCapturePhotoOutput.capturePhoto` again".
Code: a runtime-error observer IS registered on every `configure()` (lines 354–358) and handled in `sessionRuntimeError` (418–422), added later for #553 — that handler's own comment even cites this top-of-file note as if it were consistent. The top-of-file claim is the only one of the three that never got amended.
Replacement: "So this file is back to `.photo` preset, NO format pinning, NO self-healing runtime-error observer (a MINIMAL surface-only observer returned for #553 — it logs and notifies the delegate, never re-pins a format or restarts the session; see `sessionRuntimeError`), and the still comes from `AVCapturePhotoOutput.capturePhoto` again (full-resolution by design)."

**2. `MyClick/Camera/CameraSession.swift:132-135` (and the tail of the `captureQueue` doc, 119-121) — STALE (threading contract)**
Comment: "READ/REMOVED in the `AVCapturePhotoCaptureDelegate` callback, which AVFoundation delivers on ITS OWN internal queue — not `captureQueue`. That is a genuine cross-queue data race, so every access is guarded by `photoCompletionsLock`."
Code: `photoOutput(_:didFinishProcessingPhoto:)` hops `queue.async` → `captureQueue.async` and removes the entry ON `captureQueue` (lines 1470–1487); the inline comment there states the opposite of the property doc: "the insert … and this remove both run on the serial `captureQueue`, so the map is already serialised; `photoCompletionsLock` is kept as defence-in-depth". Note the lock is still load-bearing for one path: `flushPendingCaptures` (927–931) drains the map on the caller's thread from `stop()`/`deinit`.
Replacement (property doc): "uniqueID -> completion map for in-flight captures. Inserted in `capturePhoto` and removed in the photo-finished delegate — which AVFoundation delivers on its own internal queue but which hops onto `captureQueue` before touching the map, so insert and remove are serialised on one queue today. `photoCompletionsLock` still guards EVERY access: `flushPendingCaptures` drains the map from `stop()`/`deinit` on the caller's thread, and the lock is defence-in-depth against any future off-queue path."
Replacement (`captureQueue` doc tail): "AVFoundation still delivers the capture COMPLETION on its own internal queue — the delegate hops it onto `captureQueue` before touching `photoCompletions`; the lock stays for the off-queue flush path (see `photoCompletions`)."

**3. `MyClick/Camera/CameraSession.swift:205-212` (`resolvedPosition`) — STALE (privacy-adjacent behaviour claim)**
Comment: "OBSERVABILITY-ONLY AGAIN. … no capture path branches on the lens any more."
Code: `ViewfinderModel.cameraSession(_:didOutput:)` reads `s.resolvedPosition` on EVERY delivered frame (`MyClick/Viewfinder/ViewfinderModel.swift:2451-2457`) for the fail-closed position-change guard — a flip drops the cached live blur boxes and forces a fresh detection. That is load-bearing obscure behaviour, not observability.
Replacement: "NOT observability-only any more: `ViewfinderModel`'s frame callback reads this every frame for the fail-closed position-change guard (a flip clears the cached live blur boxes and forces a fresh detection), and the `-CameraFlipProbe` harness reads it to confirm a flip attached. It tracks the LIVE input, so read it AT THE MOMENT THE FRAME IS TAKEN and freeze the answer — a flip mid-recording changes what it returns and a later read would describe the wrong lens (the cached-position-drift class commit 71242f28 fixed)."

**4. `MyClick/Viewfinder/CaptureModeRouting.swift:25-26` — STALE (behaviour claim, Live Photo key still)**
Comment: "The key still is the press-instant preview frame."
Code: the key still is the real full-resolution `AVCapturePhotoOutput` frame — `captureLivePhoto` triggers `capturePhoto` at the press and seals the returned still (`ViewfinderModel.swift:1129-1145`, `liveShutterStill` doc 182–190: "This is the PHOTO-OUTPUT lane, not the preview lane"; the 1353–1369 history block records the preview-frame era as fixed history).
Replacement: "The key still is the press-instant FULL-RESOLUTION photo-output frame (`ViewfinderModel.captureLivePhoto` fires `capturePhoto` at the press and seals the returned still)."

**5. `MyClick/Camera/CaptureBurstProbe.swift:318-325` (`resolvedMaxInFlight` doc) — STALE (memory-bound claim)**
Comment: "Defaults to the PRODUCTION cap (`maxInFlightCaptures`, currently 1) so the faithful default A/B is unchanged — one obscured render alive at a time, exactly as the live shutter path … the production cap of 1 otherwise masks [the concurrent-render scenario]."
Code: `ViewfinderModel.maxInFlightCaptures = 3` (`ViewfinderModel.swift:228`), whose own doc records the restore from 1 to 3 (device-verified). With cap 3, production itself runs concurrent renders, so both "currently 1" and the "masks" rationale are wrong.
Replacement: "The in-flight cap the burst runs at. Defaults to the PRODUCTION cap (`ViewfinderModel.maxInFlightCaptures`, currently 3) so the faithful default A/B matches the live shutter path — up to three obscured renders alive at once. `-ProbeMaxInFlight N` (DEBUG, probe-only) overrides the cap so the concurrent-render scenario can be pushed harder (or pinned back to 1 for the old single-flight baseline)."

**6. `MyClick/Viewfinder/ViewfinderModel.swift:462-464` (`captureObscurer` doc) — STALE (same class as 5)**
Comment: "so the burst-memory bound is unchanged: at cap-of-1 exactly one render is alive at a time, exactly as the decoded original is."
Code: the cap is 3 (line 228, same file — the two comments contradict each other in one file).
Replacement: "so the burst-memory bound is unchanged: at most `maxInFlightCaptures` renders are alive at a time, exactly as the decoded originals are."

**7. `MyClick/Viewfinder/ViewfinderModel.swift:65-71` (`processingCount` doc) — STALE (references a removed control; wrong "only place")**
Comment: "Drives the round light box button's determinate progress ring (ready out of ready+processing) — the only place the in-flight count appears; there is no separate banner."
Code: the round light box button no longer exists (`ViewfinderView.swift:886-889`: the corner overlay and `reviewPill` builder are removed; the entry point is RingNavShell's PeanutHandle, #12). `processingCount` now feeds `onTableCount` (line 212 — the PeanutHandle badge + the Light Table `/ total`) and is threaded into `LightTableView` (`ViewfinderView.swift:1075`, `RingNavShell.swift:712`).
Replacement: "Feeds `onTableCount` (the ring's right-edge PeanutHandle badge and the Light Table's `/ total`) and is threaded into `LightTableView`, so in-flight shots count on the table the instant they are fired. There is no separate banner."

**8. `MyClick/Viewfinder/ViewfinderModel.swift:79-85` (`lastThumbnail` doc) + `:2378-2385` (importImages #329 note) — STALE, dead write**
Comment: "the background of the round light box button … `nil` until the first capture resolves (the button shows a glyph until then)"; importImages: "Reflect the LAST photo INTRODUCED onto the table on the viewfinder's Light Table icon (#329)".
Code: no view reads `lastThumbnail` — a repo-wide grep finds it only inside `ViewfinderModel.swift` (writes at 2146 and 2383-2384). The button it decorated is gone, and `RingNavShell`'s PeanutHandle draws no thumbnail. The property is a pure dead write; both comments describe a consumer that does not exist. (Not proposing text beyond flagging: either the property goes, or the comment must say nothing currently reads it — that is a code decision, so I flag rather than draft the keep-text.)

**9. `MyClick/Viewfinder/ViewfinderView.swift:1011-1014` — STALE (same removed control)**
Comment: "The in-flight processing count is now shown by the round light box button (bottom-right) as a determinate progress ring that fills as shots finish".
Code: same evidence as findings 7–8.
Replacement: "The in-flight processing count has no dedicated viewfinder surface: it rides `onTableCount` (the ring's right-edge PeanutHandle badge) and the Light Table's `/ total` (threaded below) — no separate 'processing N' hint or banner competing for attention."

**10. `MyClick/Viewfinder/ViewfinderView.swift:713-716` (`viewfinderTools` doc) — STALE (contradicts the same file, dead view)**
Comment: "The status HUD strip (`CameraStatusStrip`) still shows the mic state always-on — the card is the CONTROL, the HUD is the always-on INDICATOR."
Code: `CameraStatusStrip` is never mounted anywhere — zero production call sites (only `MyClickTests/CameraStatusTests.swift` touches `CameraStatus.glyphs`); this file's own line 920-922 states the strip is GONE (item A) and the mic glyph lives on the merged toolbar.
Replacement: "The always-on status strip is gone (item A) — the merged toolbar's mic glyph is both the live state read and the one-tap control; the card's Mic tile is the same toggle."
Related: `MyClick/Viewfinder/CameraStatusStrip.swift:78` ("always-on row") and `:68-70` ("INTEGRATION POINT … mount `CameraStatusStrip` on the Light Table view") describe usage that never happened — the whole view is production-dead.

**11. `MyClick/Viewfinder/ViewfinderView.swift:1395-1396` + `MyClick/Viewfinder/ViewfinderModel.swift:299-304, 880-884` — STALE ("the ONLY place the camera stops")**
Comment (view): "Tear the session down here (item 6) — this is now the ONLY place the camera stops, so a navigation push keeps it live"; (model, twice): "`stop()` (true scene-background teardown, the one place the camera stops)".
Code: `model.stop()` is also called on Light Table open (`RingNavShell.swift:1025,1037` — `pausePreviewPublishing()` then `stop()`) and while the sign-in gate is up (`setSuspendedByAuthGate`, `ViewfinderModel.swift:788`, driven from `MyClickApp.swift:415`). Matters because `stop()` also tears down the cold-start roster-retry chain and GPS — those side effects fire in all three contexts, not just backgrounding.
Replacement (view): "…this is the scene-driven stop that replaced the disappear-driven one, so a navigation push keeps the camera live; the Light Table open (RingNavShell) and the sign-in gate (`setSuspendedByAuthGate`) also stop it." Model docs: replace "the one place the camera stops" with "every path that stops the camera routes through here: scene backgrounding, Light Table open, and the sign-in gate."

**12. `MyClick/Camera/CapturePipeline.swift:22-25` — STALE (cross-ref to a throw site that does not exist)**
Comment: "`.obscuring` / `.encoding` — … named so those sites throw a specific case rather than a contextless one (the camera-nil path in ViewfinderModel uses `.encoding`)."
Code: no code anywhere throws `.embedding`, `.matching`, `.obscuring`, or `.encoding` (repo-wide grep: zero throw sites; the enum's cases are referenced nowhere outside this file). The camera-nil path (`ViewfinderModel.shutter`, 1931-1938) sets `lastError` and decrements the count without entering the pipeline.
Replacement: "…named so a future hard-fail site can throw a specific case rather than a contextless one. None are thrown today — the camera-nil press path surfaces `lastError` without entering the pipeline."

## Overflow (one line each)

- `CameraSession.swift:1460-1462` — "the preview `queue` — the ONE place `videoInput`/`position` are mutated (by swap)": cold-start `addInput` mutates both on the main thread during `configure()`, and `recoverInputIfNeeded` mutates on `queue`; "one place" overstates.
- `CameraSession.swift:33-35` (delegate doc) — "`error` is non-nil … the owner then discards the (unusable) file rather than sealing it": the owner seals any file that exists even with a non-nil error (deliberate max-duration behaviour, `ViewfinderModel.swift:2618-2638`); it discards only when the file is absent.
- `CameraSession.swift:1632` (`VideoSampleRecorder.finish` doc) — "completion … fired on the writer's own queue": in the never-started error path it fires synchronously on the sample-buffer queue.
- `ShutterEventLog.swift:34-36` — "Monotonic instant (`CACurrentMediaTime`-style seconds)": `at` is `Date().timeIntervalSince(epoch)` — wall-clock-derived, not monotonic (DEBUG rig only, so low stakes).
- `LiveDetectionSuspend.swift:48-50` — "Seed the lever from the persisted setting": the default argument is the compile-time constant `pauseDetectionDuringBurstDefault`, not `storedPauseDetectionDuringBurst()`; the persisted re-source only happens later in `ViewfinderModel.start()`.

No REVEALS-BUG findings: every guarantee-class comment I could check (compressed-hold never-on-disk, pocket temp prefixes registered in `LightTablePlaybackTemp.sweptPrefixes`, `FileProtection.writeProtected` complete-protection + backup exclusion, capture-orientation never mirrored with its named tripwire test, threshold parity binding and its named test, backpressure exactly-once permit accounting, monotone-badge ordering) matched the code.

## Coverage

Read in full: all 31 Swift files in scope — every file under `Camera/` (CameraFlipProbe, CameraLoadProbe, CameraRapidFireProbe, CameraSession incl. both pages, CaptureBurstProbe, CapturePipeline, CaptureProcessor, CapturedFrame, HeadFallback, HumanBodyDetector, LiveDetectionCadence, LiveDetectionSuspend, VideoRenderWorker, VideoTrackAnalyser, VideoTrackTimeline) and every file under `Viewfinder/` (CameraStatusStrip, CaptureModeRouting, ClicksPillRig, ContributingClicksPresentation, FaceStabilizer, LivePreviewStore, OfflineModeBanner, RecordingCountdown, ShutterEventLog, ShutterFeedback, ShutterFeedbackRig, ShutterTiming, SimRig, ViewfinderModel across four pages, ViewfinderView across two pages). Verified out-of-scope claims by targeted read/grep only (not full audits): `LightTablePlaybackTemp.swift` (prefix registration), `FileProtection.swift` (full), `AppSettings.swift` (grep for defaults/threshold), `RingNavShell.swift`/`MyClickApp.swift` (stop-site and thumbnail greps), `ReviewQueue.swift` (grep), and test-target greps for referenced test names (`CameraOrientationTests`, `VideoRenderWorkerThresholdParityTests`, `CameraStatusTests`). Claims about `RecognitionEngine`/`TiledFaceDetector` internals (RecognitionKit package) were taken on trust as out of scope except for symbol-existence checks (`VisionGeometry`, `obscureOnly`).

## Edge functions + migrations flag-only

All audit targets are read and cross-checked. Compiling the report.

**COMMENT AUDIT REPORT — edge functions (Scope A) + migrations 0080-0092 (Scope B, flag-only)**
Worktree audited: `/Users/chm/dev/myClick/.claude/worktrees/an-merge-candidate` at 7e6fab89. No file was edited.

---

**FINDINGS (priority order)**

**1. REVEALS-BUG — A (editable) — `supabase/functions/stream-blob-url/index.ts:30` and `:168-173`**
Quote: header `"404 if the blob row is gone"`; inline `"a missing blob is a 404"` guarding `if (code === "no_data_found") return json({ error: "blob_not_found" }, 404)`.
What the code actually does: both gating RPCs raise `using errcode = 'no_data_found'` (`supabase/schema/functions/fetch_stream_blob_ciphertext.sql:94`; `supabase/migrations/0045_withdrawal_and_reblur_rpcs.sql:170`). PostgREST transmits the SQLSTATE — `"P0002"` — in `error.code`; the literal condition name never crosses the wire. The 404 branch is dead code: a missing blob falls to the `rpc_error` arm and returns **400**, which the iOS client words as "Couldn't decrypt" (per 0087's own post-mortem). The `42501 → 403` branch is correct (SQLSTATE is literal there). The stated 404 contract is violated; fix is `code === "P0002"` (or both), not a comment edit.

**2. MISLEADING — B (flag-only) — `supabase/migrations/0089_revoke_public_anon_execute.sql:137-141`**
Quote: `"migrations apply in ordinal order, so every function named here exists by the time 0089 runs."`
False in this ledger: `private.dispatch_stream_notifications_from_cron()` is defined by no migration at or below 0089 (first homed at 0092), and `private.drain_stream_blob_r2_deletions_from_cron()` (0075) itself fails a from-zero replay because no migration creates schema `private` before it. 0092:56-62 measured the replay dying at exactly 0089:207. An auditor trusting this premise concludes 0089 is replay-safe; it is a known replay breaker.

**3. MISLEADING — B (flag-only, cross-ref finding 1) — `supabase/migrations/0087_fix_flow_meter_ambiguous_blob_id.sql:10-12`**
Quote: `"the stream-blob-url edge function maps any error that is neither no_data_found (404) nor 42501 (403) to a 400"`.
The "(404)" half never happens (finding 1): the edge function compares against the condition name while PostgREST sends `P0002`, so a missing blob is also a 400. The rest of 0087's diagnosis is unaffected, but an auditor following this sentence will mis-model the error surface.

**4. STALE — A — `supabase/functions/stream-blob-url/index.ts:196-198` (and header `:22`)**
Quote: `"(fetch_for_reblur does not return it; absent on reblur is expected.)"` (re `group_key_version_id`).
`fetch_for_reblur` **does** return `group_key_version_id` — `0045:145` and `supabase/schema/functions/fetch_for_reblur.sql:24` — so the conditional pass-through emits it on the reblur path too.
Replacement for :196-198: `// group_key_version_id lets the device pick the right group-key generation to unwrap the per-blob key. Both RPCs return it (fetch_stream_blob_ciphertext and fetch_for_reblur); pass it through whenever present.`
Replacement for the header reblur shape at :22: `//   reblur   body { path: "reblur", blob_id: uuid }` -> `//     -> 200 { signed_url, wrapped_blob_key_b64, group_key_version_id, expires_at, face_regions_ciphertext_b64? }`

**5. STALE — A — `supabase/functions/stream-blob-shred/index.ts:9-10`**
Quote: `"HELD until the reviewed cutover (with the v8 stream-blob-url deploy + the 0075 reroute migration)."`
The cutover happened: 0092 (2026-07-21) verifies the 0075 drain live on staging, and 0087 (2026-07-19) narrates the R2-era stream-blob-url in production.
Replacement: `// DEPLOY: verify_jwt=false. Requires the edge-fn secret STREAM_SHRED_SECRET (also in Vault for the drain) plus the R2 secrets. Deployed with the v8 stream-blob-url R2 cutover (ADR-0041; 0075 reroute applied).`

**6. AMBIGUOUS (environment claim) — A — `supabase/functions/stream-blob-shred/index.ts:3-5` vs `supabase/config.toml`**
Quote: `"uses the dispatch-secret convention (verify_jwt=false + x-shred-secret) exactly like send-stream-notifications / send-approval-notifications"`.
Both cited functions carry explicit `verify_jwt = false` blocks in `supabase/config.toml`; stream-blob-shred has **no** block, and no deploy script pins `--no-verify-jwt`. A future CLI redeploy defaults to verify_jwt=true and the pg_net drain (no Authorization header) 401s — a silent shred-queue stall of the same class as the known SB2. Recommend appending `[functions.stream-blob-shred] verify_jwt = false` (and, optionally, documenting stream-blob-url's verify_jwt=true there; that one matches the platform default so it is currently harmless).

**7. AMBIGUOUS — A — `supabase/functions/passkey-login-finish/index.ts:112-114`**
Quote: `"the new counter must move strictly forward UNLESS the authenticator doesn't use counters (both old and new are 0 ...) A regression means a cloned credential — reject."`
The guarded line implements only `newCounter !== 0 && newCounter <= oldCounter`; by itself it admits new=0 against stored>0 (and would then write `sign_count` back to 0). The contract still holds end-to-end because `@simplewebauthn/server@^11`'s `verifyAuthenticationResponse` throws on regression when the stored counter is > 0, caught at :104. The comment should credit the library for the old>0/new=0 case; the local check is a redundant, weaker backstop.

**8. STALE (minor) — A — `supabase/functions/_shared/passkey.ts:55-56`**
Quote: `"the deny-all webauthn_* tables (migration 0037) are reachable only from these functions"`.
0037 creates only `webauthn_credential` + `webauthn_challenge`; `webauthn_account_state` + `webauthn_recovery` are 0038, and these functions read all four.
Replacement: `... the deny-all webauthn_* tables (migrations 0037/0038) are reachable only from these functions.`

---

**Overflow (one line):** minor nits, no action forced — 0080:117 "CLIENT-SUPPLIED id" column still declares `default gen_random_uuid()`; 0081's "HELD AT THE MERGE GATE" is now a historical status note; `passkey-register-finish/index.ts:6` "(origin = RP ID)" conflates EXPECTED_ORIGIN with RP_ID; `passkey-recovery-cancel` GET failure copy says "expired" though `cancelByToken` never checks expiry; 0086's "latest definition: 0076" was accurate at write, superseded by 0087.

**Coverage:** all 17 Scope A files read in full, including both test files (no findings in tests); migrations 0080-0092 read in full for Scope B. Cross-checks ran against the ADR-0050 canonical files in `supabase/schema/functions/` (true-latest) plus migrations 0037, 0038, 0044, 0045, 0051, 0055, 0058, 0063, 0064, 0065(x2), 0066, 0068, 0069, 0070-0073, 0075-0079 (targeted greps), and `supabase/config.toml` (all ten declared verify_jwt blocks match the passkey/send-* header claims; 0092 confirms the cron + Vault dispatch-secret path, so the dispatcher env claims are true). Verified true and therefore unreported: Live Activity token ordering / peek-vs-resolve parity (0090), claim/mark RPC shapes and retry caps (0063/0065/0068), `get_account_id_by_email` (0072), reblur gate exemptions (0045), 0084's claims about 0058, 0088's cited test file exists. **Not verified:** PROTOCOL.md section pointers (spec lives in the separate public myclick-protocol repo, absent from this worktree — §11.2/§11.3/§11.4/§6.2.x references taken on trust), ADR section-level pointers for ADRs absent from this code branch (file existence confirmed on origin/main for 0017/0029/0030/0041/0042/0043/0050), and Apple/ActivityKit behavioral claims. Excluded per brief: SB4 (dispatcher signs Supabase Storage while the byte plane is R2 — the header's "mints a short-lived signed URL" and `STREAM_BLOBS_BUCKET` fall under this), CFG4 (hand-mirrored Live Activity content-state contract), SB2 (STREAM_SHRED_SECRET drain stall; finding 6 is the adjacent config-drift trap, not the stall itself), and 0086's "migration 0083" self-references + ADR-0038 pointer.

## Review L-Z

Audit complete. Final report follows.

---

# Comment audit — `ios/MyClick/Review/` filenames L–Z (worktree `an-merge-candidate` @ 7e6fab89, read-only)

**Files in scope: 62** (list confirmed via case-insensitive L–Z filename filter, recursive; includes `Pill/`, `Publish/`, `EditHistory/` subdirs). Absolute root for all paths below: `/Users/chm/dev/myClick/.claude/worktrees/an-merge-candidate/ios/MyClick/Review/`.

The dominant pattern: three retired features — the **drying line / keep-and-hang**, the **standalone undo discs**, and the **removal centre-confirm-card + 10s quick-undo window** — each left a belt of present-tense comments describing behaviour the code no longer has. Findings are grouped so one fix-pass per cluster is possible.

## Findings (capped at 25)

**1. `LightTable/LightTableView.swift:21-25` — STALE (top-priority: publish/develop semantics in the file's headline doc).**
Quote: "A KEPT negative shrinks and flies down to hang on a DRYING LINE… The light-switch is now the ONLY commit: switching off dries the hung prints into Apple Photos and powers down… A hung print is dragged back UP to return to the strip."
Code: down-drag past threshold **publishes** (`:3912` `publishCurrentFromStrip()`); leaving the table routes to `dismissWithoutDevelop()` which "writes NOTHING to Photos" (`:3772-3840`); `DryingLine` is never instantiated anywhere (grep: only its struct definition) and `:1684` says it is retired. Replacement for the stale sentences: *"An UP drag cuts (laser shred behind a 4s undo window); a DOWN flick PUBLISHES the centred negative to the armed bands (Click streams and/or My Photos — the leak boundary). Leaving the table is pure navigation (`dismissWithoutDevelop()`): nothing is written to Photos and the pocket persists. The old drying line / light-switch-develops model is retired."*

**2. `LightTableView.swift:4078-4091` — STALE.** The first half of the doc block on `publishCurrentFromStrip()` still describes KEEP-AND-HANG ("a down-drag is always a KEEP — never an un-keep… interpolates down to its drying-line thumbnail"). The function it documents publishes. Replacement: delete lines 4078–4091 (the §13 half at 4092-4123 is the accurate doc; the keep description belongs, if anywhere, on the dead `keepAndHang()` below).

**3. `LightTableView.swift:3517` and `:3532-3533` — STALE.** Quote: "the deliberate publish still lives ONLY behind the gated Develop card action (`developTable()`)". `developTable()`/`keepTable()` are deleted (`:3475-3477` says so; grep confirms no definition). Replacement, both sites: *"the deliberate publish lives ONLY in the per-print downward flick (`PublishBandRack` → `flickPublish` / `session.saveToMyPhotos`)."*

**4. `LightTableView.swift:326-332` and `:745-777` — STALE.** The `undoRingTrim` doc ("The fraction of the ring still drawn around the top-right undo disc") and the "THE UNDO DISC — top-RIGHT" block (incl. "the disc rides the TRAILING end of the power switch's SINGLE top safe-area band (an `HStack { powerSwitch; Spacer; undoBar }` in the body)") describe chrome that no longer renders: `:4568-4571` states the discs are GONE and the `undoRingTrim` writes are "retained but no longer painted"; `undoRingTrim` has writes only, no reads in any view; `undoDiscSize`/`undoRingWidth`/`undoDiscTrailingInset`/`undoDiscTopInset` are unused. Replacement for `:326-332`: *"Legacy draining-ring trim for the retired top-right undo disc. Still written by `finishCut`/`commitPendingShred` (cheap, keeps the cut path unchanged) but painted nowhere — the take-back affordance is the bar's undo chip + the card's Undo action."* The `:745-777` block and the four dead constants should be cut to a one-line retirement note.

**5. `LightTableView.swift:1311-1316` — STALE.** Quote: "the undo capsule (`undoBar`) is NOT mounted here in the ZStack any more… It is now a top-level overlay applied AFTER the line (above it in z)." Neither `undoBar` nor the line overlay exists. Replacement: *"NOTE: no undo chrome mounts here — the shred take-back lives on the floating tool bar (undo chip + card Undo; see the part-4 note near `finishCut`)."*

**6. `LightTableView.swift:792` ("the 16 precomputed column crops"), `:429` ("the whole-plate render + the 16 column crops"), `:1218` and `:3100` ("…is 16 lifting strips") — STALE.** The kerf geometry produces **13** shreds from 12 edge-inset beams (`laserDotCount = 12` at `:664`; `Kerf.shredRects` doc pins "13 shreds / 12 channels" in `LightTable/LightTableLayout.swift:215-275`; `ShredStrips.swift:8` says the crop "is NO LONGER a fixed 16-flush-column split"). Replacement at all four sites: "the 13 kerf-cropped shreds" / "13 lifting shreds (12 beam channels)".

**7. `LightTableView.swift:541-548`, `:3743-3744`, `:3768-3769` — STALE.** Quote: "Bumped by `resetInFlightGestures()` to RE-MINT the `DryingLine` (it rides this in the line's `.id`)." `gestureResetTick` is written at `:3769` and read nowhere; no `DryingLine` is mounted, so the tick re-mints nothing. Replacement: *"Vestigial: incremented on gesture-cancellation paths; nothing reads it since the DryingLine was retired. Remove with the dead take-back machinery."* (The take-back/keep functions `keepAndHang`/`takeBackBegan`/`takeBackProgress`/`takeBack`/`takeBackCancelled` are all call-site-dead for the same reason.)

**8. `LightTableView.swift:3692-3696` — STALE.** `pillSafeFrame` doc: "The `.table` surface additionally insets the TOP power/undo band and the BOTTOM drying-line band so a snapped pill never lands on top of those controls." The function returns `CGRect(origin: .zero, size: pillLayoutSize(geo:))` with the AH3 comment (`:3723-3728`) explicitly saying "no safe-area inset and no power/undo or drying-line band insets". Replacement: delete the stale paragraph; keep the AH3 description (full-glass frame, only boundary is the screen).

**9. `LightTableView.swift:4191-4202` (and `:4118`, `:4180-4181`) — REVEALS-BUG (known: OCD56).** Comments assert the contract: "On SUCCESS the original is CRYPTO-SHRED + the frame dropped permanently", "delivered → now safe to crypto-shred the original (ADR-0008)". Code is `try? session.confirmShred(frameID)` (`:4199`) — a shred failure is silently swallowed: the frame is gone from the strip while the encrypted original persists un-shredded, with no `lastError` and no reconciliation trigger. Same `try?` pattern at `:3309`, `:3426`, `:3460`, `:4562`. Comments state the intended contract; no comment change — tracked as OCD56.

**10. `LightTable/LightTableSession.swift:84-86` — STALE.** `manualObscureMode` doc: "Defaults OFF… reset to OFF whenever the surface deactivates so reopening the table never starts in placement mode." Contradicted by AH11: init seeds from `AppSettings.storedManualObscureMode` (`:311`) and `setSurfaceActive(false)` deliberately does NOT reset it (`:69-71`: "we no longer reset Blur to OFF on close"). Replacement: *"Persisted (AH11): seeded from the stored toggle at init and written on every change, so it survives table-close and app-kill; it is deliberately NOT reset on surface deactivate."*

**11. `LightTableSession.swift:188-195` — STALE (dead state).** `RemovalUndoPayload` doc: "Pre-erase snapshot for the strip's quick-undo window (same ~10s `removalFlow` countdown the loupe uses). Held here so Undo works whether the loupe is open or not after a strip erase." Grep: `removalUndoPayload` is only ever assigned `nil` (8 sites) — no erase path populates it since ADR-0035, so `performSessionRemovalUndo()` (`:1764`) can never restore anything. Replacement: *"Legacy pre-erase snapshot for the retired ~10s quick-undo window. Never populated since ADR-0035 made the photo-level edit stack the take-back authority; kept only until `performSessionRemovalUndo` is removed."*

**12. `LightTable/RemovalFlowController.swift:8-13` (+ `LightTableSession.swift:224-228`, `RemovalFlowController.armUndo` doc `:102-104`) — STALE.** Header: "a CENTRE-SCREEN confirm card appears and the erase runs only on an explicit Confirm… A successful erase arms a ~10s quick-undo window with a depleting countdown." Both halves retired: the confirm card was replaced by the X54 arm-confirm ring (`LightTableInspectEditor:1540-1548` "REPLACES the retired centre-screen modal confirm CARD. … Carl: NO modal confirms anywhere"), and `armUndo` has **zero production callers** (tests only) — every erase path calls `clearUndo()` (`LightTableSession:1807-1808, 1844-1845, 1899-1900`; `InspectEditor:3044-3048` "no 10s countdown"). Replacement for the header's c/d-e bullets: *"c) BRUSH → ARM-CONFIRM RING (X54): a resolved target shows the shared two-tap ActionTile ring; the second tap erases. d/e) TAKE-BACK: photo-level stack Undo (ADR-0035) is the authority; the legacy armUndo/undoProgress window remains only for its unit tests and the toolbar-chip availability plumbing."*

**13. `LightTableSession.swift:394-396` — STALE.** `keptFrames` doc: "The clothesline scrubs through these; the deliberate, gated Develop action develops them to Photos and clears the line." No production caller of `develop()` exists (tests only), the card's Develop/Keep-all were deleted (#20), and no UI stamps frames any more (only the dead `keepAndHang` calls `keep`). Replacement: *"Kept (stamped) frames, excluded from the pageable strip. Currently reachable only via the legacy keep API (no live UI stamps frames); `develop()` remains the bulk commit API exercised by tests — the live leak-boundary path is the per-print flick (`saveToMyPhotos`)."*

**14. `LightTable/Publish/LightTablePublishModel.swift:71-73` — STALE.** Quote: "The My Photos save — the leak boundary. The host wires this to `session.develop(using:)` (or the per-frame saver)". The host wires it to the per-frame `session.saveToMyPhotos(id, using: saver)` (`LightTableView:1483-1486`); `develop` is never wired. Replacement: *"The host wires this to `session.saveToMyPhotos(_:using:)` — the per-frame leak-boundary save — so the My Photos band inherits the table's irreversible-write gate."*

**15. `LightTablePublishModel.swift:1230-1231` (with the HARD INVARIANT comments at `:79-80` and `:712`) — REVEALS-BUG (known: UI2S-2).** The doc on `maybeCompleteFrameAfterRetry` states the contract ("consume the frame only when every destination for that photo has finished — no frozen failures and no in-flight glyphs"), and the class-level invariant says "never removed unless delivered to ALL armed destinations". The retry-completion path (`:1232-1240`) infers "all finished" from the *currently visible glyph set* and fires `onPublishOutcome(frameID, true)` — the known retry-consumption defect. Comments assert the intended contract; no comment change — tracked as UI2S-2.

**16. `LightTablePublishModel.swift:1575-1579` and `LightTableView.swift:252-254` — STALE.** `frozenPhotoRect` doc: "the frame is OPTIMISTICALLY removed from the strip on flick… so the DRAIN reads this frozen snapshot instead"; `lastStripPhotoRect` doc repeats it. Build 908 reversed this: the frame **stays** in `negativeFrames` for the whole drain, the host passes `photoRect: nil` (`LightTableView:4130`), and the frozen rect is "only a fallback for a non-flick teleport entry" (`LightTableView:5492-5497`, `LightTableView:4107-4113`). Replacement (model): *"Build 908: normally nil — the flicked frame stays in the strip (slot held) and the drain reads the LIVE cell rect; this frozen rect is only the fallback for a teleport entry that passed no live cell."*

**17. `LightTablePublishModel.swift:735-740`, `:764-769`, `:785`, `:1512-1513` — STALE parameter docs.** The My Photos in-lane beats are still described as "PREP 1s / TRAVEL 3s / ACK 1s". The constants are 0.5 / 1.5 / 0.5 (`myPhotosPrepDuration:294`, `myPhotosSimDuration:286` — "K23: 3s → 1.5s", `myPhotosAckDuration:303`). Replacement: swap the three literals for the constant names or the K23 values ("0.5s PREP / 1.5s TRAVEL / 0.5s ACK") at all four sites. (Same class: `:311` still says "base value is 0.5" for `teleportDuration`, two lines above the K34 halving to 0.25.)

**18. `LightTablePublishModel.swift:1541-1543` — STALE.** `LightTableFlowingGlyph.task` doc: "The in-flight upload task (present only while `.uploading`)". The task is attached at spawn in `.sealing` (`attachTask` immediately after both spawn sites) and held through `.chasing` — the same file's phase-flow comment (`:1510-1511`) says exactly that. Replacement: *"The in-flight publish task (present through `.sealing`/`.uploading`/`.chasing`) so a catch can abort before the server commits; cleared by `markDelivered`/`markFailed`."*

**19. `LightTable/LightTableInspectEditor.swift:792-794` and `:2378-2381` — STALE.** Quotes: "DEFAULT TO THE MIDDLE LEVEL ON OPEN (#17): a fresh loupe lands one rung in (medium), not at fit" and "Lands the photo on the `defaultOpenLevel` rung (medium)". `defaultOpenLevel = .fit` since K32 (`:131-135`: opening from the strip must land at fit — the old `.medium` default is called out as the bug). Replacement: *"Open at the default level — `.fit` (100%) since K32; pinch takes it beyond."*

**20. `LightTableInspectEditor.swift:94-99` — STALE.** `onKeepCurrent`/`onCutCurrent` doc: "a decisive swipe DOWN asks it to KEEP the frame onto the drying line. The host performs the keep/cut on the current frame…". The host's `keepCurrentFromLoupe` (`LightTableView:3276-3294`) performs **no keep** — build 897 made the loupe a pure edit surface; the down-swipe is keep-free ADVANCE (or close on the last frame). Replacement: *"A decisive swipe UP asks the host to SHRED the current frame (4s undo window); a decisive swipe DOWN ADVANCES to the next photo (build 897: the loupe neither publishes nor stamps — no model keep runs)."*

**21. `LightTableInspectEditor.swift:3117-3123` — STALE.** `tapDetected` doc: "with an EMPTY roster (nobody to offer) it falls straight through to the plain reveal toggle… a tap on an ALREADY-REVEALED face just re-obscures it… Only acts while editable." Code (`:3124-3134` + the AH21 comment inside it): the menu opens for ANY detected tap while `editable` — no roster check, no revealed-face auto-re-obscure (Blur is a menu action) — and when NOT editable it falls back to `toggleDetected` (so it does act). Replacement: *"While editable, a tap on a detected face ALWAYS opens the 'Who is this?' menu (roster picker + Blur/Unblur — AH21, so a stray tap never flips the blur); only the view-only path (decrypt failed) falls back to the plain toggle."*

**22. `LightTableInspectEditor.swift:3652-3658` — STALE.** `MarkerHandles` doc: "DELETE stays a real tap… so it keeps its own `.onTapGesture` above the aperture's tap router." Contradicted by the BUG B comment and code in the same struct (`:3681-3695`): all three handles are `.allowsHitTesting(false)` with no tap gesture; delete routes exclusively through `LoupeTapCatcher`/`handleCatcherTap` (`:2059-2069`). Replacement: *"…and DELETE is likewise visual-only: the UIKit `LoupeTapCatcher` is the single tap authority and routes a tap on the reported delete frame to `deleteSelected()` (BUG B — the old descendant `.onTapGesture` double-fired)."*

**23. `LightTableInspectEditor.swift:2938-2941` (and `:2857`, plus the orphaned block at `:1403-1407`) — STALE (same cluster as #12).** `confirmRemoval` doc: "the Remove button on the centre-screen card calls this… on success the quick-undo window opens." Caller is the X54 ring's FIRE transition (`handleRemovalTileTap:1696-1700`); on success `commitRemoval` pushes an ADR-0035 stack op and `clearUndo()`s the flow (`:3044-3048` — "no 10s countdown"). Replacement: *"CONFIRM the pending removal — the X54 arm-confirm ring's second tap calls this… on success the erase lands as a photo-level stack op (ADR-0035); take-back is toolbar Undo."* The stray doc block at `:1403-1407` (describing hint/confirm/undo chrome with "depleting 10s countdown", attached above `dofBrushOverlay`) should be deleted outright.

## Overflow (one-liners, not counted)

- `LightTableView:1673-1680` — paragraph still describes the drying line as always-present furniture above an overlay that now mounts the Streams band rack (cluster #1).
- `LightTableView:600-635` — `takeBackLineInset`/`takeBackStartScale`/`takeBackStartYLocal` docs describe the retired line geometry; only dead take-back code reads them (cluster #7).
- `LightTableView:3572-3591` — `lightTableTools(for:)` is dead (the pill gets `tools: []`; chrome comes from `PillChromeBuilders.lightTable`), so its "the card SPLITS them…" doc describes a vend nothing consumes.
- `LightTableView:1544-1551` — `-MultiLevelToolbarRepro` comment promises an auto-opened Style toolbar, but it only sets `stylesRackOpen`, which since the AF27 redesign mounts nothing (`styleCascade` retired at `:2002`, referenced nowhere).
- `LightTableSession:197-203` — `removeMode` doc still says "a tap on one erases them"; targeting is brush-to-confirm now (v2), tap targeting is gone.
- `Pill/ToolPillModel.swift:657` — `requiresConfirm` doc's example "Keep all just moves prints onto the on-device drying line" cites a deleted card action; `Pill/ToolIcons.swift:12-16` similarly documents keepAll/developAll icons for retired actions.
- `LightTablePublishModel:1522` — `phase: Phase = .uploading` default contradicts the "spawns `.sealing`" phase-flow doc (harmless: all call sites pass it, but the default is a trap).

## Coverage statement

Read in full, line-by-line: `LightTableView.swift` (5705), `LightTableInspectEditor.swift` (3742), `LightTableSession.swift` (2285), `LightTablePublishModel.swift` (1582), `RemovalFlowController.swift`, `ReviewQueue.swift`, `PhotoLibrarySaver.swift`, `StreamPublishGate.swift`, `PhotoEditHistoryStore.swift`, `SaveSettle.swift`, `LightTableFrame.swift` (header/model portion), `LightTablePublishContext.swift` (header + init). Verified accurate (no findings reported): `PhotoLibrarySaver`, `StreamPublishGate`, `ReviewQueue`, `PhotoEditHistoryStore`, `SaveSettle`, `PublishContext`. Grep-triaged for guarantee/lifecycle claims plus targeted excerpt reads: `LightTableLayout.swift` (Kerf section read in full), `PublishBandRack.swift`, `ToolPillModel.swift`, `PillChromeBuilders.swift`, `ToolIcons.swift`, `ReviewView.swift` (header + guarantee lines; it is the known-dead review surface — its comments are internally consistent), `ReviewModel.swift`, `LivePhotoPairing.swift`, `ManualFaceCapture.swift`, `SwipeAction.swift`, `ScrollTransform.swift`, `LightTableOverlayHitGate.swift`, `LightTablePlaybackTemp.swift`. Not audited beyond filename/scan (low guarantee-density UI/diagnostic files): `LaserCurtain(Cut)`, `LightTableControlBand`, `LightTableOpenTrace`, `LightTableReproHarness`, `LivePhotoAperturePlayback/KeyPhotoScrub/StripPeek`, `Loupe*` (six files), `MemoryBreakdown/Probe`, `NegativeTrimFrame`, `PersonBrushOverlay`, remaining `Pill/*` views, `LensChrome/LensDecisionLedger/LensLookTreatment/ProvenanceChrome`, `TeleportSimRig`, `WhoIsThisRig`, `MarkerAnnotationView`, `ZoomableImageView`, `ReviewGeometry`. Cross-reference names in every reported finding were grep-verified against the worktree. No files were edited; no builds or tests were run.

## Canonical SQL, scripts, workflows

All load-bearing findings verified at their cited lines. Compiling the final report now.

---

# Comment audit — myClick database layer (worktree `an-merge-candidate` @ 7e6fab89, read-only)

**Method and coverage honesty up front.** Five slice auditors were dispatched over the 146 canonical SQL files; slices 1 and 4 (60 files) completed with full line-by-line reads and I re-verified every load-bearing claim they made at the cited lines myself; slices 2, 3 and 5 were killed by a weekly API limit and returned nothing. I covered their 86 files directly: a mechanical pass extracted every posture/gate/caller/ordinal claim from all 146 files and cross-checked each against code facts (gate calls, grant/revoke targets, security definer, raises), all 145 machine-generated "Resolved from migration history / True-latest" headers were re-derived from the migrations ledger and diffed programmatically, and every file the cross-check flagged was then read in full (12 files). So: 72 files fully read by a verified reader; the remaining 74 were audited claim-by-claim rather than line-by-line. `scripts/` contains **5** Python files, not the 8 stated in the brief (build-wave-board.py, check-migration-ordinals.py, help_contracts.py, migration_function_diff.py, sql_functions.py) — all 5 audited; all 7 workflow files read.

**Headline result:** all 145 "True-latest definition taken from NNNN" pointers verify correct against re-derived ground truth. The dominant real problems are (a) grant/comment statements replayed onto **dropped signatures** that will abort a canonical apply, (b) comments still describing the pre-R2 shred pipeline, and (c) three copies of the now-false "SQL gate is blocked on Docker" claim.

## Findings (authorization/grant posture first)

1. **`supabase/schema/functions/publish_stream_blob.sql:125,135-136` — REVEALS-BUG.** `comment on function public.publish_stream_blob(uuid, uuid, text, text, text, uuid[], uuid)` plus the revoke/grant pair at 135-136 all target the 7-arg signature that migration `0077:13` explicitly dropped. Against any post-0077 database the COMMENT ON and the REVOKE error out and abort the file's apply (ADR-0050's "apply every file on every deploy" path, and the `db reset` seed). Fix: retarget line 125 to the 8-arg signature (`..., uuid[], uuid, bigint`); delete the dead 7-arg pair.

2. **`_enqueue_approval_notification_for_admins.sql:77` — REVEALS-BUG.** Same class: `revoke execute ... (uuid, text, uuid)` targets the 3-arg signature dropped by `0066:12` (`drop function if exists`; REVOKE has no IF EXISTS). Aborts apply on any post-0066 database. Fix: delete line 77; the 4-arg revoke at line 78 stands.

3. **`publish_stream_blob.sql:130-132` — STALE.** "These three are CLIENT-FACING -> authenticated only. The internal helpers ... get NO grant (server-only, like _advance_click_epoch)." Two errors: the operative grant (line 138, from 0077) is `to authenticated, service_role`; and `_advance_click_epoch.sql:45` holds `GRANT EXECUTE ... TO service_role` — it is not "NO grant". Replacement: `-- EXECUTE grants. CLIENT-FACING -> authenticated (plus service_role since 0077 for the server-side publish path). The internal helpers (_stream_entitlement_admits, _stream_blob_deliverable_to) get no client grant (server-only; _advance_click_epoch is service_role-only). Revoke from public/anon defensively.`

4. **`sync_stream_subscription.sql:46-48` — REVEALS-BUG (references DUP-2).** Comment: "The caller owns this subscription. A repeated StoreKit reconcile updates the tier / renews_at / trial_ends_at in place (no duplicate rows)." The SET list (line 52) additionally re-points `owner_id = excluded.owner_id` with no ownership guard — any authenticated account replaying the same `(provider, external_ref)` silently steals the row and mints itself an active entitlement. The sibling `sync_subscription.sql:76-79` implements the model the comment describes: it leaves owner_id alone and raises "not owned by caller". The comment states the intended model; the code contradicts it.

5. **`_shred_blob_object.sql:23-24` — REVEALS-BUG.** "Retract / admin-shred / republish-supersede / TTL-expiry all already funnel through `_shred_blob_object`, so they inherit the reroute for free." Republish does **not** call the helper (deliberately — it must stamp `superseded`, not `shredded`); it inlines a direct `delete from storage.objects` (`republish_stream_blob.sql:178-183`) and enqueues nothing into `stream_blob_r2_deletion`. At the R2 cutover this migration note governs, a superseded predecessor's ciphertext bytes on R2 are never swept (the wrap discard still holds). Verified callers of the helper: retract_stream_blob:69, admin_retract_stream_blob:67, _ttl_shred_expired_blobs:45 — only.

6. **`republish_stream_blob.sql:172-175, 29-31` — REVEALS-BUG (same defect, its other face).** "discard the wrap AND delete the storage object, exactly as retract / _shred_blob_object do" — the canonical helper (0075) no longer deletes the object; it enqueues the key for the async R2 drain. Republish's inline Supabase-bucket delete misses R2. Cutover runbook should reroute republish's predecessor byte-delete to the queue.

7. **`list_pending_members.sql:38` — STALE.** "an invite creator with a redeemed invite on this Click also sees pending joins **they sourced**." Code (27-34) returns EVERY pending row once `_is_inviter_with_used_invite` is true; no per-row invite linkage exists in the schema. Names stay safe (pending_name_ciphertext is ECIES-sealed to the specific inviter). Replacement: `'Lists accounts awaiting admission (state=pending). Admins see the full queue; an invite creator with at least one redeemed invite on this Click sees the full pending queue too (rows are account_id + timestamp + a pending-name ciphertext that only decrypts for the inviter it was sealed to). admit_member remains admin-gated.'`

8. **`list_stream.sql:15-19, 51-54` — STALE.** "gated by ALL FIVE clauses" / count "computed AFTER receive_scope + state=live + standing-withdrawal". The gate is now SIX clauses — `_stream_blob_deliverable_to` enforces the JOIN WINDOW (clause 6) and list_stream calls it for both list and count. Replacement: say "ALL SIX clauses" and append "+ the join window (clause 6)" to the count enumeration.

9. **`fetch_rotation_reseal_blobs.sql:50,78` — AMBIGUOUS (reconcile with SB8).** Comment says "is_admin-gated" and the body carries `and public.is_admin(p_click_id)` in the WHERE (non-admin gets an empty page, not an error). This contradicts known finding SB8 ("ungated reader") as I received it: either SB8 means "empty-set instead of fail-loud" (comment then arguably fine — siblings document the empty-result pattern) or SB8 is itself stale. Not re-derived here; flagged for the orchestrator to reconcile.

10. **`_ttl_shred_expired_blobs.sql:16-17, 41-42` — STALE.** Claims the helper "CASes state->shredded ... and deletes the storage object". The 0075 helper's UPDATE is unconditional (serialisation is this sweep's own `for update skip locked`) and it enqueues the R2 delete instead of deleting. Replacement (header): "crypto-shred via _shred_blob_object — which nulls the wrap, marks shredded, bumps version, and enqueues the R2 object delete. The FOR UPDATE SKIP LOCKED select serialises against a concurrent retract/republish; already-shredded blobs are excluded by the state predicate, so a re-run is a no-op."

11. **`retract_stream_blob.sql:67-68` — STALE.** "(... object deleted) atomically under the held row lock" — object is enqueued for the async R2 drain, not deleted in-transaction. Replacement: "Crypto-shred via the shared helper (state->shredded, wrap null, version++; object key enqueued for the async R2 byte-delete drain — the wrap discard alone makes the ciphertext unrecoverable) under the held row lock."

12. **`_stream_notification_recipient_eligible.sql:83-84` — STALE.** "Uses _stream_blob_deliverable_to when present; otherwise a documented stub." Delegation is unconditional (line 79); the install-time DO-block branch is 0065 history this hand-authored file has pinned away. Replacement: `'Internal helper: evaluates whether an account should receive a Stream poke for a blob. Gates on entitlement (when _stream_entitlement_admits exists), then active membership with stream notifications enabled, then delegates the final decision to _stream_blob_deliverable_to.'` Caveat: edits here will surface as a COMMENTS-tier diff in `sql_functions.py verify`.

13. **`_enqueue_stream_notifications.sql:81-82` — STALE.** "Uses the full delivery gate when _stream_blob_deliverable_to exists" — the full gate is now always applied via the helper above. Replacement per slice report: eligibility "delegates to _stream_notification_recipient_eligible (entitlement, membership, and the full _stream_blob_deliverable_to delivery gate)."

14. **`_backfill_approval_notifications_for_account.sql:94-95` — STALE.** COMMENT ON says "inviter pending joins on **live** invites"; code (76-79) matches live OR redeemed (`used_count > 0` — the 0067 widening the file's own line-13 note records). Replacement: "(admin queues + inviter pending joins on live or redeemed invites)".

15. **`list_click_members.sql:193-197` — STALE (systemic: replayed migration prose in one-function files).** The 0089 banner replayed into this file says "The five statements below restate the full house ACL" (two statements follow, for one function) and "This migration is REVOKE-ONLY" (this is not a migration). Same class elsewhere: `withdraw_distribution.sql:29` "Four RPCs" and `:97` "all four are authenticated-callable"; `private.dispatch_approval_notifications_from_cron.sql:25` "the two functions this file creates" (it creates one); `publish_stream_blob.sql:130` "These three"; `_install_blob_reseals.sql:18` "the two RPCs below"; `create_account.sql:28` "This migration is ADR-0048 Stage 0". Fix pattern: reword counts/self-references to name the functions or this file's single function.

## Ordinal pointers

16. **`admit_member.sql:58` — STALE.** COMMENT ON says admitted_at join-window is "(migration 0083)"; it is **0086** (0083 is self_capture_control; verified 0086 adds/backfills admitted_at). Replacement: same text with "(migration 0086)".

17. **`_stream_blob_deliverable_to.sql:88,93` — STALE.** "Clause 6 (JOIN WINDOW — migration 0083)" and "when 0083 landed" — both should read **0086** (the file's own header names 0086 as true-latest). (SB1's fresh recipient-principal comments verified correct: clause-3 narrowing reads the recipient's own membership row; no `public.is_admin()` call remains.)

18. **`republish_stream_blob.sql:24,172` — STALE.** "0041_republish_deletes_predecessor_object" / "***FIX (0041)***" — in-repo the fix is **0048** (0041 is stream_blob_core; "0041" is the pre-homing staging label 0048 carries internally). Replacement: "0048" at both sites.

19. **`scripts/sql_functions.py:322` (HEADER template) — STALE wording, propagated into 9 headers.** "defined {count} time(s) across {files}" — `files` is every migration that *touched* the function (grants/comments included), so nine canonical headers list non-defining migrations under "defined ... across" (click_purpose_immutable, create_account, get_my_clicks_hub_revision, list_click_members, list_my_published_stream, list_pending_members, my_actionable_counts, private.dispatch_stream_notifications_from_cron, private.drain_stream_blob_r2_deletions_from_cron — mostly 0089, which contains zero definitions). All True-latest pointers are nonetheless correct. Replacement template line: `-- Resolved from migration history: defined {count} time(s); history (definitions, grants, comments) across {files}.`

## Scripts and workflows

20. **`scripts/check-migration-ordinals.py:28-30` — STALE.** "not blocked behind the Docker-on-runner problem that blocks the SQL/pgTAP gate (#419, #429)" — the SQL gate now exists (`supabase-sql-tests.yml`, ubuntu-latest, full from-zero replay + suite) and its own header documents the tests are not pgTAP. Replacement: "This check is valuable because it is pure filename inspection — it needs no database at all, unlike the SQL test gate (supabase-sql-tests.yml), which boots a full local stack."

21. **`.github/workflows/migration-hygiene.yml:4-9` — STALE.** "migration-only PRs have no gate at all today ... the real SQL/pgTAP gate is blocked on Docker availability on the runner (#419, #429)" — both halves false since supabase-sql-tests.yml landed (runs on every PR with in-job change detection). Replacement: "supabase-sql-tests.yml is the full SQL gate (from-zero replay + supabase/tests on ubuntu-latest); this check complements it with instant filename-only hygiene that needs no stack."

22. **`.github/workflows/ios-ci.yml:12-14` — STALE.** "The dedicated SQL/pgTAP gate for supabase/** is a separate, **future** workflow blocked on Docker availability on the runner" — it exists (supabase-sql-tests.yml) and is not pgTAP. Replacement: "The dedicated SQL gate for supabase/** is supabase-sql-tests.yml, which uses the same always-runs + in-job-detection pattern."

23. **`.github/workflows/migration-function-diff.yml:53` — REVEALS-BUG.** `if: ... && hashFiles('/tmp/function-diff.md') != ''` — `hashFiles()` only evaluates paths under GITHUB_WORKSPACE; on `/tmp` it always returns empty, so the sticky-PR-comment step (whose comments at 52-57 and 67-68 describe its behavior) can **never** run, for all PRs, not just forks. Enforcement is unaffected (the Gate step re-raises the analyse outcome; the report is still in the step summary). Fix: write the report inside the workspace, or gate on the analyse step's outcome instead.

24. **`scripts/migration_function_diff.py:34-35` — STALE.** "For join_click, migrations 0007/0016/0017/0055/0063/0066 define it while 0027/0086 only mention it" — **0088** also defines it (the repair the same docstring cites at line 20; verified by grep). Replacement: "...0007/0016/0017/0055/0063/0066/0088 define it while 0027/0086 only mention it."

25. **`scripts/sql_functions.py:32` — STALE (minor).** Usage says `verify --live <staging-manifest.json>` but the manifest is slash-delimited plain text (the single string_agg value from MANIFEST_SQL), not JSON. Replacement: `<staging-manifest.txt>`.

26. **`scripts/sql_functions.py:391-393` — STALE (minor).** "MUST stay byte-identical to the SQL expression ... (see the canonical-form query in ADR-{n} ...)" — literal unfilled `{n}` placeholder, and the query lives in MANIFEST_SQL in this same file, not in the ADR. Replacement: "(see MANIFEST_SQL below and the manifest generator)".

## MAIN-DOC items (live on origin/main — outside this worktree's editable scope, flagged only)

27. **ADR-0050 §2.7** (known, confirmed): "the suite still does not run in CI, blocked on Docker availability on the self-hosted runner" — supabase-sql-tests.yml exists and runs the suite on ubuntu-latest.

28. **ADR-0050 §2.4 and §3/§5 follow-ups list — STALE.** §2.4: "our predicates reference only tables, so a single pass suffices [alphabetical]" — false now: `fetch_rotation_reseal_inputs` is `language sql` and calls `public.is_admin` (its line 51), and `sql_functions.py apply_order()` already implements the topological sort §2.4 said would only be needed hypothetically. §3/§5: `_stream_notification_recipient_eligible` now has its hand-authored canonical file, and the two `private` cron dispatchers were homed by migration 0092 with canonical files present — the "owed follow-up" list is partly done.

## Overflow (one line each)

- `peek_invite.sql:50`: "invalid token yields no rows" — a non-UUID token raises a cast exception at line 42 instead.
- `_licence_applies_to_click.sql:71`: "callers above" — sole caller is `accept_capture.sql:41` (singular; claim otherwise holds).
- `assign_licence.sql:17`: "target account must exist" understates — code also requires `closed_at is null` (safe direction).
- `accept_capture.sql`: also flips membership pending->active on accept — undocumented side effect, no comment contradicted.
- Duplicate same-signature grant/revoke blocks (replay noise, harmless — unlike findings 1-2 which target dropped signatures): `_shred_blob_object.sql:68-73`, `accept_guardian.sql:79-82`, `admit_member.sql:61-77`, `opt_in_person.sql:82-91`, plus the known `_stream_blob_deliverable_to` pair.
- `_ttl_shred_expired_blobs.sql:43`: "no exception-driven control flow" sits directly above a begin/exception guard (wording, behavior fine).
- `supabase-sql-tests.yml:240`: "unblocks the other 89 migrations" — 93 files now (dated count).
- `request_guardianship.sql`: accepts a PENDING opt-in while comments reason from "opted into that Click" (mostly moot post-0053).
- `migration_function_diff.py` usage block omits the `--files` mode named in its own parser error.

## Known-context reconciliation (checked, deliberately NOT findings)

- **DUP-1** `opt_in_person.sql`: comments are silent on any consent_ref guard (consent_ref merely stored/coalesced) — no comment claims the reverted guard exists, so no REVEALS-BUG.
- **SB5** `publish_stream_blob.sql`: comments nowhere claim a streaming_enabled gate — correctly silent.
- **SB1**: rewritten recipient-principal comments in `_stream_blob_deliverable_to.sql` verified accurate against the body.
- `_stream_blob_deliverable_to.sql` duplicate trailing revokes: known cosmetic, not re-reported.
- Migration 0086's internal "0083" self-references: ledger, untouched — but findings 16-17 are canonical files carrying that wrong ordinal, which is the reportable/fixable half.

**Coverage statement.** SQL: 72 of 146 files read line-by-line end-to-end by a verified reader (slices 1+4 via completed agents whose cited evidence I re-checked, plus 12 by me); the other 74 were covered by mechanical extraction of every posture/caller/ordinal comment claim cross-checked against code facts, with full reads of everything flagged — not a human line-by-line read of those 74, stated plainly. All 145 resolver headers and every "True-latest" pointer machine-verified (clean). Python: 5 files exist (not 8 as briefed); sql_functions.py and check-migration-ordinals.py read in full; migration_function_diff.py read in its docstring/gate/CLI/self-test regions (~350 of 1513 lines) with claims grep-verified; help_contracts.py and build-wave-board.py read at header/CLI level and verified against their workflow callers. Workflows: all 7 read (supabase-sql-tests, migration-hygiene, migration-function-diff, help-contracts, help-projection-sync in full; ios-ci and ios-deploy headers plus their gating logic verified).
