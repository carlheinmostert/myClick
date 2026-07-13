# R2 blob-storage migration plan — Supabase Storage → Cloudflare R2

> **For the implementer:** this is a migration of a *live, deployed* backend (the streaming relay on staging), executed via the normal feature-branch → staging flow, built on workline X69's live edge function v7. It is grounded in [ADR-0041](../adr/0041-encrypted-blobs-on-cloudflare-r2.md) (the R2 decision) and [ADR-0042](../adr/0042-flow-pricing-photographer-metered.md) (the Flow meter). Verify each phase against a real round-trip (publish → deliver → decrypt) and a fresh `supabase db reset`, not just types. Data-flow overview: the Library diagram "r2_blob_storage_migration_dataflow".

**Goal:** move the encrypted stream-blob *bytes* from the Supabase `stream-blobs` Storage bucket to Cloudflare R2, keeping Supabase as the control plane, and add the ADR-0042 Flow delivery meter — without weakening the blind relay or the direct-fetch rule.

**Architecture:** Supabase stays the control plane (auth, RLS, the `SECURITY DEFINER` gating RPCs, all metadata rows, and now the Flow meter). Cloudflare R2 is the data plane, holding only AES-256-GCM ciphertext under opaque keys. The `stream-blob-url` edge function gates each request exactly as today, then mints a **short-lived S3 pre-signed R2 URL**; the device transfers ciphertext **directly to/from R2** and is never proxied through Supabase.

**Tech stack:** Deno edge function (Supabase Functions), `aws4fetch` for S3 SigV4 pre-signing, Cloudflare R2 (S3-compatible API), Postgres (`SECURITY DEFINER` RPCs, `pg_cron` + `pg_net` for the delete drain), Swift client (`URLSession`).

## Global constraints

Copied verbatim from ADR-0041/0042 and the workline landmines — every task inherits these:

- **Bytes NEVER through Supabase.** Blob bytes flow device ↔ R2 directly via pre-signed URL. Never proxy ciphertext through an edge function — that re-bills the egress this migration exists to escape. (ADR-0041 §2.2, a standing landmine.)
- **The relay stays blind.** R2 holds only ciphertext; the per-blob AES-256-GCM key stays wrapped under the Click's current `GroupKeyVersion` in Postgres (`stream_blob.wrapped_blob_key`); Cloudflare never holds a key or plaintext. (ADR-0041 §2.3.)
- **Build on X69's v7**, keep its deliver-sidecar fix — `face_regions_ciphertext_b64` is forwarded on the deliver path. Do not regress to v6. (Workline X69.)
- **Pre-signed URL TTL ≈ 30–60 s**, opaque object keys (no Click/subject/kind decodable from the path). (`PROTOCOL.md` §11.3–§11.4; ADR-0041 §2.2.) Current v7 uses 120 s — tighten to 60 s.
- **The Flow meter goes in `fetch_stream_blob_ciphertext` only** — after the five gates, immediately before the return — counted **once per recipient per photo**, debited from the **publisher**. **Never** meter `fetch_for_reblur` (a privacy op starts no paid clock). (ADR-0042 §2.3; handover.)
- **Non-destructive to deployed history.** New migrations use pure-integer versions and are applied via `apply_migration` to staging *and* committed to git in the same session (see [ADR-0043](../adr/0043-home-out-of-band-migrations-into-git-replay-folder.md)).

## Table of contents

