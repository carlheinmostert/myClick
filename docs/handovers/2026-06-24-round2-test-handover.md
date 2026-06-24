# Round-2 device-test handover — myClick build 796 (2026-06-24)

> For a FRESH session whose job is to (1) DRIVE OUT the remaining round-2 test verdicts on build 796, then (2) BUILD the round-2 fix stack in a background wave, redeploy, and re-verify. Build 796 (dev flavour `camera.myclick.ios.dev`, staging backend) is installed on iPhone CHM. Follow the wave-round discipline: while Carl tests, only stack/reflect-as-table/answer — no builds until he calls the round done; then the wave runs in background sub-agents.

## Table of contents
1. [Mission](#1-mission)
2. [Current state](#2-current-state)
3. [The 19-item test list + status](#3-the-19-item-test-list--status)
4. [Remaining to verdict — how to test](#4-remaining-to-verdict--how-to-test)
5. [Round-2 fix stack — agreed fixes](#5-round-2-fix-stack--agreed-fixes)
6. [Open decisions for Carl](#6-open-decisions-for-carl)
7. [Rails and gotchas](#7-rails-and-gotchas)
8. [References](#8-references)

## 1. Mission
Drive out the remaining test-list verdicts (items 2, 8, 12, 18) on build 796. Then build the round-2 fix stack (§5) in a background wave, merge to staging (CI-gated), redeploy a dev build to iPhone CHM, and have Carl re-verify the fixed items.

## 2. Current state
- All 19 items of the 2026-06-24 device-feedback wave are on `staging` (PR #432 = 12 items; PR #433 = recovery of auth/settings + My Clicks hub/#362). The card fix (PR #435) added: the white-on-white affordance fix + dark-glass cards that REUSE the Light Table's real backdrop `FrostedViewfinderBackdrop` (blurred live camera + frost) fed via a shared LiveFrameStore.
- Build 796 (dev flavour, staging) is installed on iPhone CHM.
- Round-2 device testing is in progress. PASSED: 1, 4, 5, 6, 7, 9, 10, 11, 19. STACKED (issues, not yet built): 3, 13, 14, 15(#427), 16, 17, #362. NOT YET VERDICTED: 2, 8, 12, 18.
- Backend: `my_actionable_counts()` RPC exists on the staging Supabase branch (gjwsgizrruxhviuffhqj).

## 3. The 19-item test list + status
A — wave deliverables: 1 save-password "already set" (PASS) · 2 account page email identity (TO VERDICT) · 3 "Your name" dash (ISSUE: extends past name) · 4 dev tools triple-tap (PASS) · 5 dev captions inline (PASS) · 6 enrolment Done/Next person (PASS) · 7 no redundant import (PASS) · 8 tools icon = wrench.and.screwdriver (TO VERDICT) · 9 landscape import fits (PASS) · 10 import EXIF orientation (PASS) · 11 places spacing (PASS) · 12 add place → current location (TO VERDICT, device-only) · 13 satellite map + layers (ISSUE) · 14 delete place/event (ISSUE: swipe) · 15 add-event works / event window (ISSUE: window = #427) · 16 handle-based polygon editor (ISSUE: handles don't track zoom — critical) · 17 viewfinder landscape orientation (ISSUE: still rotates) · 18 "circle"→"Click" copy (TO VERDICT) · 19 My Clicks hub + #362 social drill-down (PASS).
The interactive checklist lived at `.claude/preview/test-list-792/index.html` (served on a local http port). A fresh session can re-serve it via `.claude/launch.json` (a `test-list-792` entry) or recreate it from this list.

## 4. Remaining to verdict — how to test
- 2 (Account page): Settings → tap Account → shows your EMAIL as identity + "End-to-end encryption is set up"; the raw account id + technical lines only under Developer.
- 8 (Tools icon): the Light Table tool-tray button is the wrench-and-screwdriver glyph (not the sliders icon).
- 12 (Add place → current location): add a place → the map starts on your current location (device-only; needs a real GPS fix).
- 18 (Copy): creating / joining a Click says "Click" everywhere, never "circle".

## 5. Round-2 fix stack — agreed fixes
- 3 — "Your name" dash: left-align the dashed underline with the name's first character (dash = name width); value-column scoping is otherwise correct.
- 13 — Map layer toggle: Hybrid (default) renders but switching to Satellite/Standard does nothing. `Map`'s `.mapStyle` is not re-applying live; force the Map to rebuild on layer change (e.g. `.id(mapLayer)`); verify all three layers switch.
- 14 — Delete swipe: the explicit "Delete" in the editor works, but list swipe-to-delete (`.onDelete`) doesn't fire — the row's tap-to-open gesture is starving the List swipe. Make swipe fire (Carl ALWAYS wants swipe kept as a secondary shortcut). Device-only to verify.
- 16 (CRITICAL) — Polygon handles don't track zoom: the handles are positioned by projecting vertices to screen points but that projection isn't recomputed against the map camera on zoom/pan, so handles detach from the polygon and editing breaks. Re-project handles against the live map camera on every zoom/pan. Device-only.
- 17 — Viewfinder still rotates 90° right in landscape (the wave's fix didn't take). The app is portrait-locked so interface orientation never goes landscape; drive the live-preview rotation from the camera connection's actual rotation angle (`videoRotationAngle` / `RotationCoordinator`), not interface orientation. Device-only.
- #362 — Notifications incomplete: only the in-app SOCIAL drill-down shipped (Clicks-button + per-Click badges, dark until you owe an admit/approval). Build the rest of #362 v1: (a) the APP-ICON badge set locally on background = (social owed) + (Light Table un-resolved capture count) — no push (push is v2); (b) style ALL count badges Apple WHITE-ON-RED (the in-app social badge is currently monochrome; the Light Table count too); (c) the in-app count is a SEPARATE overlay at the viewfinder BOTTOM-LEFT (a standalone "you owe N" indicator), kept clear of the camera-flip control there.

## 6. Open decisions for Carl
- Premises-editor cluster (13 + 14 + 16): hotfix now (they all live in the same editor; 16 blocks editor testing) OR fold into the round-close wave. Carl had not decided at handover.
- #427 (premises event-window authoring): item 15 — an event's window currently defaults at creation and is read-only afterwards (only "Extend the end"); full start/end authoring is the backlogged #427. BUILD now (a create-time start/end picker + editing) or leave deferred?

## 7. Rails and gotchas
- App/engineering CODE → `staging` (feature branch → staging, CI-gated, hard gate). DOCS → `main` + the Library. Do NOT merge to main, apply prod Supabase schema, or push a production TestFlight — Carl's gated calls.
- Agent worktree isolation: every build agent MUST create an EXPLICIT known worktree, edit ONLY under it (never the bare /Users/chm/dev/myClick/ios/... path — cwd resets leak edits into the shared checkout), use `git -C <worktree>`, and VERIFY `rev-list --count origin/staging..HEAD >= 1` before declaring done. The wave lost two whole groups to this; a recovery run was needed. Orchestrators must verify each branch is ahead before merging. Install watchers must check the REAL exit code (`if cmd; then`), never a piped `| tail` (false-positived once).
- Device-truth only: drag-tracking, map zoom, landscape orientation, live-location, and the frosted-camera glass show-through are NOT verifiable on the simulator (no camera/GPS, synthetic gestures emit no intermediate moves). Verify on iPhone CHM.
- Card glass: to match the Light Table on any surface, REUSE FrostedViewfinderBackdrop (the blurred live camera + frost) — never reinvent a backdrop (two attempts failed that way).
- Notification/count badges use Apple white-on-red — the one sanctioned exception to the app's monochrome rule; everything else stays monochrome/single-accent.
- xcodegen generate before every device build; BuildInfo is auto/lock-stepped — don't hand-edit it.

## 8. References
- PRs: #432, #433 (wave + recovery), #435 (card fix: white-on-white + dark glass).
- #362 spec: docs/superpowers/specs/2026-06-22-drill-down-notifications-design.md (the badge families, the my_actionable_counts RPC, v1 app-icon badge).
- #427: premises event-window authoring (backlog).
- Build 796 on iPhone CHM (dev flavour, staging backend).
