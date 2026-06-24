# myClick — Data Model and RPC Surface

Status: DRAFT — data model v1, designed 2026-05-28. Companion to the cryptographic protocol (myclick-protocol/PROTOCOL.md) and docs/data-model-diagrams.md.

This document specifies the persistent data model and the data-access RPC surface for myClick. It is the storage-and-access complement to the cryptographic protocol: where the protocol defines how keys are derived, how embeddings are wrapped, and what the server is structurally unable to see, this document defines the tables that hold those ciphertexts, the entities that carry the app's domain (Clicks, accounts, premises, licences), and the enumerated functions through which every read and write passes.

Visual companions live alongside this document. The mermaid source is in [docs/data-model-diagrams.md](data-model-diagrams.md); the interactive rendered viewer is [docs/data-model-diagrams.html](data-model-diagrams.html). Each major section below references the relevant diagram by name rather than reproducing it here.

## Table of Contents

1. [Purpose and relationship to the protocol](#1-purpose-and-relationship-to-the-protocol)
2. [Architecture principle: the Storage Port and the RPC door](#2-architecture-principle-the-storage-port-and-the-rpc-door)
3. [Core entities (D1)](#3-core-entities-d1)
4. [Crypto-artifact storage (D2)](#4-crypto-artifact-storage-d2)
5. [Premises (D2)](#5-premises-d2)
6. [Commercial entities (D3)](#6-commercial-entities-d3)
7. [RPC surface (D4)](#7-rpc-surface-d4)
8. [Access control (D5)](#8-access-control-d5)
9. [On-device persistence: the pocket journal](#9-on-device-persistence-the-pocket-journal)
10. [Open and parked decisions](#10-open-and-parked-decisions)

---

## 1. Purpose and relationship to the protocol

The cryptographic protocol (`myclick-protocol/PROTOCOL.md`) and this document describe two halves of one system. The protocol is the cryptographic core: it specifies the three-layer key hierarchy (PROTOCOL.md §3), how a face becomes an encrypted embedding, how a per-Click group key is distributed and rotated (§6), how revocation is forward-immediate and forward-only (§8), and how keys are escrowed and recovered (§9). It also enumerates exactly what the server can and cannot see (§5). What the protocol deliberately does not specify is *where the ciphertext lives* or *how a client asks for it*. That is this document's job.

The public `myclick-protocol` codebase is a pure cryptographic core. It depends only on an abstract Storage Port — an interface for "hand me this opaque blob by ID" and "store this opaque blob under this ID" — and never on any concrete database, schema, or app-domain concept. Our side of the line implements that port. The adapter that satisfies the Storage Port calls our RPC surface; the RPC surface is the only thing that ever addresses the Postgres tables. So this document is the storage-plus-RPC complement to the protocol: it names the tables the protocol's ciphertext is stored in, names the app-domain entities the protocol never mentions, and catalogs the functions that mediate all of it.

A reader who has the protocol open should treat the two documents as cross-referenced. Where a table here exists to hold a ciphertext defined there, this document points to the protocol section by number. In particular, the crypto-relevant constructs — Account identity, content key, vault key, identity key, group key and GroupKeyVersion, the wraps, Click as a keying scope, and Membership as key possession — are defined canonically in PROTOCOL.md §2 (Canonical model). This document does not re-define them; it gives their concrete storage and adds the app-domain entities the protocol never touches (guardianship, the opt-in approval flow, premises, licences, subscriptions).

## 2. Architecture principle: the Storage Port and the RPC door

There are two independent isolation boundaries in this system, and conflating them is the most common way to get the architecture wrong. Keeping them distinct is the principle this section exists to state.

See the architecture-principle diagram in the companion.

The first boundary is the **Storage Port**. The protocol core depends only on this abstract interface, which is defined in the public protocol repository. The core never knows what database sits beneath it, never constructs a query, and never names one of our functions. Our adapter implements the port and, in implementing it, calls our RPC surface. Critically, the Storage Port traffics *only* in opaque ciphertext and identifiers. It never carries plaintext, and it never carries an app-domain concept — it knows nothing of licences, premises, pricing, or roster approval. Those concepts are ours, served by our own RPCs directly, and are entirely ours to shape without touching the public protocol. The protocol-port functions (RPC family 6, below) are the only ones the adapter calls, and the public protocol never names any of them.

The second boundary is the **RPC door**. All database access — without exception, from both the protocol adapter and the app's own domain code — passes through enumerated `SECURITY DEFINER` RPCs. Tables are never addressed directly by anything: not by the app, not by the adapter, not by an admin console. This is the "no direct DB access" rule from `CLAUDE.md`, enforced at the Postgres level (see [section 8](#8-access-control-d5)).

The word "isolate" in "isolate the crypto core" means *decoupled and pure*, not *secret*. The protocol is open source and developed in the open. The core is isolated in the sense that it has exactly one dependency direction (it depends on the abstract port; nothing about our schema depends back on it), and it is pure in the sense that it handles only opaque material. It is not hidden. The secrecy that matters lives in the keys, which never reach the server, not in the code, which is published.

## 3. Core entities (D1)

The core model has one principal — the `Account` — and builds every relationship from it. There is no "Family" entity; what earlier drafts called the family is simply an account's first Click. The same account can be biometrically enrolled in some Clicks and authenticated-only in others.

**No single "active Click" for the camera.** Recognition has *no* single active Click — it is the **premises-scoped union** of all the photographer's `can_capture` Clicks, computed automatically on-device (§7.5; PROTOCOL.md §7.1/§7.9). The per-account persisted Click id (the device-local stamp) is the **home (family) Click**: the self-enrolment target (a freshly-enrolled person is opted into it) and the first-Click idempotency stamp (§7.4) — **not** the camera's recognition context. The two are separate concerns kept under separate names: enrolment *writes* a person into the family Click; recognition *reads* the union of all `can_capture` Clicks.

See the core entity model (D1) and its three concrete object diagrams in the companion.

### 3.1 The principal entities

| Entity | Role | Key fields |
|--------|------|------------|
| `Account` | The login and principal. One human, one account, always. | `id`; `authProvider` (email magic link in v1; federated providers addable later with no schema change); `authRef` (the provider's reference for this account); `identityPublicKey` (the account's Secure Enclave public key, PROTOCOL.md §3.1); `licenceState` |
| `Person` | An enrolled human (the holder, or a child). | `id`; `displayName` **stored encrypted** (`display_name_ciphertext`, AES-256-GCM sealed under the person's content key — E2EE at rest, the server cannot read it; migration 0020. The legacy `display_name` text column is a non-PII `Person <id-stub>` placeholder during the migration window and is dropped in a later migration); `isSelf` (distinguishes the holder's own face from a dependent's); `ageBand` (drives re-enrolment cadence, PROTOCOL.md §4.5 — computed **on-device**, never server-read) **stored encrypted** (`age_band_ciphertext`, AES-256-GCM sealed under the **same** content key as the name — E2EE at rest; migration 0025. The legacy `age_band` enum column is pinned to `unknown` for rows minted after 0025 and holds the real value only for pre-0025 rows until their owning client backfills; dropped in a later migration) |
| `Guardianship` | The `Account` to `Person` link conferring management rights. | `role` (`primary` or `co`) |
| `Embedding` | A `Person`'s encrypted face template. | See [section 4](#4-crypto-artifact-storage-d2); six per person, composition of the `Person` |
| `Click` | The universal grouping primitive. | `id`; `name` **stored encrypted** (`name_ciphertext`, AES-256-GCM sealed under the Click's group key — E2EE at rest, the server cannot read it; migration 0023. The legacy `name` text column holds the **real** name for rows that predate 0023 (it was never rewritten) and a non-PII `Click <id-stub>` placeholder for rows minted after; **no non-member read returns it** — `peek_invite` / `list_my_people_click_exposure` emit a derived id-stub, and only the member-scoped `list_my_clicks` returns the legacy plaintext, to a MEMBER, for re-sealing (migration 0024). Dropped in a later migration once every live Click is re-encrypted); `category` (`family`, `school`, or `peer`) |
| `Membership` | The `Account` to `Click` link. | `canCapture`; `isAdmin`; `state` |
| `OptIn` | The `Person` to `Click` link — the recognition roster. | `state`; `optedInAt`; `distribute` (post-v1.0 streaming — see [section 4.4](#44-streaming-relay-storage-post-v10)) |

The product-facing name for the opt-in flow is **myClick Pass**; `OptIn` remains the technical term.

`authProvider` is a discriminator rather than a hard binding. v1 ships email magic link only; adding a federated provider later changes the set of allowed `authProvider` values, not the schema, so the door to "Sign in with Apple" or similar stays open without migration.

### 3.2 Guardianship and the co-parent solution

A `Person` is `guardedBy` one or more accounts. Exactly one guardianship is `primary`: that account is the enroller and the holder of the `Person`'s vault key. Any number of others may be `co` guardians.

Co-guardianship is the co-parent solution. Both parents keep their own account, and both can fully manage the child *and* capture photos of the child. It is nearly free cryptographically: co-parents already share a child's embedding through the family Click's group key, so a co-guardian who is a member of the family Click can already recognise the child without owning them. Co-guardianship is therefore mostly an *authorisation* concept layered on top — it grants management rights (re-enrol, opt in, rename), not a separate cryptographic grant. See the co-parent object diagram in the companion.

**Adding a co-guardian is a strict two-sided grant, server-enforced (migration 0030).** A co-guardianship is the most powerful authorisation in the model — it confers the full guardian biometric surface (re-enrol, opt in, set pause, recover the person's vault wrap). It therefore may be created by exactly **two** paths and no other: (a) the enroller's own `primary` guardianship, minted by `create_person` for `auth.uid()` over the person they are creating; and (b) the propose→accept handshake, where an **existing** guardian writes a durable **pending proposal** naming the exact `(person, proposed account, proposer)` triple via `propose_guardian`, and the **named** account — and only that account — turns it into an active `co` guardianship via `accept_guardian`, which consumes the proposal. `accept_guardian` with no matching pending proposal addressed to the caller fails loud and mints nothing. A `person_id` is not a secret (Click members and admins legitimately see it), so the proposal — not knowledge of the id — is the capability. This upholds "admins can't drop people into biometric-processing roles without consent": no account can self-mint guardianship over a child it was never invited to guard. (`handover_person` re-points the single `primary` slot but is gated on the caller already being the current primary; it creates no new authorisation from nothing.)

Two lifecycle events ride on the `primary` distinction:

- **Promotion.** If the primary guardian leaves, a co-guardian is promoted to primary.
- **Age-16 handover.** When a child turns 16 and opens their own account, the primary guardianship re-points: it moves from the parent's account to the child's new account. The parents typically remain family-Click members; the child becomes their own primary guardian. See the faceless-account-and-handover object diagram in the companion.

### 3.3 The opt-in refinement: two joins, not three flags

The founding brief describes a member with three orthogonal attributes (`can_capture`, `is_admin`, `is_biometrically_enrolled`). The refinement locked in this model is that those three attributes split across two different joins, and one of them is not stored at all.

- `canCapture` and `isAdmin` are **account-level**, and live on `Membership` (the `Account` to `Click` join). They describe what an account may do in a Click.
- `is_biometrically_enrolled` is **not a stored flag**. It is *derived*. A `Person` is enrolled in a Click if and only if that person has an approved `OptIn` for it. A Click's recognition roster is exactly the set of persons with an approved `OptIn` (the `Person` to `Click` join).

This separation is what lets the model express the real cases cleanly. See the opt-in refinement object diagram in the companion.

| Case | Membership (`canCapture` / `isAdmin`) | Roster presence | Mechanism |
|------|----------------------------------------|-----------------|-----------|
| A parent who joins a class Click only to opt a child in | `false` / `false` (authenticated-only) | The parent's own face is *not* in the roster; one of their children *is*, another *is not* | Per-child `OptIn` rows; the parent's own face has no `OptIn` |
| A school marketing officer | `true` / `true` | Not in the roster | She captures and governs, but has no `OptIn`, so the on-device matcher never tries to recognise her |
| An opted-in child with no account | n/a (a `Person`, not an `Account`) | In the roster | An approved `OptIn` on the child `Person`, created by a guardian account |

Because enrolment is derived from `OptIn` state, a parent can be a member of a Click with their own face absent from the roster while selectively opting in some children and not others, and a captured-only account (a faceless school mailbox guarding zero persons) sits naturally in the model.

## 4. Crypto-artifact storage (D2)

This section is the storage backing for the protocol's key hierarchy (PROTOCOL.md §3) and group-key mechanics (§6). The constructs themselves — content key, vault key, group key and GroupKeyVersion, ContentKeyWrap, GroupKeyWrap — are defined canonically in PROTOCOL.md §2 (Canonical model); the entities below are their concrete storage. The server stores only ciphertext and wraps; it never holds a usable key (§5.2).

See the key-wrapping concept diagram and the crypto-artifact entity diagram (D2) in the companion.

### 4.1 The wrap chain

The chain is uniform and has one piece of indirection at its centre:

1. A **per-person content key** encrypts all six of that person's templates. The templates are stored once, under this content key.
2. That content key is wrapped twice over: under the owner's **vault key** (for the owner's private access) and under **each Click group key** the person is opted into (for shared recognition within that Click).
3. Each **Click group key** is itself wrapped under **every current member's identity public key**, so only that member's Secure Enclave can unwrap it.

The content-key indirection is uniform: the embedding ciphertext is stored exactly once under its content key, and only the small content key is wrapped multiple times — never the full embedding. This tightens PROTOCOL.md §3, which currently reads as though a child's embedding exists as two full ciphertext copies (one under the vault key, one under each group key). In the storage model there is one embedding ciphertext; the multiplicity is in the cheap content-key wraps. Per-person granularity on the content key is what makes rotation cheap: rotating a Click re-wraps N content keys for N children (a handful of bytes each), not N full embeddings (kilobytes each), per PROTOCOL.md §6.3.

**The content key also seals the person's app-domain PII (names first).** The same per-person content key now seals the person's **display name** (`display_name_ciphertext`, AES-256-GCM) in addition to their templates — "the name is just another thing the content key locks." No new key material is introduced: the name rides the *existing* wrap chain (the vault wrap + each Click group wrap), so exactly the audience that can already recognise the person — their guardians and every member of a Click they are opted into — can read their name, and the server, holding only ciphertext and the wraps, reads neither the face nor the name. The `ContentKeyWrap` mechanics are unchanged: the PII is extra ciphertext under the same key, not a new wrap. (The same content key now also seals the person's **age band** (`age_band_ciphertext`, migration 0025) — one content key locks the face, the name, and the age band, same audience. The **group** key seals the Click's name (`click.name` → `name_ciphertext`, migration 0023). The follow-on PII sweep extends the same pattern to `premises.label` / `premises.polygon` under the **group** key — no new key material anywhere.)

**Re-enrolment keeps the same content key.** When a person's looks change *after* first enrolment — a look added, removed, or re-captured — the new templates are re-sealed under the **same** content key, never a fresh one. The content key is recovered on-device from the person's existing Click group wrap (the owner holds the group key as a member), the new templates are encrypted under it, and the server embeddings are replaced in place: `reenroll_person` clears the stale `Embedding` rows (so a now-shorter set leaves no orphaned higher slots) and `store_embedding` writes the fresh ciphertexts. Because the content key is unchanged, **every existing `ContentKeyWrap` — the vault wrap and each Click group wrap — keeps opening the new ciphertexts untouched**; no wrap is re-written and no rotation is triggered. This is the "one embedding, many locks" invariant applied to a *changed* embedding: only the locked thing is replaced, the locks are reused. The first-enrolment write is fire-once per session; the re-enrolment path is what carries a later look-change to the server roster the camera matches against, so the new look is recognised on the owner's own device and by every other member, not just stored locally.

### 4.2 The entities

| Entity | Holds | Key fields |
|--------|-------|------------|
| `Embedding` | One template's ciphertext (six per person). | `templateIndex` (0..5); `ciphertext`; `modelVersion` (the MobileFaceNet model that produced it) |
| `ContentKeyWrap` | A person's content key wrapped under one key. | `wrappedUnder` (`vaultKey` or `groupKey`); references a `GroupKeyVersion` when `wrappedUnder = groupKey`; `wrappedContentKey` |
| `GroupKeyVersion` | One generation of a Click's group key. | `version` (the optimistic-concurrency guard, PROTOCOL.md §6.5); `createdAt`. Rotation mints a new version; the prior version is then dead. |
| `GroupKeyWrap` | A `GroupKeyVersion` wrapped for one member. | `wrappedGroupKey`; belongs to a `GroupKeyVersion`, received by an `Account` |

A `ContentKeyWrap` whose `wrappedUnder` is `groupKey` references the specific `GroupKeyVersion` it is wrapped under, so a rotation's re-wraps are unambiguously tied to the new version.

### 4.3 What the server never stores

The server stores ciphertext and wraps and nothing else. It never holds a plaintext content key or a plaintext group key (PROTOCOL.md §5.2). The vault key is escrowed in iCloud Keychain — that is, with Apple, never with us (PROTOCOL.md §9) — and the identity private key never leaves the Secure Enclave (PROTOCOL.md §3.1). Both the Secure Enclave and iCloud Keychain are device-and-OS features of the platform; they are independent of how the account logs in (email magic link in v1). An email compromise therefore exposes metadata and membership, but no biometric, because the login path and the cryptographic path do not share a secret.

### 4.4 Streaming relay storage (post-v1.0)

This subsection is the storage backing for **myClick Streaming** ([docs/myclick-streaming.md](myclick-streaming.md), [ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md)), a post-v1.0 feature. It is recorded here so the entities are designed alongside the rest of the model, but it is not part of the v1.0 surface. The cryptography is defined normatively in PROTOCOL.md (the relay-and-distribution section added by ADR-0016); the entities below are its concrete storage. The relay is **blind** by exactly the same construction as the rest of the system: it holds ciphertext blobs and wraps, never a usable key, and never decrypts (PROTOCOL.md §5.2 / [section 4.3](#43-what-the-server-never-stores)).

A streamed photo is the **shared copy** of a captured photo — strangers blurred *and* every sharing-off recognised child blurred, only sharing-on children clear ([myclick-streaming.md §6](myclick-streaming.md), the photo rule). It is sealed under a fresh per-blob content key (AES-256-GCM, PROTOCOL.md §3.3), and that per-blob key is wrapped under the Click's **current** `GroupKeyVersion` — the same ContentKeyWrap-under-group-key indirection embeddings use ([section 4.1](#41-the-wrap-chain)). **Crypto-shred** discards the wrap and deletes the storage object, so the ciphertext becomes unrecoverable while the Click's group key lives on.

#### The distribution flag on `OptIn`

`OptIn` gains a **`distribute boolean NOT NULL` with no database default**. The absence of a default is deliberate and structural: every write must supply `true` or `false`, which enforces "no silent default in either direction" (the mandatory-to-answer distribution consent — [myclick-streaming.md §5](myclick-streaming.md)) at the schema level rather than relying on UI discipline. It is guardian-set and mutable, written by a new `set_distribution` RPC ([section 7.5](#75-family-4--opt-in-and-roster)). The roster ciphertext read (or a sibling) returns the flag so a capturing device knows which recognised children to blur when it builds the shared copy. Recognition consent (an approved `OptIn`) and distribution consent (`distribute`) are two genuinely separate dials on the same join — a child can be recognised-and-clear in the photographer's own copy yet blurred in every shared copy.

#### The streaming entities

| Entity | Holds | Key fields |
|--------|-------|------------|
| `StreamBlob` | One shared-copy ciphertext on the relay (the bytes live in object storage, not the row). **One blob = one Click**: sharing a photo into several Clicks writes several blobs, each sealed under its own Click's key (the deliberate per-Click share model — [ADR-0016 §2.3](adr/0016-streaming-relay-distribution-and-light-table-publish.md)). | `id`; `click_id` (FK); `group_key_version_id` (FK — the version the per-blob key is wrapped under); `uploaded_by` (`Account` FK); `uploaded_at`; `expires_at` (= `uploaded_at` + the Click's stream TTL); `storage_path` (the object-storage key); `wrapped_blob_key` (bytea — the per-blob content key wrapped under the group key; crypto-shred = set null + delete the object); `face_regions_ciphertext` (the subject face bounding boxes, sealed under the group key, for withdrawal re-blur — see below); `shredded_at`. **No `state` column**: a shared photo is deliverable the instant it is published — there is no developing/fixed two-state (collapsed by [ADR-0016 §2.3](adr/0016-streaming-relay-distribution-and-light-table-publish.md)); `shredded_at IS NULL` is the only liveness flag |
| `StreamBlobSubject` | The routing tags: which sharing-on recognised children are present in a blob. | `blob_id` (FK); `person_id` (FK). One row per sharing-on subject; used to route "just-mine" delivery |
| `StreamBlobRead` | The recipient's per-photo **read flag** (`seen`) **and** a durable per-photo **downloaded mark**. One row per `(blob, recipient)` the recipient has looked at or saved. **Local-only** — written and read on the recipient's own device, **never relayed to the server, never a read-receipt and never a download-receipt** to the photographer or anyone else. Powers the Stream's on-device coverage heatmap (the seen-map; [section 9.2](#92-the-seen-map-a-projection-of-per-photo-read-state-post-v10-streaming)) and the durable "Downloaded" glyph in the feed. | `blob_id`; `seen boolean`; `seen_at`; `downloaded boolean`; `downloaded_at`. Durable across relaunch. Persisted in the device's local store, **not a relay table** — it is the only entity in this list that the server never holds. The `downloaded` mark is deliberately **retained past crypto-shred / TTL expiry**: when the stream copy and its `seen` state are purged, the local downloaded mark survives so the feed can still show "you saved this" for a photo that has left the relay |
| `StreamEntitlement` | The source-agnostic, **per-account** receive gate the relay checks at download. | `account_id` (FK); `status` (`active` / `trial` / `lapsed` / `none`); `source` (`own_subscription` / `family_shared` / `trial` / `school_sponsored`); `subscription_id` (FK, nullable — links to the `Subscription` of [section 6](#6-commercial-entities-d3)); `sponsoring_click_id` (FK, nullable — the school Click paying, when `source = school_sponsored`); `trial_started_at` (the **first-authorized-fetch** timestamp — the first delivery the relay actually authorizes, **null until then** — the app-managed window, not StoreKit's intro trial); `trial_expires_at` |

The shared-copy **bytes** live in Supabase Storage (which fronts a CDN), addressed by `storage_path`; the row carries only metadata and the wrap. This mirrors the established "ciphertext blob plus a metadata row, server holds no key" pattern.

The `face_regions_ciphertext` sidecar is the known face bounding boxes for the blob's subjects, sealed under the **group** key (so it joins the group-key-sealed set that rotation re-seals — see [section 7.1](#71-conventions)). It exists so a guardian's device can re-blur a withdrawn child against the *exact* known region without re-running face detection (the withdrawal re-publish flow — [ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md), Decision B).

**`StreamEntitlement` is per-account, and the trial is a latent state that the first authorized delivery starts.** "Trial never started" (`status = none`, `trial_started_at IS NULL`) is itself a **deliverable** state: the download gate (`fetch_stream_blob_ciphertext`, [section 7.10](#710-family-9--streaming-relay-post-v10)) admits a caller who is a member with a matching `receive_scope` AND has any of — an active own subscription, an active family-shared subscription, an active trial, or this latent-trial state. The first fetch that passes the gate through the latent-trial arm **stamps the trial open in the same transaction**: under a row lock (idempotent upsert on `account_id`) it sets `trial_started_at = now()`, `trial_expires_at = now() + 30 days`, flips `status` `none → trial`, and returns the URL. Because the stamp is state-checked (`trial_started_at` non-null never re-bootstraps), the operation is idempotent and never restarts a spent trial. After the window, an expired account with no subscription is `status = lapsed`: the fetch is denied and `list_stream` returns a count only.

**A family-shared subscription outranks a personal trial.** Entitlement resolves **per account**: an Apple Family Sharing seat covering an account resolves that account to `active` with `source = family_shared`, and that **shadows** any concurrent personal trial (so "my trial expired, my partner bought" just works without a re-purchase, and household members run independent staggered trials until any one purchase lands). The relay never models the family as an entity (mirroring [section 6.3](#63-apple-family-sharing)); each covered account simply resolves to active.

**Coverage is an on-device computation, not a stored field.** The Light Table's per-Click band arming is driven by `coverage(C)` — the count of *this* photo's recognised subjects who are sharing-on (an approved `OptIn` with `distribute = true`) in Click C, i.e. the faces that would stay clear in C's published copy. It is computed per-photo **on the device** from roster state the device already holds; the relay is never consulted and there is **no new server field**. An unanswered (and therefore mandatory) distribution consent counts as **not** sharing-on (fail-closed). The single strictly-highest-coverage Click is pre-armed; an exact-equality tie arms nothing (forcing a choice); the armed set is per-photo and never carries to the next photo.

**The published copy's provenance is recomputed at Download, not stored on the blob.** The provenance stamp on a published copy ([ADR-0014](adr/0014-unified-photo-provenance.md)) is written into the JPEG bytes **only when a recipient Downloads** to Apple Photos — never onto the relay ciphertext. On that recipient's Download, the stamp's contributing-Clicks field is replaced with **exactly the single target Click UUID this copy was published to** (not the photographer's full contributing set), and the kept/obscured face counts are recomputed against the *published* copy's face set (so sharing-off children now count as obscured). The mode marker stays `c` / `i`. To a fellow Click member that UUID is no new identifier — it is the relay's `click_id`, their own group-key handle; to an outsider downstream it is a name-free per-Click **correlator** (it can show two files came from the same Click, but resolves to no identity without the group key). The photographer's own Download keeps the existing ADR-0014 behaviour (the full contributing set).

**The destinations a photo can go to are its contributing Clicks plus a My Photos band; both are reached by the one Publish gesture.** A streamed photo's valid Click destinations are the Clicks that supplied its recognition context — the contributing Click UUIDs recorded in its provenance stamp ([ADR-0014](adr/0014-unified-photo-provenance.md)). The Light Table surfaces exactly those Clicks as the **bands** a capture can be **Published** into (the locked outbound verb on the Light Table; the only outbound gesture there is the downward Publish flick into armed bands); a photo can never be Published into a Click it carries no recognition context for (the "publish only to contributing Clicks, never auto-fan" rule). **My Photos** — the band that saves the photo to the device's Apple Photos library — is the one band that is **not** a Click and **not** a relay blob: publishing into it writes the shared copy to Apple Photos ([myclick-streaming.md](myclick-streaming.md)), it does **not** create a `StreamBlob`. There is no separate Download action on the Light Table: saving to Apple Photos there is simply the My Photos band of the same Publish gesture (DOWNLOAD is the verb on the receive side — [section 7.10](#710-family-9--streaming-relay-post-v10)). Only a Publish into a contributing Click writes a `StreamBlob` (one blob per Click, as above), and that blob is **in the recipients' Stream immediately** — publishing is instant and recallable (Retract) for the whole retention window; nothing waits and nothing "graduates" after a delay.

**A zero-Click photo can only reach My Photos.** A solo / Normal-Mode capture, or one where every recognised subject is sharing-off, contributes to **no** Click. Its band rack shows **only** the My Photos band plus an inert "No Click to publish into" placeholder that cannot be armed; it is un-publishable to a Click by construction, and a bare Publish flick on it is a fail-closed no-op (see the gesture-grammar note below).

**The per-photo read flag is the recipient's own, durable, and local.** `StreamBlobRead.seen` is set the first time the recipient brings a photo into view in the Stream (the dwell threshold is a tunable dial — [myclick-streaming.md §18](myclick-streaming.md)) and persists across relaunch. It is **per-photo, per-recipient** — a property of the *photo* in the recipient's possession, not of a position in any list — so when the feed reorders (a new arrival adds a fresh band at the top with **anchor-preserving** insertion that never moves the viewport, a zoom or filter changes layout) each photo's read state travels with it; the seen-map is recomputed from each photo's current position plus its own flag, never a positional region fill. It lives on the recipient's device only: it is **never sent to the relay**, so there is **no read-receipt** — the photographer cannot learn that "X viewed your photo." The relay neither stores nor routes by it.

**Read state carries across a withdrawal re-publish, on-device and with no new server field.** When a guardian's withdrawal re-publishes a corrected (tighter) version of a blob ([ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md), Decision B), the corrected version is **the same photo** to the recipient, so its `seen` state must carry over — a privacy-tightening correction must never re-open a cleared gap or nudge the recipient back at the child. The predecessor blob's identity rides **inside the group-key-sealed payload**, decryptable only on a member device; it is deliberately **not** a server-visible `StreamBlob` lineage column. The recipient's device reads that sealed predecessor id and resolves `seen` across versions locally, delivering the corrected version silently into the same feed slot rather than as a fresh bright band. The relay sees only an unrelated new blob and a shredded old one.

**Retract and Shred are distinct operations.** **Retract** (`retract_stream_blob`, [section 7.10](#710-family-9--streaming-relay-post-v10)) stops serving a published blob and crypto-shreds it at **any point in the retention window**, not just a brief cool-off; it pulls the photo back from every recipient who had not yet **Downloaded** it. A copy a recipient has already Downloaded (written to their Apple Photos) is **forward-only** — beyond reach, the same honest limit as Mode-A revocation. On the Light Table, Retract is the deliberate act of pulling a published copy's glyph back **out** of its band; it is the safe direction (it removes access), distinct from the downward Publish flick that sends — and it carries no two-tap arm-confirm. (The *first* Publish into a given Click still raises the one-time blast-radius confirm.)

**Shred** is a different act: it deletes only the **local pocket copy** of a capture and does **not** recall any published copies. Retract is what recalls a published copy; Shred is local data-loss only. Because the two are separate, shredding the last local copy does not orphan its publishes — the photographer can still Retract them from the Stream's Outbound side, and the Light Table reads whether a photo still has live publishes from that Outbound Stream (no new RPC). Dispatch (Publish) is **non-destructive**: a published photo is not consumed or removed by being published. The only removals on the table are Shred (up = delete the local copy) and a photo aging out of the rolling 24-hour band view (below).

**The Light Table bands show a rolling last-24-hours view of recently-published photos, not a clock on captures.** Each Click band shows a rolling 24-hour preview of the photos **you have published** into that Click — a recent-outbound glance. A photo drops out of that 24-hour band view on the table but **never leaves the recipients' Stream** until its retention TTL ends; the 24 hours is purely the Light-Table display window for recently-published photos. **Un-published captures** are not on this 24-hour clock at all — they sit on the table under the normal pocket leash ([ADR-0006](adr/0006-on-device-encrypted-store-lanes-and-persistence.md)) until you deal with them (deal = Publish down into one or more bands, or Shred up).

**Gesture grammar and fail-loud no-op.** On the Light Table: up = Shred; a downward flick = Publish to the armed bands; sideways = page to another photo (which re-pre-arms from that photo's own coverage, never inheriting the previous photo's armed set); tap-in = loupe. At full pixel-peek zoom a drag **pans**, so the Publish and Shred flicks are suppressed there — Publish via the Action toolbar instead, or zoom out first. A Publish flick with nothing armed (a tie that pre-armed nothing, or a zero-Click photo) **fails loud, never silently**: the photo springs back with a short bounce, one rejection haptic, and a one-line "Pick a stream to publish to" caption (the tied top bands pulse once). Monochrome throughout.

#### `Click` and `Membership` additions

`Click` gains two columns: `streaming_enabled boolean` (whether the Click streams at all) and `stream_ttl_days int` (default 30, range 7-90 — the one window that governs both the relay blob and the parents' in-app gallery, [myclick-streaming.md §8](myclick-streaming.md)). The "Everything" receive-scope governance is **derived from `category`** — symmetric (`family` / `peer`) Clicks let any member choose "Everything"; an asymmetric (`school`) Click restricts it to staff/admins — so there is **no new column** for it, but the rule is documented here and reuses the symmetric/asymmetric distinction the Capturer ACL already draws ([section 6.1](#61-the-entities)).

`Membership` gains `receive_scope` (`off` / `mine` / `all`) per member per Click. Unlike the biometric fields, this is **server-visible plaintext**: the blind relay routes delivery by it (`mine` delivers only blobs whose `StreamBlobSubject` set intersects the caller's guarded persons; `all` delivers every blob in the Click, subject to the Click-shape gate). It reveals a member's receive preference to the server, which is incremental membership metadata on top of the social graph the server already concedes (PROTOCOL.md §5.3).

#### What the relay still cannot see

The relay gates *which* encrypted blob it hands out; it never reads one. The download gate is met when the caller (a) is a member of the Click, (b) holds an active `StreamEntitlement` (own subscription, family-shared subscription, active trial, latent trial, or school-sponsored), and (c) has a `receive_scope` that matches the blob. A shared photo is **deliverable the instant it is published** — there is no developing/cool-off state and no view-only stage (the publish model collapsed both — [ADR-0016 §2.3](adr/0016-streaming-relay-distribution-and-light-table-publish.md)); the photographer's safety margin is **retraction for the whole retention window**, not a held-back delivery. A non-entitled member gets only a **count** of waiting photos, never a teaser image. The one new metadata leak is the subject tags: they tell the server which persons (by id, never by face or name) co-appear in a photo within a Click — incremental co-appearance metadata noted for the DPIA and the v2 metadata-hiding scope (PROTOCOL.md §10).

## 5. Premises (D2)

A premises is a geofence belonging to a Click; a Click has zero, one, or many. Premises gate where a Click's recognition is active.

See the premises diagram (D2) in the companion.

### 5.1 One table, a kind discriminator

A single `Premises` table carries a `kind` discriminator:

- `permanent` — always active for the Click (for example, school grounds).
- `event` — bounded by `startAt` and `endAt`, and auto-deactivates after `endAt` (for example, an away sports day or a camp).

A Click is active when the photographer is inside **any** active polygon — union semantics, with no compound state for overlapping polygons. The polygon is stored as GeoJSON. Point-in-polygon evaluation runs on-device; there is no server-side geo engine (no PostGIS) in v1. Premises are server-visible plaintext in v1; premises-encryption is a v2 item (PROTOCOL.md §5.5).

### 5.2 EventExclusion

`EventExclusion` is the `Person` to `Premises` join that records a per-child opt-out of a *single event premises*. The default is opt-in: a child opted into the Click is, by implicit consent extension, included in the Click's events. An `EventExclusion` row is therefore the exception, recorded only when a guardian opts a specific child out of a specific event. An exclusion has no effect on the Click's permanent premises — it scopes a single event only.

## 6. Commercial entities (D3)

The governing principle is that photographers pay and subjects do not. The commercial model is built so the same mechanic scales from one individual photographer to a 500-pupil school without separate plan tiers.

See the commercial entities diagram (D3) in the companion.

### 6.1 The entities

| Entity | Role | Key fields |
|--------|------|------------|
| `Subscription` | A provider-agnostic billing entitlement owned by one account. | `provider` (`apple_iap`, `web`, or `invoice`); `externalRef`; `paidSeatCount`; `tier`; `renewsAt`; `trialEndsAt` |
| `Licence` | One assignable seat. | `kind` (`free_personal` or `paid`); owned by the buyer; assigned to at most one assignee account (the human who captures) |

A `Licence` of kind `free_personal` is auto-created, one per account, and is valid only for the account's family Click. A `paid` licence is valid for any Click.

**Capture ELIGIBILITY vs capture LICENCE (migration 0026 / [ADR-0012](adr/0012-capture-eligibility-vs-billing-licence.md)).** `Membership.canCapture` reflects capture **eligibility** — *who is allowed to be a capturer in a Click, by the Click's ACL shape* — decoupled from capture **licensing**, the future billing gate. Eligibility follows the symmetric-vs-asymmetric Capturer ACL: a **family** or **peer** (symmetric) Click makes the creator and every admitted member capture-eligible (`canCapture = true`); a **school** (asymmetric) Click makes only the creator/admin eligible at create time, with other staff granted later via the two-sided propose/accept flow. The capture **licence** rule below (`free_personal` is family-only; `paid` is any Click) is the **deferred billing overlay** — a future StoreKit-backed gate on whether an eligible capturer may actually fire the shutter under a non-family Click. It is *not* the gate for eligibility in the beta. The licence machinery (`_licence_applies_to_click`, `apply_capture_licence`, `propose_capture`, `accept_capture`) stays in place untouched and returns as that overlay; it was the original `canCapture` gate (migration 0007) but, because no billing is wired yet, it never granted capture and left recognition dark — the bug ADR-0012 fixes. What the paid tier ultimately gates is an open monetization question deferred to the founders (ADR-0012 §6).

### 6.2 The school flow

The school flow is the model's stress test, and it falls out of the entities directly:

1. The school buys a `Subscription` for N seats.
2. That funds N `paid` `Licence`s, owned by the school account.
3. Each licence is assigned to one staff account (marketing officer, sports coach, contracted event photographer).
4. Each licensed staffer is then granted `canCapture` in the relevant school Clicks.

### 6.3 Apple Family Sharing

Apple Family Sharing is handled at the StoreKit entitlement layer, not modelled as our own entity. A personal paid seat purchased through Apple IAP extends to a household of **up to six** (one organiser plus up to five others) through Apple's standard mechanism; we do not introduce a "family billing" entity to represent that. For streaming receive, each covered account resolves to an `active` `StreamEntitlement` with `source = family_shared`, which outranks (shadows) any personal trial that account may have started ([section 4.4](#44-streaming-relay-storage-post-v10)). Institutional sharing is the opposite: it uses our explicit `Licence` assignment rather than relying on any platform family mechanism.

## 7. RPC surface (D4)

Every read and write goes through a `SECURITY DEFINER` RPC. The functions are organised into eight families (a ninth, the streaming relay, is a designed-but-post-v1.0 addition — [section 7.10](#710-family-9--streaming-relay-post-v10)); tables are never addressed directly. The protocol adapter calls *only* the key-distribution family (family 6), which deals in opaque ciphertext and IDs; the public protocol never names any of these functions. Every other family is app-domain and is ours to shape. (The streaming family adds its own protocol-port functions, marked `[P]`, for the relay's blind ciphertext handling.)

See the RPC surface shape diagram (D4) in the companion.

### 7.1 Conventions

- **Idempotent and state-stamped.** RPCs are designed to be safely re-callable; state transitions are guarded by state stamps rather than exception-driven control flow.
- **Two-sided grants are propose/accept pairs.** Anything that drops a person into a biometric-processing or billing role requires an explicit acceptance. These are marked `[2]` below — one half of a pair.
- **Optimistic concurrency on rotation.** Group-key rotation references the version it intends to replace; a stale version is rejected and retried (PROTOCOL.md §6.5).
- **Rotation re-seals every group-key-sealed field.** Group-key rotation re-wraps member keys + roster content keys under the new version, AND re-seals the group-key-sealed PII — `click.name_ciphertext` (migration 0023) and every active `membership.member_name_ciphertext` (migration 0027) — under the new version as first-class steps of the same flow (migration 0031 `rotate_group_key`). The admin's device gathers the inputs via `fetch_rotation_reseal_inputs`, decrypts each name under the OLD key, and re-seals under the NEW key; the server stores only the ciphertext. Live invites (whose `inviter_name_ciphertext` is bound to the old version) are **revoked** rather than carried over — a fresh invite re-mints under the new key. A future field sealed under the **group** key (e.g. `premises.label` / `premises.polygon` in the follow-on PII sweep) joins this re-seal set when it lands. A field that fails to decrypt under the old key is skipped (fail-closed — a missing value, no leak — never a reason to abort revocation). **Post-v1.0 streaming extends this set** ([ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md), Decision A): rotation must also re-wrap every **unshredded `StreamBlob`'s `wrapped_blob_key`** and re-seal its **`face_regions_ciphertext`** under the new version, **for the remaining members only** (the removed member is excluded, losing access immediately; new members get no pre-join backlog). This keeps a routine membership change from silently emptying remaining parents' pending galleries ([section 4.4](#44-streaming-relay-storage-post-v10)).
- **Audit is server-side.** Every RPC writes its own audit entry as part of its execution. There is no client-callable audit-append RPC.

Notation: `[P]` marks a protocol-port function (opaque ciphertext and IDs only, called by the adapter). `[2]` marks one half of a two-sided propose/accept pair.

### 7.2 Family 1 — Account and identity

| Function | Effect |
|----------|--------|
| `create_account(auth_ref, identity_pubkey)` | Mints an `Account` plus its `free_personal` `Licence` |
| `publish_identity_key(pubkey)` | Registers or replaces the Secure Enclave public key on a new device |
| `close_account()` | Soft-deletes for 30 days, then hard-deletes (PROTOCOL.md §8.5) |
| `export_my_data()` | Returns a JSON right-of-access export |

### 7.3 Family 2 — Person and enrolment

| Function | Effect |
|----------|--------|
| `create_person(id, display_name_ciphertext, is_self, age_band_ciphertext)` | Mints a `Person` (under the **client-supplied `id`**, idempotent on `id`: create-or-resume) plus the caller's `primary` `Guardianship`. BOTH the display name AND the age band are passed as **base64 ciphertext** (sealed under the **same** person's content key, `text` param + `decode(...,'base64')` in-SQL — the established bytea/base64 pattern; migrations 0020 + 0025); the server stores only ciphertext, never a plaintext name or age band |
| `propose_guardian(person_id, proposed_account_id)` `[2]` | An **existing** guardian proposes a co-parent. WRITES a durable **pending** `guardian_proposal` row naming `(person, proposed account, proposer)`. `is_guardian`-gated; idempotent (one live proposal per `(person, proposed account)`; re-propose refreshes). The propose half of a server-enforced two-sided grant (migration 0030) |
| `accept_guardian(person_id)` `[2]` | The **proposed** co-parent accepts. Requires a live `guardian_proposal` whose `proposed_account_id` is the caller; only then mints the `co` `Guardianship` and **consumes** the proposal (state → `accepted`). No matching pending proposal → **raise** (mints nothing). The accept half of the two-sided grant — closes the 0006 self-mint bug (migration 0030) |
| `revoke_guardian_proposal(person_id, proposed_account_id)` `[2]` | An existing guardian withdraws a pending co-parent proposal (state → `revoked`). `is_guardian`-gated; idempotent (migration 0030) |
| `update_person(person_id, display_name_ciphertext?, age_band_ciphertext?)` | Renames and/or re-seals the age band, both client-side (**base64 ciphertext** params; a NULL for either leaves it unchanged). Doubles as the client-driven lazy-migration backfill write for the name + age band (migrations 0020 + 0025) |
| `fetch_my_persons()` | Guardian-scoped read of the caller's own people, returning the name AND the age band as **base64 ciphertext** (`encode(...,'base64')`; the owner decrypts both with the content key recovered from their vault wrap) + per-field `name_needs_backfill` / `age_band_needs_backfill` flags. The legacy plaintext **name** is never returned; the legacy plaintext **age band** (`age_band_legacy`) is returned **only** for an unconverted row and **only** to the guardian-owner (this read is guardianship-gated), to be re-sealed — never to a non-entitled caller (migrations 0020 + 0025) |
| `reenroll_person(person_id)` | Clears the person's stale templates so a changed look-set re-stores into clean slots (new ciphertext via family 6, re-sealed under the **same** content key — §4.1) |
| `handover_person(person_id, new_account_id)` `[2]` | Age-16 primary-guardianship re-point |
| `set_biometric_pause(person_id, reason)` | Co-parent claim pause (v1: support-triggered) |

**The client owns the person id; the enrolment write is idempotent and resumable.** The enrolment backend write is a non-atomic sequence of RPCs (`create_person` → `store_embedding` × N → `put_content_key_wraps` → `fetch_my_group_key_wraps` → `put_content_key_wraps` → `opt_in_person` → `approve_optin`). To make that sequence safe to retry, the **client generates the person UUID** (it already holds the local `EnrolledPerson.id`) and passes it to `create_person`, which is **idempotent on that id**: if the id does not exist it creates the person and the caller's primary guardianship; if it exists and the caller is a guardian it is a no-op returning the same id (the resume path); if it exists and the caller is *not* a guardian it is rejected (no id hijack). Because every downstream step is already idempotent on the person id (`store_embedding` upserts on `(person_id, template_index)`; `put_content_key_wraps` upserts; `opt_in_person`/`approve_optin` are idempotent), making `create_person` idempotent makes the **whole write resumable**: a retry finishes the *same* person, never a duplicate, and there is no client↔server id reconciliation because the local id *is* the server id. This is recorded in [ADR-0010](adr/0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md). A scheduled cleanup sweep of persons with no approved opt-in older than a few minutes (abandoned/failed enrolments) lands with the read-RPC work ([#320](https://github.com/carlheinmostert/myClick/issues/320)); it is hygiene, not safety, because a half-written person is already invisible to recognition (see §7.5).

### 7.4 Family 3 — Click and membership

| Function | Effect |
|----------|--------|
| `create_click(name_ciphertext, category)` | Mints a `Click`, the creator's admin `Membership` (with `can_capture = true` — the creator is capture-**eligible** under their own Click by its ACL, all categories; migration 0026 / ADR-0012), and the first `GroupKeyVersion`. The name is passed as **base64 ciphertext** (sealed under the Click's group key, `text` param + `decode(...,'base64')` in-SQL; migration 0023); the server stores only ciphertext, never a plaintext Click name |
| `list_my_clicks()` | Lists the caller's Clicks (active + pending memberships) with role + member count. The membership read the recognition union filters by `can_capture` + `active`. The server-side replacement for the device-local home-Click stamp. The Click name is returned as **base64 ciphertext** (sealed under the group key, decrypted client-side by a member) + a `name_needs_backfill` flag (migration 0023). This read is **member-scoped**, so for a legacy Click that needs backfill it also returns `name_plaintext_for_backfill` — the legacy plaintext name, MEMBER-ONLY — which the client re-seals under the held group key and writes via `update_click` (migration 0024), so a legacy Click isn't nameless forever for its members (Click names have no local store, unlike person names) |
| `update_click(click_id, name_ciphertext?, category?)` | Updates Click settings; renames re-seal the name client-side under the group key (**base64 ciphertext** param). Doubles as the client-driven lazy-migration backfill write (migration 0023) |
| `create_invite(click_id, expiry)` | Returns an invite token |
| `peek_invite(invite_token)` | Previews an invite before joining (a valid live token is the authorisation; not member-gated). Returns the Click id, category, and member count — and a **derived, non-PII `Click <id-stub>` placeholder** for the name (computed in-SQL from the already-visible id), **never** the plaintext `click.name` and **never** the ciphertext (useless without the group key). The previewer is not a member and not entitled to the real name; it resolves only after joining + admission (migration 0024 closes a legacy-plaintext leak here) |
| `join_click(invite_token)` | Creates a `Membership` (pending if approval is on) |
| `propose_capture(click_id, account_id, licence_offer?)` `[2]` | Proposes the photographer role (the billing moment) — part of the **deferred billing-licence overlay** (§6.1 / ADR-0012), not the gate for capture eligibility in the beta. Used to grant capture to selected staff in an asymmetric **school** Click (the only category where admitted members are not capture-eligible by default) |
| `accept_capture(click_id)` `[2]` | The member accepts the photographer role; **enforces the deferred capture-licence rule** (§6.1: `free_personal` is family-only, `paid` is any Click). This is the future StoreKit billing overlay, NOT how capture **eligibility** is granted in the beta (eligibility follows the ACL at `create_click` / admission; ADR-0012). Left in place untouched |
| `set_admin(click_id, account_id, is_admin)` | Grants or revokes governance rights |
| `leave_click(click_id)` | Caller leaves (membership `'left'`). The leaver **cannot** rotate (minting + distributing the new key is an admin act, and they hold the key they're abandoning), so it raises `click.needs_rotation` — a durable stamp the next admin action completes. Forward-only honesty: until an admin rotates, the leaver still holds the current version (migration 0031) |
| `remove_member(click_id, account_id)` | Admin removes a member (membership `'removed'`). The admin's device then **rotates immediately** (`rotate_group_key` with `removed_account_id`) — flip first, rotate second — so revocation is forward-immediate (migration 0007 + 0031) |
| `archive_click(click_id)` | Archives a Click |
| `delete_click(click_id)` | Deletes a Click |

### 7.5 Family 4 — Opt-in and roster

| Function | Effect |
|----------|--------|
| `opt_in_person(click_id, person_id, consent_ref)` `[2]` | A guardian opts a child in (pending); the guardian's device writes the per-person content-key wrap under the Click group key. `consent_ref` is free-text PII **not yet storable encrypted**, so the RPC **rejects any non-null `consent_ref`** until the encrypted-consent-record slice ships; every caller passes NULL today (migration 0025) |
| `approve_optin(optin_id)` `[2]` | Admin approves — a pure state-flip (pending → approved) that makes the already-wrapped child visible in the roster; performs no crypto (ADR-0011) |
| `reject_optin(optin_id, reason)` | Admin rejects |
| `opt_out_person(click_id, person_id)` | Triggers rotation plus wrap removal |
| `set_distribution(person_id, click_id, distribute)` | **Post-v1.0 streaming.** A guardian sets the per-child, per-Click distribution consent (`optin.distribute`). `is_guardian`-gated. Writes a non-null boolean — there is no schema default, so the mandatory-to-answer consent is enforced structurally ([section 4.4](#44-streaming-relay-storage-post-v10); [ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md)). Mutable: a guardian can change the answer later, which triggers the withdrawal re-publish flow for in-flight blobs (below) when it flips to `false`. Flipping it back to `true` is **forward-only** — a pure consent-state write that does **not** reach back to un-blur in-flight copies; future Publishes build the child clear, with no re-publish and no new RPC ([ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md) §2.6) |
| `event_exclude_person(premises_id, person_id)` | Per-child event opt-out |
| `list_my_people_click_exposure()` | Maps the caller's guarded people to the real (non-family) Clicks they're opted into (state pending/approved), with the caller's admin role per Click. Guardianship-gated; family Clicks excluded. The person name is returned as **base64 ciphertext** (decrypted client-side) + a `name_needs_backfill` flag (migration 0020); the Click name is returned as **base64 ciphertext** + a `click_name_needs_backfill` flag, decryptable client-side **only by a member**, plus a **derived, non-PII `Click <id-stub>` placeholder** fallback (migration 0024 — never the plaintext `click.name`; the caller guards a person opted into the Click but may not be a member of it). Drives the person-card and Click-row exposure pills |

**The camera roster is the client-side union, by design.** There is no server-side "give me my recognition roster" RPC — the server must never compute the union (it cannot decrypt anyway). The camera roster is composed *on-device* from existing reads: `list_my_clicks` (filter to `can_capture` + `active`) + `list_my_premises` (scope each by location, on-device) + per-applicable-Click `fetch_my_group_key_wraps` + `fetch_roster_ciphertext` (§7.7), then decrypt-and-merge de-duplicated by person id. Recognition is the **premises-scoped union of the photographer's `can_capture` Clicks**, computed automatically (PROTOCOL.md §7.1/§7.9) — there is no single "active Click" the camera reads.

**A premises read failure fails CLOSED — and is its own distinct state.** If `list_my_premises` *fails* (transport fault), the client cannot prove where any Click applies, and crucially **cannot distinguish a Click that genuinely has no premises (unrestricted, always-on) from one whose premises simply failed to load**. The only safe rule is therefore to treat **no** entitled Click as applicable — decrypt nothing, recognise nobody, obscure everyone — and surface a distinct, loud `premisesUnavailable` state ("Can't check your places right now — everyone's blurred to be safe"), separate from the honest `outOfPremises` ("you're not at a Click's place"). This re-applies automatically on the next successful premises read. The fail-open trap this guards against: collapsing the failed read to an empty premises map would make a school Click (real polygon) look premises-less ⇒ unrestricted ⇒ applicable **everywhere**, leaking its roster wherever the read failed. The client must thread the read-failure signal explicitly, not model it as "no premises."

**The content-key wrap is written by the guardian at opt-in, not by the admin at approval.** The per-person `.group` content-key wrap is written by the **guardian's device** at opt-in time: the guardian holds the person's content key and, as an admitted member, holds the Click's group key, so theirs is the only device that can produce the wrap. In the **family-Click case** (guardian *is* the Click's admin) the same account opts the child in, writes the wrap, and auto-approves inline — the `EnrolmentBackendWriter` path of [ADR-0010](adr/0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md). In the **cross-Click case** (guardian ≠ admin, per [ADR-0011](adr/0011-click-membership-key-distribution-rides-on-admin-admission.md)) the guardian opts in (`pending`) **and** writes the wrap, and a *separate* admin then calls `approve_optin` — a pure state-flip (pending → approved) that makes the already-wrapped child visible in the roster and itself performs no crypto. Either way the wrap exists before approval; `approve_optin` never produces it.

**The roster is gated on the *approved* opt-in — which is the partial-write safety property.** `fetch_roster_ciphertext` (§7.7) returns only persons whose opt-in `state = 'approved'` and inner-joins the group content-key wrap, so a pending *or* wrapless child is never exposed. The make-live opt-in (`opt_in_person` then `approve_optin`) is the **last** step of the enrolment write (§7.3). So a person whose write failed before those steps has no approved opt-in and is **invisible to recognition** — the camera never sees a half-written person, and it cannot cause a wrong match or a leak. This is the same gate as the school consent flow: *pending means not in the roster*, whether the pending state is because an admin has not yet approved or because the write did not finish. The blast radius of a partial enrolment write is therefore junk rows and (absent idempotency) duplicates — never unsafe recognition. See [ADR-0010](adr/0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md).

### 7.6 Family 5 — Premises

| Function | Effect |
|----------|--------|
| `add_premises(click_id, label, polygon)` | Adds a permanent premises |
| `add_event_premises(click_id, label, polygon, start_at, end_at, notify_copy)` | Adds an event premises; fires parent notifications |
| `extend_event(premises_id, new_end_at)` | Extends an event window; re-notifies |
| `update_premises(...)` | Updates a premises; re-notifies |
| `delete_premises(premises_id)` | Deletes a premises |
| `list_my_premises()` (migration 0021) | Returns every premises (`id, click_id, kind, label, polygon, start_at, end_at`) of the caller's Clicks (active + pending memberships), as **plaintext** GeoJSON polygons (v1; premises-encryption is v2, §5.1 / PROTOCOL.md §5.5). The missing **read** that lets the client evaluate the premises-scoped recognition union on-device. It does **not** filter by `can_capture` server-side — the client lists memberships (`list_my_clicks`) and filters by `can_capture`, then runs point-in-polygon + the event-window gate locally. The device location **never** reaches the server (PROTOCOL.md §7.9): the server hands out the polygons and learns nothing about where the device is |

Point-in-polygon evaluation runs **on-device** (§5.1); there is no server-side geo engine. An `event` premises returns regardless of its window — "is *now* inside `[start_at, end_at]`" is the device's call, like every other geo decision.

### 7.7 Family 6 — Key distribution `[P]`

Opaque ciphertext and IDs only. This is the only family the protocol adapter calls.

| Function | Effect |
|----------|--------|
| `store_embedding(person_id, template_index, ciphertext, model_version)` `[P]` | Stores one encrypted template |
| `put_content_key_wraps(person_id, wraps[])` `[P]` | Stores content-key wraps (vault and/or group) |
| `distribute_group_key(click_id, version, member_wraps[])` `[P]` | Distributes a group-key version on admit |
| `rotate_group_key(click_id, expected_version, new_version, member_wraps[], rewrapped_content_keys[], name_reseals, removed_account_id?)` `[P]` | Rotates on member removal/leave with optimistic concurrency on `expected_version` (PROTOCOL.md §6.5): mints v+1, installs the new-key wraps for REMAINING members only, re-wraps roster content keys, **re-seals the group-key-sealed PII** (Click name + member names) under v+1, **revokes live invites**, and **deletes the removed member's wraps**. Atomic; is_admin-gated (migration 0031). **Post-v1.0 streaming extends the re-seal set** ([ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md), Decision A): the call also accepts re-wrapped `wrapped_blob_key`s + re-sealed `face_regions_ciphertext` for every unshredded `StreamBlob`, installed for remaining members only, so the streamed-photo backlog survives a membership change for the people who stay |
| `fetch_rotation_reseal_inputs(click_id)` `[P]` | The admin device's pre-rotation read: the Click name ciphertext + each active member's `account_id`, identity public key, and member-name ciphertext/version (opaque base64), so the admin re-seals every group-key-sealed name under the new version. is_admin-gated (migration 0031) |
| `fetch_my_group_key_wraps(click_id)` `[P]` | Returns the wraps for the calling member |
| `fetch_roster_ciphertext(click_id)` `[P]` | Returns roster ciphertext for on-device recognition (PROTOCOL.md §7.3) |
| `fetch_account_pubkey(account_id)` `[P]` | Returns a public key, to wrap a group key for a new member |

### 7.8 Family 7 — Licences and billing

| Function | Effect |
|----------|--------|
| `sync_subscription(provider, external_ref, seats, tier, renews_at, trial_ends_at)` | Provider-agnostic reconcile from StoreKit, web, or invoice |
| `assign_licence(licence_id, assignee_account_id)` | Assigns a seat (usually bundled into `propose_capture`'s offer) |
| `accept_licence(licence_id)` `[2]` | Accepts an assigned seat (bundled with `accept_capture`) |
| `revoke_licence(licence_id)` | Revokes a seat |
| `transfer_licence(licence_id, new_assignee)` | Re-assigns a seat |

### 7.9 Family 8 — Approvals and audit

| Function | Effect |
|----------|--------|
| `get_pending_approvals(click_id)` | Lists pending opt-ins (is_admin-gated). The child's display name is returned as **base64 ciphertext** + the `.group` content-key wrap + its `group_key_version_id`, so the admin (a Click member, holding the group key) recovers the content key and decrypts the name on-device (migration 0022); outlier flags are on-device. |
| `list_click_recognised_people(click_id)` | Lists a Click's **approved recognised people** — the opted-in **persons** (distinct from members/accounts), for the member-facing "Recognised people" list (Clicks UX wave-2 #6, migration 0028). **is_member-gated** (any member may see who is recognised — the roster is shared by construction, mirroring `fetch_roster_ciphertext`'s gate). One row per person; the display name is returned as **base64 ciphertext** + the `.group` content-key wrap + its `group_key_version_id`, so a member recovers the content key and decrypts the name on-device — the server returns no readable name. The same wrap-carrying shape as `get_pending_approvals`, for the approved roster rather than the pending queue. |
| `bulk_approve(optin_ids[])` | Approves many opt-ins |
| `bulk_reject(optin_ids[], reason)` | Rejects many opt-ins |
| `fetch_audit_log(click_id, filters)` | Returns the activity feed |
| ~~`export_click_consent_csv(click_id)`~~ | **Removed (migration 0032).** It assembled a consent CSV server-side from the now-placeholder `display_name` and the door-closed `consent_ref` — the last server-side plaintext-PII read — and had no live consumer. A correct consent export is **client-assembled** from decrypted name ciphertext + consent metadata, part of the deferred encrypted-consent-record slice ([§9.5](#95-e2ee-at-rest-pii--names-first-migration-0020)). |

### 7.10 Family 9 — Streaming relay (post-v1.0)

The streaming relay's RPC surface. It is designed here alongside the rest but is **not part of the v1.0 surface** — it lands with myClick Streaming ([docs/myclick-streaming.md](myclick-streaming.md), [ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md)). The ciphertext-handling functions are protocol-port `[P]` (opaque blobs and IDs only, called by the adapter); the rest are app-domain gates the blind relay enforces. The relay holds no key and never decrypts (PROTOCOL.md §5.2 / [section 4.4](#44-streaming-relay-storage-post-v10)).

| Function | Effect |
|----------|--------|
| `publish_stream_blob(click_id, group_key_version, storage_path, wrapped_blob_key, face_regions_ciphertext, subject_person_ids[])` `[P]` | The photographer's device publishes a shared-copy blob: writes the `StreamBlob` metadata row (computing `expires_at` from the Click's `stream_ttl_days`), the `StreamBlobSubject` routing tags, and seals the per-blob key under the current `GroupKeyVersion`. The bytes are uploaded to object storage out of band. `is_member` + `can_capture`-gated. The blob is **deliverable immediately** — no developing/fixed state. One call publishes into **one** Click; sharing a photo into several Clicks is several calls, one blob per Click ([ADR-0016 §2.3](adr/0016-streaming-relay-distribution-and-light-table-publish.md)) |
| `set_receive_scope(click_id, scope)` | A member sets their per-Click `membership.receive_scope` (`off` / `mine` / `all`). `is_member`-gated; `all` is rejected for an ordinary (non-staff) member of an asymmetric **school** Click (the Click-shape gate derived from `category`, [section 4.4](#44-streaming-relay-storage-post-v10)). Server-visible — the relay routes by it |
| `set_distribution(person_id, click_id, distribute)` | A guardian sets the per-child distribution consent. Listed in Family 4 ([section 7.5](#75-family-4--opt-in-and-roster)) since it lives on `OptIn`; repeated here as the consent input the relay's routing respects |
| `list_stream(click_id, cursor)` | The recipient's paged read. Returns **deliverable blob references** — gated by entitlement (an active or latent-trial `StreamEntitlement`) AND `receive_scope` — or, for a member who is currently non-entitled (lapsed), only a **count** of waiting photos, never a teaser. The count is the **per-caller deliverable count, computed after the `receive_scope` filter and the sharing-off blur** — the honest "photos that would actually reach you" number, **never** the Click's gross blob total; a `receive_scope = off` member sees `0` (no pill). Server-blind: it returns references and counts, never plaintext. `is_member`-gated |
| `fetch_stream_blob_ciphertext(blob_id)` `[P]` | The gated ciphertext download **and the first-delivery trial bootstrap**. Returns the blob ciphertext (a CDN URL to the object) iff the caller is a Click member, the `receive_scope` matches the blob's subjects, AND the caller passes the entitlement gate: an active own subscription, an active family-shared subscription, an active trial, OR the **latent-trial** state (`status = none` and `trial_started_at IS NULL`). This **is** the first-delivery trigger — the first fetch the relay authorizes to actually show a photo, not a list glance and not a client-side decrypt/render (the blind relay cannot observe those). When the caller passes through the latent-trial arm, the **same `SECURITY DEFINER` transaction**, under a row lock (idempotent upsert on `account_id`), stamps `trial_started_at = now()`, `trial_expires_at = now() + 30 days`, flips `status` `none → trial`, and returns the URL; a non-null `trial_started_at` never re-bootstraps (state-stamped, idempotent). An expired account with no subscription is `lapsed` and the fetch is **denied**. The withdrawing guardian's own device may fetch its own child's blobs **regardless of entitlement** (a privacy operation, not a convenience receive — see the withdrawal flow). The server hands over ciphertext; it cannot read it |
| `retract_stream_blob(blob_id)` `[P]` | **Retraction** (the Light Table or Stream-Outbound Retract): stops serving the blob and crypto-shreds it (null the wrap + delete the object). This is the **only** operation that recalls a published copy — **Shred** is a separate, local-only act that deletes the device's pocket copy and does **not** call this RPC ([section 4.4](#44-streaming-relay-storage-post-v10)). Available for the **whole retention window**, not just a cool-off — it pulls the photo back from every recipient who had not Downloaded it; already-Downloaded copies are forward-only ([ADR-0016 §2.3](adr/0016-streaming-relay-distribution-and-light-table-publish.md)). `uploaded_by`-gated |
| `withdraw_distribution_stop_serving(person_id, click_id)` | The first half of the withdrawal flow: the relay immediately **stops serving** every in-flight (unshredded) blob the child is a subject of. Pairs with `republish_stream_blob`. `is_guardian`-gated ([ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md), Decision B) |
| `republish_stream_blob(old_blob_id, storage_path, wrapped_blob_key, face_regions_ciphertext, subject_person_ids[])` `[P]` | The second half: the withdrawing guardian's device, having re-blurred its own child against the known face region, uploads the corrected blob as a **new version** and this RPC crypto-shreds the old one. The relay re-edits no pixels — a device does. `is_guardian`-gated |
| `sync_stream_subscription(provider, external_ref, tier, renews_at, trial_ends_at)` | StoreKit reconcile for the parent receive subscription. **Reuses the `Subscription` table** of [section 6](#6-commercial-entities-d3) with a streaming `tier` and writes/updates the member's `StreamEntitlement` (`source = own_subscription`). The app-managed 30-day trial window (`trial_started_at` set on first delivery) is distinct from any StoreKit intro trial and is *not* set here |

The crypto-shred at the retention window (`expires_at`) is a relay-side scheduled job, not a client RPC: it discards each expired blob's `wrapped_blob_key` and deletes the object, so the photo vanishes from the relay and from any gallery that had not Downloaded it. Already-Downloaded copies survive, forward-only.

There is **no read-state RPC**. A recipient's per-photo `seen` flag ([section 4.4](#44-streaming-relay-storage-post-v10), `StreamBlobRead`) is set and read entirely on the recipient's own device and is never relayed — so it is **not a read-receipt**, and the relay neither stores it nor routes by it. The seen-map that drives the Stream's coverage heatmap is a purely local projection of these flags ([section 9.2](#92-the-seen-map-a-projection-of-per-photo-read-state-post-v10-streaming)).

## 8. Access control (D5)

`SECURITY DEFINER` functions run privileged and bypass row-level security, so the access-control model places one authorisation predicate inside each RPC, checked before the function acts.

See the access control diagram (D5) in the companion.

### 8.1 Deny-all tables, EXECUTE-only clients

The tables are RLS deny-all to clients. Clients are granted `EXECUTE` on the functions and nothing else — no table access of any kind. The "no direct DB access" rule from `CLAUDE.md` is therefore enforced at the Postgres level, as defence in depth: even if application logic were bypassed, a client has no privilege to read or write a row directly. Authorisation lives in the function bodies, and the database refuses everything else.

### 8.2 The predicate vocabulary

The predicate set is small and explicit:

- `is_self`
- `is_guardian(person)` — primary or co-guardian
- `is_member(click)`
- `is_admin(click)`
- `is_licence_owner` / `is_assignee`

The mapping from predicate to the operations it gates:

| Predicate | Gates |
|-----------|-------|
| `is_self` | Account create / close / export |
| `is_guardian(person)` | Enrol, re-enrol, store embedding, opt-in, handover |
| `is_member(click)` | Fetch roster ciphertext, fetch my group-key wraps |
| `is_admin(click)` | Invite, set admin, remove member, premises, approve/reject, rotate and distribute keys |
| `is_licence_owner` / `is_assignee` | Owner: assign / revoke / transfer. Assignee: accept |

### 8.3 Two key properties

**(1) Ciphertext fetch is membership-gated; secrecy beyond that is crypto-gated, not access-gated.** A member can fetch their Click's roster ciphertext, but can only unwrap what is wrapped for them. This is the conceded authorised-member boundary (PROTOCOL.md §1.2): within a Click, members necessarily share the embeddings of opted-in children, because a photographer's device must hold those plaintext embeddings to match at all. We do not hide a Click's roster from its own members; the protection is consent plus the non-reversibility of an embedding, not access secrecy.

**(2) Opt-in is gated by `is_guardian`.** The biometric self-protection rule — you can only opt in a face you guard — is enforced as code. `opt_in_person` checks `is_guardian(person)` before it acts, so no account can opt in a child it does not guard.

**(3) Name (and age-band) reads return ciphertext; secrecy is crypto-gated, exactly like the biometric.** The name-returning reads (`fetch_my_persons`, the exposure read `list_my_people_click_exposure`, and any roster-carried name) return the display name as **base64 ciphertext**, never plaintext (migration 0020); `fetch_my_persons` likewise returns the **age band** as base64 ciphertext (migration 0025). Entitlement to *decrypt* a name is identical to entitlement to recognise the person — possession of the person's content key — so the boundary is the same as the embedding's: access-gated to membership/guardianship, secrecy-gated by the key. An unentitled caller does not receive the row in the first place; an entitled caller who cannot decrypt a particular name **fails closed** (the name is simply not shown — no plaintext fallback, no placeholder that leaks existence).

### 8.4 Auth in v1

v1 authentication is Supabase email magic link only. There are no federated logins, so App Store Review Guideline 4.8 (which compels offering Sign in with Apple alongside other social logins) does not apply. Inside an RPC, `auth.uid()` resolves to `account_id`.

The login path is separate from the platform cryptography. Login is email; the crypto is the Secure Enclave plus iCloud Keychain (PROTOCOL.md §3, §9). The two share no secret. An email compromise therefore exposes metadata and membership — the social and institutional graph the server already concedes it can see (PROTOCOL.md §5.3) — but never a biometric, because the keys that decrypt embeddings are not reachable through the login.

## 9. On-device persistence: the pocket journal

Everything above lives on the server. One persistent store lives only on the device: the encrypted pocket journal, the record of captures sitting in the pocket awaiting Light Table review. Its encryption posture and lifecycle are governed elsewhere (ADR-0005 and the protocol's capture-posture section); this section documents only app-domain fields that ride inside it.

### 9.1 `displayOrder` (2026-06-10, issue #153)

Each pocket item carries a `displayOrder`: a sortable `Double` in createdAt-timestamp space. It is assigned at capture as append-at-end (the new item lands after every existing key), and rewritten when a take-back splices a frame back into the strip — the splice writes the midpoint between the two neighbours' keys. The effect is that the strip order a user curates on the Light Table is the order the strip reopens in after an app relaunch.

`displayOrder` is privacy-inert review-UX metadata. It is stored inside the encrypted pocket journal alongside the item it orders; it carries no biometric material, changes no key, lane, or capture state, and nothing about it is server-visible. That is why this field is documented here and PROTOCOL.md is unchanged: the protocol's section-2 canonical-model boundary scopes it to cryptographic constructs and server-visible data flows, and `displayOrder` crosses neither line.

### 9.2 The seen-map: a projection of per-photo read-state (post-v1.0 streaming)

myClick Streaming's stream-browsing model (the coverage heatmap on the Stream's timeline spine — [myclick-streaming.md §15](myclick-streaming.md), [ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md)) keeps a per-photo **read flag**: `seen` is set the first time a streamed photo is brought into view in the feed. This is the device's local mirror of the `StreamBlobRead` entity ([section 4.4](#44-streaming-relay-storage-post-v10)) — **per-photo, per-recipient, durable, and local to the recipient**.

The "seen-map" is **not a record in its own right**: it is a **projection** of these per-photo read flags. "Read" is a property of the **photo**, never of a position or region on the bar. The heatmap (bright/hot = not-yet-seen, dim/cool = seen) is recomputed from each photo's *current* position in the feed plus its own `seen` flag. So when photos move — a new arrival inserts at the top with **anchor-preserving** insertion (the viewport never jumps), a pinch changes the zoom level, a filter narrows the set — each photo's read state **travels with it**, and the bar re-derives; nothing is a positional fill that would smear when the layout changes. New arrivals add fresh bright bands at the top; as the recipient brings photos into view they are marked `seen` (when a photo is ≥50% in the viewport for a continuous dwell of ~400 ms, or immediately on opening the single-photo loupe — both tunable dials, [myclick-streaming.md §18](myclick-streaming.md)) and the bar cools in behind them. This drives the "you're all caught up" closure state, computed over the currently *visible* set (so unseen photos hidden under an off pill or the other Outbound/Inbound side surface as an honest "all caught up here — N more under hidden Clicks", never a false zero).

**`seen` carries across a withdrawal re-publish, on-device.** When a corrected (tightened) version of a blob is re-published, it is the *same photo* to the recipient. The device resolves the predecessor's identity from **inside the group-key-sealed payload** ([section 4.4](#44-streaming-relay-storage-post-v10)) — there is no server-visible lineage column — and carries the `seen` flag forward, delivering the corrected version silently into the same feed slot rather than re-opening a cleared gap with a fresh bright band.

**On crypto-shred / TTL expiry, the `seen` row is purged but the local "downloaded" mark survives.** When a blob is retracted or ages out, the recipient's device purges its `StreamBlobRead.seen` state along with the gone photo — but the durable `downloaded` mark ([section 4.4](#44-streaming-relay-storage-post-v10)) is **retained** in the local store, so the feed can still show the on-device "Downloaded" glyph for a photo the recipient saved before it left the relay. The downloaded mark is local-only and is **never** a server signal or a receipt back to the photographer.

**The Outbound spine measures time-to-expiry, not seen.** On the Outbound side every photo is trivially "seen" (you published it), so its timeline-spine brightness is redefined as **time-to-expiry** — bright = soonest to its relay TTL — and is labelled honestly ("soonest to expire"). It reuses the same monochrome scrubber as the Inbound seen-map; only the quantity it projects differs.

It is **on-device only**, in the same privacy class as `displayOrder` above: local review-UX state that is **never sent to the server** and is **never a read-receipt** to the photographer or anyone else. The flag is the recipient's private projection of their own attention; "X viewed your photo" is forbidden by design — it is the surveillance dark pattern myClick defines itself against. Like `displayOrder`, it is documented here and **not** in PROTOCOL.md, because it is neither a cryptographic construct nor a server-visible data flow. (The complementary guardrail — gamify closure, never engagement; no streaks, no daily nudges — is a product rule recorded in the streaming doc and ADR-0016, not a storage concern.)

## 10. Open and parked decisions

These are the edges of what is designed, recorded so an auditor sees them.

### 10.1 Protocol touch-ups to fold into PROTOCOL.md

- **§3 — content-key indirection is uniform.** The text reads as though a child's embedding exists as two full ciphertext copies. The storage model stores one embedding ciphertext plus small content-key wraps (see [section 4.1](#41-the-wrap-chain)). §3 should be tightened to match.
- **§1.2 — name the lock-screen-camera surface.** The conceded surfaces should explicitly name the lock-screen camera flow (described in PROTOCOL.md §7.5).
- **§5.5 — clarify the per-person figure.** The roughly 12 KB per person is the *plaintext* size of the six-template set; ciphertext is modestly larger. The text should say so.

### 10.2 Billing channels (business and Apple-policy decision, pending)

The likely shape is hybrid: individuals via Apple IAP, schools via web or invoice. This is a business and Apple-policy decision, not an engineering one, and it is not yet locked. The data model is already provider-agnostic (`Subscription.provider`), so the model is not blocked on this decision.

### 10.3 Auth doc updates pending

v1 is email magic link only. Several documents still describe a different posture and should be updated to email-primary: the founding brief, the UX spec (§3.1 currently reads "Sign in with Apple (or email fallback)"), and `CLAUDE.md`.

### 10.3a Streaming pre-code gate (owed before any streaming RPC is built)

The streaming entities and RPCs above are designed, not yet cleared to build. Two classes of open decision gate the code, tracked in full in [myclick-streaming.md §18](myclick-streaming.md) and owed in PROTOCOL.md first (protocol-spec-first):

- **Relay-and-distribution cryptography (PROTOCOL.md, owed).** Per-blob atomicity/ordering (compare-and-set); who re-seals on group-key rotation and the orphaned-publisher case; the honest bound of forward-immediate revocation under cached group keys; the concurrency of withdrawal / rotation / expiry races; school-scale re-seal bounds; and one-Publish-to-many-Clicks atomicity/idempotency. The §7.1 rotation re-seal note and the §7.10 publish/retract/withdraw RPCs are the data-model touch points these resolve.
- **Two consent-correctness blockers.** (1) **Cross-photographer withdrawal authorization** — does a guardian's `withdraw_distribution_stop_serving` reach *other* photographers' blobs of their child, and by what authorization rule. (2) **Distribution-consent freshness at Publish** — a re-read rule so a stale local cache cannot publish a clear copy of a just-withdrawn child (the coverage computation of [section 4.4](#44-streaming-relay-storage-post-v10) must read fresh consent, not cached).

Tunable dials (recorded, not load-bearing on the schema): the `seen` dwell threshold (~50% in view / ~400 ms), time-bucket sizes on the spine, and the My-Photos-default-off arming default.

### 10.4 v2 deferrals carried from the protocol

- **Metadata-hiding.** Sealed-sender-style protection that would blind the server to the social graph and timing (PROTOCOL.md §10).
- **Premises-encryption.** Hiding premises locations from the server. **Graduating from a v2 deferral into the follow-on PII sweep** (the same key-reuse pattern the names slice established — `premises.label` / `premises.polygon` sealed under the owning Click's group key; point-in-polygon stays on-device, run against the decrypted polygon). It earns its own ADR-style note when the sweep is planned because it reverses this documented deferral (PROTOCOL.md §5.5, §10).

### 9.5 E2EE at-rest PII — names first (migration 0020)

The display name of an enrolled person (most sensitively, a child's name) was the last class of app-domain PII the server held in the clear. It is now sealed under the person's existing content key (see [section 4.1](#41-the-wrap-chain)); the server stores only `display_name_ciphertext`. Recorded edges of this slice:

- **The migration window is client-driven and honest.** The server has no keys, so it cannot encrypt existing rows. Re-encryption is lazy — on the owning client's next write (rename / re-enrol / an opportunistic backfill when its roster decrypts). Consequence, stated plainly: **the plaintext name of an already-enrolled person remains server-visible until that person's owning client next runs the new build and backfills.** New enrolments are ciphertext-only from day one. A `name_needs_backfill` flag (`display_name_ciphertext IS NULL`) drives the client backfill; the legacy plaintext is **never returned over the wire** — the client backfills from its own local roster, the device source of truth for names it enrolled.
- **The legacy `display_name` text column is retired, not dropped.** During the window it holds a non-PII `Person <id-stub>` placeholder (derivable from the already-visible `person.id`) so the `NOT NULL` contract and any text-name machinery still hold. A later, separate migration drops it once every live row is re-encrypted — the cutover stays reversible until then.
- **Length leakage.** The ciphertext length leaks the approximate UTF-8 byte length of the name. Accepted for the names slice; optional fixed-bucket padding is a noted hardening, decided before the premises sweep (a polygon leaks more — vertex count).
- **Admin approvals surface (`get_pending_approvals`) decrypts the pending name on-device — resolved.** The RPC now returns the name ciphertext + the `.group` content-key wrap + its version, and the admin (a Click member, holding the group key) recovers the content key and decrypts the pending child's name on-device via the Click group key (migration 0022) — fixing the regression where the queue showed the `Person <id-stub>` placeholder after the names slice. A visible approve/reject confirmation was added (issue #338). Already-enrolled rows keep their legacy plaintext name there until dropped — the same honest migration cost.
- **Follow-on sweep.** `click.name` is **done** (under the group key, migration 0023). `age_band` is **done** (under the **same** content key as the name, migration 0025) — verified server-safe to encrypt: cadence is computed on-device, and no RLS predicate / filter / branch reads `age_band`, so encrypting it breaks no server logic. Remaining: `premises.label` + `polygon` (under the group key; graduates the v2 deferral; own ADR). Same key-reuse principle throughout; no new key material anywhere.
- **`optin.consent_ref` — assessed and deliberately parked (migration 0025).** It is free-text PII by design (the schema + the export CSV treat it as a consent note next to the name), so it must never sit in the clear — but it is **never populated today** (every client passes NULL; there is no UI to set it) and it **cannot be cleanly encrypted under the content key yet** because the consent CSV was assembled **entirely server-side**. Encrypting it would break that assembly and force a client-decrypt-and-assemble redesign of the CSV (which also still emitted the now-placeholder `display_name`) — a separable slice. So rather than leave a cleartext-PII hole a future caller could silently fill, `opt_in_person` **closes the door loudly**: it rejects any non-null `consent_ref` until the encrypted-consent-record slice ships. When built, `consent_ref` will be sealed under the person's content key with a client-assembled CSV. (No silent fallback; do the right thing by default.)
- **`export_click_consent_csv` — removed in the pre-production privacy review (migration 0032).** The pre-production review flagged it as the **last surviving server-side plaintext-PII read**: it was `SECURITY DEFINER` and assembled the consent CSV by reading `person.display_name` (`replace(p.display_name, …)`) and `consent_ref` server-side. After the names sweep, `display_name` is only the non-PII `Person <id-stub>` placeholder (the real name is `display_name_ciphertext`, undecryptable server-side) and `consent_ref` is always NULL (door-closed above), so the CSV could no longer assemble a readable consent record without breaking server-blindness. With **no live consumer** (the only reference was a never-called `exportClickConsentCSV` wrapper in `ApiClient.swift`, removed in the same change), the function was **dropped** rather than left latent. The replacement is a **client-assembled** consent record — a future export RPC returns the name ciphertext + consent metadata for client decryption and assembly — landing with the encrypted-consent-record slice. After 0032 there is **no server-side read of `person.display_name` plaintext or `consent_ref` for any CSV**.

### 9.6 Server-blind account display names (migration 0027)

An Account had an email + UUID but **no human name**. This slice gives the account a self-chosen display name and keeps it **server-blind**: the server stores only ciphertext for every form of the name and reads none of them. The same name must resolve for **four audiences**, each gated by a key that audience already holds — so the name is sealed *separately* under four keys, reusing the existing key hierarchy with **no new key material**. Full design: `docs/superpowers/specs/2026-06-21-server-blind-member-names-design.md`.

- **The four paths, each under the reader's own key.**
  - **Self** (cross-device) — sealed under the account **vault key** (escrowed in iCloud Keychain), stored on `account.display_name_ciphertext`, written by `set_my_display_name`. No content-key indirection: a self-only datum has one audience, and the vault key *is* self's private key.
  - **Co-members** of a Click — sealed under that Click's **group key**, stored per-membership on `membership.member_name_ciphertext` (+ `member_name_version`), written by `set_member_name` (the member's own write, once they hold the group key), read by `list_click_members`. This is the `click.name` treatment (migration 0023) applied per membership — "the name is just one more thing the group key locks".
  - **Pending member**, before the group key is shared — sealed under the **inviter's identity public key** (ECIES over P-256; the same asymmetric wrap that delivers group keys), stored on `membership.pending_name_ciphertext`, written by `set_pending_name` at join, read by `list_pending_members`. The admitting admin holds the matching identity private key (Secure Enclave) and decrypts it — so the admin sees who they're admitting *before* admission distributes the group key.
  - **Inviter**, on the invite preview — sealed under the Click **group key** (carried in the invite link, ADR-0011), stored on `invite.inviter_name_ciphertext`, written by `create_invite`, read by `peek_invite`. The invitee decrypts who invited them with the group key from the link. `peek_invite` also returns the inviter's identity **public** key (public by construction) as the joiner's wrap target for the pending-name seal — so the pending name works without a link-format change in this slice.

- **Born ciphertext-only; nothing to migrate.** Unlike person/Click names, the account name has **no legacy plaintext column** to retire — there was never an account-name field. A NULL ciphertext means "name not set yet", handled fail-closed on read (the surface shows the id-stub placeholder). No migration window, no backfill.

- **Writes fail loud, reads fail closed.** A crypto error sealing any name **throws** and the write aborts — a plaintext name is never sent to any RPC. A name that can't be decrypted (wrong/absent key, tampered ciphertext — AES-GCM is authenticated, so it throws rather than yielding junk; or a NULL ciphertext) resolves to a neutral placeholder, never a crash, never a wrong/leaked name. `set_member_name` cannot verify the ciphertext was sealed under the right key (the server has no keys); it gates on active membership, and the *client* only calls it once it holds the group key — a mis-sealed name simply fails closed on read, the same blind-write discipline `update_click` already uses for the Click name.

- **The beta assumption: inviter == admitting admin.** The pending name is sealed to the **inviter's** identity public key; the reader is the **admitting admin**. In beta a single admin both invites and admits, so this holds. If a *different* admin admits (multi-admin Clicks), they hold a different identity private key and the pending name fails closed to the id-stub placeholder for that row — no leak, just no name. Resolving it (seal to every admin's pubkey, or a deferred reveal once the group key is distributed) is **post-beta**.

- **Group-key rotation re-seals the group-key-sealed name fields.** A name sealed under the group key (`membership.member_name_ciphertext`, `invite.inviter_name_ciphertext`) is bound to a group-key version. When the group key rotates (leave/remove — PROTOCOL.md §6.4), those fields would fail closed under the new version until re-sealed (no leak — just a missing value). The leave/remove rotation flow now re-seals them as a first-class step (migration 0031): `rotate_group_key` re-seals `click.name_ciphertext` and every active `membership.member_name_ciphertext` under the new version (the admin device decrypts each under the old key via `fetch_rotation_reseal_inputs` and re-seals under the new), bumping `member_name_version`. Live invites are **revoked** instead of carried — an outstanding invite is a join path during a revocation, and its `inviter_name_ciphertext` is bound to the old version; the inviter re-mints a fresh invite under the new key. The self name (vault key) and the pending name (inviter identity pubkey) are **not** group-key-bound and are unaffected by rotation.

- **Out of scope this slice.** The member-list / approvals / invite-preview *UI* (a later stage consumes these RPCs); `is_biometrically_enrolled` on the member list; the multi-admin pending-name reveal. Same key-reuse principle as the earlier sweeps; no new key material anywhere.
