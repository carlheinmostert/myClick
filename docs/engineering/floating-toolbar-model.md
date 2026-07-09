# Floating toolbar model

Interactive specification of the shared **Floating Tool Pill** — surfaces, contexts, L1 chips, and L2+ drill content. Discussion / redesign source of truth for removing the chevron + bottom card.

## Artifacts

| File | Role |
|---|---|
| [`floating-toolbar-model.json`](./floating-toolbar-model.json) | **Source of truth** — hierarchy, locked decisions, composition examples |
| [`floating-toolbar-viewer.html`](./floating-toolbar-viewer.html) | Interactive expandable tree (open in Cursor) |

Open the viewer from the same folder so it can `fetch` the JSON sibling.

## How to talk about nodes

Cite a node by its stable **dot-path id**:

```text
pill.durable.myClick
pill.surface.lightTable.shared.l1.styles.mosaic
pill.surface.lightTable.context.loupeAtFit
pill.surface.stream.l1.misc.download
```

Example: *“Shred all lives at `pill.surface.lightTable.shared.l1.misc.shred` with arm-confirm; Undo is `…l1.undo` on L1 when the stack is non-empty.”*

## Locked interaction model

- **No chevron, no bottom card.** The pill is the whole UI.
- **Max two rows:** L1 always visible; one exclusive L2 row.
- **Depth beyond L2** drills in-place on the L2 row (back arrow). Untoggle the L1 parent to collapse.
- **Chip kinds:** `toggle` · `branch` · `action` · `navigate`.
- **Durable spine:** myClick + Settings on every surface (`navigate`, outside exclusive expand).
- **No duplication:** L1 tools never reappear under Misc.
- **Misc** = true orphans only. **Undo** is L1 + stack badge when relevant — not Misc.
- **Light Table** = one surface with `strip` / `loupeAtFit` / `loupeZoomed` contexts that inherit shared defaults.
- **Styles** = L1 branch → families on L2 → variants drill the same L2 row.
- **Destructive** = existing ActionGate arm-confirm on the chip.

Stream’s L1 shape is **seeded as `discuss`** — reshape it in the viewer.

## Editing the model

1. Edit `floating-toolbar-model.json` (add/move chips, change kinds, fill context overrides).
2. Reload the HTML viewer — no build step.
3. Keep ids stable once cited; rename labels freely.

## Related

- `ios/MyClick/Review/LightTable/Pill/` — current implementation (chevron + ToolCard still live)
- `docs/engineering/notification-accumulation-model.md` — sibling pattern this model mirrors
