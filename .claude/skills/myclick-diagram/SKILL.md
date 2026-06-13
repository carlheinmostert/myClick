---
name: myclick-diagram
description: myClick's house standard for Library diagrams — self-contained offline HTML/SVG, dark single-accent style, hover tooltips that expand every acronym inline, accessible, deep-linked into the Document Library on main. Flow/architecture diagrams add orthogonal connectors + line-jumps, numbered nodes and connectors, and pan/zoom/reset + drag; interactive simulators keep their controls re-skinned to the house style. Use when creating a new architectural/flow/data/pipeline diagram, schematic, explainer, or visualization for the Library, upgrading an existing one (mermaid or static SVG) to this standard, or whenever Carl asks to build, upgrade, or standardise a diagram.
---

# myClick interactive diagrams

The house standard for explanatory diagrams in the myClick Document Library: one self-contained, interactive, explorable HTML/SVG file. **Canonical reference implementation:** `docs/diagrams/post-shutter-pipeline.html` ("Post-shutter pipeline" in the Library). Open it, match it, beat it.

Why this standard exists: Carl is a visual learner; the Library is the home for everything we write; he wants every diagram to feel the same and to be deep-linkable in conversation (see the user memory on suggesting Library artifacts with deep links).

## Diagram kinds — apply the right module

The standard is two layers. The **universal house style** applies to EVERY diagram. On top of it, pick the module that fits the artifact — don't force one kind's treatment onto another:

- **Flow / architecture / data-flow diagram** (nodes + connectors: pipelines, dataflows, state machines, entity maps) → the **flow-diagram module**: hand-SVG in a `<g id="viewport">`, orthogonal connectors + line-jumps, numbered nodes (round) + connectors (square `F#`/`A#`), pan/zoom/reset + drag. The post-shutter pipeline is the reference.
- **Interactive simulator / parameter explorer** (live sliders, presets, a readout calibrated to real data) → the **simulator module**: keep the controls and the live model; apply the house style + tooltips + accessibility. Do NOT bolt on connector badges or line-jumps — there are no connectors to number. `docs/explainers/detection-tiling-explainer.html` is this kind.

## Universal house style — EVERY diagram has ALL of these

- [ ] **Self-contained & offline.** ONE `.html` file, NO external/CDN deps (no mermaid CDN, no web fonts). Inline `<style>`, `<svg>`, `<script>`. (A mermaid-CDN import is the most common thing an upgrade must remove.)
- [ ] **Hover tooltips** on every meaningful element — a rich fixed-position HTML `<div>` (NOT the SVG `<title>`), from a JS `data-tip` map. Each tooltip is SELF-CONTAINED: spell out every acronym inline the first time it appears in THAT tooltip (a reader hovering one element must understand every term in it).
- [ ] **Style** — dark, flat (no gradients or decorative shadows), ONE accent only (gold `#e6b34d`). NO multi-colour action-coding (Carl's standing rule — e.g. NEVER red=bad/green=good); carry meaning with shape, grouping, numbering, text tags, and the single accent. The one sanctioned second tone is `--leave` (`#d98a5b`) for a single "leaves the device / leaves safety" emphasis.
- [ ] **Accessible** — leading visually-hidden `<h2 class="sr-only">` one-sentence summary of the whole diagram; interactive elements `tabindex`-focusable with `aria-label`s; controls labelled.
- [ ] **Accurate** — content matches the current code/spec; cite measured figures where relevant; preserve EVERY fact when upgrading (read the old version first).

## Flow-diagram module — additionally, for node-and-connector diagrams

- [ ] **Hand-authored inline SVG**, all content wrapped in a single `<g id="viewport">` so pan/zoom is one transform, never a re-layout.
- [ ] **Orthogonal connectors** — horizontal/vertical segments and right-angle bends only, never diagonals (the badge + line-jump math assumes axis-aligned `M`/`L` paths).
- [ ] **Line-jumps** — where one connector crosses another, the later edge hops over with a small semicircular arc, so a crossing never reads as a junction. (Algorithm in REFERENCE.md.)
- [ ] **Numbered everything, for reference.** Round badges on nodes (`1..N`); square badges on connectors — `F#` for solid flow edges, `A#` for dashed access edges. A legend explains the scheme so Carl can say "step 5 / flow F4 / access A2".
- [ ] **Pan / zoom / reset + drag.** `+` / `−` / live `%` readout / **Reset** controls (≈0.4×–4×, ~1.2× step); wheel/pinch zoom centred on the cursor; **drag the background to pan** (grab→grabbing; never starts on a node/badge/control; hide the tooltip during a drag). Reset → `translate(0,0) scale(1)`.

## Simulator module — additionally, for parameter explorers

- [ ] **Keep the live model and controls** (sliders, presets, readouts) and the calibration to real data; re-skin to the house style, add tooltips (acronym-expanding) on controls/legend/marks, and the accessibility layer. No connector badges or line-jumps.

## Workflow

1. **Build / upgrade.** Decide the diagram KIND (flow vs simulator) and read the canonical reference for that kind. For an upgrade, first read the existing diagram for its CONTENT (preserve every fact) and note its current form (mermaid / static SVG) and what violates the standard (CDN import, red/green coding, light theme). Then author the new `.html` to the universal checklist + the right module. For the heavy SVG work, delegate to a `frontend-architect` agent with the checklist + the reference file as the brief; require verification (flow: line-jumps present, tooltips fire after a transform, zoom/reset/drag work, every connector badged; simulator: controls still drive the model, tooltips fire, house style applied).
2. **Integrate into the Library** (docs go to MAIN). Place under `docs/diagrams/`. Add ONE item to `docs/library/library.json` (file/title/desc) under the right group. Run `python3 scripts/build-library.py`. Commit + push DIRECT to main via a worktree off `origin/main` — never the shared checkout, never a PR. Exact commands + the slug/deep-link rule are in [REFERENCE.md](REFERENCE.md).
3. **Hand Carl the deep link** — `docs/library/index.html#<slug>` (the Library iframes HTML docs, so the JS runs).

## Keeping it consistent

When the standard changes, update THIS skill AND the canonical reference first, then bring older Library diagrams up to match — every diagram should feel identical. The diagram a feature changes ships its own diagram update (extends "protocol/brand changes ship with the feature").
