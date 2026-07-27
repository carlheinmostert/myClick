# ADR 0033 — Light Table publish destinations: streaming-on current membership

*Status: Accepted (2026-07-02). Carl confirmed 2026-07-02. **Amended 2026-07-27 — the picker rule in §2.1 also requires the photographer grant (`can_capture`). The include/exclude list as originally written names only current membership, family category and `streaming_enabled`, and is superseded on that one point: a member who has lost `can_capture` is not a destination, because losing photographer rights closes the publish direction too. The original bullets in §2.1 are left in place as history — see [section 5](#5-amendment-2026-07-27--the-picker-also-requires-the-photographer-grant).** Supersedes the **publish-picker** portions of [ADR-0016 §2.3](0016-streaming-relay-distribution-and-light-table-publish.md) ("publish only to contributing Clicks") and **amends** [ADR-0032 §2.6](0032-eager-offline-first-click-store.md) item 1 (which filtered the action surface to current membership **intersect** frozen `contributingClickIDs`). **Unchanged:** one blob per Click, no auto-fan, provenance stamp frozen at develop ([ADR-0014](0014-unified-photo-provenance.md)), provenance **report** still reads the full frozen set with tombstones ([ADR-0032 §2.6](0032-eager-offline-first-click-store.md) item 2). No `PROTOCOL.md` or server schema change — a client UX / action-surface rule only.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision) *(§2.1's include/exclude list amended 2026-07-27 — see §5)*
3. [Consequences](#3-consequences)
4. [Relates to](#4-relates-to)
5. [Amendment (2026-07-27) — the picker also requires the photographer grant](#5-amendment-2026-07-27--the-picker-also-requires-the-photographer-grant)

## 1. Context

The Light Table STREAMS panel is the **action surface** where the photographer chooses where a developed photo goes. Prior docs (ADR-0016, data-model §4.4, ADR-0032 §2.6) tied that picker to the photo's **frozen `contributingClickIDs`** — only Clicks that supplied recognition context at capture/import could appear as destinations. LT-3 debugging (2026-07-01) then layered a **`streaming_enabled`** filter so non-streaming Clicks were dimmed or hidden.

Carl's decision (2026-07-02): the picker should list **every Click the photographer can currently publish into** — all **current non-family memberships with `streaming_enabled=true`** — and let the human choose. Frozen provenance remains the **audit** record, not the gate on deliberate publish. Zero-face / zero-coverage publish stays **advisory-only** (red band, still publishes).

## 2. Decision

### 2.1 Publish picker = streaming-on current membership (non-family)

The Light Table STREAMS panel (Mode A) and the Mode B import publish picker share one rule:

- **Include:** every Click the account is a **current member** of, where the Click is **not `family` category** and **`streaming_enabled=true`**.
- **Exclude:** family Clicks (never stream — `set_streaming_enabled` rejects them), Clicks with streaming off, and Clicks the user has left (no current membership / group key).
- **Do not filter** on the photo's frozen `contributingClickIDs`. A photo may be published into a streaming-on Click even when that Click did not contribute recognition context at develop time.

**Amended 2026-07-27 — the list above is missing the `can_capture` predicate; this is the operative rule (see [section 5](#5-amendment-2026-07-27--the-picker-also-requires-the-photographer-grant)).** The three bullets are left in place as history. The framing sentence in §1 — "every Click the photographer can currently publish into" — always implied the photographer grant; the list never spelled it out, and as written it admitted a member who is *not* a photographer for the Click. Corrected:

- **Include:** every Click the account is a **current (`state='active'`) member** of, where the account holds **`can_capture=true`** for that Click, and the Click is **not `family` category** and **`streaming_enabled=true`**. All four conditions, all fail-closed.
- **Exclude:** family Clicks (never stream — `set_streaming_enabled` rejects them), Clicks with streaming off, Clicks the user has left (no current membership / group key), **and Clicks where the account is still a member but has lost — or was never granted — `can_capture`**.
- **Do not filter** on the photo's frozen `contributingClickIDs` — unchanged.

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
- **[ADR-0032 §8](0032-eager-offline-first-click-store.md#8-amendment-2026-07-27--publishing-into-a-click-requires-the-photographer-grant-open-question-3-closed)** — the founder decision this ADR's §5 applies to the picker: publishing into a Click requires `can_capture`

## 5. Amendment (2026-07-27) — the picker also requires the photographer grant

*Corrects the normative include/exclude list in §2.1, which named three conditions and omitted a fourth the server has enforced all along. Nothing else in this ADR moves: §2.2 (coverage, sort, zero-face advisory), §2.3 (provenance stays audit-only), §2.4 (Matrix rain), and the no-auto-fan / one-blob-per-Click rule all stand. No `PROTOCOL.md` change, no server schema change — the server already implements this.*

**The rule.** The Light Table STREAMS panel and the Mode B import publish picker list a Click only when the account is a **current active member** of it, **holds `can_capture` for it**, the Click is **not `family` category**, and the Click has **`streaming_enabled=true`**. Losing `can_capture` closes the publish direction, not only the capture direction. A school marketing officer whose photographer rights are revoked mid-term keeps her seat on the roster and keeps receiving the stream, but the Click stops appearing as a destination on her Light Table.

**Why §2.1 was wrong rather than merely incomplete.** §1's framing sentence says the picker should list "every Click the photographer can currently publish into" — the intent was always the photographer's set. The bullet list underneath then enumerated membership, category and the streaming flag, and stopped. Read literally it admits a plain member who is not a photographer for the Click, which is a destination the product refuses. The list is the normative artifact implementers read, so the omission was a defect in the rule, not a gap in prose.

**This is the picker face of a domain decision recorded elsewhere.** The underlying founder decision of 2026-07-27 — that publishing to a Click requires `can_capture`, because the two grants are one grant and there is no `can_publish` in the model — is recorded in [ADR-0032 §8](0032-eager-offline-first-click-store.md#8-amendment-2026-07-27--publishing-into-a-click-requires-the-photographer-grant-open-question-3-closed), where it closes that ADR's deferred open question 3. This section is the action-surface consequence of it, nothing more.

**The server has always enforced it, at two fail-closed gates.** `authorize_stream_upload(p_click_id)` returns `true` only for an active member with `can_capture=true` in a `streaming_enabled` Click — the edge function maps `false` to a 403, so an un-entitled member is never handed a signed upload URL. `publish_stream_blob(...)` re-checks the same predicate and raises `42501` ("caller lacks `can_capture` in click %") before it mints a `StreamBlob`. Both read `membership.can_capture` directly for `state='active'`, and both treat a missing row as refusal. The rule in this amendment therefore changes nothing about what the system does; it makes the picker's documented rule agree with what the system already did.

**The client filter is a courtesy; the server gate is load-bearing.** Relinquishing or losing `can_capture` is **cryptographically inert** (myclick-protocol `PROTOCOL.md` §6.2.1) — it is a membership-attribute flip that distributes no key material, mints no `GroupKeyVersion`, and must not trigger a rotation, because the account is still a member and still entitled to the roster it was admitted to. It therefore still holds the current group key and can still seal a perfectly valid blob. Nothing in the cryptography stops the publish; the RPC is the only thing that does. That is why the two SQL gates are the enforcement and a client-side predicate can only ever be UX — keeping a destination the user cannot complete off the picker, per the fail-closed / no-silent-fallbacks discipline, instead of letting them arm it, flick, and collect a 42501.

**Work owed on the client.** The picker's destination set is currently computed without the predicate (`streamingEnabled && category != .family && state == .active`), so a member who has lost `can_capture` still sees the band, can arm it, and gets the refusal only after the flick — the error path already recognises the case and says "not a capture-authorized member". The flag is already on the row the picker reads, so the fix is the predicate, not new data. **Also corrected in this wave:** [ADR-0032 §2.6, §6.3 item 3 and §8](0032-eager-offline-first-click-store.md), and [data-model.md §4.4](../data-model.md), which carried the same three-condition rule forward.
