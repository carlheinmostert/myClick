# ADR 0038 — Stream envelope pre-production bridges (epoch bootstrap + transport binding + join window)

*Status: Accepted (2026-07-11); amended 2026-07-21 to record a third bridge, the membership join window (migration 0086). Interim until PROTOCOL §6.2.2 recipient wraps and `delivery-record-v1` land. Does not amend PROTOCOL.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [PROTOCOL alignment path](#3-protocol-alignment-path)
4. [Consequences](#4-consequences)

## 1. Context

PROTOCOL §11.2 / §11.2.1 requires Stream publications (still and video) on one authenticated envelope plane: `stream-envelope-v1`, `sidecar-envelope-v1`, HKDF `K_payload` / `K_sidecar` / `K_stream_wrap`, exact `ENCODE` AAD, and `K_blob` wrapped under a Stream-epoch key — never under the biometric group key.

PROTOCOL §6.2.2 requires an independent random Stream epoch key distributed via `stream-epoch-recipient-wrap-v1` to authenticated device keys, with history exclusion on membership change.

The live relay today still returns `wrapped_blob_key_b64` + face-region ciphertext fields without a full `delivery-record-v1`, so recipients cannot reconstruct AAD solely from the deliver row.

The missing §6.2.2 history exclusion also had a server-visible symptom: the five-clause Stream delivery gate (PROTOCOL §11.4, migration 0044) had no notion of *when* a member was admitted, so admitting a member to a Click handed them the Click's entire Stream back catalogue — every photo published before they joined, which nobody consented to.

## 2. Decision

Until those server/crypto primitives ship, three **named interim bridges** stand in — two client-side (implemented in `StreamEnvelopeCrypto`, fail-loud), one server-side (in the Stream delivery gate):

1. **Stream-epoch bootstrap.** Derive `K_stream_epoch` via HKDF-SHA256 from the held Click group key under info label `myclick.stream.epoch.bootstrap.v1`, with salt bound to `(world_id, click_id, stream_epoch_id)`. Bootstrap `stream_epoch_id` equals the Click id; generation is fixed at `1`. This is **not** §6.2.2-conforming: history exclusion is incomplete (anyone with the biometric group key can open Stream history sealed under the bootstrap). New publishes fail loud on seal/open errors; there is no silent group-key wrap of `K_blob`.

2. **Transport binding beside wrap.** Package `stream-key-wrap-v1` inside a versioned transport map that also carries a cleartext binding of the AAD fields (world/click/publication/publisher/expiry/consent/subject tags/epoch/GKV). The binding is not secret — it mirrors what `delivery-record-v1` will return. Crypto remains AAD-authenticated; a mismatched binding fails open.

3. **Membership join window (`admitted_at`).** Migration 0086, server-side. A member receives Stream photos published at or after the moment their current admission began, and no earlier ones. `membership.admitted_at` is stamped by `admit_member` on **every** pending-to-active transition, so a leave-and-rejoin re-stamps the window — deliberately not `membership.created_at`, which records the first-ever join and would hand a rejoining member their whole original back catalogue. Enforced as a sixth clause in `_stream_blob_deliverable_to`: `stream_blob.uploaded_at >= membership.admitted_at`, with the caller's own publications exempt (a photo you took yourself is not somebody else's back catalogue). That one helper is what `list_stream`, `fetch_stream_blob_ciphertext`, the sidecar delivery and the Stream notification eligibility check all consult, so all four inherit the window from one place. `fetch_for_reblur` deliberately does **not** route through the gate: a guardian's re-blur of their own child must reach pre-admission photos, or the consent machinery would be defeated by the privacy gate. Every membership that existed when the migration ran was backfilled to at or before the earliest possible blob in its Click, so nobody already in a Click lost any access when the rule landed.

   **This is a GATE, not a LOCK.** It is server-enforced authorization — a behavioural list filter: the relay declines to list the blob and declines to serve the ciphertext. It is not cryptographic history exclusion. A newly admitted member's client is not *shown* the back catalogue, but that member holds a group key that can, mathematically, open Stream history sealed under the epoch bootstrap (bridge 1) — they simply cannot get the bytes from us to try. The cryptographic guarantee that they *could not decrypt it* — real Stream epochs with per-recipient device wraps per §6.2.2 — remains owed and is tracked separately (issue #889; ADR-0048 stage 4). That gap is the bridge's whole point: it is interim, and it must never be described, in copy or in an audit, as history being cryptographically out of reach.

   *Status (2026-07-21):* live on the light-table integration wave and applied to staging. To date the clause has never actually excluded a real blob — every live blob postdates every member's admission — so the gate is live but unexercised.

   *Numbering note (2026-07-21):* migration 0086's in-file comments refer to "migration 0083" (five mentions across four comment sites: the column comment twice, the `admit_member` function comment, and the clause-6 comment twice) — a pre-land renumbering artefact; the correct ordinal is 0086. The SQL file is applied history and is not edited to fix this.

[ADR-0051](0051-world-id-deployment-singleton-minted-by-relay-pinned-by-client.md) (accepted, 2026-07-24) names a further non-conformance in the same client file — the hand-typed `world_id` constant. Its break slice landed on staging (AN6, PR #944), so that bridge now has its own row in the table below. It is only **partially** retired: staging binds the resolver-pinned world; production still carries the renamed constant until its own deliberate §11.2.1 break.

**Stills and video share the envelope plane.** New Stream still publishes use `still-component-v1` + `observation-sidecar-v1` under the same seal path as video. Legacy BlobCrypto + FaceRegionSidecar JSON is closed for new publishes. Receive may still open pre-break BlobCrypto stills until the destructive §11.2.1 wipe.

## 3. PROTOCOL alignment path

| Bridge | Replace with | Gate |
| --- | --- | --- |
| Epoch bootstrap | Mint random `K_stream_epoch`; distribute `stream-epoch-recipient-wrap-v1` per §6.2.2; stop HKDF-from-group-key | Authenticated Click device-key ledger + epoch RPC + cohort ledger |
| Transport binding | Deliver returns `delivery-record-v1`; wrap field is pure `stream-key-wrap-v1`; recipient rebuilds AAD from the record | New fetch/deliver wire; client drops binding map |
| Join window (GATE, not LOCK) | Real Stream epochs per §6.2.2: per-recipient device wraps + rotation on membership change, so pre-admission history is excluded by construction and no server decision is load-bearing | Same machinery as the epoch-bootstrap row (ADR-0048 stage 4; issue #889) |
| Hand-typed `world_id` constant (**partially addressed, AN6**) | The seal/open paths now bind the `WorldResolver`-pinned deployment world (migration 0091's `get_world_id`), passed in explicitly; the `PublicationContext` / `bootstrapStreamEpochKey` world *defaults* are gone, so a missing world fails loud. The constant survives, renamed `StreamEnvelopeCrypto.productionFallbackWorldID`, as the **Release/production** fallback only — compiled out of staging by the `#if DEBUG \|\| MYCLICK_STAGING` gate in `SupabaseStreamRelayApiClient.streamWorldID()` | **Staging:** done (AN6, PR #944 — resolver live, 0091 applied). **Production:** the deliberate §11.2.1 break is still owed — apply 0091 to prod, wipe Stream, set the version floor, retire the constant (ADR-0051 §7) |
| Pre-break BlobCrypto receive | Destructive §11.2.1 wipe; reject non-envelope objects | Server wipe + client migration marker |

No production Stream traffic until the epoch and delivery-record rows in this table are green (the join-window row rides the epoch row's gate).

## 4. Consequences

- Pre-production device testing can exercise still + video envelope seal/open end-to-end.
- Protocol-clean for **media envelope crypto** (still/video kinds, HKDF, AAD, wrap shape) with three documented interim bridges.
- Not protocol-clean for **history exclusion** or **delivery-record verification** until §6.2.2 + `delivery-record-v1` land. The join window narrows the practical exposure — a new member is no longer handed the back catalogue — without touching the cryptographic gap.
- Auditors must treat bootstrap, transport binding, join window and the production `world_id` fallback constant as temporary, named non-conformances — not as silent legacy parsers, and the join window never as cryptographic exclusion.