1. [Context](#1-context)
2. [Prerequisites](#2-prerequisites)
3. [The migration surface](#3-the-migration-surface)
   - [3.1 R2 provisioning + config](#31-r2-provisioning--config)
   - [3.2 Edge function v8 — R2 pre-signing](#32-edge-function-v8--r2-pre-signing)
   - [3.3 Crypto-shred re-route](#33-crypto-shred-re-route)
   - [3.4 The Flow delivery meter](#34-the-flow-delivery-meter)
   - [3.5 Client (Swift)](#35-client-swift)
4. [Phased tasks](#4-phased-tasks)
5. [Risks and landmines](#5-risks-and-landmines)
6. [Verification](#6-verification)
7. [Owed docs that ship with this feature](#7-owed-docs-that-ship-with-this-feature)
8. [Relates to](#8-relates-to)

## 1. Context

The streaming relay's control plane is built and live on staging: `publish_stream_blob` / `fetch_stream_blob_ciphertext` / `fetch_for_reblur` / `authorize_stream_upload`, the `stream-blob-url` edge function (X69 v7), and the private `stream-blobs` Supabase Storage bucket. ADR-0041 decided the blob bytes move to R2 because at a Click's fan-out, Supabase egress (~R1.67/GB) dominates cost — ~42× storage at a class-of-30, ~R2,784/month for a 400-parent school — while the same workload on R2 (zero egress fee) is ~62× cheaper. ADR-0042 then defined **Flow**, the publisher-side value meter that rides on top: metered at link-handoff, once per recipient per photo.

This plan turns those two decisions into the concrete change set. The device byte/crypto plane (`feat/streaming-crypto`) is proven but unmerged, so little real data has to move; the point of doing it now is to wire the byte plane to R2 from the start rather than migrating it twice.

## 2. Prerequisites

- **A Cloudflare R2 bucket** (Carl confirms the account exists). Needed before any Phase-1 code: bucket name, account id (for the S3 endpoint `https://<account-id>.r2.cloudflarestorage.com`), and an **R2 API token** (S3 Access Key ID + Secret Access Key) scoped to that bucket. These are stored as Supabase **edge-function secrets** (`R2_ACCOUNT_ID`, `R2_BUCKET`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`) — never in git.
- **Base branch:** cut off `feat/rats-and-mice` (X69 v7) or off `staging` after X69 merges, so the edge function starts from v7 with the deliver-sidecar fix.
- **Keep the `stream-blobs` bucket** in place until the migration is proven end-to-end; retire it only after Phase 1 verifies R2 round-trips (there is no data to migrate if the byte plane isn't live yet, but the bucket + its deny-all policies are the rollback).

## 3. The migration surface

### 3.1 R2 provisioning + config

- Create the R2 bucket (private). Object-key scheme is unchanged from v7: `<click_id>/<random-uuid>.enc` — Click-scoped prefix, no identity or ordering signal, never listable.
- Add an **R2 lifecycle rule**: expire objects by age matching the maximum Click TTL, as the belt-and-braces retention backstop alongside crypto-shred and the reconciliation sweep (ADR-0041 §2.4). Because `expires_at` is per-Click (variable TTL), the lifecycle rule is a coarse ceiling; precise expiry is driven by the delete drain (§3.3).
- Store the four secrets on the edge function. No CORS is needed for server-side pre-signing, but the **device** does a direct PUT/GET to R2, so the bucket needs a CORS policy permitting `PUT` and `GET` from the app's origin (native apps send no `Origin`, so a permissive `*` on the two methods is acceptable — the pre-signed URL is the real authorization).

### 3.2 Edge function v8 — R2 pre-signing

The gate logic (run the RPC as the caller, fail-closed) is **unchanged**. Only the signing step changes: Supabase Storage → R2 S3 pre-signed URLs, via `aws4fetch`.

```ts
import { AwsClient } from "npm:aws4fetch";

const R2 = new AwsClient({
  accessKeyId: Deno.env.get("R2_ACCESS_KEY_ID")!,
  secretAccessKey: Deno.env.get("R2_SECRET_ACCESS_KEY")!,
  service: "s3",
  region: "auto",
});
const R2_BASE = `https://${Deno.env.get("R2_ACCOUNT_ID")}.r2.cloudflarestorage.com/${Deno.env.get("R2_BUCKET")}`;
const URL_TTL_SECONDS = 60; // was 120; PROTOCOL.md §11 pins ~30-60s

async function presign(objectKey: string, method: "GET" | "PUT"): Promise<string> {
  const u = new URL(`${R2_BASE}/${objectKey}`);
  u.searchParams.set("X-Amz-Expires", String(URL_TTL_SECONDS));
  const signed = await R2.sign(new Request(u, { method }), { aws: { signQuery: true } });
  return signed.url;
}
```

- **upload** path: after `authorize_stream_upload` returns true, mint `objectKey = ${clickId}/${crypto.randomUUID()}.enc`, then `presign(objectKey, "PUT")`. **Response shape changes:** return `{ storage_path: objectKey, upload_url }` (a pre-signed PUT URL) instead of `{ storage_path, token }`.
- **deliver / reblur** paths: after the gating RPC returns the row, `presign(row.storage_path, "GET")` and put it in `signed_url`. The rest of the response (`wrapped_blob_key_b64`, `group_key_version_id`, `face_regions_ciphertext_b64`, `expires_at`) is **unchanged** — keep X69's sidecar-on-deliver behaviour verbatim.
- **shred** path (new, §3.3): service-role-only; issues an R2 `DELETE` for the given `storage_path`.

The service-role Supabase client (`asService`) is no longer used for signing; keep it only if some other step needs it (none does after this change) — otherwise remove it.

### 3.3 Crypto-shred re-route

Today `_shred_blob_object` does `DELETE FROM storage.objects` — impossible against R2 from Postgres. Split the shred into an **immediate crypto step** and a **queued byte step**:

1. **Immediate (in `_shred_blob_object`, Postgres):** discard the wrap and mark the row — the ciphertext is unrecoverable the instant the wrap is gone, so the crypto-shred guarantee holds synchronously.
   ```sql
   update public.stream_blob
      set wrapped_blob_key = null, state = 'shredded'
    where id = p_blob_id;
   insert into public.stream_blob_r2_deletion (storage_path)
     select storage_path from public.stream_blob where id = p_blob_id
     on conflict (storage_path) do nothing;
   ```
2. **New durable queue:**
   ```sql
   create table if not exists public.stream_blob_r2_deletion (
     storage_path text primary key,
     enqueued_at  timestamptz not null default now(),
     deleted_at   timestamptz,
     attempts     int not null default 0
   );
   ```
3. **Drain job (pg_cron → pg_net → edge function shred path):** a `pg_cron` job every minute selects undeleted rows and, for each, `pg_net.http_post` to the edge function's `shred` path with a shared-secret header (`X-Shred-Secret`, an edge-fn secret), setting `deleted_at` on the async response (tracked the same way the Live-Activity dispatch verdicts are reconciled from `net._http_response`). The edge function's `shred` path verifies the secret and issues `R2.fetch(`${R2_BASE}/${storage_path}`, { method: "DELETE" })`.

Retract, admin-shred, republish-supersede, and TTL-expiry all already funnel through `_shred_blob_object`, so they inherit the re-route for free. R2 lifecycle rules (§3.1) are the backstop if the drain ever falls behind.

### 3.4 The Flow delivery meter

Per ADR-0042: Flow is metered at link-handoff, once per recipient per photo, debited from the publisher. It goes in `fetch_stream_blob_ciphertext` **after the five gates, immediately before the final `select ... return`** — and nowhere else.

1. **Blob size.** Add `size_bytes bigint` to `stream_blob`, populated at publish (the client knows the ciphertext length; pass it to `publish_stream_blob` as a new trailing parameter, defaulted so existing callers keep working). The delivery meter bills this many bytes per unique recipient.
2. **Delivery ledger** — enforces once-per-recipient-per-photo:
   ```sql
   create table if not exists public.stream_delivery (
     blob_id              uuid not null references public.stream_blob(id) on delete cascade,
     recipient_account_id uuid not null references public.account(id) on delete cascade,
     delivered_at         timestamptz not null default now(),
     billed_bytes         bigint not null,
     primary key (blob_id, recipient_account_id)
   );
   ```
3. **The hook** (inside `fetch_stream_blob_ciphertext`, after gate 5, before the return; `v_account` is the recipient, `v_uploaded_by` the publisher, `v_size` the blob size — the own-blob path where `v_is_own` skips the gates also skips the meter):
   ```sql
   if not v_is_own then
     insert into public.stream_delivery (blob_id, recipient_account_id, billed_bytes)
       values (p_blob_id, v_account, coalesce(v_size, 0))
       on conflict (blob_id, recipient_account_id) do nothing;
     if found then
       perform public._flow_debit(v_uploaded_by, coalesce(v_size, 0));  -- publisher's Flow usage rollup
     end if;
   end if;
   ```
4. **`_flow_debit(publisher, bytes)`** rolls the bytes into the publisher's current-period Flow usage (the accounting surface that ADR-0042's Photographer-licence bundle + Expansion Packs draw down). Its exact table shape is the one billing seam this plan does *not* fully specify — it depends on the licence/subscription schema and is called out as the interface to the pricing implementation (a companion migration). For this plan, `_flow_debit` is a `SECURITY DEFINER` internal that increments a `flow_usage_period` counter keyed by (account, billing period); overflow handling (warn → grace → pause new publishing) is ADR-0042's job, not the meter's.

The meter is storage-cheap and never blocks delivery: an `on conflict do nothing` insert plus a counter increment inside the existing transaction. Storage-held Flow (the ~1% component) is folded in by the reconciliation sweep, not this hot path.

### 3.5 Client (Swift)

- **Download is nearly free.** The deliver path already returns `signed_url` and the client fetches it as a plain GET; only the URL's origin changes (Supabase → R2). Confirm the download is a bare `URLSession` GET of `signed_url` with no Supabase-Storage SDK assumptions, and it is done.
- **Upload changes.** v7 returns `{ storage_path, token }` and the client calls `supabase.storage.from("stream-blobs").uploadToSignedURL(path, token, data)`. Replace with a plain `URLSession` PUT of the ciphertext body to the new `upload_url`, then call `publish_stream_blob(..., size_bytes)` with the ciphertext length. Remove the Supabase-Storage SDK dependency from the streaming upload path.
- Keep all crypto client-side unchanged: seal under the fresh per-blob key, wrap under the group key, upload only ciphertext.

## 4. Phased tasks

Each phase is an independently testable deliverable; land them in order on a feature branch off X69 v7.

- **Phase 0 — R2 provisioning (no app code).** Create the bucket, lifecycle rule, CORS (PUT/GET), and the four edge-fn secrets + the `X-Shred-Secret`. Deliverable: a manual `aws4fetch` pre-sign + curl PUT/GET round-trip against the bucket proves the credentials and endpoint. **Verify:** object appears and is fetchable via a pre-signed GET; expires after TTL.
- **Phase 1 — signing swap + client upload.** Edge fn v8 (`presign`, upload PUT, deliver/reblur GET, TTL 60 s, upload response `{storage_path, upload_url}`); Swift upload → plain PUT; confirm download is origin-agnostic. **Verify:** full round-trip on device — publish a photo into a Click, deliver it to a second account, decrypt and view. Bytes never touch Supabase (check the edge-fn logs show only a signed URL, no body).
- **Phase 2 — crypto-shred re-route.** `_shred_blob_object` (discard wrap + enqueue), the `stream_blob_r2_deletion` table, the edge-fn `shred` path, the `pg_cron` drain via `pg_net`. **Verify:** retract a delivered blob → its wrap is null within the transaction (recipient can no longer decrypt), and the R2 object is gone within a drain cycle (confirm via a pre-signed GET returning 404).
- **Phase 3 — Flow delivery meter.** `stream_blob.size_bytes` (+ `publish_stream_blob` param), the `stream_delivery` ledger, the hook in `fetch_stream_blob_ciphertext`, `_flow_debit` + the `flow_usage_period` counter. **Verify:** deliver the same blob to one recipient twice → one ledger row, one debit; deliver to a second recipient → a second debit; re-blur the blob → **no** debit. Publisher usage equals `size × unique-recipients`.
- **Phase 4 — retention, protocol, sub-processor docs.** R2 lifecycle rule reconciled with the drain; `PROTOCOL.md` §11 coherence pass (the pre-signed fetch is already in §11.3–§11.4 — confirm no residual `ticket`/`redeem_stream_object` references, overlapping with owed item #3a); the Cloudflare **sub-processor line** in the DPIA and the public "what we store" page (owed with the feature per ADR-0041 §4). **Verify:** a fresh `supabase db reset` replays all new migrations cleanly; docs land on `main` + Library.

## 5. Risks and landmines

- **The direct-fetch rule is the standing landmine.** Any reviewer must reject a change that routes ciphertext through the edge function. The edge fn only ever *signs*; it must never read or forward a blob body.
- **Build on v7, not v6.** A stale v6 edge-fn copy exists in history; starting from it would drop the deliver-sidecar fix and re-break envelope opens. Diff against `feat/rats-and-mice:supabase/functions/stream-blob-url/index.ts`.
- **Meter placement is load-bearing.** In `fetch_stream_blob_ciphertext` only, after the gates, skipped on the own-blob path, never in `fetch_for_reblur`. A misplaced meter either bills privacy ops or bills the wrong party.
- **Shred must be crypto-immediate.** The wrap discard is synchronous; only the byte-delete is queued. Never make the crypto-shred guarantee depend on the async drain.
- **Pre-signed URL TTL is a withdrawal-freshness bound.** Authorization is checked at mint time, so a minted URL stays valid for its TTL even if the caller is withdrawn a moment later. 60 s is the accepted bound (E2EE payload; forward-only limit already stated in ADR-0016).
- **`_flow_debit` couples to the pricing schema.** Phase 3 defines the meter and a minimal usage counter; the full licence/pack draw-down is ADR-0042's implementation and may land as a companion migration. Keep the meter's interface (`_flow_debit(account, bytes)`) stable so the pricing work can back it without touching the hot path.

## 6. Verification

- **Per phase:** the device round-trips above (publish → deliver → decrypt; retract → gone; deliver-twice → one debit).
- **Replay:** every new migration is pure-integer, idempotent, and passes a fresh `supabase db reset` (per ADR-0043).
- **Cost sanity:** after Phase 1, confirm the deliver path shows R2 egress and **zero** Supabase Storage egress for blob bytes (the whole point).
- **Blindness:** confirm the edge fn env holds R2 credentials but the function never buffers a blob body; confirm R2 holds only ciphertext (a fetched object is undecryptable without the group key).

## 7. Owed docs that ship with this feature

Per the triggering-feature rule, these land *with* the migration, not later:

- `PROTOCOL.md` §11 — pre-signed R2 fetch is already normative (§11.3–§11.4); finish the coherence sweep (residual ticket/redeem references). Overlaps owed item #3a.
- **DPIA** + the public **"what we store"** page — add Cloudflare R2 as a named sub-processor (ADR-0041 §4).
- `data-model.md` §4.4 / §7.10 — note `storage_path` is an R2 key, `fetch_stream_blob_ciphertext` returns a pre-signed R2 URL, and the new `size_bytes` / `stream_delivery` / `stream_blob_r2_deletion` entities.

## 8. Relates to

- [ADR-0041 — Encrypted blobs on Cloudflare R2](../adr/0041-encrypted-blobs-on-cloudflare-r2.md) — the decision this executes.
- [ADR-0042 — Flow pricing](../adr/0042-flow-pricing-photographer-metered.md) — the delivery meter this wires in.
- [ADR-0016 — Streaming relay distribution and Light-Table publish](../adr/0016-streaming-relay-distribution-and-light-table-publish.md) — the parent feature (its §2.1 object-store choice is what ADR-0041 amends).
- [ADR-0043 — Home out-of-band streaming migrations into git's replay folder](../adr/0043-home-out-of-band-migrations-into-git-replay-folder.md) — the migration discipline (pure-integer, apply-and-commit-together) this plan follows.
- Workline X69 server brief — `docs/engineering/2026-07-13-x69-stream-deliver-sidecar-server-brief.md` — owner of the v7 edge fn and the final `fetch_stream_blob_ciphertext` this builds on.
- `PROTOCOL.md` §11 (public `myclick-protocol` repo) — the normative pre-signed-fetch spec.
