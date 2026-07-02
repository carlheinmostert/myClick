# Handover — Light Table streaming destinations (2026-07-02)

*Carl locked a product rule change on 2026-07-02. Docs land on `main`; implementation follows on the engineering branch. Supersedes the contributing-Click intersection gate for the Light Table STREAMS panel (LT-3 handover notes, ADR-0016 §2.3, ADR-0032 §2.6 item 1).*

## Table of contents

- [Locked rules (Carl 2026-07-02)](#locked-rules-carl-2026-07-02)
- [What changed vs prior docs](#what-changed-vs-prior-docs)
- [Device test checklist (Carl)](#device-test-checklist-carl)
- [Affected files](#affected-files)
- [Doc trail](#doc-trail)

## Locked rules (Carl 2026-07-02)

1. **Light Table STREAMS panel — destination set.** Show **all current non-family Clicks where `streaming_enabled=true`**. **Not** gated by the photo's frozen `contributingClickIDs` ([ADR-0014](adr/0014-unified-photo-provenance.md)). The human chooses the publish destination deliberately. **Zero-face publish is allowed** — a red advisory only, never a block (same posture as [data-model §4.4 coverage](data-model.md)).
2. **Sort order.** **Unpinned** stream rows sort by **coverage count descending** for the photo currently on the table (coverage = recognised sharing-on subjects in that Click). **Pinned** rows hold their position. **Provenance stamp stays audit-only** — the frozen `contributingClickIDs` set is for the provenance report and in-file stamp, not for constraining the publish picker.
3. **Clicks Hub visual cue.** Rows where **`streaming_enabled` is on** show the **Matrix-rain animation** behind the row — a visual reminder of why a Click may or may not appear on the Light Table (streaming off = absent from the picker; family Clicks never stream).

## What changed vs prior docs

| Surface | Before (LT-3 / ADR-0032 §2.6) | After (Carl 2026-07-02) |
|---|---|---|
| STREAMS publish picker | Intersection: current membership **and** photo's frozen `contributingClickIDs` | All current **non-family** Clicks with **`streaming_enabled=true`** |
| Zero coverage | Red advisory, publish allowed | Unchanged |
| Provenance report | Full frozen set + tombstones | Unchanged |
| Hub | No streaming-on indicator | Matrix rain behind streaming-on rows |

**Still true:** one blob per Click, no auto-fan, human arms destinations, family Clicks never stream, `set_streaming_enabled` admin-gated.

## Device test checklist (Carl)

Run on a `.dev` build that carries the implementation (not this docs-only commit).

1. **Picker completeness** — On the Light Table, open STREAMS for a photo whose frozen provenance does **not** include a school Click you belong to. That Click **still appears** in the list if `streaming_enabled=true` (non-family).
2. **Streaming-off absent** — A peer/school Click with `streaming_enabled=false` does **not** appear as a publish destination (toggle it on in Hub → Click settings → verify it appears).
3. **Family never listed** — A family Click never appears in STREAMS (server rejects `set_streaming_enabled` for family).
4. **Zero-face publish** — Arm a stream for a photo with **zero** recognised faces in that Click (or zero sharing-on coverage). Band shows **red advisory**; flick-down **still publishes** (writes a `StreamBlob`).
5. **Unpinned sort** — With several unpinned streaming Clicks armed/disarmed, page to photos with different face sets. Unpinned rows **reorder by coverage high → low** for the current photo; pinned rows **stay put**.
6. **Hub matrix rain** — In Clicks Hub, rows with streaming **on** show the Matrix-rain backdrop; rows with streaming **off** do not.
7. **Provenance unchanged** — Open the on-device provenance report for the same photo. It still lists the **frozen capture/import contributing Clicks** (including left/dissolved with tombstones) — **not** limited to streaming-on membership.
8. **Multi-destination publish** — Arm two streaming-on Clicks, flick down once. Both uploads run (one blob per Click); no silent drop of a non-contributing destination.

## Affected files

**Docs (this handover):**

- `docs/handovers/2026-07-02-light-table-streaming-destinations-handover.md` (this file)
- `docs/adr/0033-light-table-publish-destinations-streaming-on.md` (new — normative rule)
- `docs/adr/0032-eager-offline-first-click-store.md` (§2.6 amendment note → ADR-0033)
- `docs/data-model.md` (§4.4 publish-destination paragraph)
- `docs/library/library.json` + `docs/library/index.html` (Library entry)

**Implementation (engineering branch — not in this commit):**

- `ios/MyClick/LightTable/` — STREAMS panel destination filter (`LightTablePublishModel`, `PublishBandRack`, or successor)
- `ios/MyClick/Clicks/MyClicksHubView.swift` — Matrix-rain backdrop gated on `streaming_enabled`
- `ios/MyClick/Clicks/ClicksListView.swift` / row chrome — if rain is per-row
- `ClickStore` (when ADR-0032 lands) — publish-destination query: membership + non-family + `streaming_enabled`, not `contributingClickIDs` intersection
- Mode B import publish picker — same destination rule as Light Table ([ADR-0026](adr/0026-mode-b-import-foreground-attended-cancellable-batch.md))

## Doc trail

- [ADR-0033](../adr/0033-light-table-publish-destinations-streaming-on.md) — records the rule change
- [ADR-0032 §2.6](../adr/0032-eager-offline-first-click-store.md) — amended; provenance-vs-action split survives, publish filter superseded
- [2026-07-01 Light Table layout wave handover](2026-07-01-light-table-layout-wave-handover.md) — LT-3 history (contributing + streaming filter); superseded for picker membership by this change
