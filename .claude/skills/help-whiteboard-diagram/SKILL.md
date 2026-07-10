---
name: help-whiteboard-diagram
description: >-
  Create or redraw myClick product-guide diagrams in the locked lo-fi
  whiteboard (hand-drawn teaching) style. Use when adding Help diagrams,
  refreshing stale guide graphics, iterating diagram style tokens, or when
  Carl asks to redraw / restyle product-guide SVGs.
---

# Help whiteboard diagram

## Table of contents

1. [When to use](#when-to-use)
2. [Locked style](#locked-style)
3. [Create a new diagram](#create-a-new-diagram)
4. [Iterate / redraw later](#iterate--redraw-later)
5. [Restyle after brand finalizes](#restyle-after-brand-finalizes)
6. [Do not](#do-not)

## When to use

- New atom needs a **diagram** (relationships / flows) — not a UI screenshot
- Existing Help SVG is stale, wrong, or Carl wants a redraw
- Brand tokens change and diagrams need a **token pass** (not a conceptual rewrite)

Canonical lock mockup (preview on localhost from `docs/mockups/`):

`docs/mockups/help-whiteboard-diagram-style.html`

Full rules + tokens: [STYLE.md](STYLE.md). SVG stroke vocabulary: [kit.svg](kit.svg).

**Home:** lives in this worktree for now; on `myclick-help` bootstrap, **copy this skill into that repo** (authoring home for the guide). Do not invent a second diagram language.

## Locked style

- **Lo-fi hand-drawn whiteboard** — teaching theme, marker on board
- **Diagrams = ideas**; **screenshots = real controls** (never fake iPhone chrome)
- Labels: Caveat (or equivalent handwritten feel); body UI copy stays Source Sans / product fonts
- Colours via CSS/SVG variables only — see STYLE.md (`--marker` is temporary, not coral, not final brand)
- One idea per figure; max ~5–7 labels; alt text required
- Prefer **SVG** so redraw/restyle is cheap

## Create a new diagram

1. Read [STYLE.md](STYLE.md) and skim the lock mockup.
2. Write a one-sentence **teaching point** (if you need two sentences, split into two diagrams).
3. Draft SVG using [kit.svg](kit.svg) primitives (wobbly box, circle, arrow, stick figure, accent stroke).
4. Set `role="img"` + meaningful `aria-label` / `<title>` (Assistant + a11y).
5. Preview via local static server from the mockups or help assets folder; open in Cursor browser.
6. Wire into the atom as a media id (when the help corpus exists); keep source SVG in the help repo `assets/diagrams/`.

## Iterate / redraw later

When Carl says “redraw X” or style drifts:

1. Open the existing SVG + the atom’s teaching point (do not change the point unless asked).
2. Re-apply STYLE.md — fix out-of-style bits (fake UI, too many labels, wrong accent).
3. Keep the same **media id** if the meaning is unchanged; bump asset hash / file when publishing the pack.
4. Re-preview on localhost; show Carl before publishing.
5. If the **method** itself changes (new rules), update STYLE.md + the lock mockup **in the same change** as the first redraw that uses the new rules — never leave skill and mockup disagreeing.

## Restyle after brand finalizes

1. Update CSS variables in STYLE.md + lock mockup (`--marker`, board, ink).
2. Batch-replace variable values in SVG sources (do not hand-recolour paths to hex).
3. Do **not** redraw every diagram unless shapes themselves are wrong.
4. Still no coral (`#FF6B35` / homefit accent).

## Do not

- Draw fake phone bezels, shutter buttons, or UI that pretends to be a screenshot
- Use emoji, glow, purple gradients, or dense “infographic” clutter
- Put legal/Privacy Policy prose into a diagram
- Author diagrams only as raster PNG when SVG will do
- Change the locked style casually mid-corpus — update STYLE.md + mockup first
