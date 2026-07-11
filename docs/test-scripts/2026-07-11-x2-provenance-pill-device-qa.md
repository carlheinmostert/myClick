# X2 provenance pill — device QA (2026-07-11)

Focused retest for the X2 redesign: provenance moved from an on-photo watermark to an **As Taken–style popup pill** (`ProvenancePillView`), gated by the floating-toolbar **Provenance** toggle in Misc. The pill is presentation-only chrome on the **centred strip photo** and in the **loupe** — it rebinds per current photo and must **not** bake into developed pixels.

Supersedes section **B** of [2026-07-10-rats-and-mice-device-qa.md](2026-07-10-rats-and-mice-device-qa.md) for provenance-only runs. Other rats-and-mice items (X1, X4, X8, etc.) stay on that script.

## Table of Contents

- [Build under test](#build-under-test)
- [Device record](#device-record)
- [Prerequisites](#prerequisites)
- [A. Toolbar toggle](#a-toolbar-toggle)
- [B. Strip centre + scroll rebind](#b-strip-centre--scroll-rebind)
- [C. Loupe + zoom](#c-loupe--zoom)
- [D. Develop-to-Photos (no visual bake-in)](#d-develop-to-photos-no-visual-bake-in)
- [E. Accessibility spot check](#e-accessibility-spot-check)
- [F. Edge cases](#f-edge-cases)
- [Fail signals](#fail-signals)

## Build under test

- **App:** myClick dev (`camera.myclick.ios.dev`) — red **DEV** badge on the home screen
- **Branch:** `feat/rats-and-mice`
- **SHA:** `63932417` (tip; includes provenance-pill rebind fix on top of `e84ed7cf`)
- **Build:** **1594** or later — confirm in Settings → About (or dev footer) shows **build 1594+**
- **Scope:** X2 provenance pill only. Stream video publish, X5 long-press Live preview, and X11 pre-roll are out of scope.

## Device record

Fill in before you start:

| Field | Value |
| --- | --- |
| Device model | |
| iOS version | |
| Build shown in app | |
| Tester | Carl |
| Date | |

## Prerequisites

Do this once before the numbered checks:

1. **Light Table with multiple photos** — at least **three** items on the strip, with **different** provenance where possible:
   - **Mode A capture** (taken in myClick) with at least one recognised face and one obscured stranger.
   - **Mode B import** (if you have one handy) — different style token and/or different contributing Click.
   - Ideally mixed styles (e.g. Mosaic vs Sticker) so scroll rebind is obvious.
2. **Named Clicks** — at least one photo whose contributing Click resolves to a **local name** (so the pill shows a Click line, not counts-only).
3. **Photos preferred for core checks** — use stills for sections A–E. Keep one **Live** or **video** item for section F only.
4. Open **Light Table** with the floating toolbar visible:
   - If the bar shows only a collapsed **TOOLS** capsule (uppercase label + chevron), **tap it once** to expand the full toolbar.
   - On the expanded L1 row, tap **Misc** (far-left **ellipsis** `⋯` chip) to open its L2 row beneath.
5. Start with **Provenance OFF** (seal outline glyph) so toggle-on behaviour is clean.

**Toolbar path for checks 1–3:** expand **TOOLS** (if collapsed) → L1 **Misc** (ellipsis) → L2 **Provenance** tile (seal glyph + label). Settings and Microphone sit in the same Misc L2 row.

**Video note:** the bottom-trailing **Lens: As Taken** label appears only on stills using the publish lens surface; plain **video** plates omit it by design. With **Provenance ON**, the top-leading provenance pill should still appear on centred video and in the loupe (check 23).

**What the pill should show (when ON):** compact white-on-scrim popup, top-leading on the current photo. Lines are stamp-safe only — **Capture** or **Import**, style name, **Kept / Obscured / Removed** counts, contributing **Click name(s)**, and capture/import **date + time**. No face names, no raw Click ids.

## A. Toolbar toggle

- [ ] 1. **Misc → Provenance present** — Expand **TOOLS** if the bar is collapsed, then tap L1 **Misc** (ellipsis `⋯`). **Pass:** L2 row shows **Provenance** with seal glyph (`checkmark.seal` / `checkmark.seal.fill`) and label.
- [ ] 2. **Toggle ON** — Tap Provenance in the Misc L2 row. **Pass:** tile shows ON (filled seal); centred strip photo or video gains the popup pill top-leading. Transient hint may read "Photo provenance shown".
- [ ] 3. **Toggle OFF** — Tap Provenance again. **Pass:** pill disappears immediately from the centred strip; no ghost scrim or stale text left on the plate or neighbours.

## B. Strip centre + scroll rebind

These checks target the prior bug: pill only appeared when **no** photo was focused on the strip.

- [ ] 4. **Pill on centred photo** — With Provenance ON and a photo centred on the strip, **Pass:** pill is on **that** centred photo (not only on empty strip / not only on side neighbours).
- [ ] 5. **Neighbour plates clean** — While one photo is centred, glance at partially visible neighbour plates. **Pass:** pill appears on the **centre** plate only, not duplicated on left/right neighbours.
- [ ] 6. **Scroll rebind** — Scroll the strip so a **second** photo centres (different mode/style/Click if possible). **Pass:** pill **updates** to match the new centred photo (mode line, counts, Click name, timestamp all change appropriately).
- [ ] 7. **Scroll back** — Return to the first photo. **Pass:** pill matches the first photo again (proves rebind, not a single static overlay).
- [ ] 8. **Rapid scroll** — Flick through several photos quickly, then stop on one. **Pass:** pill settles on the final centred photo with correct content; no stuck text from an in-between frame.

## C. Loupe + zoom

- [ ] 9. **Loupe inherits pill** — With Provenance ON, double-tap the centred photo to open the loupe. **Pass:** same provenance pill appears top-leading over the loupe photo (content matches the current frame).
- [ ] 10. **Loupe page rebind** — In the loupe, swipe/page to the next photo (if multiple). **Pass:** pill updates per loupe current photo the same way as on the strip.
- [ ] 11. **Pinch zoom** — Pinch to zoom in the loupe (or double-tap zoom). **Pass:** pill stays as **chrome** over the image (scrim popup), scales/moves with the loupe layout, and does **not** look painted into the photo pixels.
- [ ] 12. **Pan while zoomed** — Pan around the zoomed image. **Pass:** pill remains readable chrome; photo detail under it is not permanently labelled (no watermark burn-in effect).
- [ ] 13. **Close loupe** — Dismiss loupe back to strip. **Pass:** pill still on centred strip photo if Provenance remains ON; strip and loupe did not desync (same content for same photo).

## D. Develop-to-Photos (no visual bake-in)

The in-file **metadata** provenance stamp (ADR-0014) is expected on develop. This check is only for the **visual** pill overlay.

- [ ] 14. **Develop with pill ON** — On a photo with Provenance ON, develop/export to Apple Photos.
- [ ] 15. **Photos app inspection** — Open the developed photo in Apple Photos (full screen, pinch-zoom into top-leading corner). **Pass:** **no** visible provenance popup, scrim box, or watermark text baked into the image. Stranger obscuring and style effects are normal; only the review-time pill must be absent.
- [ ] 16. **Develop with pill OFF** — Toggle Provenance OFF, develop a different photo. **Pass:** same — no visual overlay in Photos. (Metadata stamp may still exist; that is correct and not part of this visual check.)

## E. Accessibility spot check

- [ ] 17. **VoiceOver label** — Enable VoiceOver. Focus the provenance pill on the centred strip (or loupe). **Pass:** spoken label starts with **"Photo provenance"** and reads mode/style, kept/obscured/removed counts, Click name(s), and timestamp. **Fail:** any **face name** or internal id spoken.
- [ ] 18. **Pill is non-interactive** — With VoiceOver, swipe through elements on the plate. **Pass:** pill is announced but does not trap focus as a tappable control that blocks strip paging or loupe gestures.

## F. Edge cases

- [ ] 19. **Single photo** — Light Table with only **one** item. Provenance ON. **Pass:** pill shows on that sole centred photo; toggle OFF removes it cleanly.
- [ ] 20. **Persistence** — Toggle Provenance ON, leave Light Table, reopen Light Table on the same session/device. **Pass:** toggle state restores (ON) and pill returns on the centred photo without needing to re-toggle.
- [ ] 21. **Import-only photo** — On a Mode B import frame, pill ON. **Pass:** first line reads **Import** (not Capture); style and counts match that import.
- [ ] 22. **No Click name line** — If you have a frame whose Click ids do not resolve locally, pill ON. **Pass:** pill still shows mode/style, counts, and timestamp; Click line omitted (not a crash, not placeholder ids).
- [ ] 23. **Live or video item** *(if available on strip)* — Centre a Live Photo or Mode A video with Provenance ON. **Pass:** provenance pill shows top-leading on the centred plate and in the loupe (same as stills). **Note:** bottom-trailing **Lens: As Taken** may be absent on plain video — that is expected; fail only if the provenance pill is missing, layout crashes, or develop bakes the visual pill in.

## Fail signals

- Pill visible only when **no** photo is centred on the strip → rebind bug not fixed (pre-`63932417` behaviour).
- Pill on **neighbour** plates simultaneously, or text stuck after scroll → centre-only binding broken.
- Strip shows pill but loupe does not (or content mismatches for the same photo) → strip/loupe presentation drift.
- Developed JPEG/Live still shows the **visual** scrim popup in Photos → presentation chrome incorrectly baked into output.
- VoiceOver speaks a **person name** from face markers → provenance pill leaked PII (stamp-safe field violation).
- Toggle OFF leaves residual scrim/text → visibility gate not clearing.
