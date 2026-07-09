# Floating toolbar model

## Table of contents

- [Artifacts](#artifacts)
- [How to talk about nodes](#how-to-talk-about-nodes)
- [Icons](#icons)
- [Locked interaction model](#locked-interaction-model)
- [Editing the model](#editing-the-model)
- [Related](#related)

Interactive specification of the shared **Floating Tool Pill** — surfaces, contexts, L1 chips, and L2+ drill content. Discussion / redesign source of truth for removing the chevron + bottom card.

## Artifacts

| File | Role |
|---|---|
| [`floating-toolbar-model.json`](./floating-toolbar-model.json) | **Source of truth** — hierarchy, locked decisions, composition examples, per-node icons |
| [`floating-toolbar-viewer.html`](./floating-toolbar-viewer.html) | Interactive expandable tree (open in Cursor) |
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
#23  →  pill.surface.lightTable.shared.l1.undo
#26  →  pill.surface.lightTable.shared.l1.misc.shred
#34  →  pill.surface.stream.l1.direction
#60  →  pill.surface.stream.l1.filters
#42  →  …misc.download (single Download, selectionCount ≥ 1)
#44  →  …misc.retract (arrow.uturn.up)
```

Example: *“#49 Faces opens #13/#14; #15 Styles L2 is Mosaic · Painterly · Sticker · App default; Stream L1 is Direction · Select · Filters · Clicks · Misc.”*

Keep `#N` stable once cited. New nodes get the next free number; do not renumber existing refs.

## Icons

Every node has an `icon` object:

| `kind` | Meaning |
|---|---|
| `custom` | `ToolIconView` / FaceGlyph geometry from `ToolIcons.swift` — `#49` Faces (bare face), `#13` Face blur, `#14` Face markers, `#26` Shred all |
| `sfSymbol` | Real SF Symbol — `on` / optional `off` names from code, PNG under `floating-toolbar-icons/` |
| `textLabel` | Control is `Text(...)` in code today (Style rack families, Click filter capsules) — no glyph |
| `unset` | Planned chip; glyph not chosen yet (e.g. Misc) |
| `none` | Structural node (surface / row / cluster), not a chip |

When a tool has `cardIcon`, **both bar and card** draw `ToolIconView` (`BarToggle` in `FloatingToolPill.swift`). The tree shows that custom glyph, not the SF Symbol fallback.

## Locked interaction model

- **No chevron, no bottom card.** The pill is the whole UI.
- **Max two rows:** L1 always visible; one exclusive L2 row.
- **Depth beyond L2** drills in-place on the L2 row (back arrow). Untoggle the L1 parent to collapse.
- **Chip kinds:** `toggle` · `branch` · `action` · `navigate`.
- **Durable spine:** myClick + Settings on every surface (`navigate`, outside exclusive expand).
- **No duplication:** L1 tools never reappear under Misc.
- **Misc** = true orphans only. **Undo** is L1 + stack badge when relevant — not Misc.
- **Light Table** = one surface with `strip` / `loupeAtFit` / `loupeZoomed` contexts that inherit shared defaults.
- **Faces** = L1 branch → Face blur + Face markers on L2 (shared FaceGlyph icon on the parent).
- **Styles** = L1 branch → L2 = Mosaic · Painterly · Sticker · App default → variants/glyphs drill the same L2 row.
- **Stream Direction** = L1 branch → Both · In · Out.
- **Stream Filters** = L1 branch → Heart · Show hidden · Unseen (badge retained).
- **Stream Download** = one Misc action (`selectionCount ≥ 1`); Retract uses `arrow.uturn.up`.
- **Destructive** = existing ActionGate arm-confirm on the chip.

## Editing the model

1. Edit `floating-toolbar-model.json` (add/move chips, change kinds, fill context overrides).
2. Reload the HTML viewer — no build step.
3. Keep ids stable once cited; rename labels freely.

## Related

- `ios/MyClick/Review/LightTable/Pill/` — current implementation (chevron + ToolCard still live)
- `docs/engineering/notification-accumulation-model.md` — sibling pattern this model mirrors
