# ADR 0038 — Stream envelope pre-production bridges (epoch bootstrap + transport binding)

*Status: Accepted (2026-07-11). Interim until PROTOCOL §6.2.2 recipient wraps and `delivery-record-v1` land. Does not amend PROTOCOL.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [PROTOCOL alignment path](#3-protocol-alignment-path)
4. [Consequences](#4-consequences)

## 1. Context

PROTOCOL §11.2 / §11.2.1 requires Stream publications (still and video) on one authenticated envelope plane: `stream-envelope-v1`, `sidecar-envelope-v1`, HKDF `K_payload` / `K_sidecar` / `K_stream_wrap`, exact `ENCODE` AAD, and `K_blob` wrapped under a Stream-epoch key — never under the biometric group key.

PROTOCOL §6.2.2 requires an independent random Stream epoch key distributed via `stream-epoch-recipient-wrap-v1` to authenticated device keys, with history exclusion on membership change.

The live relay today still returns `wrapped_blob_key_b64` + face-region ciphertext fields without a full `delivery-record-v1`, so recipients cannot reconstruct AAD solely from the deliver row.

## 2. Decision

Until those server/crypto primitives ship, clients use two **named, fail-loud interim bridges** (implemented in `StreamEnvelopeCrypto`):

1. **Stream-epoch bootstrap.** Derive `K_stream_epoch` via HKDF-SHA256 from the held Click group key under info label `myclick.stream.epoch.bootstrap.v1`, with salt bound to `(world_id, click_id, stream_epoch_id)`. Bootstrap `stream_epoch_id` equals the Click id; generation is fixed at `1`. This is **not** §6.2.2-conforming: history exclusion is incomplete (anyone with the biometric group key can open Stream history sealed under the bootstrap). New publishes fail loud on seal/open errors; there is no silent group-key wrap of `K_blob`.

2. **Transport binding beside wrap.** Package `stream-key-wrap-v1` inside a versioned transport map that also carries a cleartext binding of the AAD fields (world/click/publication/publisher/expiry/consent/subject tags/epoch/GKV). The binding is not secret — it mirrors what `delivery-record-v1` will return. Crypto remains AAD-authenticated; a mismatched binding fails open.

**Stills and video share the envelope plane.** New Stream still publishes use `still-component-v1` + `observation-sidecar-v1` under the same seal path as video. Legacy BlobCrypto + FaceRegionSidecar JSON is closed for new publishes. Receive may still open pre-break BlobCrypto stills until the destructive §11.2.1 wipe.

## 3. PROTOCOL alignment path

| Bridge | Replace with | Gate |
| --- | --- | --- |
| Epoch bootstrap | Mint random `K_stream_epoch`; distribute `stream-epoch-recipient-wrap-v1` per §6.2.2; stop HKDF-from-group-key | Authenticated Click device-key ledger + epoch RPC + cohort ledger |
| Transport binding | Deliver returns `delivery-record-v1`; wrap field is pure `stream-key-wrap-v1`; recipient rebuilds AAD from the record | New fetch/deliver wire; client drops binding map |
| Pre-break BlobCrypto receive | Destructive §11.2.1 wipe; reject non-envelope objects | Server wipe + client migration marker |

No production Stream traffic until the epoch and delivery-record rows in this table are green.

## 4. Consequences

- Pre-production device testing can exercise still + video envelope seal/open end-to-end.
- Protocol-clean for **media envelope crypto** (still/video kinds, HKDF, AAD, wrap shape) with two documented interim bridges.
- Not protocol-clean for **history exclusion** or **delivery-record verification** until §6.2.2 + `delivery-record-v1` land.
- Auditors must treat bootstrap and transport binding as temporary, named non-conformances — not as silent legacy parsers.
