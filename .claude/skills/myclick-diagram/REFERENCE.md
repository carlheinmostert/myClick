# myclick-diagram — reference

The reusable scaffold behind the standard. **The canonical, always-current source is `docs/diagrams/post-shutter-pipeline.html`** — when in doubt, copy from there. This file distils its patterns so an agent (or a `frontend-architect` sub-agent brief) can reproduce them without re-deriving them.

**Scope of this file:** the *universal* sections (Design tokens, Tooltip system, Accessibility, Library integration) apply to every diagram kind. The *flow-diagram-module* sections (Authoring the SVG, Connector badges, Line-jumps, Pan/zoom/drag) apply only to node-and-connector diagrams — a simulator (e.g. the detection-tiling explainer) keeps its own live controls and skips them. See the SKILL "Diagram kinds" note.

## Table of contents

1. [File skeleton](#file-skeleton)
2. [Design tokens](#design-tokens)
3. [Authoring the SVG](#authoring-the-svg)
4. [Tooltip system](#tooltip-system)
5. [Connector badges](#connector-badges)
6. [Line-jumps](#line-jumps)
7. [Pan / zoom / drag](#pan--zoom--drag)
8. [Accessibility](#accessibility)
9. [Library integration](#library-integration)

---

## File skeleton

One self-contained `.html`. No CDN, no web fonts, no build step — it must open offline and run identically when iframed by the Library.

```
<!doctype html><html lang="en"><head>
  <meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
  <title>myClick — <topic></title>
  <style> :root tokens + page chrome + #tip + .zoomctl + #diagram cursors </style>
</head><body>
  <h2 class="sr-only"> one-sentence summary of the whole diagram </h2>
  <h1> title </h1>
  <p class="sub"> legend sentence: what solid vs dashed mean, how to interact </p>
  <div class="card stage">
    <div class="zoomctl" role="group" aria-label="Diagram zoom and pan controls"> + / % / − / Reset </div>
    <svg id="diagram" viewBox="0 0 W H" role="img" aria-label="...">
      <defs> arrowhead markers </defs>
      <style> SVG class styles (.node-bg, .fl, .ac, badges, …) </style>
      <g id="viewport">        <!-- EVERYTHING lives here; pan/zoom is one transform on it -->
        <path class="fl flowedge" data-edge="F1" data-tip="F1" d="M… L…" marker-end="url(#flowhead)"/>
        <g class="node-g" data-tip="t1" data-kind="node"> <rect class="node-bg"/> <text class="t">…</text> </g>
        <path class="ac accedge" data-edge="A1" data-tip="A1" d="…" marker-end="url(#acchead)"/>
        <g id="edgeBadges"></g>   <!-- connector badges injected here by script -->
      </g>
    </svg>
  </div>
  <div id="tip" role="status" aria-live="polite" aria-hidden="true"></div>
  <script> (IIFE: TIPS map → tooltips → badges → line-jumps → pan/zoom/drag) </script>
</body></html>
```

Script ordering inside the IIFE is load-bearing: **badges are computed from the original path `d` BEFORE line-jumps rewrite it.** Wire tooltips, then inject badges, then run the line-jump pass, then pan/zoom.

---

## Design tokens

Dark, flat. The neutral chrome below is shared by every diagram so they feel identical; on top of it, **add the semantic colour tokens that encode this diagram's meaningful axis** (see "Diagram colour vocabulary" in SKILL.md). Colour is an instructive tool here — the app's monochrome rule does NOT apply to diagrams.

```css
:root{
  /* shared neutral chrome — copy verbatim */
  --bg:#0f1115; --panel:#161a21; --ink:#e7ebf0; --dim:#9aa4b2; --line:#2a313c;
  --accent:#e6b34d;            /* gold — base accent / structural emphasis */
  --node:#1b212b; --node-stroke:#3a4452;
  --flow:#5b6675; --flowhead:#8a93a1;

  /* semantic palette — include the subset this diagram's axis needs, and legend it */
  --sync:#e6b34d;   /* fast / synchronous path (now, at the press)        */
  --async:#5aa9e6;  /* async / deferred / queued path (backpressured)     */
  --ram:#5fbf8f;    /* in-memory / safe / never persists                  */
  --disk:#d9654f;   /* on-disk / persists / risk surface                  */
  --leave:#d98a5b;  /* leaves the device / leaves safety (the one export) */
  --queue:#b08ad9;  /* queue/persistence ACCESS edges (dashed N/D)        */
}
```

Colour reinforces shape + numbering + labels; it is never the only channel (greyscale-/colourblind-safe). Give every colour a legend entry naming what it means.

SVG element classes (inside the in-SVG `<style>`):

```css
.node-bg{fill:#1b212b;stroke:#3a4452;stroke-width:1.4}     /* default node */
.q-bg{fill:#1c1a12;stroke:#e6b34d;stroke-width:1.5}        /* a queue/persistent store */
.dest-bg{fill:#181e1b;stroke:#5d7a55;stroke-width:1.4}     /* a destination */
.leave-bg{fill:#241a14;stroke:#d98a5b;stroke-width:1.7}    /* the one that leaves the device */
.t{fill:#e7ebf0;font:600 13.5px -apple-system,Segoe UI,Roboto,sans-serif}   /* node label */
.ts{fill:#aab2bf;font:11px …}                              /* node sub-label */
.fl{stroke:#5b6675;stroke-width:1.8;fill:none;stroke-linejoin:round;stroke-linecap:round}  /* solid flow */
.ac{stroke:#e6b34d;stroke-width:1.5;stroke-dasharray:5 4;fill:none;stroke-linejoin:round}  /* dashed access */
/* connector badges — SQUARE so they never read as round step badges */
.ebadge-bg{fill:#0f1115;stroke-width:1.3} .ebadge-flow{stroke:#8a93a1} .ebadge-acc{stroke:#e6b34d}
.ebt{font:800 10px ui-monospace,Menlo,monospace} .ebt-flow{fill:#c4ccd8} .ebt-acc{fill:#f2d79a}
g.node-g:hover .node-bg{stroke:var(--accent)}              /* hover highlight via the accent only */
```

The `#tip` and `.zoomctl` CSS are stable chrome — copy them from the canonical file unchanged.

Meaning is carried by **shape, grouping, numbering, labels — reinforced by purposeful colour.** Colour the meaningful semantic axis (fast/sync vs async, RAM vs disk, shared vs duplicated) using the semantic tokens above, e.g. give "fast-path" nodes/edges a `--sync` stroke and "async-path" ones a `--async` stroke; tag on-disk nodes `--disk`, in-RAM nodes `--ram`. Always add a legend row per colour, and make sure shape + number still carry the meaning so the diagram survives greyscale. (This is the deliberate OPPOSITE of the app UI, which is monochrome.)

---

## Authoring the SVG

- **Coordinates are hand-placed.** Pick a `viewBox` (e.g. `0 0 1180 1020`) and lay nodes on a rough grid. Keep the main spine on one x; fan branches out to parallel columns.
- **Connectors are orthogonal.** Every `d` is `M`/`L` only, axis-aligned segments with right-angle bends. NO diagonal `L`, no curves except the line-jump arcs the script adds. Diagonals break the badge + line-jump math (both assume axis-aligned segments).
- **Every node** is a `<g class="node-g" data-tip="KEY" data-kind="node|leave">` wrapping its `rect`/`text`. The `data-tip` keys a TIPS entry. Add a round step badge (`<circle>` + `<text class="nd">N</text>`) for numbered steps.
- **Every connector** is a `<path class="fl flowedge" …>` (solid flow) or `<path class="ac accedge" …>` (dashed access), carrying BOTH `data-edge="F#"/"A#"` (the label the script stamps onto its badge) and `data-tip="F#"/"A#"` (its tooltip key).
- **Number scheme:** round badges `1..N` on nodes; square `F#` on solid flow edges; square `A#` on dashed access edges. A legend (the `.sub` line + an aside list) explains it so Carl can say "step 5 / flow F4 / access A2".

---

## Tooltip system

A single fixed-position HTML `<div id="tip">` (NOT the SVG `<title>` — that can't be styled and lags). Content comes from a `TIPS` map keyed by `data-tip`.

```js
var TIPS = {
  t1: { n:"1", title:"Shutter pressed", body:"… self-contained prose …" },
  F1: { n:"F1", edge:true, title:"flow F1 · A → B", body:"Solid flow edge. …" },
  // n: the badge number/label; edge:true → square badge in the tooltip; kind:"leave" → warm accent
};
```

**The self-contained-acronym rule (the heart of the standard).** Inside each `body`, the first time an acronym/jargon term appears *in that tooltip*, expand it inline in parentheses — even if another tooltip already defined it. A reader hovering one node in isolation must understand every term in it. e.g. "…on the ANE (Apple Neural Engine — a dedicated AI chip)…", "ZSL (Zero-Shutter-Lag — pulls the frame from a rolling buffer…)". Expand again in the next tooltip that uses it.

Wiring (one `wireTip` per node, badge, and edge): `mouseenter`→`showTip`, `mousemove`→`positionTip`, `mouseleave`→`hideTip`, plus `tabindex="0"` + `aria-label` + `focus`/`blur` so keyboard users get the same tip. `showTip` builds `innerHTML` from `escapeHtml(title)`/`escapeHtml(body)` with the number span; `positionTip` reads `evt.clientX/clientY` (already in screen space, so it stays correct at any pan/zoom) and flips the tip to stay on-screen. Copy `showTip`/`hideTip`/`positionTip`/`escapeHtml`/`wireTip` from the canonical file unchanged.

---

## Connector badges

Square badges injected by script at a clear point on each connector, AFTER tooltips and BEFORE line-jumps. Reuses the path geometry:

- `parsePts(d)` — regex the `M`/`L` points out of the `d`.
- `segsOf(pts)` — adjacent axis-aligned segments (each tagged `horiz`/`vert`).
- `badgeAnchor(pts)` — midpoint of the **longest** segment (most room, least likely to collide with a hop).
- `makeEdgeBadge` — a `<g class="edge-g" data-tip=KEY>` with a `~19×15` rounded `rect` + the `F#`/`A#` text; appended to `#edgeBadges` and `wireTip`-d.

Iterate `svg.querySelectorAll('path.flowedge, path.accedge')`, badge each. Square shape + monospace text is what distinguishes them from the round step badges.

---

## Line-jumps

Post-process pass: where a *later* connector crosses an *earlier* one, the later edge hops over with a small semicircular arc, so a crossing never misreads as a T-junction. Run AFTER badges (it mutates `d`).

Algorithm:
1. Collect every connector as `{el, idx, pts, segs}` in document order (`idx` = draw order; later idx = the one that hops).
2. For each `later` edge, for each of its segments, scan every `earlier` edge's segments for a **true interior X-crossing** — `crossHV(h, v)` returns the point only when the vertical's x lies strictly inside the horizontal's x-range AND the horizontal's y strictly inside the vertical's y-range (epsilon = 2, so touching endpoints/junctions don't count).
3. `rebuildWithHops(edge, hops)` rewrites the `d`: walk each segment, and at each hop draw `L` to `R` (=7) before the crossing, an `A R R 0 0 sweep` arc over it, then continue. Sweep direction depends on travel direction (horiz vs vert) so the arc always bows the same way. Dedup hops per segment and sort them along the direction of travel.

Copy `crossHV`, `parsePts`, `segsOf`, `rebuildWithHops`, `fmt` from the canonical file — they are geometry, not content, and need no per-diagram change. **They require orthogonal, `M`/`L`-only paths** — which is why diagonals are banned.

---

## Routing around nodes (never behind)

A connector must never pass *behind* a node — an edge whose interior crosses an activity/decision/queue/destination box reads as if it terminates there. Each edge may touch only its own source and target nodes, at their boundary; everywhere else it routes through clear space.

How to author it: lay nodes out first, then thread each edge through the **corridors between** node columns/rows, adding orthogonal breakpoints to detour. When a straight drop/run would clip a box, step the edge sideways into the nearest gap, run parallel to the box, then step back. (Worked example — the post-shutter pipeline's A8 ran down `x=420`, straight behind node 6 whose bbox is `x:150–450`; rerouted to the open corridor at `x=700`, between node 8's right edge `650` and the queue column's left edge `760`.)

Verify mechanically with the bundled checker:

```bash
python3 scripts/check_routing.py docs/diagrams/<file>.html      # exits non-zero, lists every violation
```

It parses each `g.node-g` bbox (union of its child shapes) and every `flowedge`/`accedge` path, and flags any segment whose interior (inset 5px) crosses a node that is NOT that edge's endpoint. Re-route the listed edges and re-run until it prints `TOTAL violations: 0`. Run it as the last gate before integrating any flow diagram. (It also catches accidental diagonals — those bbox-overlap a column of nodes.)

---

## Pan / zoom / drag

All implemented as ONE transform on `#viewport`: `translate(tx,ty) scale(s)`. The layout never re-flows; only the transform changes — so it's cheap and tooltips (which read screen-space `clientX/Y`) stay accurate.

State: `{ s:1, tx:0, ty:0 }`, with `VB_W/VB_H` = the viewBox dims, `MIN_S 0.4`, `MAX_S 4`, `STEP 1.2`.

- `applyTransform()` writes the transform + updates the `%` readout + the live `aria-label`.
- `clientToUser` / `zoomBy(factor, clientX, clientY)` — zoom keeping the point under the cursor fixed (buttons omit the coords → zoom about centre).
- `resetView()` → `s=1, tx=0, ty=0`.
- Buttons `#zoomIn`/`#zoomOut`/`#zoomReset`; `wheel` (incl. trackpad pinch = ctrl+wheel) zooms toward the cursor, softened by `Math.pow(factor, …deltaY…)` so one notch isn't a full step.
- **Drag-to-pan** via Pointer Events: `pointerdown` starts a pan ONLY if `!isInteractive(e.target)` (not on a `g.node-g` or `g.edge-g`) — so dragging never trips a tooltip or fights a button; toggle `grab`→`grabbing`; `hideTip()` for the duration; `setPointerCapture`. `pointermove` converts the screen delta to viewBox units and updates `tx/ty`. `pointerup`/`cancel`/`leave` end it.
- Keyboard: `+`/`-`/`0` zoom-reset, arrows pan, when the SVG is focused.

Copy this whole block from the canonical file — it is fully generic; only `VB_W`/`VB_H` change per diagram.

---

## Accessibility

- Leading `<h2 class="sr-only">` that summarises the ENTIRE diagram in one sentence (a screen-reader user gets the gist without traversing nodes).
- Every node/edge/badge: `tabindex="0"`, `role="img"`, `aria-label` built from its tip (`n + title + body`), and `focus`/`blur` that show/hide the same tooltip.
- Controls are real `<button>`s with `aria-label`/`title`. The `%` readout is `aria-hidden` (the live `aria-label` on the SVG carries zoom state instead).

---

## Library integration

Docs live on **main** (never staging, never a PR). Work from a throwaway worktree off `origin/main` so the shared checkout is untouched.

```bash
cd /Users/chm/dev/myClick
git fetch origin
WT=$(mktemp -d)/lib-diagram
git worktree add "$WT" origin/main           # detached off latest main
cd "$WT"
git switch -c docs/diagram-<slug>            # short-lived; we push to main below

# 1. place the file
cp /path/to/new-or-upgraded.html docs/diagrams/<name>.html

# 2. register ONE manifest item (under the right group, e.g. "How it works")
#    edit docs/library/library.json:
#      { "file": "docs/diagrams/<name>.html", "title": "<Title>", "description": "<one line>" }

# 3. regenerate the reader
python3 scripts/build-library.py

# 4. commit docs + manifest + generated index together, push to MAIN
git add docs/diagrams/<name>.html docs/library/library.json docs/library/index.html
git commit -m "docs(diagrams): <name> — <what changed>"
git push origin HEAD:main

cd /Users/chm/dev/myClick && git worktree remove "$WT" --force
```

Then **pull main in the shared checkout** so the file appears in Carl's tree (`git -C /Users/chm/dev/myClick pull`), and hand Carl the deep link.

### Deep link / slug rule

The Library viewer routes on `location.hash`. The slug is the doc's repo-relative path, lowercased, every non-alphanumeric run replaced by `-`:

```
docs/diagrams/post-shutter-pipeline.html  →  docs-diagrams-post-shutter-pipeline-html
deep link = docs/library/index.html#docs-diagrams-post-shutter-pipeline-html
```

The Library iframes HTML docs, so the embedded JS (tooltips, pan/zoom) runs inside the reader. See the user memory on suggesting Library artifacts with deep links.
