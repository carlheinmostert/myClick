# Floating toolbar model

## Table of contents

- [Artifacts](#artifacts)
- [How to talk about nodes](#how-to-talk-about-nodes)
- [Icons](#icons)
- [Presentation chrome](#presentation-chrome)
- [Conditional visibility](#conditional-visibility)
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
#26  →  pill.surface.lightTable.shared.l1.misc.shred
#9   →  pill.surface.viewfinder.l1.misc.mic (gated: video / livePhoto)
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

## Presentation chrome

Locked: **L1 = icon-only**; **L2 (and in-place drill on that row) = captionStatus** — icon + caption + status, mirroring old ToolCard tiles. See the mock and `presentation` on chip nodes in the JSON.

| Field | Meaning |
|---|---|
| `presentation.l1.chrome` | Always `iconOnly` |
| `presentation.l2.chrome` | `captionStatus` |
| `presentation.l2.caption` | Defaults to `label` when omitted |
| `presentation.l2.status.kind` | `onOff` · `branch` · `action` · `none` |

Status kinds: `onOff` (toggles), `branch` (short line; may include `example`), `action` (idle/armed cue), `none` (navigate etc.). The viewer shows a `cap+…` badge on tree rows and a L2 tile preview in the detail pane.

## Conditional visibility

Chips may declare optional `visibility` so the host only composes them for certain environments (e.g. Microphone on Viewfinder when capture mode is video or Live Photo).

- **Hidden ≠ removed** — the node stays in the tree; the host filters before L1/L2 composition.
- **Orthogonal** to badges and the legacy `conditional` string (counts / relevance).
- Omit `visibility`, or `default: "visible"` with empty/absent `when` → always visible.
- `when` entries are **OR'd**; fields within an entry are **AND'd**. A match flips opposite of `default`.
- Environment dimensions: `surface`, `context`, `mode`, `selectionMin`, `undoStackNonEmpty`.
- Modes catalog (viewfinder, extend later): `photo` · `video` · `livePhoto`.

Seeded example: `#9` Microphone under Viewfinder Misc — `default: hidden`, visible when `surface=viewfinder` and `mode` ∈ `{video, livePhoto}`. Light Table Mic (`#25`) stays always-on for now (playback-mute split TODO).

The viewer shows a purple `gated` badge and a **Simulate env** control (surface + mode) that dims nodes that would not compose.

## Locked interaction model

- **No chevron, no bottom card.** The pill is the whole UI.
- **Max two rows:** L1 always visible; one exclusive L2 row.
- **Depth beyond L2** drills in-place on the L2 row (back arrow). Untoggle the L1 parent to collapse.
- **Chip kinds:** `toggle` · `branch` · `action` · `navigate`.
- **Presentation:** L1 icon-only; L2 caption + status (`captionStatus`).
- **Conditional visibility:** optional env predicates; host filters before compose (see above).
- **Durable spine:** myClick + Settings on every surface (`navigate`, outside exclusive expand).
- **No duplication:** L1 tools never reappear under Misc.
- **Misc** = true orphans only. **Undo** is L1 + stack badge when relevant — not Misc.
- **DoF (#61) / Remove (#63)** = L1 branches; brush is L2 only (`#62` / `#64`). Mutually exclusive via exclusive-expand. Flat `refineFocus` chip is retired (`#65`).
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

See locked decisions and composition examples in the JSON; open the viewer for the interactive tree.
