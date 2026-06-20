---
name: myclick-diagram
description: myClick's house standard for Library diagrams — self-contained offline HTML/SVG, dark style with colour used as an instructive tool (a semantic palette + legend, NOT the app's monochrome rule), hover tooltips that expand every acronym inline, accessible, deep-linked into the Document Library on main. Flow/architecture diagrams add orthogonal connectors + line-jumps, numbered nodes and connectors, and pan/zoom/reset + drag; interactive simulators keep their controls re-skinned to the house style. Use when creating a new architectural/flow/data/pipeline diagram, schematic, explainer, or visualization for the Library, upgrading an existing one (mermaid or static SVG) to this standard, or whenever Carl asks to build, upgrade, or standardise a diagram.
---

# myClick interactive diagrams

The house standard for explanatory diagrams in the myClick Document Library: one self-contained, interactive, explorable HTML/SVG file. **Canonical reference implementation:** `docs/diagrams/post-shutter-pipeline.html` ("Post-shutter pipeline" in the Library). Open it, match it, beat it.

Why this standard exists: Carl is a visual learner; the Library is the home for everything we write; he wants every diagram to feel the same and to be deep-linkable in conversation (see the user memory on suggesting Library artifacts with deep links).

## Diagram kinds — apply the right module

The standard is two layers. The **universal house style** applies to EVERY diagram. On top of it, pick the module that fits the artifact — don't force one kind's treatment onto another:

- **Flow / architecture / data-flow diagram** (nodes + connectors: pipelines, dataflows, state machines, entity maps) → the **flow-diagram module**: hand-SVG in a `<g id="viewport">`, orthogonal connectors + line-jumps, numbered nodes (round) + connectors (square `F#`/`A#`), pan/zoom/reset + drag. The post-shutter pipeline is the reference.
- **Interactive simulator / parameter explorer** (live sliders, presets, a readout calibrated to real data) → the **simulator module**: keep the controls and the live model; apply the house style + tooltips + accessibility. Do NOT bolt on connector badges or line-jumps — there are no connectors to number. `docs/explainers/detection-tiling-explainer.html` is this kind.
- **Reference / entity diagram** (a dense entity-relationship, UML, or architecture graph, often many of them in one doc — e.g. the data model) → the **reference module**: ENGINE LAYOUT is acceptable and expected (hand-authoring orthogonal routing for a 20-entity graph is impractical and not how these are drawn). Apply the universal house style (dark, instructive colour by entity CLASS with a legend, tooltips, accessibility, pan/zoom per diagram) on top of the laid-out graph. The orthogonal-connector + line-jump + routing-checker requirements do NOT apply here (the engine routes; it generally routes around nodes already). NEVER alter an entity or relationship when re-skinning — the data model is the source of truth. `docs/data-model-diagrams.html` is this kind.

## Universal house style — EVERY diagram has ALL of these

