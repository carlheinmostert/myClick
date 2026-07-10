# Floating toolbar stacked polish — device QA (2026-07-10)

Branch `feat/floating-toolbar-designer` · SHA `f7fce551` · build **1585** (Debug, `camera.myclick.ios.dev`). Not merged to integ. Covers the six stacked polish items on top of base `1741cd50` (build 1584).

## A. Chrome behaviour

- [ ] 1. Open any L2 (e.g. Faces / Styles / Misc). Tap outside the pill on the dimmed scrim — L2 retracts to L1 only.
- [ ] 2. Open an L2, then tap a different L1 toggle (e.g. Select on Stream, or Undo when present) — open L2 collapses before the toggle fires.
- [ ] 3. Confirm Misc (ellipsis) is the leftmost L1 chip on Viewfinder, Light Table, and Stream; myClick + Settings stay on the right.

## B. L2 layout + Clicks cloud

- [ ] 4. Open a busy L2 (Styles families, or Stream Clicks with several Clicks). Pill width stays at L1 width — content wraps / grows downward, never sideways.
- [ ] 5. Stream → Clicks: wrapping chip cloud; **All** is first; on = black-on-white, off = white-on-black (no On/Off text). Tap All to select-all / deselect-all.

## C. Styles effect previews

- [ ] 6. Light Table → Styles L2: Mosaic / Painterly / Sticker / App default show real effect swatches (not ellipsis). Drill Mosaic/Painterly → variant swatches; Sticker → glyph discs.
