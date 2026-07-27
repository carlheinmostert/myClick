# Floating toolbar model

## Table of contents

- [Artifacts](#artifacts)
- [How to talk about nodes](#how-to-talk-about-nodes)
- [Icons](#icons)
- [Presentation chrome](#presentation-chrome)
- [Styles chip visuals](#styles-chip-visuals)
- [Conditional visibility](#conditional-visibility)
- [L1 promotion](#l1-promotion)
- [Locked interaction model](#locked-interaction-model)
- [Editing the model](#editing-the-model)
- [Related](#related)

Interactive specification of the shared **Floating Tool Pill** — surfaces, contexts, L1 chips, and L2+ drill content. Discussion / redesign source of truth for removing the chevron + bottom card.

## Artifacts

| File | Role |
|---|---|
| [`floating-toolbar-model.json`](./floating-toolbar-model.json) | **Source of truth** — hierarchy, locked decisions, composition examples, per-node icons + presentation |
| [`floating-toolbar-viewer.html`](./floating-toolbar-viewer.html) | Interactive expandable tree (open in Cursor) |
| [`floating-toolbar-l2-mockup.html`](./floating-toolbar-l2-mockup.html) | L2 captionStatus mock (ToolCard-style tiles; L1 stays icon-only) |
| [`floating-toolbar-clicks-pills-mockup.html`](./floating-toolbar-clicks-pills-mockup.html) | L2 multiSelectCloud mock (wrapping Click filter chips; All slot 0; contrast-only On/Off) |
| [`floating-toolbar-styles-effects-mockup.html`](./floating-toolbar-styles-effects-mockup.html) | Styles L2 family/variant effect-preview mock (`SyntheticFace.swatch` language; no ellipsis) |
| [`floating-toolbar-collapse-mockup.html`](./floating-toolbar-collapse-mockup.html) | Collapse/expand mock — expanded L1 (Misc + tools + collapse handle); Tools Capsule locked as collapsed affordance (glass, full-surface drag + tap, **drag handle restored 2026-07-27**); other options kept in compare for history; per-surface memory demo |
| [`floating-toolbar-icons/`](./floating-toolbar-icons/) | Real SF Symbol PNGs exported from the Mac catalog (`NSImage(systemSymbolName:)`) — same names the iOS bar uses |

Open the viewer from the same folder (or via the local docs server) so it can `fetch` the JSON and icon PNGs.

## How to talk about nodes

Cite a node by its yellow **`#N`** ref (preferred in discussion) or its stable **dot-path id**:

```text
#49  →  pill.surface.lightTable.shared.l1.faces
#13  →  …faces.faceBlur (L2 under Faces)
#14  →  …faces.faceMarkers (L2 under Faces)
#15  →  pill.surface.lightTable.shared.l1.styles
#56  →  …styles.painterly
#61  →  …l1.depthOfField (→ #62 Refine focus)
#63  →  …l1.remove (→ #64 Erase brush)
#23  →  pill.surface.lightTable.shared.l1.undo
#26  →  pill.surface.lightTable.shared.l1.misc.shred (custom shredAll)
#27  →  …misc.import (tray.and.arrow.down)
#9   →  pill.surface.viewfinder.l1.misc.mic (promote to L1 when video / live)
#72  →  pill.surface.viewfinder.l1.selfTimer (→ #73 Off / #74 3s / #75 5s / #76 10s) — immediately left of #67
#67  →  pill.surface.viewfinder.l1.captureMode (→ #68 Photo / #69 Video / #70 Live)
#72  →  pill.surface.viewfinder.l1.format (→ #73 Aspect / #77 Quality clouds)
#34  →  pill.surface.stream.l1.direction
#60  →  pill.surface.stream.l1.filters
#39  →  pill.surface.stream.l1.clicks (→ #71 All · #40 per-Click cloud)
#42  →  …misc.download (single Download, selectionCount ≥ 1)
#44  →  …misc.retract (arrow.uturn.up)
```

Example: *“#49 Faces opens #13/#14; #72 Format opens Aspect/Quality clouds; Timer opens Off/3s/5s/10s; #67 Capture mode opens #68/#69/#70; #15 Styles L2 is Mosaic · Painterly · Sticker · App default; Stream L1 is Misc · Direction · Select · Filters · Clicks; #39 Clicks L2 is multiSelectCloud (All + per-Click).”*

Keep `#N` stable once cited. New nodes get the next free number; do not renumber existing refs.

## Icons

Every node has an `icon` object:

| `kind` | Meaning |
|---|---|
| `custom` | `ToolIconView` geometry from `ToolIcons.swift` — `#49` Faces, `#13` Face blur (`manualObscure`), `#14` Face markers, `#26` Shred all (`shredAll`); also `ShutterModeIcon` for `#67`–`#70` Capture mode |
| `sfSymbol` | Real SF Symbol — `on` / optional `off` names from code, PNG under `floating-toolbar-icons/` |
| `textLabel` | Control is `Text(...)` in code today (Click filter capsules, etc.) — no glyph |
| `effectSwatch` | Live Settings-equivalent obscure preview via `SyntheticFace.swatch` — Styles family tiles + mosaic/painterly variants + App default |
| `stickerGlyph` | Bundled sticker glyph asset (`StickerGlyphDisc`) — Styles sticker variants |
| `unset` | Planned chip; glyph not chosen yet (e.g. Misc) |
| `none` | Structural node (surface / row / cluster), not a chip |

When a tool has `cardIcon`, **both bar and card** draw `ToolIconView` (`BarToggle` in `FloatingToolPill.swift`). The tree shows that custom glyph, not the SF Symbol fallback.

## Presentation chrome

Locked defaults: **L1 = icon-only**; **L2 (and in-place drill on that row) = captionStatus** — icon + caption + status, mirroring old ToolCard tiles. See the L2 mock and `presentation` on chip nodes in the JSON.

**Exception — multi-select lists:** L2 may use **`multiSelectCloud`** instead (wrapping name-only chips, contrast-only On/Off, no status text). Locked for Stream Click filters (`#39` → `#71` All + `#40` per-Click). See `l2-multiselect-cloud` / `l2-no-widen` and the Clicks pills mock.

**Exception — Viewfinder Format:** L2 may use **`formatClouds`** (title + mode hint + labeled Aspect / Quality pill clouds; recording lock note). Locked for Format (`#72`). Spec: `docs/design/camera-format/camera-format.md`.

| Field | Meaning |
|---|---|
| `presentation.l1.chrome` | Always `iconOnly` |
| `presentation.l2.chrome` | `captionStatus` (default) · `multiSelectCloud` (multi-select filter lists) · `formatClouds` (Format sheet variant B) |
| `presentation.l2.caption` | Defaults to `label` when omitted |
| `presentation.l2.status.kind` | `onOff` · `branch` · `action` · `none` · `contrastOnly` (cloud) |

Status kinds: `onOff` (toggles), `branch` (short line; may include `example`), `action` (idle/armed cue), `none` (navigate etc.), `contrastOnly` (cloud — filled invert vs hollow, no On/Off text). The viewer shows a `cap+…` badge for captionStatus and a `cloud` badge for multiSelectCloud / formatClouds; detail pane previews both.

## Styles chip visuals

Locked (`styles-effect-previews`): Styles L2 family tiles and in-place variant chips show **real effect previews** — not ellipsis, not solid-color placeholders, not plain text-only discs.

| Row | Visual |
|---|---|
| Family tiles (Mosaic · Painterly · Sticker · App default) | Derived group visual from the family's representative effect (square / watercolor / smiley-on-blur / factory watercolor) |
| Mosaic / Painterly variants | Settings-equivalent `SyntheticFace.swatch` (same path as `ObscureStyleSection` / `StyleSwatchCache`) |
| Sticker variants | Sticker glyph assets (`StickerGlyphDisc`) |

Production reuses `SyntheticFace.swatch` for family tiles and non-sticker variant swatches. See the styles-effects mock and `conventions.stylesChipVisual` in the JSON.

## Conditional visibility

Chips may declare optional `visibility` so the host only composes them for certain environments.

- **Hidden ≠ removed** — the node stays in the tree; the host filters before L1/L2 composition.
- **Orthogonal** to badges, the legacy `conditional` string, and **placement** (see below).
- Omit `visibility`, or `default: "visible"` with empty/absent `when` → always visible.
- `when` entries are **OR'd**; fields within an entry are **AND'd**. A match flips opposite of `default`.
- Environment dimensions: `surface`, `context`, `mode`, `selectionMin`, `undoStackNonEmpty`.
- Modes catalog (viewfinder): `photo` · `video` · `live` — matches `CaptureMode` rawValues.

The viewer shows a purple `gated` badge and a **Simulate env** control that dims nodes that would not compose.

## L1 promotion

**Promotion ≠ visibility.** A chip can live permanently under an L2 parent and *also* appear on L1 when relevant.

```json
"placement": {
  "home": "l2",
  "parent": "pill.surface.viewfinder.l1.misc",
  "promoteToL1When": [
    { "surface": "viewfinder", "mode": ["video", "live"] }
  ]
}
```

- **Home** stays L2 — the chip is always under its parent when that branch is open.
- **`promoteToL1When`** (same predicate shape as `visibility.when`) adds an L1 appearance when any entry matches.
- Do **not** use `visibility.default: hidden` for promote-style tools.

Seeded: `#9` Microphone — always under Viewfinder Misc L2; promotes to L1 when mode is `video` or `live`. In photo mode it is L2-only. Viewer badge: `promote` / `L1 now` / `L2 only`.

## Locked interaction model

- **No chevron, no bottom card.** The pill is the whole UI.
- **Max two rows:** L1 always visible; one exclusive L2 row.
- **Depth beyond L2** drills in-place on the L2 row (back arrow). Untoggle the L1 parent to collapse.
- **Chip kinds:** `toggle` · `branch` · `action` · `navigate`.
- **Presentation:** L1 icon-only; L2 caption + status (`captionStatus`) by default; multi-select lists use `multiSelectCloud` (wrapping cloud, contrast-only); Format uses `formatClouds`. L2 never widens the FT.
- **Conditional visibility:** optional env predicates; host filters before compose (see above).
- **L1 promotion:** optional `placement` — L2 home + promote to L1 when relevant (Mic #9).
- **Durable spine (v14):** myClick + Settings move under Misc — **not** L1 durable anchors. Trailing slot = collapse/expand only (`settings-to-misc`, `handle-collapse`).
- **Collapse memory:** remembered per surface (Viewfinder / Light Table / Stream).
- **Collapse discards L2:** expand returns to L1 only.
- **Collapsed visual:** Tools Capsule (`collapsed-affordance-tools-capsule`) — frosted glass, full-surface drag, full-surface tap-to-expand, **plus a drag handle** (amendment 2026-07-27, below). Mock: [`floating-toolbar-collapse-mockup.html`](./floating-toolbar-collapse-mockup.html).
  - *Amendment 2026-07-27 (Carl).* The 10 July decision removed the handle ("no grip dots"). It comes back. Full-surface drag and full-surface tap-to-expand are **unchanged** and remain the primary interaction — the handle is **additive**, and carries the same gesture, so a tap on it expands and a drag on it repositions exactly as anywhere else on the pill. The collapsed pill grows ~14pt wider to reserve the handle's band. Everything else in the 10 July decision stands as written.
- **Drag handle traces the toolbar** (`grip-traces-silhouette`, 2026-07-27): the handle is an offset outline of whatever silhouette the toolbar's trailing side presents, at two fixed clearances — never a fixed pair of arcs. Bar alone → the cap-hug. Bar + card below → over the cap, straight down the shared trailing edge, round the card's bottom outer corner. Card above → the mirror. The seam corner is squared to match, so the handle never curves back inward across the card. Every state that shows a handle reserves the handle's band in its own width.
- **Misc far left:** ellipsis Misc is L1 slot 0 on every surface (`misc-far-left`).
- **No duplication:** L1 tools never reappear under Misc — except placement-promoted chips.
- **Misc** = true orphans only, plus myClick + Settings (navigate). **Undo** is L1 + stack badge when relevant — not Misc.
- **DoF (#61) / Remove (#63)** = L1 branches; brush is L2 only (`#62` / `#64`). Mutually exclusive via exclusive-expand. Flat `refineFocus` chip is retired (`#65`).
- **Light Table** = one surface with `strip` / `loupeAtFit` / `loupeZoomed` contexts that inherit shared defaults.
- **Faces** = L1 branch → Face blur + Face markers on L2 (shared FaceGlyph icon on the parent).
- **Styles** = L1 branch → L2 = Mosaic · Painterly · Sticker · App default → variants/glyphs drill the same L2 row; chip circles = effect swatches / sticker glyphs (`styles-effect-previews`).
- **Stream Direction** = L1 branch → Both · In · Out.
- **Stream Filters** = L1 branch → Heart · Show hidden · Unseen (badge retained).
- **Stream Clicks** = L1 branch `#39` → L2 multiSelectCloud: All (`#71`, slot 0) + per-Click chips (`#40`).
- **Stream Download** = one Misc action (`selectionCount ≥ 1`); Retract uses `arrow.uturn.up`.
- **Viewfinder Capture mode** = L1 branch `#67` → Photo · Video · Live (`CaptureMode` / `ShutterModeIcon`).
- **Viewfinder Format** = L1 branch `#72` → in-pill Format sheet (`formatClouds`: Aspect + Quality pill clouds). Icon-only `slider.horizontal.3`. Locked while Video recording.
- **Destructive** = existing ActionGate arm-confirm on the chip.

## Editing the model

1. Edit `floating-toolbar-model.json` (add/move chips, change kinds, fill context overrides).
2. Reload the HTML viewer — no build step.
3. Keep ids stable once cited; rename labels freely.

## Related

See locked decisions and composition examples in the JSON; open the viewer for the interactive tree.
