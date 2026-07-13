# ADR 0041 — Encrypted stream blobs live on Cloudflare R2; Supabase stays the control plane

*Status: Accepted (2026-07-13, conceptual — post-v1.0; a greenfield target choice made before the streaming relay is built). myClick's encrypted stream and published-photo/video blobs — the ciphertext the streaming relay produces ([ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)) — are stored in **Cloudflare R2**, not Supabase Storage. Supabase remains the **control plane**: auth, Postgres, RLS, the `SECURITY DEFINER` RPC surface, and every metadata row (`StreamBlob` and its kin) stay exactly where they are; only the large encrypted blobs move to an R2 **data plane**. The client still calls the existing gating RPC (`fetch_stream_blob_ciphertext`, ADR-0016 §2.4), which authorizes identically to today — Click member + active entitlement + `receive_scope`, including the latent-trial bootstrap that stamps the trial on first fetch — and then returns a **short-lived pre-signed R2 URL**; the client fetches the ciphertext **directly from R2**. Blob bytes are **never** proxied through a Supabase edge function — a hard constraint, because a proxy would re-bill the very egress this decision exists to escape. The blind relay is unchanged: R2 holds only ciphertext, the per-blob AES-256-GCM content key stays wrapped under the Click's current `GroupKeyVersion`, and Cloudflare never holds a key or plaintext — the identical privacy guarantee Supabase Storage would have given. Retention is unchanged in intent: `expires_at` (= `uploaded_at` + the Click's TTL) drives deletion via R2 object-lifecycle rules and/or the relay's existing reconciliation, and crypto-shred is now "discard the `wrapped_blob_key` and DELETE the R2 object"; `StreamBlob.storage_path` becomes an R2 object key. This is driven by the Flow cost model ([docs/business/flow-cost-model.html](../business/flow-cost-model.html)): at a class-of-30 fan-out egress runs about 42x storage, a 400-parent school runs about R2,784/month in Supabase egress alone, and the identical scenario on R2 (zero egress fee) is about R3.46/month — a roughly 62x swing purely because R2 does not bill egress. This **amends [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) §2.1**, whose text says the device uploads the ciphertext "to object storage (Supabase Storage, CDN-fronted)" — the object store is now R2; every other ADR-0016 crypto and product decision is unchanged. Because the relay is post-v1.0 and unbuilt, this is a target choice, not a data migration — nearly free to make now. It **parks** the pricing/metering question ([ADR-0012](0012-capture-eligibility-vs-billing-licence.md) §6): R2's near-free egress dissolves the cost-recovery rationale for usage-metering; the monetization model is deferred to a focused follow-up decision, not decided here. Relates to [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) (amends its §2.1 object-storage choice; all else stands), [ADR-0012](0012-capture-eligibility-vs-billing-licence.md) §6 (the open monetization question), the Flow cost model, `PROTOCOL.md` (the future relay-and-distribution section), and `data-model.md` §4.4 / §7.10 (`StreamBlob.storage_path` becomes an R2 key; the fetch RPC returns a pre-signed R2 URL).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 Control plane and data plane — Supabase gates, R2 stores](#21-control-plane-and-data-plane--supabase-gates-r2-stores)
   - [2.2 The fetch flow — the gating RPC returns a short-lived pre-signed R2 URL](#22-the-fetch-flow--the-gating-rpc-returns-a-short-lived-pre-signed-r2-url)
   - [2.3 The blind relay is preserved — R2 holds only ciphertext](#23-the-blind-relay-is-preserved--r2-holds-only-ciphertext)
   - [2.4 Retention and crypto-shred on R2](#24-retention-and-crypto-shred-on-r2)
   - [2.5 This amends ADR-0016 §2.1, and nothing else](#25-this-amends-adr-0016-21-and-nothing-else)
3. [Alternatives considered and rejected](#3-alternatives-considered-and-rejected)
4. [Consequences](#4-consequences)
5. [Relates to](#5-relates-to)

## 1. Context

The streaming relay ([ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)) is the parent-side half of the product: a photo taken of your child inside a Click you trust flows back to your phone as an encrypted blob you can Download. The relay is a **blind** carrier — it stores ciphertext, gates who may fetch which blob, and never holds a key or a readable image. ADR-0016 §2.1 named the object store for those blobs as "Supabase Storage, CDN-fronted", chosen for one-vendor operational continuity with the rest of the backend.

The Flow cost model ([docs/business/flow-cost-model.html](../business/flow-cost-model.html)) quantified what that choice costs at scale, and the answer is decisive. A published photo is stored **once** but **fetched by every recipient**, so a Click's fan-out multiplies egress while storage stays flat. At a class-of-30 fan-out, egress is about **42x** storage — roughly **R208/month of egress against R4.94/month of storage** for a single photographer's output. Scaled to a 400-parent school the model puts Supabase egress at about **R2,784/month** — several times the revenue such a school is assumed to bring in. Supabase Storage bills egress at about **\$0.09/GB (≈ R1.67/GB)**; the model's plain finding is that this egress line, not photo resolution and not the pricing mechanic, is the dominant cloud-cost lever, and at fan-out it is a **market-limiter** — the more successful a school Click is, the more it loses.

The same scenario on **Cloudflare R2**, which does not charge for egress, comes out at about **R3.46/month** — a roughly **62x swing**, driven almost entirely by R2's zero egress fee (storage per-GB is comparable; R2 is marginally cheaper there too). The dominant cloud-cost lever turns out to be the **storage vendor**, not anything about the photos.

The timing makes this cheap to decide. The relay is **post-v1.0 and unbuilt**, so choosing R2 now is a greenfield target choice, not a data migration — there is nothing to move. This ADR records that choice and fixes the fetch, blindness, and retention semantics so the protocol section and the data-model entities are designed against R2 from the start.

## 2. Decision

**Encrypted stream blobs are stored in Cloudflare R2. Supabase remains the control plane; R2 is the data plane. The client fetches ciphertext directly from R2 via a short-lived pre-signed URL that the existing Supabase gating RPC hands out.**

### 2.1 Control plane and data plane — Supabase gates, R2 stores

The system splits cleanly along a control-plane / data-plane line:

- **Supabase is the control plane.** Auth, Postgres, RLS, the enumerated `SECURITY DEFINER` RPC surface, and **all metadata rows** stay in Supabase unchanged. Every `StreamBlob` row and its kin — `click_id`, `group_key_version`, `uploaded_by`, `uploaded_at`, `expires_at`, `storage_path`, `wrapped_blob_key`, the subject routing tags, the encrypted `face_regions_ciphertext` sidecar (ADR-0016 §2.1) — remain Postgres rows behind RLS and RPCs. All authorization, entitlement resolution, and routing decisions are made here, exactly as ADR-0016 specifies.
- **R2 is the data plane.** Only the **large encrypted blobs** — the ciphertext of published photos and videos — move to R2. Nothing about *who may read them* moves; R2 is a dumb, blind byte store keyed by object path.

Nothing in the access-control model changes. What changes is only *where the opaque bytes physically live* once the control plane has authorized their release.

### 2.2 The fetch flow — the gating RPC returns a short-lived pre-signed R2 URL

The client-visible flow is unchanged up to the point of authorization, and only the handover of bytes moves:

1. The client calls the existing `fetch_stream_blob_ciphertext` RPC (ADR-0016 §2.4) on Supabase.
2. The RPC authorizes **exactly as before**: the caller must be a Click member **and** hold an active entitlement (own subscription, family-shared subscription, active trial, or the **latent-trial** arm — `status = 'none'` with `trial_started_at IS NULL`) **and** `receive_scope` must match. The **latent-trial bootstrap** is unchanged: on the first qualifying fetch the RPC stamps `trial_started_at` / `trial_expires_at`, flips `status` `none → trial`, idempotently under a row lock, in the same `SECURITY DEFINER` transaction (ADR-0016 §2.4). First-delivery, and therefore the trial-clock trigger, is still this fetch.
3. On success the RPC returns a **short-lived pre-signed R2 URL** for the blob object (R2 is S3-compatible, so an S3-style pre-signed GET is the mechanism; a Cloudflare Worker-issued scoped token is the equivalent alternative). The URL is time-boxed to a few minutes — long enough to fetch, too short to hoard.
4. The client fetches the ciphertext **directly from R2** using that URL, then decrypts locally with the Click's group key.

**Blob bytes are NEVER proxied through a Supabase edge function.** This is a hard constraint, not a preference. Routing the ciphertext back through Supabase — to keep everything one-vendor or to reuse RLS on the byte path — would have Supabase **egress the bytes**, re-incurring the exact cost this decision exists to escape and defeating the entire move. The rule is therefore split cleanly: **gating goes through Supabase; bytes do not.** Supabase authorizes and hands out a URL; R2 serves the bytes.

### 2.3 The blind relay is preserved — R2 holds only ciphertext

The blindness guarantee is identical to what Supabase Storage would have provided, because the crypto is unchanged and only the byte-store vendor differs:

- R2 holds **only ciphertext**. The blob is sealed under a **fresh per-blob content key (AES-256-GCM)** exactly as ADR-0016 §2.1 specifies.
- That per-blob content key stays **wrapped under the Click's current `GroupKeyVersion`** — the same ContentKeyWrap-under-group-key indirection embeddings and stream blobs already use. The wrap lives in the Supabase `StreamBlob.wrapped_blob_key` metadata, never on R2.
- **Cloudflare never holds a key or plaintext.** It cannot decrypt a blob; it stores and serves opaque bytes. Neither vendor, alone or together, can read a photo: Supabase holds the wrapped key but not the ciphertext object body it seals, and R2 holds the ciphertext but no key.

The one metadata leak ADR-0016 already noted (the subject routing tags that reveal which person ids co-appear within a Click) is a Supabase-side property of the metadata rows and is **unchanged** by this ADR — moving the blob bytes to R2 neither adds nor removes it.

### 2.4 Retention and crypto-shred on R2

Retention keeps its ADR-0016 semantics; only the deletion mechanism gains an R2 form:

- **`expires_at` = `uploaded_at` + the Click's TTL**, as today, stored on the `StreamBlob` metadata row.
- Deletion at expiry is driven by **R2 object-lifecycle rules** (R2 can expire objects by age/rule natively) **and/or** the relay's **existing reconciliation** sweep (the same discipline that reconciles the review-set journal and pocket lanes elsewhere). Either path — belt and braces — removes the object at or after `expires_at`.
- **Crypto-shred = discard the `wrapped_blob_key` and DELETE the R2 object.** Dropping the wrap makes the ciphertext unrecoverable while the Click's group key lives on (the same crypto-shred discipline as the pocket store, ADR-0006/0008); deleting the R2 object removes the bytes outright. A recipient who had not Downloaded loses the photo; a Downloaded copy in their Apple Photos survives, forward-only — unchanged from ADR-0016 §2.1.
- **`StreamBlob.storage_path` becomes an R2 object key** rather than a Supabase Storage path. It is the same column with the same role — an opaque pointer to where the ciphertext lives — now resolving into an R2 bucket.

Retract (ADR-0016 §2.3 / §2.6) reaches copies through the same two moves — stop serving (the control plane refuses to mint a URL) and crypto-shred (discard wrap + delete object) — so no product behaviour changes; the "stop serving" step is now "stop issuing pre-signed URLs", which the gating RPC already controls.

### 2.5 This amends ADR-0016 §2.1, and nothing else

ADR-0016 §2.1 reads: "The device uploads the ciphertext blob to object storage (Supabase Storage, CDN-fronted) plus a metadata row …". **This ADR amends exactly that clause**: the object store is **Cloudflare R2**, and the upload is an R2 PUT (again S3-compatible, or a Worker-mediated upload); the metadata row is unchanged and stays in Supabase. Every other decision in ADR-0016 — the blind relay, the per-blob-key crypto-shred indirection, mandatory distribution consent, the Light Table publish-and-save model, the receive model and its entitlement gate, group-key rotation re-sealing in-flight blobs (Decision A), withdrawal-re-publishes (Decision B), and the on-device coverage heatmap — **stands unchanged**. This is a storage-substrate amendment, not a re-opening of the streaming design.

## 3. Alternatives considered and rejected

- **Supabase Storage (the ADR-0016 §2.1 status quo).** Rejected. Supabase bills egress at about \$0.09/GB (≈ R1.67/GB), and at a Click's fan-out egress dominates cost — about 42x storage at a class-of-30, and about R2,784/month for a 400-parent school, several times its assumed revenue. The identical workload on R2 is about 62x cheaper. Keeping blobs on Supabase makes high-fan-out schools structurally unprofitable and caps the market at exactly the point of success; it is a market-limiter.
- **Backblaze B2 fronted by Cloudflare (Bandwidth Alliance).** Viable and genuinely cheaper on storage — free egress through the Bandwidth Alliance when fronted by Cloudflare, and storage at about \$0.006/GB-month, below R2's per-GB rate. Not chosen now because R2 is **S3-native and single-vendor-simple with Cloudflare** (one account, one console, native lifecycle rules, no cross-vendor fronting to wire and reason about), and the storage delta is negligible against the retention-bounded storage volume. **Noted as a future storage cost-optimization** if storage ever becomes a line worth squeezing.
- **Proxying blob bytes through a Supabase edge function (to keep one vendor / reuse RLS on the byte path).** Rejected outright. Proxied bytes are **egressed by Supabase**, so the escaped egress cost is re-incurred in full — it defeats the entire decision. Gating stays in Supabase; bytes flow directly from R2 (§2.2).
- **Keeping blobs on Supabase purely for one-vendor operational simplicity.** Rejected. The two-vendor operational cost is minor and bounded (one more provider to configure and monitor), while the cost delta is ~62x and market-limiting. Operational simplicity does not justify making the product's flagship parent-side feature lose money at scale.
- **Letting Cloudflare hold a key or a decrypt path (e.g. server-side transform).** Rejected on principle — it is the whole thing the product refuses to be. R2 stores opaque ciphertext only; the per-blob key stays wrapped under the group key in Supabase (§2.3).

## 4. Consequences

- **Cloudflare becomes a named sub-processor.** It owes a line in the **DPIA** and on the public **"what we store"** page. Per the project rule that a triggering feature ships its own brand/protocol updates, this is **owed with the streaming feature** — and because streaming is post-v1.0 and not yet public, it is recorded here as **owed-with-the-feature, not done in this ADR**.
- **Two-vendor architecture — Supabase (control) + Cloudflare (data).** The privacy claim is **unchanged**: neither vendor can decrypt. Supabase holds wrapped keys and metadata but not the ciphertext bodies; R2 holds ciphertext but no keys.
- **A small per-operation cost appears on R2.** R2 charges per class-of-operation (reads at roughly \$0.36 per million ≈ R7/million) where Supabase Storage folded that into egress. It is negligible even at school scale — on the order of **R1–2/month** — and does not change the ~62x conclusion.
- **Storage becomes the only real cloud cost, and it is bounded.** With egress gone, storage is what remains, and it is bounded by the **retention window**: crypto-shred at `expires_at` keeps total stored bytes from growing without limit (§2.4). Cloud cost becomes predictable and small.
- **The direct-fetch rule is a standing landmine.** Any future convenience that routes blob bytes back through a Supabase edge function silently re-incurs the egress cost this ADR escaped. **Bytes must never be proxied through Supabase** (§2.2); this must be called out in the PROTOCOL.md relay section and guarded in review.
- **Pricing / metering is explicitly PARKED, not decided here.** R2's near-free egress **dissolves the COGS rationale** for the storage-times-egress "Flow" usage-metering that was under design: with egress no longer the dominant cost, there is little cost to recover by metering it. Metering is therefore **demoted to an optional abuse-ceiling / value lever**, not a cost-recovery necessity, and this ADR **removes the cost-recovery justification** for both the interim resolution-gate idea and full egress-metering. The monetization model — a value-tier vs a simple licence vs a light abuse-guard — is **deferred to a focused follow-up decision** and relates to the open question already parked in [ADR-0012](0012-capture-eligibility-vs-billing-licence.md) §6. **This ADR does not decide pricing**; it records only that the cost pressure that motivated metering is gone.
- **PROTOCOL.md owes the R2 specifics.** The relay-and-distribution section (to be authored before any streaming code, protocol-spec-first, in the separate public `myclick-protocol` repo) must specify the **R2 pre-signed-URL fetch**, the **direct-fetch rule** (bytes never through Supabase), and **crypto-shred as an R2 object delete plus wrap discard**. This ADR is the design input to that section.
- **The data model gains an R2 reading of two existing fields.** `StreamBlob.storage_path` is now an R2 object key, and `fetch_stream_blob_ciphertext` returns a pre-signed R2 URL rather than a Supabase Storage URL — a re-interpretation of existing columns/RPC contracts (`data-model.md` §4.4 / §7.10), not new schema.

## 5. Relates to

- **[ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)** — the streaming relay, distribution consent, and the Light Table publish model. This ADR **amends its §2.1 object-storage choice** (Supabase Storage → Cloudflare R2) and fixes the pre-signed-URL fetch, the direct-fetch rule, and crypto-shred-as-R2-delete against it. **Every other ADR-0016 decision stands unchanged** — the blind relay, the per-blob-key indirection, the entitlement gate and latent-trial bootstrap, Decisions A and B, and the coverage heatmap.
- **[ADR-0012](0012-capture-eligibility-vs-billing-licence.md) §6** — the open monetization question, deferred to the founders. R2's free egress removes the cost-recovery rationale for usage-metering; this ADR **parks** the pricing decision and points it at that open question rather than resolving it.
- **[docs/business/flow-cost-model.html](../business/flow-cost-model.html)** — the interactive Flow cost model that quantified the storage-vs-egress economics: egress dominates at fan-out, Supabase egress (R1.67/GB) is the market-limiter, and R2 (free egress) is a ~62x swing. The evidence base for this decision.
- **`PROTOCOL.md`** (public [myclick-protocol](https://github.com/carlheinmostert/myclick-protocol) repo) — the future relay-and-distribution section must specify the R2 pre-signed-URL fetch, the direct-fetch rule, and crypto-shred as an R2 object delete. Recorded here as the input to that spec (protocol-spec-first); not edited in this repo.
- **`data-model.md` §4.4 / §7.10** — the streaming relay storage and RPC surface: `StreamBlob.storage_path` becomes an R2 object key, and the `fetch_stream_blob_ciphertext` RPC returns a short-lived pre-signed R2 URL. A reading change on existing entities, not new schema.
- **[ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md) / [ADR-0008](0008-pocket-metadata-per-item-sidecars.md)** — the crypto-shred discipline (discard the wrap to make ciphertext unrecoverable) that the R2 object delete pairs with.
