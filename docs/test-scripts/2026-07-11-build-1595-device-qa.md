# Build 1595 — device QA (2026-07-11)

Focused retest for the combined rats-and-mice wave install on **build 1595**. Retest the five items that failed or were pending on 1593/1594. Items already Passed on 1595 (or earlier) are listed for skip-unless-regression only. Stream video publish/receive and several Live features remain gated — confirm fail-closed, do not expect them to work.

## Table of Contents

- [Build under test](#build-under-test)
- [Device record](#device-record)
- [Prerequisites](#prerequisites)
- [A. Light Table video play/pause (X8)](#a-light-table-video-playpause-x8)
- [B. Toolbar swallows taps over face markers (X23)](#b-toolbar-swallows-taps-over-face-markers-x23)
- [C. Remove People arm does not bump undo (X24)](#c-remove-people-arm-does-not-bump-undo-x24)
- [D. Erase person → Erase brush (X22)](#d-erase-person--erase-brush-x22)
- [E. My Clicks Hub scroll smoothness (X12)](#e-my-clicks-hub-scroll-smoothness-x12)
- [Already passed — skip unless regression](#already-passed--skip-unless-regression)
- [Skip / gated — not on this build](#skip--gated--not-on-this-build)
- [Fail signals](#fail-signals)

## Build under test

- **App:** myClick dev (`camera.myclick.ios.dev`) — red **DEV** badge on the home screen
- **Branch:** `feat/rats-and-mice`
- **Build:** **1595** — confirm in Settings → About (or dev footer)
- **SHA:** tip **`fbed701e`** plus **uncommitted working-tree fixes** for X8 / X12 / X22 / X23 / X24 (combined wave). The installed binary is not a clean tagged SHA alone — note that if you file feedback.
- **Wave note:** X8 play/pause was Fail on 1594 (no visible control). 1595 includes the SwiftUI Button fix (sim-verified). Re-test strip + loupe on device.

## Device record

Fill in before you start:

| Field | Value |
| --- | --- |
| Device model | |
| iOS version | |
| Build shown in app | 1595 |
| SHA / note | fbed701e + uncommitted wave fixes |
| Tester | Carl |
| Date | 2026-07-11 |

## Prerequisites

Do this once before the numbered checks:

1. **Confirm build 1595** — Settings → About (or home DEV footer) shows **1595**.
2. **Mode A video on Light Table** — at least one short video taken in myClick (obscured strangers OK). Needed for section A.
3. **Still photo with face markers** — a centred still that shows face markers (recognised and/or stranger). Needed for sections B–D.
4. **Undo-visible photo** — same still (or another) where you can see whether an Undo chip/badge appears. Ideally one photo that already has Depth of Field applied (for the X24 DoF side-check).
5. **My Clicks Hub with several rows** — enough Clicks to scroll; include at least one streaming-enabled Click (matrix rain band) if you have one.
6. **Floating toolbar** — on Light Table, expand **TOOLS** if collapsed so the full L1 row is visible.
7. **Provenance OFF** for section D — Misc → Provenance should start OFF so erase-brush chrome is unambiguous. (You will briefly turn it ON for one check.)

---

## A. Light Table video play/pause (X8)

**Goal:** Mode A video plays and pauses **inside** the film-strip plate and the loupe aperture — no separate player sheet. Prior Fail on 1594: no visible play/pause.

### Strip (centred plate)

- [ ] 1. **Centre a video** — On Light Table, scroll until a Mode A video is the centred plate. **Pass:** plate shows a video poster (not a still-only look); you are ready to look for in-plate controls.
- [ ] 2. **Play control visible** — Without opening loupe, look at the centred video plate. **Pass:** a clear **play** control is visible **inside** the plate aperture (not a system full-screen player, not a sheet). **Fail:** no play/pause chrome at all (1594 failure).
- [ ] 3. **Tap play** — Tap the play control. **Pass:** video plays **in place** inside the plate; no modal sheet, no full-screen `VideoPlayer`, no jump to another surface.
- [ ] 4. **Tap does not open loupe** — While tapping play/pause, **Pass:** loupe does **not** open from that tap; strip does **not** page to a neighbour.
- [ ] 5. **Pause** — While playing, tap **pause**. **Pass:** playback stops in place; pause/play control remains in the plate.
- [ ] 6. **Strip still pages** — Drag horizontally on the strip (not on the play button). **Pass:** neighbouring items page as usual.
- [ ] 7. **Keep/cut unchanged** — Vertical keep/cut gesture on the plate still works as today. **Pass:** no regression from video chrome.
- [ ] 8. **Leave centre** — Scroll so the video is no longer centred. **Pass:** playback stops / tears down cleanly; no orphan player chrome on a neighbour plate.

### Loupe

- [ ] 9. **Open loupe on video** — Centre the video again, then double-tap the plate to open loupe. **Pass:** loupe opens on that video; face markers (if any) remain visible.
- [ ] 10. **Loupe play** — Tap play in the loupe aperture. **Pass:** video plays **inside** the loupe; no detached/full-screen player.
- [ ] 11. **Loupe scrub** — If a scrubber is present, drag it. **Pass:** scrub moves within the loupe aperture; still no separate player surface.
- [ ] 12. **Loupe pause + dismiss** — Pause, then dismiss loupe. **Pass:** returns to strip; no leftover player; centred strip control still usable.

### Motion / a11y spot

- [ ] 13. **Reduce Motion** *(optional)* — Enable Reduce Motion, centre the video. **Pass:** no unwanted auto-loop of motion; play still works when you tap.
- [ ] 14. **Double-tap while ready** — With video centred and ready (or playing), double-tap the plate (away from play if needed). **Pass:** loupe still opens; play chrome did not break double-tap.

---

## B. Toolbar swallows taps over face markers (X23)

**Goal:** Taps on the floating toolbar fire toolbar actions only — they must **not** fall through to face markers underneath ("Who is this?" / change-who).

- [ ] 15. **Park toolbar over a face** — On Light Table, centre a still with a visible face marker. Drag the floating toolbar so a toolbar button sits **directly over** that face marker.
- [ ] 16. **Tap an L1 tool** — Tap a toolbar button that overlaps the face (e.g. Misc, Faces, Styles, or another L1 chip). **Pass:** the toolbar action runs (branch opens / tool arms as expected). **Fail:** "Who is this?" / change-who menu or face sheet appears instead (or as well).
- [ ] 17. **Tap chevron / capsule** — With toolbar still overlapping a face, tap the collapse chevron or collapsed **TOOLS** capsule. **Pass:** expand/collapse only; no face menu.
- [ ] 18. **Tap L2 while overlapping** — Open any L2 row, drag so an L2 tile overlaps a face, tap that tile. **Pass:** L2 action only; no face marker menu.
- [ ] 19. **Loupe repeat** — Open loupe on a photo with face markers, park toolbar over a marker, tap a toolbar control. **Pass:** same swallow behaviour as on the strip.
- [ ] 20. **Face still tappable beside toolbar** — Move toolbar clear of faces; tap a face marker. **Pass:** face "Who is this?" / change-who still works when **not** covered by toolbar (proves markers are not dead).

---

## C. Remove People arm does not bump undo (X24)

**Goal:** Selecting / arming Remove People must **not** push an undo step. Undo increments only on a real edit (person removal or brush stroke).

- [ ] 21. **Note undo baseline** — Centre a still. Note whether an **Undo** chip/badge is present and its depth (or confirm Undo is absent when the stack is empty).
- [ ] 22. **Arm Remove People** — Tap **Remove People** on the floating toolbar (current L1 behaviour may auto-arm remove mode). **Pass:** undo depth is **unchanged**; no new Undo chip appears solely from arming.
- [ ] 23. **Real edit bumps undo** — While Remove is armed, remove a stranger (tap-to-remove / confirm) **or** paint one erase brush stroke. **Pass:** undo depth increments by **1**.
- [ ] 24. **Undo reverses the real edit** — Tap Undo. **Pass:** the last real edit reverses; arming Remove alone never left a spurious undo step underneath.
- [ ] 25. **DoF side-check** *(if available)* — On a photo that already has Depth of Field applied, note undo depth, then arm Remove People. **Pass:** undo depth still unchanged (DoF teardown on mode switch must not record history).

---

## D. Erase person → Erase brush (X22)

**Goal:** Erase person → Erase brush enters **manual obscure drawing** mode. No provenance / metadata / "Lens: As Taken" chrome appears from that path. Brush strokes actually obscure.

Start with **Provenance OFF** (Misc → Provenance).

- [ ] 26. **Open erase path** — On Light Table, centre a still. Tap **Erase person** (or Remove People → erase path), then **Erase brush**. **Pass:** brush / drawing mode arms for manual obscure.
- [ ] 27. **No provenance/metadata chrome** — With erase brush armed and Provenance OFF. **Pass:** **no** provenance pill, **no** metadata watermark, **no** "Lens: As Taken" (or similar) chrome appears because you entered erase brush. **Fail:** As Taken / provenance chrome shows as a side-effect of erase brush (1594 failure).
- [ ] 28. **Brush works** — Paint over a face or region. **Pass:** strokes obscure as expected (manual obscure drawing mode is live, not a dead tool).
- [ ] 29. **Provenance ON is independent** — Disarm erase if needed. Turn **Misc → Provenance ON**. **Pass:** provenance pill shows only because the toggle is ON. Arm erase brush again. **Pass:** erase brush still draws; provenance does **not** appear solely because erase brush was selected (pill may remain if toggle stays ON — that is OK; fail if erase brush **forces** chrome on when toggle is OFF).
- [ ] 30. **Provenance OFF + erase again** — Turn Provenance OFF, repeat Erase person → Erase brush. **Pass:** still no metadata/provenance overlay; brush still works.

---

## E. My Clicks Hub scroll smoothness (X12)

**Goal:** Hub list scrolls smoothly. Prior Fail on 1593: stutter from per-row matrix rain animation during scroll.

- [ ] 31. **Open Hub** — From the floating toolbar, open **My Clicks Hub** with several Clicks listed (include streaming-enabled rows with matrix rain if you have them).
- [ ] 32. **Scroll the list** — Flick and drag through the Hub list. **Pass:** motion feels smooth — no continuous per-frame stutter / hitch tied to rain animation.
- [ ] 33. **Streaming rows** — While scrolling past streaming-enabled rows, **Pass:** rain does not keep the scroll janky (rain may freeze or hide while dragging — that is OK).
- [ ] 34. **Control case** — If you have non-streaming rows only, or Reduce Motion on, scroll again. **Pass:** still smooth.
- [ ] 35. **Names / placement** — After scrolling, **Pass:** Click names and row placement still look correct (no layout regression).

---

## Already passed — skip unless regression

These Passed on build **1595** (or earlier on this wave). Do **not** retest unless something above feels related and broken.

| ID | What passed | Build note |
| --- | --- | --- |
| **X1** | Viewfinder landscape: bean handles hide; portrait: they return | Pass on 1595 |
| **X2** | Provenance as As Taken–style popup pill (Misc → Provenance); strip rebind; loupe chrome; not baked into develop | Pass on 1595 (after script path fix) |
| **X14** | Hub landing: Refresh \| Add left; Done right | Pass on 1593 |
| **X17** | Floating toolbar L1: My Clicks Hub immediately next to the chevron | Pass on 1595 |
| **X18** | Expanded toolbar glass matches collapsed toolbar + chevron | Pass on 1593 |
| **X19** | Bean handles use same glass as toolbar chevron | Pass on 1593 |

Quick regression only if you notice it while doing A–E:

- Landscape Camera still hides beans (X1).
- Provenance toggle still shows a pill, not a watermark (X2) — and erase brush must not fake that chrome (covered in D).
- Hub toolbar layout still Refresh \| Add / Done (X14).
- Hub chip still beside chevron; glass still consistent (X17–X19).

---

## Skip / gated — not on this build

Do **not** expect these to work. Optional: confirm fail-closed only.

| Item | Status | What to expect |
| --- | --- | --- |
| **Stream video publish / receive** (X9, X10, X13, X15) | Gated — PROTOCOL §11.2.1 measurement | Publishing video/Live to Stream fails loud or is unavailable. **Stills** Stream publish may still work. |
| **X5** Live long-press in-app preview | Queued | Strip may auto-peek; true press-hold `PHLivePhotoView` is **not** on this build. |
| **X11** Live pre-roll (~1.5s before shutter) | Queued | Live capture is post-shutter ~1.5s only. |
| **X20 / X21 / X25 / X26 / X27** | Design approved or open — not implemented on 1595 | Skip. X22/X24 behaviour here is the **current** Remove path, not the future X27 L2 redesign. |
| **X4** Live spine device verify | Integrated locally; not the focus of this script | Skip unless you specifically want a Live smoke; not required for 1595 wave sign-off. |

---

## Fail signals

- **X8:** No play/pause on centred video plate or loupe; play opens a sheet / full-screen player; play tap opens loupe or pages the strip.
- **X23:** Toolbar tap over a face opens "Who is this?" / change-who / blur sheet instead of (or as well as) the toolbar action.
- **X24:** Undo chip appears or depth increments when only arming Remove People; Undo after a real edit reveals a phantom arming step.
- **X22:** Erase brush shows Lens/provenance/metadata chrome with Provenance OFF; brush does not draw / does not obscure.
- **X12:** Hub scroll still hitchy whenever streaming/matrix rows are on screen (same feel as 1593 recording).