- [ ] **Self-contained & offline.** ONE `.html` file, NO external/CDN deps (no mermaid CDN, no web fonts). Inline `<style>`, `<svg>`, `<script>`. (A mermaid-CDN import is the most common thing an upgrade must remove.)
- [ ] **Hover tooltips** on every meaningful element — a rich fixed-position HTML `<div>` (NOT the SVG `<title>`), from a JS `data-tip` map. Each tooltip is SELF-CONTAINED: spell out every acronym inline the first time it appears in THAT tooltip (a reader hovering one element must understand every term in it).
- [ ] **Style** — dark, flat (no gradients or decorative shadows) on the canonical `:root` tokens. **Use colour as a deliberate, instructive tool** — see "Diagram colour vocabulary" below. (NOTE: Carl's no-colour-coding rule is for the APP UI, which is cloned monochrome; it does NOT apply to diagrams. In diagrams colour is encouraged where it makes the structure more understandable.)
- [ ] **Accessible** — leading visually-hidden `<h2 class="sr-only">` one-sentence summary of the whole diagram; interactive elements `tabindex`-focusable with `aria-label`s; controls labelled.
- [ ] **Accurate** — content matches the current code/spec; cite measured figures where relevant; preserve EVERY fact when upgrading (read the old version first).

## Flow-diagram module — additionally, for node-and-connector diagrams

- [ ] **Hand-authored inline SVG**, all content wrapped in a single `<g id="viewport">` so pan/zoom is one transform, never a re-layout.
- [ ] **Orthogonal connectors** — horizontal/vertical segments and right-angle bends only, never diagonals (the badge + line-jump math assumes axis-aligned `M`/`L` paths).
- [ ] **Route AROUND nodes, never behind.** A connector must never pass behind an activity/decision/queue/destination block — an edge crossing under a node reads as if it connects to it. Give the edge extra orthogonal breakpoints to detour through a clear corridor; it may only touch its own source and target nodes (at their boundary). VERIFY mechanically with `scripts/check_routing.py <file>` (it flags any segment whose interior crosses a non-endpoint node's bbox) — re-route until it reports 0 violations.
- [ ] **Line-jumps** — where one connector crosses another, the later edge hops over with a small semicircular arc, so a crossing never reads as a junction. (Algorithm in REFERENCE.md.)
- [ ] **Numbered everything, for reference.** Round badges on nodes (`1..N`); square badges on connectors — `F#` for solid flow edges, `A#` for dashed access edges. A legend explains the scheme so Carl can say "step 5 / flow F4 / access A2".
- [ ] **Pan / zoom / reset + drag.** `+` / `−` / live `%` readout / **Reset** controls (≈0.4×–4×, ~1.2× step); wheel/pinch zoom centred on the cursor; **drag the background to pan** (grab→grabbing; never starts on a node/badge/control; hide the tooltip during a drag). Reset → `translate(0,0) scale(1)`.

## Simulator module — additionally, for parameter explorers

- [ ] **Keep the live model and controls** (sliders, presets, readouts) and the calibration to real data; re-skin to the house style, add tooltips (acronym-expanding) on controls/legend/marks, and the accessibility layer. No connector badges or line-jumps.

## Diagram colour vocabulary

Colour is encouraged in diagrams when it makes the structure more understandable — Carl's words: "Using color can be very instructive... the fast path versus the asynchronous path, you could apply color at many points there." Use it to encode the ONE meaningful semantic axis of the diagram (not decoration), with a **legend** naming what each colour means, and keep it **greyscale-/colourblind-safe** (colour reinforces shape + numbering + labels; it is never the only channel).

Recommended palette (extend the canonical `:root`; pick the subset that fits the diagram's axis):

```css
--accent:#e6b34d;   /* gold  — the base accent / structural emphasis            */
--sync:#e6b34d;     /* gold  — FAST / SYNCHRONOUS path (happens now, at the press) */
--async:#5aa9e6;    /* blue  — ASYNC / DEFERRED / QUEUED path (backpressured, later) */
--ram:#5fbf8f;      /* green — IN-MEMORY / safe / never persists                 */
--disk:#d9654f;     /* red   — ON-DISK / persists / risk surface                 */
--leave:#d98a5b;    /* warm  — LEAVES THE DEVICE / leaves safety (the one export) */
--queue:#b08ad9;    /* violet— queue / persistence ACCESS edges (the dashed N/D) */
```

Worked example (the canonical pipeline): colour the **synchronous spine** (shutter → fire-cue → capture, steps 1–3, "feels instant") in `--sync` gold and the **asynchronous heavy spine** (permit gate → detect → segment → obscure → resolve, steps 5–10, "~1.5 s, queued behind the permit") in `--async` blue, with the permit gate as the visible boundary between them. That single colour split makes "why a press feels instant but the safe image arrives a moment later" legible at a glance. Apply the same discipline per diagram: disk-lifecycle → `--ram` vs `--disk`; explainer-diagrams → shared core vs duplicated/own pipeline.

## Workflow

1. **Build / upgrade.** Decide the diagram KIND (flow vs simulator) and read the canonical reference for that kind. For an upgrade, first read the existing diagram for its CONTENT (preserve every fact) and note its current form (mermaid / static SVG) and what violates the standard (CDN import, red/green coding, light theme). Then author the new `.html` to the universal checklist + the right module. For the heavy SVG work, delegate to a `frontend-architect` agent with the checklist + the reference file as the brief; require verification (flow: line-jumps present, tooltips fire after a transform, zoom/reset/drag work, every connector badged; simulator: controls still drive the model, tooltips fire, house style applied).
2. **Integrate into the Library** (docs go to MAIN). Place under `docs/diagrams/`. Add ONE item to `docs/library/library.json` (file/title/desc) under the right group. Run `python3 scripts/build-library.py`. Commit + push DIRECT to main via a worktree off `origin/main` — never the shared checkout, never a PR. Exact commands + the slug/deep-link rule are in [REFERENCE.md](REFERENCE.md).
3. **Hand Carl the deep link** — `docs/library/index.html#<slug>` (the Library iframes HTML docs, so the JS runs).

## Keeping it consistent

When the standard changes, update THIS skill AND the canonical reference first, then bring older Library diagrams up to match — every diagram should feel identical. The diagram a feature changes ships its own diagram update (extends "protocol/brand changes ship with the feature").
