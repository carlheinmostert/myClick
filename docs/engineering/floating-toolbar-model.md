# Floating toolbar model

## Table of contents

- [Artifacts](#artifacts)
- [How to talk about nodes](#how-to-talk-about-nodes)
- [Icons](#icons)
- [Presentation chrome](#presentation-chrome)
- [Styles chip visuals](#styles-chip-visuals)
- [Conditional visibility](#conditional-visibility)
- [L1 promotion](#l1-promotion)
- [Responsive L1 composition](#responsive-l1-composition)
- [Shared glass treatment](#shared-glass-treatment)
- [Light Table provenance](#light-table-provenance)
- [Locked interaction model](#locked-interaction-model)
- [Editing the model](#editing-the-model)
- [Landing and branch reconciliation](#landing-and-branch-reconciliation)
- [Related](#related)

Interactive specification of the shared **Floating Tool Pill** — surfaces, contexts, adaptive L1 composition, L2+ drill content, direct My Clicks Hub, shared glass, ring beans, and presentation-only Light Table provenance. The former card-opening chevron and bottom card are gone; the dedicated collapse/expand chevron remains.

## Artifacts

| File | Role |
|---|---|
| [`floating-toolbar-model.json`](./floating-toolbar-model.json) | **Source of truth** — hierarchy, locked decisions, composition examples, per-node icons + presentation |
| [`floating-toolbar-viewer.html`](./floating-toolbar-viewer.html) | Interactive expandable tree (open in Cursor) |
| [`floating-toolbar-l2-mockup.html`](./floating-toolbar-l2-mockup.html) | L2 captionStatus mock (ToolCard-style tiles; L1 stays icon-only) |
| [`floating-toolbar-clicks-pills-mockup.html`](./floating-toolbar-clicks-pills-mockup.html) | L2 multiSelectCloud mock (wrapping Click filter chips; All slot 0; contrast-only On/Off) |
| [`floating-toolbar-styles-effects-mockup.html`](./floating-toolbar-styles-effects-mockup.html) | Styles L2 family/variant effect-preview mock (`SyntheticFace.swatch` language; no ellipsis) |
| [`floating-toolbar-collapse-mockup.html`](./floating-toolbar-collapse-mockup.html) | Collapse/expand mock — adaptive expanded L1 with direct My Clicks Hub immediately before collapse; one shared glass recipe; explicit Reduce Transparency preview; Tools Capsule locked as the collapsed affordance |
| [`floating-toolbar-icons/`](./floating-toolbar-icons/) | Real SF Symbol PNGs exported from the Mac catalog (`NSImage(systemSymbolName:)`) — same names the iOS bar uses |

Open the viewer from the same folder (or via the local docs server) so it can `fetch` the JSON and icon PNGs.

## How to talk about nodes

Cite a node by its yellow **`#N`** ref (preferred in discussion) or its stable **dot-path id**:

```text
#3   →  pill.durable.myClick (direct L1 My Clicks Hub)
#4   →  pill.durable.settings (included under every Misc)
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
#67  →  pill.surface.viewfinder.l1.captureMode (→ #68 Photo / #69 Video / #70 Live)
#34  →  pill.surface.stream.l1.direction
#60  →  pill.surface.stream.l1.filters
#39  →  pill.surface.stream.l1.clicks (→ #71 All · #40 per-Click cloud)
#42  →  …misc.download (single Download, selectionCount ≥ 1)
#44  →  …misc.retract (arrow.uturn.up)
#72  →  pill.surface.lightTable.shared.l1.misc.provenance
#73  →  pill.handle.collapse
```

Example: *“#49 Faces opens #13/#14; #67 Capture mode opens #68/#69/#70; #15 Styles L2 is Mosaic · Painterly · Sticker · App default; Stream L1 ends #3 then #73; #4 stays under Misc; #72 is Light Table Misc only.”*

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
| `unset` | No glyph catalogued yet (e.g. a still-unresolved redesign chip) |
| `none` | Structural node (surface / row / cluster), not a chip |

When a tool has `cardIcon`, **both bar and card** draw `ToolIconView` (`BarToggle` in `FloatingToolPill.swift`). The tree shows that custom glyph, not the SF Symbol fallback.

## Presentation chrome

Locked defaults: **L1 = icon-only**; **L2 (and in-place drill on that row) = captionStatus** — icon + caption + status, mirroring old ToolCard tiles. See the L2 mock and `presentation` on chip nodes in the JSON.

**Exception — multi-select lists:** L2 may use **`multiSelectCloud`** instead (wrapping name-only chips, contrast-only On/Off, no status text). Locked for Stream Click filters (`#39` → `#71` All + `#40` per-Click). See `l2-multiselect-cloud` / `l2-no-widen` and the Clicks pills mock.

| Field | Meaning |
|---|---|
| `presentation.l1.chrome` | Always `iconOnly` |
| `presentation.l2.chrome` | `captionStatus` (default) · `multiSelectCloud` (multi-select filter lists) |
| `presentation.l2.caption` | Defaults to `label` when omitted |
| `presentation.l2.status.kind` | `onOff` · `branch` · `action` · `none` · `contrastOnly` (cloud) |

Status kinds: `onOff` (toggles), `branch` (short line; may include `example`), `action` (idle/armed cue), `none` (navigate etc.), `contrastOnly` (cloud — filled invert vs hollow, no On/Off text). The viewer shows a `cap+…` badge for captionStatus and a `cloud` badge for multiSelectCloud; detail pane previews both.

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

## Responsive L1 composition

Supported portrait widths are **375pt (iPhone 13 mini)**, **390pt (iPhone 14)**, and **402pt (iPhone 16 Pro)** at default display scaling.

- L1 measures the available width and adaptively wraps/reflows lower-priority controls; it never clips or introduces sideways toolbar scrolling.
- The final pair is always **My Clicks Hub → collapse chevron**. The pair is atomic: no row break or other control may appear between them.
- Crowded states are mandatory inputs, not edge cases: promoted Mic, Undo stack badge, Hub owed-action badge, and the complete surface tool set may coexist.
- The full measured multi-row height participates in top and bottom safe-area clamping. A wrapped toolbar cannot hang below the safe area.
- X1 is separate but related: Camera ring beans are hidden in `landscapeLeft` / `landscapeRight` and return in portrait.

## Shared glass treatment

One app-level glass recipe covers four roles:

1. Expanded toolbar shell (L1 and any open L2 remain one shell).
2. Collapsed Tools capsule.
3. Collapse/expand chevron.
4. Every `PeanutHandle` bean across Camera, Light Table, and Stream.

The paint order is locked: draw the shared fill/highlight, clip it to the role shape, draw the hairline, then apply **exactly one outer shadow** outside the clip. Call sites add **zero** shell shadows, so opening L2 cannot create a second halo.

With **Reduce Transparency** enabled, every role disables material/blur and selects the same explicit **opaque dark fill + clear hairline + one outer shadow**. This is an explicit style branch, not an accidental result of a material becoming unavailable. Hit targets remain the whole visible bean/capsule/chevron surface; edge-drag strips remain where the ring grammar owns them.

The six bean routes are:

- Camera leading → Stream: tap + edge cross-drag; portrait only.
- Camera trailing → Light Table: tap + edge cross-drag; portrait only.
- Stream trailing → Camera: tap + edge cross-drag.
- Stream leading → Light Table: handle-only wrap.
- Light Table leading → Camera: handle-only.
- Light Table trailing → Stream: handle-only wrap.

## Light Table provenance

`#72 Provenance` is a toggle under **Light Table Misc**, beside the shared Settings include. It is not direct L1 and does not appear on Viewfinder or Stream.

- Default **OFF**, persisted through `AppSettings`, and restored across relaunch.
- ON shows a compact watermark inside the current photo aperture in strip and inside the transformed photo layer in loupe; it rides zoom/pan and rebinds as the current photo changes.
- Safe vocabulary only: known mode, style, aggregate kept/obscured/removed counts, locally resolved Click names, and timestamp. Never person IDs, embeddings, stranger identity, crops, or location.
- Presentation-only SwiftUI overlay. It is never supplied to develop, save, export, seal, publish, or any pixel renderer.

## Locked interaction model

- **No card-opening chevron, no bottom card.** The pill is the whole UI; `#73` remains solely for collapse/expand.
- **Max two rows:** L1 always visible; one exclusive L2 row.
- **Depth beyond L2** drills in-place on the L2 row (back arrow). Untoggle the L1 parent to collapse.
- **Chip kinds:** `toggle` · `branch` · `action` · `navigate`.
- **Presentation:** L1 icon-only; L2 caption + status (`captionStatus`) by default; multi-select lists use `multiSelectCloud` (wrapping cloud, contrast-only). L2 never widens the FT.
- **Conditional visibility:** optional env predicates; host filters before compose (see above).
- **L1 promotion:** optional `placement` — L2 home + promote to L1 when relevant (Mic #9).
- **Direct Hub:** `#3 My Clicks Hub` is direct L1 immediately before `#73`; it keeps owed-action and offline indicators and never appears under Misc.
- **Settings / Provenance:** `#4 Settings` is machine-included under every Misc. `#72 Provenance` is an owned Light Table Misc child.
- **Adaptive width:** lower-priority tools wrap/reflow for 375/390/402pt portrait widths; the Hub-collapse pair never splits and full wrapped height is safely clamped.
- **Collapse memory:** remembered per surface (Viewfinder / Light Table / Stream).
- **Collapse discards L2:** expand returns to L1 only.
- **Shared visual:** expanded shell, Tools Capsule, collapse chevron, and six beans use one glass recipe, one outer shadow, and one opaque Reduce Transparency fallback.
- **Collapsed visual:** Tools Capsule (`collapsed-affordance-tools-capsule`) — shared glass, no grip dots, full-surface drag, full-surface tap-to-expand. Mock: [`floating-toolbar-collapse-mockup.html`](./floating-toolbar-collapse-mockup.html).
- **Misc far left:** ellipsis Misc is L1 slot 0 on every surface (`misc-far-left`).
- **No duplication:** L1 tools, including My Clicks Hub, never reappear under Misc — except placement-promoted chips.
- **Misc** = shared Settings include + true orphans; Light Table also owns Provenance. **Undo** is L1 + stack badge when relevant.
- **DoF (#61) / Remove (#63)** = L1 branches; brush is L2 only (`#62` / `#64`). Mutually exclusive via exclusive-expand. Flat `refineFocus` chip is retired (`#65`).
- **Light Table** = one surface with `strip` / `loupeAtFit` / `loupeZoomed` contexts that inherit shared defaults.
- **Faces** = L1 branch → Face blur + Face markers on L2 (shared FaceGlyph icon on the parent).
- **Styles** = L1 branch → L2 = Mosaic · Painterly · Sticker · App default → variants/glyphs drill the same L2 row; chip circles = effect swatches / sticker glyphs (`styles-effect-previews`).
- **Stream Direction** = L1 branch → Both · In · Out.
- **Stream Filters** = L1 branch → Heart · Show hidden · Unseen (badge retained).
- **Stream Clicks** = L1 branch `#39` → L2 multiSelectCloud: All (`#71`, slot 0) + per-Click chips (`#40`).
- **Stream Download** = one Misc action (`selectionCount ≥ 1`); Retract uses `arrow.uturn.up`.
- **Viewfinder Capture mode** = L1 branch `#67` → Photo · Video · Live (`CaptureMode` / `ShutterModeIcon`).
- **Destructive** = existing ActionGate arm-confirm on the chip.

## Editing the model

1. Edit `floating-toolbar-model.json` (add/move chips, change kinds, fill context overrides).
2. Reload the HTML viewer — no build step.
3. Keep ids stable once cited; rename labels freely.

## Landing and branch reconciliation

Remote-ref check on 2026-07-10 found same-path v15 artifacts from commit `ef20e3d6` (`Implement Tools Capsule collapse and enlarge Face icons.`) on:

- `origin/feat/floating-toolbar-designer`
- `origin/integ/light-table-wave-july`

The same commit is inherited by `origin/chore/help-contract-enforcement-dry-run-20260710`, `origin/chore/help-projection-proof`, and `origin/fix/help-projection-git-identity`; they carry the same paths rather than independent canonical variants.

After this v16 set lands on `main`, merge `main` into each surviving feature/integration branch and resolve add/add or content conflicts for:

- `docs/engineering/floating-toolbar-*`
- `docs/test-scripts/2026-07-10-floating-toolbar-collapse-tools-capsule.md`
- `docs/library/library.json`
- `docs/library/index.html`

Take the **v16 canonical files from `main`** for those paths. Do not accept the stale v15 Hub-under-Misc or split-glass mock/model during conflict resolution; then layer any branch-only code changes around the canonical documentation. This documentation task does not alter either branch.

## Related

See locked decisions, explicit history, bean inventory, and composition examples in the JSON; open the viewer for the interactive tree and direct JSON companion link.
