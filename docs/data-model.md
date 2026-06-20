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

See the core entity model (D1) and its three concrete object diagrams in the companion.

### 3.1 The principal entities

| Entity | Role | Key fields |
|--------|------|------------|
| `Account` | The login and principal. One human, one account, always. | `id`; `authProvider` (email magic link in v1; federated providers addable later with no schema change); `authRef` (the provider's reference for this account); `identityPublicKey` (the account's Secure Enclave public key, PROTOCOL.md §3.1); `licenceState` |
| `Person` | An enrolled human (the holder, or a child). | `id`; `displayName`; `isSelf` (distinguishes the holder's own face from a dependent's); `ageBand` (drives re-enrolment cadence, PROTOCOL.md §4.5) |
| `Guardianship` | The `Account` to `Person` link conferring management rights. | `role` (`primary` or `co`) |
| `Embedding` | A `Person`'s encrypted face template. | See [section 4](#4-crypto-artifact-storage-d2); six per person, composition of the `Person` |
| `Click` | The universal grouping primitive. | `id`; `name`; `category` (`family`, `school`, or `peer`) |
| `Membership` | The `Account` to `Click` link. | `canCapture`; `isAdmin`; `state` |
| `OptIn` | The `Person` to `Click` link — the recognition roster. | `state`; `optedInAt` |

The product-facing name for the opt-in flow is **myClick Pass**; `OptIn` remains the technical term.

`authProvider` is a discriminator rather than a hard binding. v1 ships email magic link only; adding a federated provider later changes the set of allowed `authProvider` values, not the schema, so the door to "Sign in with Apple" or similar stays open without migration.

### 3.2 Guardianship and the co-parent solution

A `Person` is `guardedBy` one or more accounts. Exactly one guardianship is `primary`: that account is the enroller and the holder of the `Person`'s vault key. Any number of others may be `co` guardians.

Co-guardianship is the co-parent solution. Both parents keep their own account, and both can fully manage the child *and* capture photos of the child. It is nearly free cryptographically: co-parents already share a child's embedding through the family Click's group key, so a co-guardian who is a member of the family Click can already recognise the child without owning them. Co-guardianship is therefore mostly an *authorisation* concept layered on top — it grants management rights (re-enrol, opt in, rename), not a separate cryptographic grant. See the co-parent object diagram in the companion.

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

A `Licence` of kind `free_personal` is auto-created, one per account, and is valid only for the account's family Click. A `paid` licence is valid for any Click. A `Membership` may set `canCapture = true` only if its account holds an applicable licence — this is the constraint that ties capture rights to payment.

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
| `create_person(id, display_name, is_self, age_band)` | Mints a `Person` (under the **client-supplied `id`**) plus the caller's `primary` `Guardianship`. **Idempotent on `id`**: create-or-resume |
| `propose_guardian(person_id, account_id)` `[2]` | Proposes adding a co-parent |
| `accept_guardian(person_id)` `[2]` | The proposed co-parent accepts |
| `update_person(person_id, ...)` | Renames or updates age band |
| `reenroll_person(person_id)` | Supersedes stale templates (new ciphertext stored via family 6) |
| `handover_person(person_id, new_account_id)` `[2]` | Age-16 primary-guardianship re-point |
| `set_biometric_pause(person_id, reason)` | Co-parent claim pause (v1: support-triggered) |

**The client owns the person id; the enrolment write is idempotent and resumable.** The enrolment backend write is a non-atomic sequence of RPCs (`create_person` → `store_embedding` × N → `put_content_key_wraps` → `fetch_my_group_key_wraps` → `put_content_key_wraps` → `opt_in_person` → `approve_optin`). To make that sequence safe to retry, the **client generates the person UUID** (it already holds the local `EnrolledPerson.id`) and passes it to `create_person`, which is **idempotent on that id**: if the id does not exist it creates the person and the caller's primary guardianship; if it exists and the caller is a guardian it is a no-op returning the same id (the resume path); if it exists and the caller is *not* a guardian it is rejected (no id hijack). Because every downstream step is already idempotent on the person id (`store_embedding` upserts on `(person_id, template_index)`; `put_content_key_wraps` upserts; `opt_in_person`/`approve_optin` are idempotent), making `create_person` idempotent makes the **whole write resumable**: a retry finishes the *same* person, never a duplicate, and there is no client↔server id reconciliation because the local id *is* the server id. This is recorded in [ADR-0010](adr/0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md). A scheduled cleanup sweep of persons with no approved opt-in older than a few minutes (abandoned/failed enrolments) lands with the read-RPC work ([#320](https://github.com/carlheinmostert/myClick/issues/320)); it is hygiene, not safety, because a half-written person is already invisible to recognition (see §7.5).

### 7.4 Family 3 — Click and membership

