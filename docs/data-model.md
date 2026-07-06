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
9. [Open and parked decisions](#9-open-and-parked-decisions)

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
| `OptIn` | The `Person` to `Click` link — the recognition roster. | `state`; `optedInAt` |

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

**Capture ELIGIBILITY vs capture LICENCE (migration 0026 / [ADR-0012](adr/0012-capture-eligibility-vs-billing-licence.md)).** `Membership.canCapture` reflects capture **eligibility** — *who is allowed to be a capturer in a Click* — decoupled from capture **licensing**, the future billing gate. The capture **licence** rule below (`free_personal` is family-only; `paid` is any Click) is the **deferred billing overlay** — a future StoreKit-backed gate on whether an eligible capturer may actually fire the shutter under a non-family Click. It is *not* the gate for eligibility in the beta. The licence machinery (`_licence_applies_to_click`, `apply_capture_licence`, `propose_capture`, `accept_capture`) stays in place untouched and returns as that overlay; it was the original `canCapture` gate (migration 0007) but, because no billing is wired yet, it never granted capture and left recognition dark — the bug ADR-0012 fixes. What the paid tier ultimately gates is an open monetization question deferred to the founders (ADR-0012 §6).

**The photographer role is request-and-approve, never auto-granted on admission (migration 0058 / [ADR-0025](adr/0025-photographer-role-request-and-approve.md)).** ADR-0012's first cut made admission of a peer/family member *auto-grant* `canCapture = true` — which lit recognition up but also meant being *let into* a Click silently made you a photographer, with no request and no consent step. ADR-0025 corrects that: **admission grants MEMBERSHIP ONLY** — `canCapture` starts `false` for **all** categories (the `create_click` creator is the one exception, a photographer under their own Click by construction). The photographer role is then **requested by the member** (`request_capture`) and **granted by an admin** (`approve_capture`), or turned down (`decline_capture`); `list_pending_capture_requests` is the admin's queue. Only an admin's approval flips `canCapture = true` — a request alone never does. So **`canCapture` now means eligibility AND the member's own consent to the role** (they asked for it; an admin approved it) — it does *not* mean "licensed to fire the shutter", which stays the separate deferred overlay above. Existing `canCapture = true` rows are **grandfathered** — 0058 revokes no grant; it changes only the forward behaviour and adds the request/approve machinery. A durable `Membership.captureRequestState` (`none` | `requested` | `approved` | `declined`) tracks where a member is in the cycle. This flow is **decoupled from billing** — it does not consult the licence gate, and `propose_capture` / `accept_capture` (the parked billing overlay) are untouched.

### 6.2 The school flow

The school flow is the model's stress test, and it falls out of the entities directly:

1. The school buys a `Subscription` for N seats.
2. That funds N `paid` `Licence`s, owned by the school account.
3. Each licence is assigned to one staff account (marketing officer, sports coach, contracted event photographer).
4. Each licensed staffer is then granted `canCapture` in the relevant school Clicks.

### 6.3 Apple Family Sharing

Apple Family Sharing is handled at the StoreKit entitlement layer, not modelled as our own entity. A personal paid seat purchased through Apple IAP extends to up to six iCloud-Family members through Apple's standard mechanism; we do not introduce a "family billing" entity to represent that. Institutional sharing is the opposite: it uses our explicit `Licence` assignment rather than relying on any platform family mechanism.

## 7. RPC surface (D4)

Every read and write goes through a `SECURITY DEFINER` RPC. The functions are organised into eight families; tables are never addressed directly. The protocol adapter calls *only* the key-distribution family (family 6), which deals in opaque ciphertext and IDs; the public protocol never names any of these functions. Every other family is app-domain and is ours to shape.

See the RPC surface shape diagram (D4) in the companion.

### 7.1 Conventions

- **Idempotent and state-stamped.** RPCs are designed to be safely re-callable; state transitions are guarded by state stamps rather than exception-driven control flow.
- **Two-sided grants are propose/accept pairs.** Anything that drops a person into a biometric-processing or billing role requires an explicit acceptance. These are marked `[2]` below — one half of a pair.
- **Optimistic concurrency on rotation.** Group-key rotation references the version it intends to replace; a stale version is rejected and retried (PROTOCOL.md §6.5).
- **Rotation re-seals every group-key-sealed field.** Group-key rotation re-wraps member keys + roster content keys under the new version, AND re-seals the group-key-sealed PII — `click.name_ciphertext` (migration 0023) and every active `membership.member_name_ciphertext` (migration 0027) — under the new version as first-class steps of the same flow (migration 0031 `rotate_group_key`). The admin's device gathers the inputs via `fetch_rotation_reseal_inputs`, decrypts each name under the OLD key, and re-seals under the NEW key; the server stores only the ciphertext. Live invites (whose `inviter_name_ciphertext` is bound to the old version) are **revoked** rather than carried over — a fresh invite re-mints under the new key. A future field sealed under the **group** key (e.g. `premises.label` / `premises.polygon` in the follow-on PII sweep) joins this re-seal set when it lands. A field that fails to decrypt under the old key is skipped (fail-closed — a missing value, no leak — never a reason to abort revocation).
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
| `create_person(id, display_name_ciphertext, is_self, age_band_ciphertext)` | Mints a `Person` plus the caller's `primary` `Guardianship`. BOTH the display name AND the age band are passed as **base64 ciphertext** (sealed under the **same** person's content key, `text` param + `decode(...,'base64')` in-SQL — the established bytea/base64 pattern; migrations 0020 + 0025); the server stores only ciphertext, never a plaintext name or age band |
| `propose_guardian(person_id, proposed_account_id)` `[2]` | An **existing** guardian proposes a co-parent. WRITES a durable **pending** `guardian_proposal` row naming `(person, proposed account, proposer)`. `is_guardian`-gated; idempotent (one live proposal per `(person, proposed account)`; re-propose refreshes). The propose half of a server-enforced two-sided grant (migration 0030) |
| `accept_guardian(person_id)` `[2]` | The **proposed** co-parent accepts. Requires a live `guardian_proposal` whose `proposed_account_id` is the caller; only then mints the `co` `Guardianship` and **consumes** the proposal (state → `accepted`). No matching pending proposal → **raise** (mints nothing). The accept half of the two-sided grant — closes the 0006 self-mint bug (migration 0030) |
| `revoke_guardian_proposal(person_id, proposed_account_id)` `[2]` | An existing guardian withdraws a pending co-parent proposal (state → `revoked`). `is_guardian`-gated; idempotent (migration 0030) |
| `update_person(person_id, display_name_ciphertext?, age_band_ciphertext?)` | Renames and/or re-seals the age band, both client-side (**base64 ciphertext** params; a NULL for either leaves it unchanged). Doubles as the client-driven lazy-migration backfill write for the name + age band (migrations 0020 + 0025) |
| `fetch_my_persons()` | Guardian-scoped read of the caller's own people, returning the name AND the age band as **base64 ciphertext** (`encode(...,'base64')`; the owner decrypts both with the content key recovered from their vault wrap) + per-field `name_needs_backfill` / `age_band_needs_backfill` flags. The legacy plaintext **name** is never returned; the legacy plaintext **age band** (`age_band_legacy`) is returned **only** for an unconverted row and **only** to the guardian-owner (this read is guardianship-gated), to be re-sealed — never to a non-entitled caller (migrations 0020 + 0025) |
| `reenroll_person(person_id)` | Clears the person's stale templates so a changed look-set re-stores into clean slots (new ciphertext via family 6, re-sealed under the **same** content key — §4.1) |
| `handover_person(person_id, new_account_id)` `[2]` | Age-16 primary-guardianship re-point |
| `set_biometric_pause(person_id, reason)` | Co-parent claim pause (v1: support-triggered) |
| `delete_person(person_id)` `[2]` | **PURGES** the person and every server row referencing them — the nine person-referencing tables `content_key_wrap`, `embedding`, `optin`, `event_exclusion`, `distribution_revocation`, `stream_blob_subject`, `guardian_proposal`, `guardianship_request`, `guardianship`, then `person` — in FK-safe order, all-or-nothing. (`stream_blob_subject` is a NO-ACTION FK, so it is deleted explicitly before `person` or the purge would raise.) `is_guardian`-gated (a non-guardian **raises**); idempotent (already-gone → no-op success); audited (`person.deleted`). **Forward-only**: removes the stored biometric and stops future recognition, but cannot reach copies already in other members' Photos; **no group-key rotation** (content removal, not member revocation). The SERVER half of "delete must purge the server" — without it the #473 reinstall-heal resurrected a deliberately-deleted person on next launch. The device additionally holds a durable deletion tombstone that blocks the heal until this purge confirms (ADR-0023, migration 0056) |

