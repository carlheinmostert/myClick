# ADR 0033 — Light Table publish destinations: streaming-on current membership

*Status: Accepted (2026-07-02). Carl confirmed 2026-07-02. Supersedes the **publish-picker** portions of [ADR-0016 §2.3](0016-streaming-relay-distribution-and-light-table-publish.md) ("publish only to contributing Clicks") and **amends** [ADR-0032 §2.6](0032-eager-offline-first-click-store.md) item 1 (which filtered the action surface to current membership **intersect** frozen `contributingClickIDs`). **Unchanged:** one blob per Click, no auto-fan, provenance stamp frozen at develop ([ADR-0014](0014-unified-photo-provenance.md)), provenance **report** still reads the full frozen set with tombstones ([ADR-0032 §2.6](0032-eager-offline-first-click-store.md) item 2). No `PROTOCOL.md` or server schema change — a client UX / action-surface rule only.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Consequences](#3-consequences)
4. [Relates to](#4-relates-to)

## 1. Context

The Light Table STREAMS panel is the **action surface** where the photographer chooses where a developed photo goes. Prior docs (ADR-0016, data-model §4.4, ADR-0032 §2.6) tied that picker to the photo's **frozen `contributingClickIDs`** — only Clicks that supplied recognition context at capture/import could appear as destinations. LT-3 debugging (2026-07-01) then layered a **`streaming_enabled`** filter so non-streaming Clicks were dimmed or hidden.

Carl's decision (2026-07-02): the picker should list **every Click the photographer can currently publish into** — all **current non-family memberships with `streaming_enabled=true`** — and let the human choose. Frozen provenance remains the **audit** record, not the gate on deliberate publish. Zero-face / zero-coverage publish stays **advisory-only** (red band, still publishes).

## 2. Decision

### 2.1 Publish picker = streaming-on current membership (non-family)

The Light Table STREAMS panel (Mode A) and the Mode B import publish picker share one rule:

- **Include:** every Click the account is a **current member** of, where the Click is **not `family` category** and **`streaming_enabled=true`**.
- **Exclude:** family Clicks (never stream — `set_streaming_enabled` rejects them), Clicks with streaming off, and Clicks the user has left (no current membership / group key).
- **Do not filter** on the photo's frozen `contributingClickIDs`. A photo may be published into a streaming-on Click even when that Click did not contribute recognition context at develop time.

**Human choice, no auto-fan:** the user **arms** one or more destinations; one downward flick publishes to every armed band. Still **one `StreamBlob` per armed Click** — never silent multi-Click routing.

### 2.2 Coverage, sort, and zero-face publish

- **Coverage** (`coverage(C)`) remains an on-device per-photo computation ([data-model §4.4](data-model.md)): recognised subjects with `distribute=true` in Click C. It drives the band chip and green/red advisory state.
- **Zero coverage** on an armed band: **red advisory, publish allowed** — not blocked.
- **Unpinned** stream rows in the picker **sort by coverage descending** for the photo on the table. **Pinned** rows keep fixed position ([ADR-0028](0028-light-table-publish-consolidated-streaming-line.md) pin/arm orthogonality unchanged).

**Amended 2026-07-26 — there is no pin ([ADR-0028 §8](0028-light-table-publish-consolidated-streaming-line.md#8-amendment-2026-07-26--the-manual-pin-is-gone-live-is-the-sole-promotion-signal)).** The pinned/unpinned distinction in the bullet above is **superseded** — the manual pin affordance was never shipped and no longer exists. The coverage-descending sort itself stands and now governs **every un-armed Click**, with no exemption available. Order is **derived**: armed (Live) destinations first, then un-armed Clicks by coverage descending, then My Photos when un-armed. **Live is the sole promotion signal.**

### 2.3 Provenance stays audit-only

The frozen `contributingClickIDs` in the develop-time stamp ([ADR-0014](0014-unified-photo-provenance.md)) and the on-device **provenance report** ([ADR-0032 §2.6](0032-eager-offline-first-click-store.md) item 2) are **unchanged**. They record which Clicks supplied recognition context **at develop time**, including left/dissolved Clicks via tombstones. They do **not** constrain the publish picker after Carl's 2026-07-02 rule.

On **recipient Download**, the published copy's stamp still carries **exactly the single target Click UUID** (ADR-0014 / ADR-0016 Theme G).

### 2.4 Clicks Hub — Matrix rain on streaming-on rows

The My Clicks Hub shows the **Matrix-rain animation** behind rows where **`streaming_enabled` is on**. Purpose: a at-a-glance reminder of which Clicks are eligible Light Table destinations (streaming off → absent from the picker). Family rows never stream, so they never show the rain.

## 3. Consequences

- **(+)** New school / peer Clicks with streaming enabled appear in the picker immediately — no need for a fresh capture to freeze them into provenance (fixes the LT-3 class of "Hub shows Click, picker doesn't" when provenance lagged membership).
- **(+)** Action surface honesty shifts from "where was this photo recognised" to "where may I deliberately send it now" — aligned with institutional workflows (marketing officer publishes into the school Click even when capture context was broader).
- **(−)** A photographer can publish into a Click whose roster context does not match the photo's faces; coverage advisory is the guardrail, not a hard gate. Stated plainly in copy where helpful.
- **Docs owed with the feature:** ADR-0016 §2.3 and data-model §4.4 carry supersession notes; ADR-0032 §2.6 item 1 amended; this ADR is the normative record.

## 4. Relates to

- **[ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)** — relay + instant publish; §2.3 contributing-Click gate **superseded for the picker** by §2.1 here
- **[ADR-0014](0014-unified-photo-provenance.md)** — frozen stamp unchanged; audit surface unchanged
- **[ADR-0032](0032-eager-offline-first-click-store.md)** — §2.6 item 2 (provenance report) unchanged; item 1 amended
- **[ADR-0028](0028-light-table-publish-consolidated-streaming-line.md)** — the destination chip (originally pin/arm; **pin retired 2026-07-26** — LENS/LIVE with a derived order, per [§8](0028-light-table-publish-consolidated-streaming-line.md#8-amendment-2026-07-26--the-manual-pin-is-gone-live-is-the-sole-promotion-signal)), consolidated streaming line, no bulk publish
- **[ADR-0026](0026-mode-b-import-foreground-attended-cancellable-batch.md)** — Mode B publish picker follows the same rule