| Function | Effect |
|----------|--------|
| `create_click(name, category)` | Mints a `Click`, the creator's admin `Membership`, and the first `GroupKeyVersion` |
| `update_click(click_id, ...)` | Updates Click settings |
| `create_invite(click_id, expiry)` | Returns an invite token |
| `join_click(invite_token)` | Creates a `Membership` (pending if approval is on) |
| `propose_capture(click_id, account_id, licence_offer?)` `[2]` | Proposes the photographer role (the billing moment) |
| `accept_capture(click_id)` `[2]` | The member accepts the photographer role |
| `set_admin(click_id, account_id, is_admin)` | Grants or revokes governance rights |
| `leave_click(click_id)` | Caller leaves; triggers rotation |
| `remove_member(click_id, account_id)` | Admin removes a member; triggers rotation |
| `archive_click(click_id)` | Archives a Click |
| `delete_click(click_id)` | Deletes a Click |

### 7.5 Family 4 — Opt-in and roster

| Function | Effect |
|----------|--------|
| `opt_in_person(click_id, person_id, consent_ref)` `[2]` | A guardian opts a child in (pending); the guardian's device writes the per-person content-key wrap under the Click group key |
| `approve_optin(optin_id)` `[2]` | Admin approves — a pure state-flip (pending → approved) that makes the already-wrapped child visible in the roster; performs no crypto |
| `reject_optin(optin_id, reason)` | Admin rejects |
| `opt_out_person(click_id, person_id)` | Triggers rotation plus wrap removal |
| `event_exclude_person(premises_id, person_id)` | Per-child event opt-out |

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

### 7.7 Family 6 — Key distribution `[P]`

Opaque ciphertext and IDs only. This is the only family the protocol adapter calls.

| Function | Effect |
|----------|--------|
| `store_embedding(person_id, template_index, ciphertext, model_version)` `[P]` | Stores one encrypted template |
| `put_content_key_wraps(person_id, wraps[])` `[P]` | Stores content-key wraps (vault and/or group) |
| `distribute_group_key(click_id, version, member_wraps[])` `[P]` | Distributes a group-key version on admit |
| `rotate_group_key(click_id, expected_version, new_version, member_wraps[], rewrapped_content_keys[])` `[P]` | Rotates with optimistic concurrency on `expected_version` (PROTOCOL.md §6.5) |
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
| `get_pending_approvals(click_id)` | Lists pending opt-ins with outlier flags |
| `bulk_approve(optin_ids[])` | Approves many opt-ins |
| `bulk_reject(optin_ids[], reason)` | Rejects many opt-ins |
| `fetch_audit_log(click_id, filters)` | Returns the activity feed |
| `export_click_consent_csv(click_id)` | Returns a consent CSV |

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

### 8.4 Auth in v1

v1 authentication is Supabase email magic link only. There are no federated logins, so App Store Review Guideline 4.8 (which compels offering Sign in with Apple alongside other social logins) does not apply. Inside an RPC, `auth.uid()` resolves to `account_id`.

The login path is separate from the platform cryptography. Login is email; the crypto is the Secure Enclave plus iCloud Keychain (PROTOCOL.md §3, §9). The two share no secret. An email compromise therefore exposes metadata and membership — the social and institutional graph the server already concedes it can see (PROTOCOL.md §5.3) — but never a biometric, because the keys that decrypt embeddings are not reachable through the login.

## 9. On-device persistence: the pocket journal

Everything above lives on the server. One persistent store lives only on the device: the encrypted pocket journal, the record of captures sitting in the pocket awaiting Light Table review. Its encryption posture and lifecycle are governed elsewhere (ADR-0005 and the protocol's capture-posture section); this section documents only app-domain fields that ride inside it.

### 9.1 `displayOrder` (2026-06-10, issue #153)

Each pocket item carries a `displayOrder`: a sortable `Double` in createdAt-timestamp space. It is assigned at capture as append-at-end (the new item lands after every existing key), and rewritten when a take-back splices a frame back into the strip — the splice writes the midpoint between the two neighbours' keys. The effect is that the strip order a user curates on the Light Table is the order the strip reopens in after an app relaunch.

`displayOrder` is privacy-inert review-UX metadata. It is stored inside the encrypted pocket journal alongside the item it orders; it carries no biometric material, changes no key, lane, or capture state, and nothing about it is server-visible. That is why this field is documented here and PROTOCOL.md is unchanged: the protocol's section-2 canonical-model boundary scopes it to cryptographic constructs and server-visible data flows, and `displayOrder` crosses neither line.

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

### 10.4 v2 deferrals carried from the protocol

- **Metadata-hiding.** Sealed-sender-style protection that would blind the server to the social graph and timing (PROTOCOL.md §10).
- **Premises-encryption.** Hiding premises locations from the server; deferred alongside the rest of metadata-hiding (PROTOCOL.md §5.5, §10).
