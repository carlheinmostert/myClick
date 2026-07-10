# Floating toolbar Tools Capsule collapse + Face icons — device QA (2026-07-10)

Branch `feat/floating-toolbar-designer` · build stamped at install · Debug (`camera.myclick.ios.dev`). Not merged to integ.

Covers model v15 Tools Capsule collapse, Face icons at **75%** disc fill, expanded collapse-chevron **drag-to-reposition**, and expanded chevron **frosted glass** (parity with Tools Capsule).

## A. Collapse / expand (Tools Capsule)

- [ ] 1. Viewfinder — expanded L1 has **no** myClick / Settings on the trailing edge. Trailing control is collapse (chevron-down). Misc (ellipsis) is far left.
- [ ] 2. Open Misc — L2 shows **myClick** and **Settings** (plus Mic). Tap myClick → hub; Settings → Settings. Same on Light Table and Stream Misc.
- [ ] 3. Tap trailing collapse — whole FT collapses to a frosted **Tools** capsule (label + chevron). **No grip dots.**
- [ ] 4. Tap anywhere on the Tools capsule — expands back to L1 only (not a previous L2).
- [ ] 5. Drag the Tools capsule — whole surface repositions; drop persists. Expand and confirm position held.
- [ ] 6. Open an L2 (e.g. Faces or Misc), then collapse — L2 is discarded. Expand returns to L1 only (no restored branch).
- [ ] 7. Collapse on Viewfinder, switch to Light Table (or Stream) — that surface’s own expand/collapse memory is independent. Return to Viewfinder — still collapsed.

## B. Face icons (~75% disc fill)

- [ ] 8. Light Table → Faces L1 chip: face glyph fills ~75% of the circle (smaller than build 1587’s ~90%; still larger than the old tiny inset).
- [ ] 9. Open Faces L2 — Face blur (dashed ring) and Face markers (boxed face) likewise fill ~75% of their discs.

## C. Expanded collapse chevron (drag + glass)

- [ ] 10. Expanded L1 — drag the trailing chevron-down: the whole floating toolbar moves; drop persists. A short tap still collapses (item 3).
- [ ] 11. Expanded collapse chevron reads as **frosted glass** (same material look as the collapsed Tools Capsule), not a flat dark disc.