### 7.4 Family 3 — Click and membership

| Function | Effect |
|----------|--------|
| `create_click(name_ciphertext, category)` | Mints a `Click`, the creator's admin `Membership` (with `can_capture = true` — the creator is a photographer under their own Click by construction, all categories; the one exception to "admission grants membership only", migration 0026 / 0058 / ADR-0012 / ADR-0025), and the first `GroupKeyVersion`. The name is passed as **base64 ciphertext** (sealed under the Click's group key, `text` param + `decode(...,'base64')` in-SQL; migration 0023); the server stores only ciphertext, never a plaintext Click name. The creator's `receive_scope` defaults by category (migration 0055; see the note below the table) |
| `admit_member(click_id, account_id)` | Admits a pending member (membership `pending` → `active`; is_admin-gated; idempotent). **Grants MEMBERSHIP ONLY** — `can_capture` is not set (stays `false` in **every** category; migration 0058 / ADR-0025). The photographer role is acquired afterwards via the request/approve flow below. The group-key distribution is the admin device's job, done first (PROTOCOL.md §6.2) |
| `list_my_clicks()` | Lists the caller's Clicks (active + pending memberships) with role + member count. The membership read the recognition union filters by `can_capture` + `active`. The server-side replacement for the device-local home-Click stamp. The Click name is returned as **base64 ciphertext** (sealed under the group key, decrypted client-side by a member) + a `name_needs_backfill` flag (migration 0023). This read is **member-scoped**, so for a legacy Click that needs backfill it also returns `name_plaintext_for_backfill` — the legacy plaintext name, MEMBER-ONLY — which the client re-seals under the held group key and writes via `update_click` (migration 0024), so a legacy Click isn't nameless forever for its members (Click names have no local store, unlike person names). **Migration 0059 (ADR-0027 #2)** also folds two **server-blind integer counts** of the recognition roster onto each row, so the My Clicks card renders "N of M" with no second read and **no decrypt**: `recognised_total` (M — the count of DISTINCT `approved` opt-in persons in the Click, matching `list_click_recognised_people` / 0028; **`is_member`-gated**, so it is **NULL for a non-member** — a pending joiner — and the card shows N only) and `my_recognised` (N — the count of the DISTINCT `approved` opt-in persons the caller **guards** (`guardianship`, `auth.uid()`), guardianship-gated by construction so always safe to return, even to a non-member guardian). Both are plain integer COUNTs over the `optin` table — no name, no embedding, no ciphertext touched |
| `update_click(click_id, name_ciphertext?, category?)` | Updates Click settings; renames re-seal the name client-side under the group key (**base64 ciphertext** param). Doubles as the client-driven lazy-migration backfill write (migration 0023) |
| `create_invite(click_id, expiry)` | Returns an invite token |
| `peek_invite(invite_token)` | Previews an invite before joining (a valid live token is the authorisation; not member-gated). Returns the Click id, category, and member count — and a **derived, non-PII `Click <id-stub>` placeholder** for the name (computed in-SQL from the already-visible id), **never** the plaintext `click.name` and **never** the ciphertext (useless without the group key). The previewer is not a member and not entitled to the real name; it resolves only after joining + admission (migration 0024 closes a legacy-plaintext leak here) |
| `join_click(invite_token)` | Creates a `Membership` (pending if approval is on). A fresh joiner's `receive_scope` defaults by category (migration 0055; see the note below the table); a re-joining member keeps their prior scope |
| `propose_capture(click_id, account_id, licence_offer?)` `[2]` | Proposes the photographer role (the billing moment) — part of the **deferred billing-licence overlay** (§6.1 / ADR-0012), not the gate for capture eligibility in the beta. Used to grant capture to selected staff in an asymmetric **school** Click (the only category where admitted members are not capture-eligible by default) |
| `accept_capture(click_id)` `[2]` | The member accepts the photographer role; **enforces the deferred capture-licence rule** (§6.1: `free_personal` is family-only, `paid` is any Click). This is the future StoreKit billing **overlay**, NOT how the photographer role is granted in the beta (that is the request/approve flow below; migration 0058 / ADR-0025). Left in place untouched as the parked billing gate |
| `request_capture(click_id)` | The **member** asks to become a photographer in a Click (`captureRequestState` → `requested`). Self-scoped (caller is the subject), is_member-gated. Does **not** flip `can_capture` — only an admin's approval does. Idempotent + state-stamped (a `declined` member may re-request). Decoupled from billing (migration 0058 / ADR-0025) |
| `approve_capture(click_id, account_id)` | An **admin** grants the role to a member who requested it: flips `can_capture = true` and stamps `captureRequestState` → `approved`. is_admin-gated; grants only on an outstanding `requested` (never conjures the role onto someone who did not ask). Does not consult the licence gate. Idempotent (migration 0058 / ADR-0025) |
| `decline_capture(click_id, account_id)` | An **admin** turns a request down: stamps `captureRequestState` → `declined` **without** granting `can_capture` (and without revoking an existing grant). is_admin-gated; acts only on an outstanding `requested`; the member may re-request later (migration 0058 / ADR-0025) |
| `list_pending_capture_requests(click_id)` | The admin's approve/decline queue — each active member with an outstanding photographer request (`captureRequestState = requested`), with the member name as **base64 ciphertext** (sealed under the group key, decrypted by the admin co-member; migration 0027). is_admin-gated inside the query: a non-admin gets an empty result (migration 0058 / ADR-0025) |
| `set_admin(click_id, account_id, is_admin)` | Grants or revokes governance rights |
| `leave_click(click_id)` | Caller leaves (membership `'left'`). The leaver **cannot** rotate (minting + distributing the new key is an admin act, and they hold the key they're abandoning), so it raises `click.needs_rotation` — a durable stamp the next admin action completes. Forward-only honesty: until an admin rotates, the leaver still holds the current version (migration 0031) |
| `remove_member(click_id, account_id)` | Admin removes a member (membership `'removed'`). The admin's device then **rotates immediately** (`rotate_group_key` with `removed_account_id`) — flip first, rotate second — so revocation is forward-immediate (migration 0007 + 0031) |
| `archive_click(click_id)` | Archives a Click |
| `delete_click(click_id)` | Deletes a Click |

**`membership.receive_scope` — how much of a Click's stream a member receives.** A per-member dial with three values: `off` (nothing), `mine` (only photos of the member's own people), `all` (every streamed photo). Set by the member via `set_receive_scope`. The `all` firehose is open to **symmetric** (`family` / `peer`) Clicks; in an **asymmetric** `school` Click only staff (`is_admin` or `can_capture`) may take it — an ordinary parent is capped at `mine` (the asymmetric Click-shape rule, enforced in `set_receive_scope`). The **default on a new membership follows the Click category** (migration 0055): a `peer` Click defaults to `all` (a symmetric trust cohort — the shared-album model), a `school` or `family` Click defaults to `mine` (`school` = asymmetric, the ordinary feed is own-people only; `family` does not stream at all — `set_streaming_enabled` rejects it — so its default is moot). The column `DEFAULT` (`mine`, migration 0052) remains the fail-closed backstop for any insert path that does not name the column. A **re-joining** member keeps their prior `receive_scope`: `join_click`'s conflict path updates only `state`. Migration 0055 does not rewrite existing rows (prod-safe); existing `peer` members were backfilled `mine`→`all` as a separate, staging-scoped data op.

### 7.5 Family 4 — Opt-in and roster

| Function | Effect |
|----------|--------|
| `opt_in_person(click_id, person_id, consent_ref)` `[2]` | A guardian opts a child in (pending). `consent_ref` is free-text PII and is **not yet storable encrypted** (the consent CSV is assembled server-side); the RPC **rejects any non-null `consent_ref`** until the encrypted-consent-record slice ships, so free-text PII never lands in the clear (migration 0025). Every caller passes NULL today |
| `approve_optin(optin_id)` `[2]` | Admin approves; triggers a content-key wrap under the Click group key |
| `reject_optin(optin_id, reason)` | Admin rejects |
| `opt_out_person(click_id, person_id)` | Triggers rotation plus wrap removal |
| `event_exclude_person(premises_id, person_id)` | Per-child event opt-out |
| `list_my_people_click_exposure()` | Maps the caller's guarded people to the real (non-family) Clicks they're opted into (state pending/approved), with the caller's admin role per Click. Guardianship-gated; family Clicks excluded. The person name is returned as **base64 ciphertext** (decrypted client-side) + a `name_needs_backfill` flag (migration 0020); the Click name is returned as **base64 ciphertext** + a `click_name_needs_backfill` flag, decryptable client-side **only by a member**, plus a **derived, non-PII `Click <id-stub>` placeholder** fallback (migration 0024 — never the plaintext `click.name`; the caller guards a person opted into the Click but may not be a member of it). Drives the person-card and Click-row exposure pills |

**The camera roster is the client-side union, by design.** There is no server-side "give me my recognition roster" RPC — the server must never compute the union (it cannot decrypt anyway). The camera roster is composed *on-device* from existing reads: `list_my_clicks` (filter to `can_capture` + `active`) + `list_my_premises` (scope each by location, on-device) + per-applicable-Click `fetch_my_group_key_wraps` + `fetch_roster_ciphertext` (§7.7), then decrypt-and-merge de-duplicated by person id. Recognition is the **premises-scoped union of the photographer's `can_capture` Clicks**, computed automatically (PROTOCOL.md §7.1/§7.9) — there is no single "active Click" the camera reads.

**A premises read failure fails CLOSED — and is its own distinct state.** If `list_my_premises` *fails* (transport fault), the client cannot prove where any Click applies, and crucially **cannot distinguish a Click that genuinely has no premises (unrestricted, always-on) from one whose premises simply failed to load**. The only safe rule is therefore to treat **no** entitled Click as applicable — decrypt nothing, recognise nobody, obscure everyone — and surface a distinct, loud `premisesUnavailable` state ("Can't check your places right now — everyone's blurred to be safe"), separate from the honest `outOfPremises` ("you're not at a Click's place"). This re-applies automatically on the next successful premises read. The fail-open trap this guards against: collapsing the failed read to an empty premises map would make a school Click (real polygon) look premises-less ⇒ unrestricted ⇒ applicable **everywhere**, leaking its roster wherever the read failed. The client must thread the read-failure signal explicitly, not model it as "no premises."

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
| `rotate_group_key(click_id, expected_version, new_version, member_wraps[], rewrapped_content_keys[], name_reseals, removed_account_id?)` `[P]` | Rotates on member removal/leave with optimistic concurrency on `expected_version` (PROTOCOL.md §6.5): mints v+1, installs the new-key wraps for REMAINING members only, re-wraps roster content keys, **re-seals the group-key-sealed PII** (Click name + member names) under v+1, **revokes live invites**, and **deletes the removed member's wraps**. Atomic; is_admin-gated (migration 0031) |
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

### 7.10 Clicks Hub offline sync revision

| Function | Effect |
|----------|--------|
| `get_my_clicks_hub_revision()` (migration 0070) | Returns an opaque `revision` (SHA-256 hex digest of a deterministic aggregate over every Click the caller belongs to — membership flags, streaming settings, max group-key version, premises count, approved/pending opt-in counts) plus a `changed_at` hint. Membership-scoped via `auth.uid()`. Lets the client skip a full hub-bundle refetch when nothing changed since the last persisted snapshot. Spec: `docs/protocol/clicks-hub-offline-sync.md`. |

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

## 9. Open and parked decisions

These are the edges of what is designed, recorded so an auditor sees them.

### 9.1 Protocol touch-ups to fold into PROTOCOL.md

- **§3 — content-key indirection is uniform.** The text reads as though a child's embedding exists as two full ciphertext copies. The storage model stores one embedding ciphertext plus small content-key wraps (see [section 4.1](#41-the-wrap-chain)). §3 should be tightened to match.
- **§1.2 — name the lock-screen-camera surface.** The conceded surfaces should explicitly name the lock-screen camera flow (described in PROTOCOL.md §7.5).
- **§5.5 — clarify the per-person figure.** The roughly 12 KB per person is the *plaintext* size of the six-template set; ciphertext is modestly larger. The text should say so.

### 9.2 Billing channels (business and Apple-policy decision, pending)

The likely shape is hybrid: individuals via Apple IAP, schools via web or invoice. This is a business and Apple-policy decision, not an engineering one, and it is not yet locked. The data model is already provider-agnostic (`Subscription.provider`), so the model is not blocked on this decision.

### 9.3 Auth doc updates pending

v1 is email magic link only. Several documents still describe a different posture and should be updated to email-primary: the founding brief, the UX spec (§3.1 currently reads "Sign in with Apple (or email fallback)"), and `CLAUDE.md`.

### 9.4 v2 deferrals carried from the protocol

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
