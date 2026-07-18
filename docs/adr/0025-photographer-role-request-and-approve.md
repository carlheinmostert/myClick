# ADR 0025 — The photographer role is request-and-approve, never auto-granted on admission

*Status: Accepted (2026-06-30). Fixing the everyone-blurred dark state ([ADR-0012](0012-capture-eligibility-vs-billing-licence.md)), migration `0026` over-corrected: admitting a member to a symmetric (family/peer) Click AUTO-GRANTED `can_capture = true`. That lit recognition up, but it also meant being **let into** a Click silently made you a photographer — running the biometric recognition pipeline under that Click — with no request and no consent step. The founding-brief domain model is explicit that the photographer role is a **two-sided grant** (a member must explicitly accept) precisely so admins cannot drop people into a biometric-processing role without consent. This ADR restores that boundary: admission grants **membership only** (`can_capture` starts `false` in every category, the `create_click` creator excepted), and the photographer role is **requested by the member and approved by an admin**. Existing grants are **grandfathered** — no migration revokes any current `can_capture`. The flow is **decoupled from billing**: it does not consult the licence gate, and `propose_capture` / `accept_capture` (the parked billing overlay from `0007`) are untouched. Relates to [ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md), [ADR-0012](0012-capture-eligibility-vs-billing-licence.md), `data-model.md` §6.1 / §7.4, `PROTOCOL.md` §6.2.1 (the membership state machine, separate public repo), and migration `0058_capture_request_and_approve.sql`. **Extended 2026-07-18** ([section 6](#6-relinquishment-and-the-admin-self-grant)): the capability's subject may withdraw it themselves, an admin self-grants in one act (migration `0083_self_capture_control.sql`), and a member may withdraw an unanswered request (migration `0084_cancel_capture_request.sql`).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [What `can_capture` means now](#3-what-can_capture-means-now)
4. [Grandfathering existing grants](#4-grandfathering-existing-grants)
5. [Decoupled from billing](#5-decoupled-from-billing)
6. [Relinquishment and the admin self-grant](#6-relinquishment-and-the-admin-self-grant)
7. [Consequences](#7-consequences)
8. [Reversibility](#8-reversibility)
9. [Relates to](#9-relates-to)

## 1. Context

The photographer role in myClick is `Membership.can_capture = true`: "this account takes photos **under** this Click." Capturing under a Click runs the on-device recognition pipeline — it processes faces, recognises the Click's opted-in people, and obscures the rest. It is a biometric-processing role, and the founding brief (CLAUDE.md, "Member") makes it a **two-sided grant** on purpose: *an admin proposes, the member must explicitly accept*, because "admins can't drop people into biometric-processing roles without consent" (the POPIA s.11 / GDPR legitimate-interest correctness hook).

[ADR-0012](0012-capture-eligibility-vs-billing-licence.md) was fixing a different, severe bug: recognition was 100% dark — even an account's own family — because the only path that set `can_capture` (`accept_capture`) was gated on a billing licence that no account holds (no billing is wired yet). To light recognition up, migration `0026` made `admit_member` set `can_capture` by the Click's category: peer & family (symmetric) → `true`, school (asymmetric) → `false`.

That worked for the dark-recognition bug, but it conflated two things. Being **admitted** to a Click (membership) and being a **photographer** under it (`can_capture`) became the same act for a symmetric Click. A parent admitted to a class peer Click silently became a photographer — no request, no consent moment, just a side effect of being let in. That is exactly the boundary the two-sided-grant rule exists to protect, and `0026` quietly crossed it.

## 2. Decision

**Admission grants MEMBERSHIP ONLY. The photographer role is request-and-approve.**

- **`admit_member`** flips `pending → active` and sets **nothing else**. `can_capture` starts `false` for **every** category — peer, family, school alike. Being let into a Click does not make you a photographer.
- **`request_capture(click_id)`** — the **member** asks for the role (self-scoped, `is_member`-gated). Stamps `capture_request_state → requested`. It does **not** flip `can_capture`.
- **`approve_capture(click_id, account_id)`** — an **admin** grants it (`is_admin`-gated): flips `can_capture = true` and stamps `capture_request_state → approved`. It grants **only** on an outstanding `requested` from an active member — an admin can approve a request that was made, never conjure the role onto a member who never asked (that would re-open the consent gap).
- **`decline_capture(click_id, account_id)`** — an **admin** turns a request down: stamps `declined` **without** granting `can_capture`. The member may request again later.
- **`list_pending_capture_requests(click_id)`** — the admin's approve/decline queue, `is_admin`-gated inside the query (a non-admin gets an empty result), returning each requester's group-key-sealed member-name ciphertext so the admin sees **who** is asking.

The **one exception** is unchanged from `0023`/`0026`: **`create_click` keeps the creator at `can_capture = true`.** The creator is the owner/admin of a Click they just made, a photographer under it by construction — there is no one to request from.

A durable `membership.capture_request_state` column (`none` | `requested` | `approved` | `declined`, default `none`) tracks the cycle so it survives reload, a member can't double-request while one is pending, and a declined member can ask again. `list_click_members` returns it so each surface — the member's own "requested, waiting" state and the admin's inline view of who's asking — reads the same source of truth.

## 3. What `can_capture` means now

After this ADR, `can_capture = true` means **eligibility AND the member's own consent to the role**: the member asked for it (`request_capture`) and an admin granted it (`approve_capture`). It is no longer something that happens *to* you when you're admitted.

It still does **not** mean "licensed to fire the shutter." That remains the separate, deferred billing overlay ([ADR-0012](0012-capture-eligibility-vs-billing-licence.md) §3): a future StoreKit gate on whether an *eligible* photographer may actually capture under a non-family Click. Two distinct layers stay distinct — **role** (this ADR: requested + admin-approved, free) and **licence** (the parked billing overlay, untouched).

## 4. Grandfathering existing grants

This migration **revokes nothing**. Every membership that already holds `can_capture = true` — every creator, and every peer/family member that `0026`'s admission and backfill made a photographer — **keeps it**. There is no destructive `UPDATE` anywhere in `0058`; it changes only the **forward** behaviour (new admissions no longer auto-grant) and adds the request/approve machinery.

This is deliberate. Re-deriving and revoking the grandfathered grants would surprise existing beta members mid-stream — a parent who has been a photographer in their class Click would suddenly find they aren't, with no action on their part. Tightening those grants is a separate, deliberate decision for the founders, not a silent side effect of this change. If they choose to, a later migration can recompute and reset `can_capture` for the affected memberships and ask those members to re-request — but that is its own named act with its own user-facing communication, out of scope here (see [Reversibility](#8-reversibility)).

## 5. Decoupled from billing

The request/approve flow does **not** call `_licence_applies_to_click` and does **not** touch any licence machinery. `propose_capture`, `accept_capture`, `apply_capture_licence`, and `_licence_applies_to_click` stay exactly as `0007` left them — the parked billing overlay ([ADR-0012](0012-capture-eligibility-vs-billing-licence.md) §3). Granting the photographer **role** is free; the **shutter-licence** gate returns later as a separate billing layer when a paid tier ships with StoreKit. Keeping the two apart is the whole point: a consent step (this ADR) must not be entangled with a payment step (deferred).

No crypto changes. The photographer role is a membership attribute; the key hierarchy, group keys, and rotation are unaffected. This is an RPC-layer semantics change, recorded here per the "decisions logged as ADRs" rule. The `BackendRosterProvider` recognition union is **deliberately untouched** — it already keeps only `can_capture && active` Click memberships, so it now simply excludes members who haven't been approved as photographers, which is the correct fail-closed behaviour.

## 6. Relinquishment and the admin self-grant

*Added 2026-07-18. This **extends** the ADR; it does not supersede it. [Section 8](#8-reversibility) already anticipated this direction — "role removal, if added later, is a separate, named act". It now exists, as three named acts: `relinquish_capture` and `self_grant_capture` ([sections 6.1](#61-the-subject-of-the-consent-may-withdraw-it)-[6.2](#62-the-admin-carve-out--and-why-the-record-still-has-to-distinguish-it), migration `0083_self_capture_control.sql`) and `cancel_capture_request` ([section 6.5](#65-the-requester-may-withdraw-an-unanswered-request), migration `0084_cancel_capture_request.sql`). The normative half is `PROTOCOL.md` §6.2.1 (public repo).*

### 6.1 The subject of the consent may withdraw it

Sections 1-3 ground the photographer role in the member's **own affirmative act**. That makes it a **consent** — and a consent its subject cannot withdraw is not a consent at all (POPIA s.11(2)(b); GDPR Art. 7(3), which requires withdrawal to be as easy as giving it). Until now the only ways out were admin-scoped: `revoke_capture` (an admin removes someone's grant) or leaving the Click entirely. A photographer who simply no longer wanted the role had to ask an admin to take it away, or quit. That is a hole in the consent story this ADR exists to tell, and the app's own disclosure copy already promised otherwise — the photographer opt-in dialog says *"You can stop being a photographer whenever you like."*

**`relinquish_capture(click_id)`** — the **member** withdraws their own grant. Self-scoped and `is_member`-gated (deliberately **not** `is_admin`): no admin approves it, and no admin can block it. It flips `can_capture = false` and resets `capture_request_state` to **`none`**, not `declined` — the member was not turned down, and `none` is the state `request_capture` moves out of, so they can ask again later without an admin first clearing a state they did not cause. Idempotent: a member who is not a photographer matches no rows and it is a silent no-op. It notifies nobody, matching `revoke_capture`.

The asymmetry with acquisition is deliberate, not an oversight: **it takes two parties to start processing other people's children's faces, and one to stop.** The two-party handshake protects a member from being put into the role; it has no business standing between them and the exit.

### 6.2 The admin carve-out — and why the record still has to distinguish it

An admin acquiring the role for their **own** membership has no second party to consult. The two-party rule protects a member **from** an admin; where one principal holds both roles there is nobody to protect, and making an admin file a request with themselves and then approve it manufactures no consent. So an admin gets **no waiting state** — their switch flips straight to on.

**`self_grant_capture(click_id)`** — `is_admin`-gated, self-scoped, **one atomic call**. Not `request_capture` followed by `approve_capture`: that is two round-trips and not atomic, and a failure between them strands the admin in `requested`, where they would see **themselves** in their own "Wants to be a photographer" queue. The house rule *"no exception-driven control flow — idempotent APIs, state stamps, or RPCs"* points at one call. A non-admin reaching it **raises** rather than no-opping silently — that path is a client bug and must fail loud.

It accepts any prior state, including `declined` and `requested` (an admin who asked and was then promoted — self-granting correctly clears them from their own queue).

**The carve-out is on the procedure, never the record.** A self-grant stamps a **new, distinct** `capture_request_state` value — **`self_granted`** — never `approved`. This is what keeps the carve-out honest: `approved` means *a member asked and an admin said yes*, and an admin's self-grant is not that. A school reconstructing who was authorised to photograph on its premises, and on whose say-so, can always tell the two apart. `0083` widens the column's CHECK constraint to admit the fifth value; the four existing values are unchanged.

### 6.3 What this does NOT change

- **No crypto, no key material, no rotation.** Relinquishment is a membership-attribute flip, exactly like acquisition. The relinquisher **remains a member**, remains entitled to the roster they were admitted to, and legitimately keeps the group key they hold — so there is nothing to rotate. Rotation stays reserved for a member **leaving or being removed** (`PROTOCOL.md` §6.4). The same holds for the admin-side `revoke_capture`. A reader expecting symmetry with removal-rotation is reading the wrong analogy: removal takes away the entitlement to *decrypt the roster*; relinquishment takes away only the right to *capture under* the Click.
- **The two-party rule for granting to someone else.** `approve_capture` still requires an outstanding request from that member. `self_grant_capture` is strictly self-scoped and cannot reach another account.
- **The grandfather** ([section 4](#4-grandfathering-existing-grants)). Nothing here revokes an existing grant; `0083` contains no destructive backfill.

### 6.4 Surface consequences

- **A decline is now surfaced.** `declined` previously rendered identically to `none` — the member simply saw the request affordance again, with no indication anyone had considered and turned them down. It now reads plainly: an admin declined, and you can ask again.
- **The email disclosure appears both ways.** The mandatory disclosure (a photographer's account email is stamped into every photo they take) stays as a confirmation gate on the way *in*, **and** appears as a permanent line for as long as the role is held. A disclosure shown only at the consent moment is one the member cannot re-read later.
- **Withdrawing the last photographer is warned, not blocked.** When the relinquishing member is the Click's only photographer, they are told plainly that nobody will be able to take photos under the Click. It is a warning, always shown, never a block — blocking would make the exit conditional on someone else's presence, which is precisely what [section 6.1](#61-the-subject-of-the-consent-may-withdraw-it) forbids.
- **A waiting request can be taken back.** The `awaiting` state previously offered the member **no affordance at all** — the toggle reads off and disabled, with only "Waiting for an admin." underneath, and nothing to act on. A **Cancel request** row now sits between that disabled toggle and the caption ([section 6.5](#65-the-requester-may-withdraw-an-unanswered-request)). It carries **no confirmation dialog**: cancelling your own unanswered request is non-destructive and reversible in one tap, and a dialog there would put friction on the exit from a consent — the thing [section 6.1](#61-the-subject-of-the-consent-may-withdraw-it) exists to keep cheap.

### 6.5 The requester may withdraw an unanswered request

*Added 2026-07-18. Implemented by migration `0084_cancel_capture_request.sql`; the normative half is `PROTOCOL.md` §6.2.1 (public repo).*

[Section 6.1](#61-the-subject-of-the-consent-may-withdraw-it) gave the subject a way out of a **grant**. It left a member **one step earlier** in the cycle with no way out at all: having asked, and while still waiting, they could not un-ask. The only route was to wait for an admin to grant them a biometric-processing role they had already decided against, and then immediately relinquish it — a round trip *through* the capability, which is an absurd thing to require of someone whose entire point is that they no longer want it. A request that can be filed but never retracted is the same defect [section 6.1](#61-the-subject-of-the-consent-may-withdraw-it) names, one state earlier.

**`cancel_capture_request(click_id)`** — the **member** withdraws their own outstanding request. Self-scoped and `is_member`-gated (deliberately **not** `is_admin`, for the same reason as `relinquish_capture`: no admin approves it and no admin can block it). It matches only the caller's own active membership while it is actually in state `requested`, and writes `capture_request_state = 'none'`. Idempotent: no outstanding request matches no rows and it is a silent no-op. It **notifies nobody** — matching `relinquish_capture` and `revoke_capture`. There is no new notification kind and no retraction of a delivery record: nothing is ever dispatched about a request while it waits, and the admin's queue is a live read, so a cancelled request simply stops appearing in it.

**Why `none` and not `declined`.** `declined` is an **admin's decision**. Stamping it here would attribute the act to an admin who never made one, and would corrupt exactly the audit trail this ADR works to keep honest — the same reasoning that makes `self_granted` a distinct value from `approved` in [section 6.2](#62-the-admin-carve-out--and-why-the-record-still-has-to-distinguish-it), read from the other side. It would also mis-serve the member, who would then be shown "An admin declined — you can ask again" for a decision nobody made. `none` is additionally the state `request_capture` moves out of, so it is what lets them ask again later.

**Why it is a separate RPC from `relinquish_capture`, not a widened one.** The two acts operate on **different objects**: relinquishment ends a **grant in force**; cancellation ends a **request that never became one**. Collapsing them is not merely inelegant — it is unsafe. `relinquish_capture` writes `can_capture = false`, and `cancel_capture_request` **must not touch `can_capture` at all**, because a membership holding a genuine grant *and* an outstanding request is **reachable**: `request_capture` gates only on `capture_request_state in ('none', 'declined')` and does **not** require `can_capture = false`, so a grandfathered photographer (grant held, state `none`) who taps the request affordance lands on `can_capture = true` with state `requested`. A cancel that also cleared `can_capture` would silently strip a real photographer grant that member still holds and still consents to. One overloaded RPC whose effect depends on which of two orthogonal fields happens to be set is also precisely the shape the house rule *"no exception-driven control flow — idempotent APIs, state stamps, or RPCs"* pushes away from.

**No crypto, no key material, no rotation** — as with every other act in this section. It is a membership-attribute flip on one column; it distributes nothing and mints no `GroupKeyVersion`.

## 7. Consequences

- **The consent boundary is restored.** A member is never a photographer without having asked and been approved. Being admitted to any Click — symmetric or asymmetric — grants membership, nothing more.
- **All categories are uniform.** Peer, family, and school admissions all grant membership only. The school Click's asymmetry is no longer special-cased at admission; *every* Click now requires the request/approve step to become a photographer (the creator excepted).
- **Recognition stays lit for existing members** because their grants are grandfathered. A freshly-admitted member must request + be approved before they recognise anyone under that Click — fail-closed and correct.
- **`can_capture` carries consent, not just eligibility.** Any reader of the column must know it now means "requested + admin-approved" (plus grandfathered legacy grants), and that the licence overlay is still a separate, later gate.
- **One new durable column** (`capture_request_state`) and four new RPCs; the existing billing RPCs are untouched and continue to exist as the parked overlay.

## 8. Reversibility

Fully reversible. To return to `0026`'s auto-grant-on-admission, a one-migration change re-adds the category-based `can_capture` set to `admit_member` and drops (or ignores) the request RPCs; the `capture_request_state` column can stay as a harmless additive column. No data is lost — `0058` never cleared a grant.

Conversely, to **tighten** the grandfather (revoke legacy auto-grants and require everyone to re-request), a later migration recomputes `can_capture` for the affected memberships, resets it to `false`, and stamps `capture_request_state = none` — a deliberate, communicated act, not part of this change.

## 9. Relates to

- **Migration** — [`supabase/migrations/0058_capture_request_and_approve.sql`](../../supabase/migrations/0058_capture_request_and_approve.sql) (the implementation; redefines `admit_member` and `list_click_members`, adds `capture_request_state` + the four request/approve/decline/list RPCs). **Not yet applied** to any database — Carl applies it to the Supabase staging branch after review.
- **[ADR-0012](0012-capture-eligibility-vs-billing-licence.md)** — capture eligibility vs the deferred billing licence. This ADR builds directly on it: `0012` decoupled eligibility from billing and (as a side effect) auto-granted on admission; `0025` re-separates the *role* from *admission* via request-and-approve, leaving `0012`'s billing overlay parked and untouched.
- **[ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md)** — admission distributes the group key. Admission still does that and now also grants **only** membership (no photographer role).
- **Migration (relinquishment + self-grant)** — [`supabase/migrations/0083_self_capture_control.sql`](../../supabase/migrations/0083_self_capture_control.sql) ([section 6](#6-relinquishment-and-the-admin-self-grant)): widens the `capture_request_state` CHECK to admit `self_granted`, and adds `relinquish_capture(click_id)` + `self_grant_capture(click_id)`. **Not yet applied** to any database.
- **`PROTOCOL.md` §6.2.1** — the membership state machine, in the separate public `myclick-protocol` repo. Carries the normative half of both directions: the two-party rule as **amended** for the admin-is-the-subject case, relinquishment as self-scoped and unilateral, and the explicit statement that relinquishment is **cryptographically inert** (no key material, no rotation — a reader would otherwise assume symmetry with §6.4's removal-rotation).
- **`data-model.md`** — §6.1 (the photographer role is request-and-approve; `can_capture` means eligibility-and-consent; withdrawal in both directions) and §7.4 (the RPC rows, including `revoke_capture`, `relinquish_capture` and `self_grant_capture`).
- **CLAUDE.md** — the "Member" domain model (the two-sided `can_capture` grant) this ADR restores; the "no silent fallbacks / fail-closed" and "decisions logged as ADRs" ground rules.
