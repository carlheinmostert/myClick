# ADR 0011 — Click membership key distribution rides on admin admission (realign the build to PROTOCOL.md §6.2)

*Status: Accepted (2026-06-19). Building the Clicks invite/join slice, the first plan made `join_click` mint an ACTIVE membership immediately — a frictionless auto-join (decision "D4" in the slice design spec). Grounding the cross-Click child opt-in revealed this CONTRADICTS the locked protocol: in an end-to-end-encrypted group the group key can only be handed over by an admin's device, "riding on the admin-approval step that already exists in the join flow" (`PROTOCOL.md` §6.2). An auto-joined member is active in the database but holds NO group key — crypto-inert: they cannot decrypt the roster or wrap a child into it. This ADR realigns the build to the protocol — `join_click` reverts to `state='pending'`, an admin admits the member, and admission is what distributes the key. The protocol is UNCHANGED. Relates to [the slice design spec](../superpowers/specs/2026-06-19-clicks-see-create-invite-design.md) and [ADR-0010](0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Consequences](#3-consequences)
4. [The protocol is unchanged — this realigns the build to it](#4-the-protocol-is-unchanged--this-realigns-the-build-to-it)
5. [Lesson](#5-lesson)
6. [Relates to](#6-relates-to)

## 1. Context

We were building the Clicks invite/join slice — the first time an account creates a Click beyond the auto-minted family one, invites another parent, and the parent joins and opts an already-enrolled child in. The first plan made `join_click` **mint an ACTIVE membership immediately**: tap the join link, and you are a full member of the Click. This frictionless auto-join is decision **"D4"** in the slice design spec (a bare member can neither capture nor recognise anyone until they opt a child in, so an admit gate looked like needless friction).

Grounding the *next* step — the cross-Click child opt-in — against `PROTOCOL.md` revealed that the auto-join **contradicts the locked protocol**.

`PROTOCOL.md` §6.2 ("Distribution rides on admin approval") is explicit about how a new member gets the group key in an end-to-end-encrypted group. The group key is never on the server in cleartext, so **nobody but an admin's device can hand it over**: the admin's device holds the current group key, wraps it under the new member's identity *public* key, and writes that wrap to the server; only the new member's Secure Enclave can unwrap it. The spec states plainly that this **"rides on the admin-approval step that already exists in the join flow"** — the moment an admin approves a joiner is the moment, and the only moment, a group key can be distributed.

Under auto-join, that step never runs. The new member is `active` in the database, but **no admin device ever wrapped the group key for them**, so they hold no key. They are **crypto-inert**:

- They cannot decrypt the Click's roster (the roster is end-to-end-encrypted under the group key they do not have).
- They cannot wrap a child into the Click (the opt-in wraps the child's content key *under the group key* — which they do not hold).

So the auto-join produces an "active" member who can do nothing a member is supposed to do. Worse, it creates a state the rest of the system does not expect: an `active` membership that does not imply key possession.

Two concrete gaps surfaced when we tried to write the cross-Click opt-in against this:

1. **A fresh joiner holds no key**, because `join_click` (auto-join) never distributes one. The opt-in's group-wrap step has no group key to wrap under.
2. **There is no on-device path to recover an already-enrolled child's content key to re-wrap it under a new Click's group key.** The child was enrolled in a *past* session; their content key is not sitting in memory waiting to be wrapped into a second Click. The slice's crypto flow (§8) assumed it was.

## 2. Decision

Three parts. The first realigns membership to the protocol; the second supplies the missing on-device content-key recovery; the third sequences the cross-Click opt-in correctly against the new admit gate.

### A. Realign to PROTOCOL.md §6.2 — a join is a PENDING request; admission distributes the key

`join_click` reverts to minting `state='pending'`. A join is a **request**, not an admission. An **admin admits the member**, and *admission is what distributes the group key*: the admin's device wraps the current group key for the new member via the existing `distribute_group_key` path (the same path used everywhere else group keys move). This **reverses the auto-join (D4)**.

The payoff is an invariant the rest of the system can rely on: an **"active" member always actually holds the key**. There is no crypto-inert limbo where a row says `active` but the member can decrypt nothing. Active means admitted means keyed.

### B. The cross-Click child opt-in recovers the child's content key ON-DEVICE

The child's content key is **not** handed over in memory at opt-in time (the child was enrolled in a past session). Instead the guardian's device **recovers it on-device from the guardian's own family-Click roster**:

- Every enrolled child is opted into the **family Click**, and the guardian is that Click's admin, so the guardian **holds the family group key**.
- The child's content key is stored wrapped under the family group key (the content-key indirection of `PROTOCOL.md` §6.3 — the content key is recoverable by the owner). The guardian **unwraps** the child's content key from that family group-wrap.
- The guardian then **re-wraps** that content key under the **target Click's group key** (which they now hold — see C).

This needs **no new backend RPC**. It is exactly the content-key indirection the protocol already specifies (§6.3): the content key is recoverable by the owner, and the owner here is the guardian who holds the family group key.

### C. The cross-Click opt-in is gated on post-admission key possession; a different admin approves it

A guardian performs the cross-Click opt-in — `opt_in_person` (→ `pending`) **plus** the group content-key wrap of the child — **only AFTER they have themselves been admitted** to the target Click (so they hold the target Click's group key, per A). Without admission they have no key to wrap under; with it, the wrap is possible.

Then a **different admin approves the opt-in** to add the child to the roster. There is **no inline auto-approve** here, because in the cross-Click case **guardian ≠ admin** — unlike the family-Click case (`EnrolmentBackendWriter` / [ADR-0010](0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md)) where the guardian *is* the admin and so opt-in → approve runs inline. The approval is a genuine consent gate held by someone other than the guardian.

## 3. Consequences

- **`join_click` + the join UX change.** `join_click` mints `pending`; the join screen now says, in effect, "waiting for the admin to let you in" rather than dropping the user straight into the Click.
- **A pending-members read and an admit action are added.** The admin needs to see who has requested to join and admit them; admission is the call that runs `distribute_group_key` for the new member. This is now part of *this* slice's build, not a deferred refinement.
- **The cross-Click opt-in is gated on post-admission key possession.** The opt-in + group-wrap cannot run until the guardian has been admitted and holds the target Click's group key (Decision C).
- **"Active" now reliably means "keyed."** No code path produces an active member without a group key, removing the crypto-inert limbo state the auto-join created.

## 4. The protocol is unchanged — this realigns the build to it

To be unambiguous: **`PROTOCOL.md` does not change.** §6.2 already said distribution rides on admin approval; §6.3 already specified the content-key indirection that makes on-device recovery possible. The auto-join was a *build* decision that drifted from a *locked* protocol. This ADR pulls the build back onto the protocol — it is a realignment, not a protocol amendment. There is no "protocol spec first, code second" spec edit to make here, because the spec was right all along.

## 5. Lesson

Consult `PROTOCOL.md` **before** any crypto or data-flow build decision — the standing "protocol spec first, code second" rule. The auto-join slipped in because that check was skipped: the membership question was treated as a UX-friction call, when it was actually a key-distribution call the protocol had already decided. The tell was that the membership state (`active` vs `pending`) silently governs whether a group key gets handed over — a crypto fact wearing a UX costume. Grounding the *next* feature (the cross-Click opt-in) against the protocol is what caught it; doing that grounding one step earlier would have caught it before the plan was written.

## 6. Relates to

- **`PROTOCOL.md` §6.2** (distribution rides on admin approval), **§6.3** (content-key indirection — the content key is recoverable by the owner), **§6.4** (group-key handling).
- **The slice design spec** — [`docs/superpowers/specs/2026-06-19-clicks-see-create-invite-design.md`](../superpowers/specs/2026-06-19-clicks-see-create-invite-design.md) (D4 realigned; §8 crypto flow corrected; §3 and §10 noted).
- **[ADR-0010](0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md)** — the family-Click case where guardian = admin and opt-in → approve runs inline (`EnrolmentBackendWriter`); this ADR is the cross-Click case where guardian ≠ admin and a separate admin approves.
