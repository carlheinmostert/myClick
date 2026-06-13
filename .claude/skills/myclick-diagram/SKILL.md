---
name: myclick-diagram
description: myClick's house standard for INTERACTIVE Library diagrams — self-contained offline HTML/SVG with orthogonal connectors + line-jumps, hover tooltips that expand every acronym, numbered nodes AND connectors, pan/zoom/reset + drag-to-pan, single-accent dark style, accessible — wired into the Document Library on main with a deep link. Use when creating a new architectural/flow/data/pipeline diagram or explainer for the Library, upgrading an existing diagram (mermaid or static SVG) to this standard, or whenever Carl asks to build, upgrade, or standardise a diagram, schematic, explainer, or visualization.
---

# myClick interactive diagrams

The house standard for explanatory diagrams in the myClick Document Library: one self-contained, interactive, explorable HTML/SVG file. **Canonical reference implementation:** `docs/diagrams/post-shutter-pipeline.html` ("Post-shutter pipeline" in the Library). Open it, match it, beat it.

Why this standard exists: Carl is a visual learner; the Library is the home for everything we write; he wants every diagram to feel the same and to be deep-linkable in conversation (see the user memory on suggesting Library artifacts with deep links).

## The standard — every diagram has ALL of these

- [ ] **Self-contained & offline.** ONE `.html` file, NO external/CDN deps (no mermaid CDN, no web fonts). Inline `<style>`, `<svg>`, `<script>`.
- [ ] **Hand-authored inline SVG**, all content wrapped in a single `<g id="viewport">` so pan/zoom is one transform, never a re-layout.
- [ ] **Orthogonal connectors** — horizontal/vertical segments and right-angle bends only, never diagonals.
- [ ] **Line-jumps** — where one connector crosses another, the later edge hops over with a small semicircular arc, so a crossing never reads as a junction. (Algorithm in REFERENCE.md.)
- [ ] **Numbered everything, for reference.** Round badges on nodes (`1..N`); square badges on connectors — `F#` for solid flow edges, `A#` for dashed access edges. A legend explains the scheme so Carl can say "step 5 / flow F4 / access A2".
- [ ] **Hover tooltips** on every node, queue, destination AND connector — a rich fixed-position HTML `<div>` (NOT the SVG `<title>`), from a JS `data-tip` map. Each tooltip is SELF-CONTAINED: spell out every acronym inline the first time it appears in THAT tooltip (a reader hovering one node must understand every term in it).
- [ ] **Pan / zoom / reset.** `+` / `−` / live `%` readout / **Reset** controls (≈0.4×–4×, ~1.2× step); wheel/pinch zoom centred on the cursor; **drag the background to pan** (grab→grabbing; never starts on a node/badge/control; hide the tooltip during a drag). Reset → `translate(0,0) scale(1)`.
- [ ] **Style** — dark, flat (no gradients or decorative shadows), ONE accent only (gold `#e6b34d`). NO multi-colour action-coding (Carl dislikes it); carry meaning with shape, grouping, numbering, and the single accent.
- [ ] **Accessible** — leading visually-hidden `<h2 class="sr-only">` one-sentence summary; nodes/edges `tabindex`-focusable with `aria-label`s; controls labelled.
- [ ] **Accurate** — content matches the current code; cite measured figures where relevant; preserve every fact when upgrading.

## Workflow

1. **Build / upgrade.** Read the canonical reference and reuse its patterns. For an upgrade, first read the existing diagram for its CONTENT (preserve every fact) and note its current form (mermaid / static SVG). Then author the new `.html` to the checklist. For the heavy SVG work, delegate to a `frontend-architect` agent with the checklist + the reference file as the brief; require headless-browser verification (line-jumps present, tooltips fire after a transform, zoom/reset/drag work, every connector badged).
2. **Integrate into the Library** (docs go to MAIN). Place under `docs/diagrams/`. Add ONE item to `docs/library/library.json` (file/title/desc) under the right group. Run `python3 scripts/build-library.py`. Commit + push DIRECT to main via a worktree off `origin/main` — never the shared checkout, never a PR. Exact commands + the slug/deep-link rule are in [REFERENCE.md](REFERENCE.md).
3. **Hand Carl the deep link** — `docs/library/index.html#<slug>` (the Library iframes HTML docs, so the JS runs).

## Keeping it consistent

When the standard changes, update THIS skill AND the canonical reference first, then bring older Library diagrams up to match — every diagram should feel identical. The diagram a feature changes ships its own diagram update (extends "protocol/brand changes ship with the feature").
