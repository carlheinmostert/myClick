# ADR 0010 — Enrolment write idempotency: phone-owned person id makes the multi-RPC enrolment write resumable and partial-failure-safe

*Status: Accepted (2026-06-19). The enrolment backend write is a non-atomic sequence of RPCs; a partial failure currently leaves an orphan person, and a retry mints a duplicate. This ADR makes the whole write idempotent and resumable by having the client own the person id. It changes the `create_person` RPC signature (a migration plus a Swift caller update) and removes the local `reconcilePersonID` step. The cryptographic contract in `PROTOCOL.md` gains a data-flow note (client owns the id; writes are idempotent/resumable; partial writes are invisible to recognition) — see [§6](#6-protocol-and-data-model-impact). Cross-references the read-RPC backlog ([#320](https://github.com/carlheinmostert/myClick/issues/320)).*

## Table of contents

1. [Context](#1-context)
2. [Two facts that shape the fix](#2-two-facts-that-shape-the-fix)
3. [Decision](#3-decision)
4. [Future hardening (documented, not built now)](#4-future-hardening-documented-not-built-now)
5. [Alternatives considered](#5-alternatives-considered)
6. [Protocol and data-model impact](#6-protocol-and-data-model-impact)
7. [Consequences](#7-consequences)

## 1. Context

Enrolling a person writes a chain of crypto artifacts to the backend. On device, that write is a **non-atomic sequence of RPCs**, run in order:

1. `create_person` — mints the `Person` row and the caller's primary `Guardianship`.
2. `store_embedding` × N — stores the N encrypted templates (one per angle slot).
3. `put_content_key_wraps` (vault) — stores the person's content-key wrap under the account vault key.
4. `fetch_my_group_key_wraps` — reads the caller's group-key material for the target Click.
5. `put_content_key_wraps` (group) — stores the content-key wrap under the Click group key.
6. `opt_in_person` — records the (pending) opt-in of the person into the Click.
7. `approve_optin` — approves the opt-in (self-Click case: the guardian is the admin).

There is no transaction spanning these calls — they are separate round-trips, and the network or the app can die between any two of them. A partial failure therefore leaves a **half-written person**: the `Person` row and some artifacts exist, but the chain never reached the make-live steps.

Worse, the write was **not safe to retry**. `create_person` minted a *fresh* server id on every call (`gen_random_uuid()` on the `person` row), with no relationship to the client's local `EnrolledPerson.id`. So a client that retried after a mid-chain failure called `create_person` again, got a *second* server id, and wrote the rest of the chain against the new person — producing a **duplicate**. The original half-written person was left behind as an **orphan**.

We observed exactly this on device: orphaned and duplicated test persons accumulated from interrupted enrolments and naive retries. (The handover record already flagged one such duplicate — "Member 0B8E" is a duplicate enrolment of Carl.) The root cause is narrow and singular: **`create_person` is the only non-idempotent step in the chain**, because it is the only one that does not key its effect to a stable id.

## 2. Two facts that shape the fix

Two properties of the existing design make the fix small and the partial-failure blast radius benign.

**Fact 1 — the recognition roster is gated on the *approved* opt-in, and opt-in is the last step.** `fetch_roster_ciphertext` ([ADR-0009 / data-model.md §7.7](0009-front-camera-preview-only-mirroring-and-enrolment-quality-instrumentation.md)) returns only persons whose opt-in `state = 'approved'`. `is_biometrically_enrolled` is not a stored flag — it is *derived* from an approved opt-in (data-model.md §3). Because `opt_in_person` + `approve_optin` are the **last** steps in the chain, a person whose write failed before them has **no approved opt-in**, so the camera never sees them. A half-written person is **invisible to recognition** — it cannot cause a wrong or unsafe match, and it cannot leak. **The blast radius of a partial write is junk rows and duplicates, never unsafe recognition.**

**Fact 2 — every step except `create_person` is already idempotent on the person id.** `store_embedding` upserts on `(person_id, template_index)`; `put_content_key_wraps` upserts the wrap slots; `opt_in_person` and `approve_optin` are idempotent on the person/opt-in. Re-running any of them with the same person id converges to the same state. The *only* step that is not idempotent — the *entire* duplicate-on-retry cause — is `create_person` minting a new id each call.

Together: if `create_person` were idempotent on a stable id, the **whole chain** would be idempotent on that id, and a retry would *finish the same person* rather than spawn a duplicate. And because the make-live opt-in is last and gates the roster, any partial state along the way is already safe.

## 3. Decision

### A. The phone owns the person id

The client generates the person UUID (it already holds a local `EnrolledPerson.id`) and passes it to `create_person`. `create_person` becomes **idempotent on that client-supplied id**:

- **id does not exist** — create the person and establish the caller's primary guardianship; return the id.
- **id exists AND the caller is a guardian of it** — no-op; return the id. This is the idempotent resume path: a retry re-enters `create_person`, finds its own half-written person, and proceeds down the (already idempotent) rest of the chain.
- **id exists AND the caller is NOT a guardian** — reject. A client cannot hijack or collide with another account's person id; id ownership is gated by guardianship exactly as every other person-scoped RPC is.

Because the local id *is* the server id, there is no client↔server id reconciliation to do. The whole enrolment write becomes **resumable and retry-safe**: a retry finishes the *same* person and never a duplicate, since every downstream step is already idempotent on the person id (Fact 2).

### B. Roster membership stays gated on the approved opt-in

No change here — it is already true (Fact 1) — but it is **load-bearing for safety** and so is recorded as part of this decision. Partial and pending writes are **not in the roster**. This is the *same* gate as the school consent flow: pending means not in the roster, whether the pending state is because the write did not finish or because an admin has not yet approved. One rule covers both: the camera recognises a person if and only if they have an approved opt-in.

### C. Cleanup sweep (scheduled, NOT built this pass)

A periodic delete of persons with **no approved opt-in older than a few minutes** — abandoned or failed enrolments — to keep the table tidy. This is deferred and will land with the read-RPC work ([#320](https://github.com/carlheinmostert/myClick/issues/320)). It is a hygiene measure, not a safety measure: per Fact 1, an un-swept half-written person is already harmless (invisible to recognition); the sweep only stops junk rows accumulating.

## 4. Future hardening (documented, not built now)

These are recorded so the edges of the design are visible, but are explicitly **out of scope for this pass**:

- **Atomic make-live RPC.** Bundle the three make-live steps — the group-key content wrap, `opt_in_person`, and `approve_optin` — into a *single* RPC so a person can never be observed "in the roster but missing its group-key wrap". Today those are three separate calls; idempotency makes a stuck state recoverable, but an atomic make-live would make the in-roster-without-key state structurally impossible rather than merely self-healing on retry.
- **Version-tag model-upgrade re-embeds.** When the embedding model is upgraded and a person is re-embedded ([PROTOCOL.md §4.5](../../myclick-protocol/PROTOCOL.md), and the local re-embedding named use of [ADR-0007](0007-encrypted-face-crop-sidecar.md)), tag the write with the model version so a person can never end up half on the old model and half on the new. The per-template `model_version` column already exists; this hardening is about making the *re-embed write* itself version-atomic, not about adding storage.

Neither is required for the idempotency property this ADR delivers; both are listed as the next refinements.

## 5. Alternatives considered

- **Wrap the whole chain in one server-side transaction (a single mega-RPC).** Rejected for this pass. It is the most thorough fix but the largest: it would fold seven RPCs (including a *read*, `fetch_my_group_key_wraps`) into one, breaching the clean separation between the protocol-port family (family 6, opaque ciphertext only) and the app-domain RPCs, and it would have to be designed around the client computing wraps *between* server steps. The atomic *make-live* RPC in [§4](#4-future-hardening-documented-not-built-now) captures the high-value slice of this without the full collapse.
- **Server-side id reconciliation (return the minted id, have the client adopt it on retry).** Rejected: it keeps `create_person` non-idempotent and pushes a fragile reconcile step onto the client (which id is canonical after a retry storm?). Client-owned ids remove the question entirely — there is one id, generated once, and it is stable across every retry.
- **A client-supplied idempotency key separate from the person id.** Rejected as redundant: the person id *is* a perfectly good idempotency key, the client already has it, and using it keeps the local and server identities the same object. A separate key would add a column and a lookup for no gain.
- **Do nothing; rely on a cleanup sweep alone.** Rejected: the sweep removes orphans but does nothing about *duplicates* — a naive retry would still create a second live person and the sweep would not catch it (it has an approved opt-in). Idempotency is what prevents the duplicate; the sweep only tidies the abandoned ones.

## 6. Protocol and data-model impact

Per the triggering-feature rule (the feature that changes the data-flow contract owns the spec change), this ADR lands with its protocol and data-model updates:

- **`PROTOCOL.md` §4 (Enrolment).** A data-flow note records that the client owns the person id, that the enrolment write is idempotent and resumable on that id, and that a partial write is invisible to recognition because the roster is gated on the approved opt-in. No cryptographic primitive, key, or wrap changes — this is a write-ordering and identity property, not a crypto change.
- **`docs/data-model.md` §7.3 / §7.5.** `create_person` is documented as taking a client-supplied id and being idempotent on it (create-or-resume, guardian-gated against hijack); the roster is documented as gated on the approved opt-in, with the partial-write-safety property stated explicitly.

## 7. Consequences

- **No duplicate persons on retry.** A retry re-enters `create_person`, recognises its own person, and finishes the same chain. The "Member 0B8E"-style duplicate cannot recur from an interrupted enrolment.
- **Resumable writes.** An enrolment interrupted at any step can be retried to completion; every step from `create_person` onward is idempotent on the person id.
- **Partial state is benign.** A half-written person has no approved opt-in, so it is invisible to recognition (Fact 1). The worst outcome of a failed write is a junk row, not an unsafe match or a leak.
- **`create_person` signature changes.** It now takes the client id as its first argument — a migration plus a Swift caller update. New persons are created with that id; the `gen_random_uuid()` default is no longer the source of the id.
- **The local `reconcilePersonID` step becomes unnecessary.** The local id is the server id; there is nothing to reconcile.
- **Hygiene is deferred, not load-bearing.** The cleanup sweep (Decision C) lands with the read-RPC work ([#320](https://github.com/carlheinmostert/myClick/issues/320)); until it does, orphans are harmless, just untidy.
- **Two refinements remain open** ([§4](#4-future-hardening-documented-not-built-now)): an atomic make-live RPC and model-upgrade re-embed versioning. Neither blocks the idempotency property this ADR delivers.
