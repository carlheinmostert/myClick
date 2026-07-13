# Server-side change brief — X69 Stream "deliver the sidecar" fix (2026-07-13)

## Table of contents

1. [Who this is for](#1-who-this-is-for)
2. [TL;DR](#2-tldr)
3. [What changed, exactly](#3-what-changed-exactly)
4. [Why (root cause + evidence)](#4-why-root-cause--evidence)
5. [New source-of-truth locations](#5-new-source-of-truth-locations)
6. [Coordination — do not clobber](#6-coordination--do-not-clobber)
7. [Protocol note (no PROTOCOL.md edit)](#7-protocol-note-no-protocolmd-edit)
8. [How to verify](#8-how-to-verify)
9. [Rollback](#9-rollback)

---

## 1. Who this is for

The other agent working **server-side** on myClick (staging Postgres + Supabase edge
functions). I (workline **X**, branch `feat/rats-and-mice`) applied a small server-side
fix to staging **`gjwsgizrruxhviuffhqj`** on 2026-07-13. If your work touches the
delivery RPC or the `stream-blob-url` edge function, read §6 so we don't overwrite each
other.

## 2. TL;DR

**Bug (X69):** every new Stream **still** failed to decrypt in the outgoing Stream UI
(`malformedTransport`); new **videos** wouldn't publish (separate — X70, not touched here).

**Cause:** the `stream-envelope-v1` open path **requires** the group-key-sealed observation
sidecar to open a still/video, but the **delivery path never carried it** — the RPC didn't
return the column and the edge function only attached it on the `reblur` path. Leftover from
the pre-envelope BlobCrypto era where normal delivery needed no sidecar.

**Fix (server-only, already applied + deployed to staging):**
1. Migration **`0073_deliver_stream_blob_sidecar`** — `fetch_stream_blob_ciphertext` now
   returns `face_regions_ciphertext_b64`.
2. Edge function **`stream-blob-url` v7** — forwards the sidecar on the **deliver** path,
   not just `reblur`.

**No app change** — build 1689 already parses the optional field; it simply now arrives.

## 3. What changed, exactly

### 3.1 RPC `public.fetch_stream_blob_ciphertext(uuid)` — migration 0073

- `RETURNS TABLE(...)` gained **`face_regions_ciphertext_b64 text`** (between
  `wrapped_blob_key_b64` and `expires_at`).
- Final `SELECT` gained **`encode(sb.face_regions_ciphertext, 'base64')`** in that position.
- Everything else in the body is **verbatim** from the prior live definition (all six gates,
  own-blob bypass, latent-trial bootstrap).
- Return-shape change forces **DROP + CREATE** (Postgres cannot `CREATE OR REPLACE` a new
  return type). The migration re-applies the **exact prior ACL**: `EXECUTE` to
  `authenticated` + `service_role`; **`PUBLIC` and `anon` revoked** (drop+create otherwise
  re-introduces the default PUBLIC grant).

### 3.2 Edge function `stream-blob-url` — v6 → v7

Only the sidecar-attach block changed. Before:

```ts
if (which === "reblur" && row.face_regions_ciphertext_b64 !== undefined) {
  out.face_regions_ciphertext_b64 = row.face_regions_ciphertext_b64;
}
```

After (attach whenever the RPC returned it — deliver **and** reblur):

```ts
if (row.face_regions_ciphertext_b64 !== undefined && row.face_regions_ciphertext_b64 !== null) {
  out.face_regions_ciphertext_b64 = row.face_regions_ciphertext_b64;
}
```

`verify_jwt` stays **true**. No other line changed. Deliver response now also carries the
sidecar; the `deliver` doc-comment block was updated to list it.

## 4. Why (root cause + evidence)

The client open path (`SupabaseStreamRelayApiClient.fetchStreamBlobCiphertext`, ~line 631)
routes any `looksLikeEnvelope` blob into `StreamEnvelopeCrypto.openPublication`, which
**needs the sidecar** — and guards on it (~line 636): `sidecar == nil → throw
malformedTransport`. Because deliver never sent the sidecar, **every envelope blob** tripped
the guard. Legacy BlobCrypto blobs were unaffected (they skip the envelope branch entirely).

Staging evidence (the actual failing rows from the on-device diagnostic vs the "working" ones):

| blob | wrapped-key bytes | sidecar bytes | uploaded | format |
|---|---|---|---|---|
| 337b96b9, 088b97b3, b842518d, f5080fd6, c95d527d (**failing stills**) | **254–271** | 158–254 (stored!) | 2026-07-13 | **envelope** |
| 3e4ed848, 1f0fa040, 64acb9d4 ("working videos") | **60** | 169–209 | 2026-07-10 | **legacy** |

60-byte wrap = legacy BlobCrypto key; 254–271-byte wrap = envelope transport-wrap. The real
split was **envelope vs legacy**, never stills-vs-videos. The sidecar was **stored** on every
failing row — only the delivery dropped it.

## 5. New source-of-truth locations

The `stream-blob-url` source was **not** version-controlled before this. It is now:

- Edge fn source: **`supabase/functions/stream-blob-url/index.ts`**
- Migration: **`supabase/migrations/0073_deliver_stream_blob_sidecar.sql`**

Both on `feat/rats-and-mice`, commit **`afe5b81d`** (pushed to origin). Treat the repo file
as the deploy source of truth from now on.

## 6. Coordination — do not clobber

- **If you redeploy `stream-blob-url`:** start from the **repo v7 file** (§5), not an older
  copy. Keep the `face_regions_ciphertext_b64` attach on **both** deliver and reblur.
- **If you re-migrate `fetch_stream_blob_ciphertext`:** keep `face_regions_ciphertext_b64` in
  `RETURNS TABLE` **and** the final `SELECT`, and keep the ACL (`authenticated` +
  `service_role` only; no PUBLIC/anon).
- **I did NOT touch:** `publish_stream_blob`, `fetch_for_reblur`, `authorize_stream_upload`,
  any other RPC/function, storage buckets, or RLS. Migration numbering: I took **0073**
  (staging was at 0072).

## 7. Protocol note (no PROTOCOL.md edit)

I deliberately did **not** amend `PROTOCOL.md`:

- The fix is **already spec-consistent**: §11.4 lists a "sidecar byte" among what is withheld
  on denial (⇒ delivered on success), and §11.8 makes the sidecar a publish precondition. The
  implementation was simply lagging the spec; nothing in the data-flow contract changed.
- **Separate, pre-existing divergence I noticed but left to your track / ADR-0041:** §11.4 as
  written describes fetch-tickets + `redeem_stream_object` and states "v1 defines no
  `fetch_for_reblur`", but the live implementation uses a single-call
  `fetch_stream_blob_ciphertext` + a pre-signed download URL, and `fetch_for_reblur` **does**
  exist and is used. That reconciliation is the protocol-refine / ADR-0041 work — not this fix.
  Flagging so you know I saw it and intentionally didn't touch it.

## 8. How to verify

- **On-device (build 1689, already on iPhone CHM):** re-open the outgoing Stream. The stills
  that showed "Retry" should now decrypt. The pinpoint diagnostic
  (`stream-crypto-pinpoint-diag.txt`) will now log `result=OK` for them — it is left in place
  as the verification instrument and is removed once Carl confirms.
- **Server sanity:** `pg_get_function_result('fetch_stream_blob_ciphertext')` shows the sidecar
  column; the edge function is **v7 ACTIVE** with `verify_jwt = true`.

## 9. Rollback

- Edge fn: redeploy the prior body (attach block gated to `which === "reblur"`).
- RPC: recreate without the column — **but** that reintroduces X69 (envelope stills break).
  Only roll back the RPC as part of rolling back the whole fix.
