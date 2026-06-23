# ADR 0015 — One canonical child enrolment per Click; a second guardian co-guardians it, not duplicates it

*Status: Accepted (2026-06-22). The same physical child can be enrolled twice into one Click by two different guardians (e.g. a child's mum and dad each enrol "Emma" into the class Click). Each enrolment mints its own guardian-owned `Person` record with its own biometric, and the system — by design — cannot correlate them across accounts, so the Click ends up holding two competing biometric records for one human. The recognition still works; the damage is to **consent, revocation, and roster accounting** (revoke-one-leaves-one, inflated consent counts, a custody-pause blind spot). This ADR decides the model: **a child has one canonical enrolment per Click, and a second guardian opting the same child in is resolved toward co-guardianship of that one record — never a second biometric enrolment.** At opt-in time the guardian's device runs an in-Click duplicate check (using the roster it is already entitled to decrypt) and nudges toward co-guardianship / the single canonical record. The exact key/record mechanics land in the follow-up build; this ADR fixes the model and the consent rule. The co-guardian **resolution mechanism** is now built — §5a records it (backend migration `0034_request_guardianship.sql`; the inverse `request_guardianship` → approve handshake specified in `PROTOCOL.md` §6.7.1). Relates to [ADR-0010](0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md), [ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md), `PROTOCOL.md` §6.7 / §6.7.1 (the sections this ADR adds), `data-model.md` §3.2 / §3.3 / §7.5, and [#339](https://github.com/carlheinmostert/myClick/issues/339).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives rejected](#3-alternatives-rejected)
4. [Consequences](#4-consequences)
5. [What lands in the follow-up build](#5-what-lands-in-the-follow-up-build)
5a. [Resolution mechanism (request_guardianship)](#5a-resolution-mechanism-request_guardianship)
6. [Relates to](#6-relates-to)

## 1. Context

A `Person` in myClick is **"a biometric record one guardian created," not "a canonical human."** The enrolment write is owned by exactly one primary guardian, who holds that record's content key (`data-model.md` §3.2, §7.3; `PROTOCOL.md` §4.9). The recognition roster is the **union** of opted-in persons' face vectors (`data-model.md` §7.5), so two enrolments of one child are simply two reference points for the same face — matching still works, and the child is recognised (possibly twice). **Recognition does not break.** The problem is elsewhere.

When two uncoordinated guardians — a child's mum and dad — each enrol the same physical child into the **same** Click, they produce **two `Person` records for one human**, and the system **cannot know they are the same human**. It cannot auto-dedupe across accounts *by design*: knowing "dad's Emma == mum's Emma" requires a cross-account biometric comparison, which is exactly the global biometric index the privacy posture refuses to build (`PROTOCOL.md` §7.2, the unconsented-face invariant; §1.2/§1.3, the accepted-trust boundary). The duplicate is the unavoidable cost of the "we never correlate a child across accounts" guarantee: you cannot *also* guarantee one canonical record per child without building the very index we promise never to build.

Two records for one child quietly undercut three things the product promises loudly:

1. **Revocation is incomplete.** If one guardian removes the child — their record drops and the group key rotates ([ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md), `PROTOCOL.md` §6.4/§9) — the child is **still recognised** via the other guardian's record. "I took my kid out" does not actually take the kid out. This silently weakens a forward-immediate-revocation promise we make in plain copy.
2. **Consent counts inflate.** A school proving "we have consent for all N children in this photo" may **double-count** a child held under two records. For the institutional consent-audit story, an accurate roster *is* the product; a roster that can over-count children breaks that story.
3. **The custody biometric-pause flow has a blind spot.** The designed pause (the co-parent claim / pause flow in the founding brief) acts on **one** `Person` record. With two records, pausing the known one **leaves the other live**, and the objecting parent may not even know the second record exists.

The crucial scoping fact that makes a fix possible without breaching the privacy line: **inside a single Click, every member already shares the group key and may legitimately decrypt the roster they are entitled to see** (`PROTOCOL.md` §1.2/§1.3, the authorised-member boundary; §7.3, the roster decryption lifecycle). So a guardian's device — once it is an admitted, keyed member of the Click — can legitimately check a *new* enrolment against the roster it is already allowed to read. A duplicate check **scoped to one Click** therefore leaks nothing the member could not already see. A duplicate check that reached **across** Click boundaries would be exactly the global correlation we forbid, and would itself be a breach (telling a stranger "a child like yours is already in here" leaks a child's presence to a non-entitled party).

## 2. Decision

**A child has one canonical enrolment per Click. A second guardian opting the same child into that Click is resolved toward co-guardianship of the one canonical record — never a second competing biometric enrolment.** The model is *one canonical child-in-Click record with co-guardians*, not two records the system pretends not to notice.

Four parts.

### A. One canonical enrolment per Click is the target state

The roster invariant we aim for is: **for a given child in a given Click, there is one biometric record, opted in once, with one or more guardians attached.** This is the accurate-roster property the consent-audit story depends on, and the single object the revocation and custody-pause flows act on. The co-guardianship machinery the data model already specifies (`data-model.md` §3.2 — `primary` plus any number of `co` guardians, the propose→accept two-sided grant of migration 0030) is exactly the shape of "one record, several guardians." This ADR makes that the *intended resolution* of a duplicate, rather than letting two records stand.

### B. A scoped, in-Click duplicate check nudges toward co-guardianship at opt-in time

When a guardian opts a child into a Click (`opt_in_person`, `data-model.md` §7.5), the guardian's device — which is by then an admitted, keyed member holding the Click's group key ([ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md)) — checks the **child being opted in against the Click's existing roster**, which that device is already entitled to decrypt. If it finds a likely match against a record it does *not* already own, it **nudges toward co-guardianship of the existing record** — "this child may already be in this Click; join as a co-guardian of the existing record instead of enrolling them again?" — rather than silently completing a second enrolment.

The check is **strictly scoped to the one Click** and runs **only** against a roster the device is already authorised to read. It never reaches across Click boundaries and never reveals a child's presence to a party who is not already entitled to see that roster (the §1 hard constraint). It is a *nudge*, not a hard block: a genuine false-positive (two different children who look alike) must be overridable, and the resolution authority differs by Click shape (part D).

### C. The consent rule — who may act on the canonical record

Co-guardianship is the most powerful authorisation in the model (it confers the full guardian biometric surface — re-enrol, opt in, set pause, recover the vault wrap; `data-model.md` §3.2). Resolving a duplicate toward co-guardianship must therefore obey the **existing two-sided consent grant**, not a side-door:

- A second guardian becomes a `co` guardian of the canonical record **only** via the existing `propose_guardian` → `accept_guardian` handshake (migration 0030): an **existing** guardian proposes the specific account, and **only the named account** can accept. No account self-mints guardianship over a child it was never invited to guard. The duplicate-check nudge **initiates** that handshake; it does not bypass it.
- Until the second guardian is admitted onto the canonical record, the model **never silently merges or reassigns** an existing biometric across accounts (that would be the cross-account correlation we forbid). The canonical record stays owned by its current guardian(s); the duplicate is resolved by *adding* a consenting co-guardian, not by moving a biometric.
- A guardian may always act on **a record they guard** — revoke it, pause it, opt it out — and those actions now operate on the **one** canonical record, so "I took my kid out" removes the child from the Click rather than leaving a second copy behind.

### D. Resolution authority differs by Click shape

- **Family / small (symmetric) Clicks:** the co-guardian path is the intended answer and the opt-in-time nudge covers most cases — be added as a co-guardian of the one record rather than re-enrolling.
- **School (asymmetric / institutional) Clicks:** the admin owns one canonical roster, so reconciliation is an **admin tool tied to the consent audit** (merge/reconcile two records the admin can see are the same child), not a peer-to-peer nudge. The same Click-scoped, no-cross-boundary constraint applies.

## 3. Alternatives rejected

- **One-guardian-per-Click hard lock — forbid a second guardian from ever opting a child in.** Rejected. It breaks the legitimate co-parent case the data model is explicitly built to support (`data-model.md` §3.2 — "Co-guardianship is the co-parent solution"): both parents are *supposed* to be able to fully manage and capture their child. A hard lock would also have no safe way to tell the second guardian *why* they are blocked without leaking that the child is already in the Click — the very cross-boundary disclosure we forbid. The problem is not that two guardians want in; it is that they currently get *two records* instead of *one shared record*.

- **Allow duplicates — accept two records and paper over the symptoms.** Rejected. This is the status quo that motivated #339. It leaves revocation incomplete (revoke-one-leaves-one), lets consent counts inflate (the institutional audit over-counts), and leaves the custody-pause flow with a blind spot (pause the known record, the unknown one stays live). The accurate roster *is* the product for the school case; tolerating a roster that can silently double-count children forfeits that.

- **Global cross-account dedupe — automatically detect "same child" across accounts and merge.** Rejected as a direct violation of the privacy posture. Correlating a child across accounts is exactly the global biometric index `PROTOCOL.md` §7.2 / §1.2 promise we never build. The whole reason the duplicate exists is that we *refuse* to build that index; "fix" it with the index and the product's core guarantee is gone. The Click-scoped check in Decision B is deliberately the *opposite*: it only ever uses a roster the checking device is already entitled to decrypt, and never reaches past the Click boundary.

## 4. Consequences

- **The roster trends toward one record per child per Click.** Revocation, consent counts, and the custody-pause flow act on a single canonical object, so "I took my kid out" works, the school audit stops double-counting, and pausing a child is not defeated by an unknown second record.
- **Co-guardianship becomes the routine resolution of a duplicate, not just the planned co-parent setup.** The existing `propose_guardian`/`accept_guardian` two-sided grant (migration 0030) is the only path in, so the strong "no self-minted guardianship without consent" invariant (`data-model.md` §3.2) is preserved — a duplicate nudge cannot become a consent bypass.
- **The privacy line is held.** The duplicate check is Click-scoped and runs only against a roster the device may already read, so it leaks nothing across the Click boundary and builds no cross-account index. The "we never correlate a child across accounts" guarantee is intact; we resolve duplicates *inside* a Click the member is already in, not by correlating across Clicks or accounts.
- **It is a nudge, not a guarantee.** Two genuinely different look-alike children must remain enrollable, so the check is overridable, and a determined pair of uncoordinated guardians who both dismiss the nudge can still produce two records. This ADR reduces the incidence and gives the admin reconciliation a tool; it does not claim a hard cryptographic uniqueness that the privacy posture structurally forbids. That residual is stated plainly, in the spirit of `PROTOCOL.md` §8.5 / §11.
- **Protocol-first, code later.** This ADR adds a normative consent subsection to `PROTOCOL.md` (§6.7, deliverable of this same change) and records the model decision; the enrolment/opt-in code that runs the scoped check and wires the co-guardian nudge follows once the spec is locked. No crypto primitive, key hierarchy, or rotation rule changes — this is a consent-and-flow model decision layered on the existing wrap chain and the existing two-sided guardian grant.

## 5. What lands in the follow-up build

Left to the build that implements this ADR, named here so the edges are visible:

- The **exact match/threshold** for the in-Click duplicate check (it reuses the on-device matcher against the already-decrypted roster; the operating point is a calibration question, like the recognition threshold in `PROTOCOL.md` §11).
- The **opt-in UX** that surfaces the nudge and initiates `propose_guardian` toward the existing record's guardian, and the **admin reconciliation/merge tool** for school Clicks.
- Whether a confirmed-same canonical record's **second biometric is discarded or retained** as additional templates of the one record (a roster-accounting and re-embed-versioning detail, adjacent to `PROTOCOL.md` §4.5/§4.9), and how a merge interacts with group-key rotation.

None of these change the model decided here; they are the mechanics the spec lock unblocks.

## 5a. Resolution mechanism (`request_guardianship`)

*Added 2026-06-23 when the co-guardian resolution was built. Decided in §2.C/§5 above; this section records the backend mechanism that makes it work, and why a new RPC was needed.*

§2.C says a second guardian becomes a co-guardian of the canonical record **only** via the existing two-sided grant — an *existing* guardian calls `propose_guardian`, and only the named account may `accept_guardian` (migration 0030). §5 listed "the opt-in UX that surfaces the nudge and **initiates `propose_guardian` toward the existing record's guardian**" as a follow-up. Building it surfaced a structural gap: **that initiation has no backend path**, because the device that detects the duplicate is the *second* guardian's, and from there the propose direction cannot start:

- **`propose_guardian` is gated on the caller already being a guardian** of the child (migration 0030: `if not is_guardian(p_person_id) then raise`). The second guardian — the one seeing the nudge — is *not* a guardian of the canonical record, so their call would fail loud, every time. The correct direction is *existing guardian proposes → second guardian accepts*, but the existing guardian is on a different device and never learns a duplicate was detected.
- **The second guardian cannot name the canonical guardian.** The in-Click roster their device decrypts (§1, §2.B) exposes only the child's `person_id`, never the owning guardian's account — by the same privacy line that forbids cross-account correlation. So even if they could propose, they have no `proposed_account_id` to target.
- **There was no "request to co-guardian" inverse, no inbox, and no "requests for me" read** in the backend — nothing let the second guardian *ask*, and nothing surfaced such an ask to the canonical guardian.

Wiring the nudge's "Join as co-guardian" button to `propose_guardian` would therefore ship a consent feature whose primary action is a guaranteed error. The resolution is the **inverse of the propose→accept handshake**, added as backend migration `0034_request_guardianship.sql` and specified in `PROTOCOL.md` §6.7.1:

- **`request_guardianship(p_person_id, p_click_id)`** — the second guardian, an active **member** of a Click the child is opted into, *requests* co-guardianship of the matched canonical record. **Click-scoped** (gated on `is_member(click)` **and** the person being opted into that Click — exactly the roster the device may already read), **idempotent**, returns nothing identifying the canonical guardian. Returns `null` (no-op) if the caller already guards the child.
- **`list_guardianship_requests_for_me()`** — the canonical guardian's inbox: pending requests over a child the **caller guards** (`is_guardian`-gated row-by-row). A requester or a stranger sees nothing — the requester never learns who the canonical guardian is until (and unless) they are admitted.
- **`accept_guardianship_request(p_request_id)`** — an **existing guardian** approves, minting the requester's co-guardianship with the **same effect** as `accept_guardian` (added to the one canonical record, role `co`) and consuming the request. **No new key scheme** — per [ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md) the group-key distribution rides on the existing membership/admission machinery; co-guardianship confers governance over the existing record, it does not move a biometric.
- **`decline_guardianship_request(p_request_id)`** — an existing guardian declines, or the requester withdraws their own ask; state-stamped, idempotent.

**Two-sided consent is preserved exactly.** The canonical guardian still has to say yes; only the *initiating side* flips (request-by-future-co-guardian, approve-by-existing-guardian, versus 0030's propose-by-existing-guardian, accept-by-future-co-guardian). A request **never self-mints** anything — it is an ask, and only a consenting existing guardian's approval produces the co-guardianship. Every RPC is `SECURITY DEFINER` with explicit membership/guardian gating, an empty `search_path`, and is `EXECUTE`-authenticated-only, mirroring the existing guardianship RPCs; no read ever maps a record to its guardian for a non-guardian, so the duplicate check and the request both stay Click-scoped and leak nothing across the boundary (§1). The iOS slice that wires the opt-in nudge to these RPCs follows; the school-admin reconciliation tool (§2.D) remains deferred.

## 6. Relates to

- **`PROTOCOL.md` §6.7** — "One canonical child enrolment per Click; co-guardianship, not duplication" (the normative consent subsection added by this same change). Also **§7.2** (the unconsented-face invariant — why no cross-account dedupe), **§1.2/§1.3** (the authorised-member boundary that makes an in-Click roster check legitimate), **§7.3** (roster decryption lifecycle), **§6.4/§9** (rotation and forward-only revocation — why revoke-one-leaves-one bites), **§4.9** (the client-owned, guardian-gated person id — duplicates are across *accounts*, which §4.9's per-account idempotency cannot catch).
- **[ADR-0010](0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md)** — phone-owned, guardian-gated person id makes *one guardian's* retries idempotent; this ADR addresses the orthogonal case of *two different guardians* enrolling one child, which that idempotency cannot and should not collapse.
- **[ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md)** — admission distributes the group key, so the opt-in-time device is a keyed member that may legitimately read the Click roster; the cross-Click opt-in flow this ADR's nudge plugs into.
- **`data-model.md`** — §3.2 (Guardianship and the co-parent solution; the `propose_guardian`/`accept_guardian` two-sided grant, migration 0030), §3.3 (the opt-in refinement — two joins, not three flags), §7.5 (`opt_in_person`, the roster union, and the on-device camera-roster composition).
- **[#339](https://github.com/carlheinmostert/myClick/issues/339)** — the governance gap this ADR resolves.
