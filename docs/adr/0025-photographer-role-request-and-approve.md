# ADR 0025 — The photographer role is request-and-approve, never auto-granted on admission

*Status: Proposed (2026-06-30). This reverses the admission auto-grant half of [ADR-0012](0012-capture-eligibility-vs-billing-licence.md). Today `admit_member` (migration `0026`) sets `can_capture = true` for every admitted member of a family- or peer-category Click (school defers), which silently turns a joiner into a biometric-processing photographer with no affirmative act on their part. This ADR makes admission grant **membership only**: for new admissions `can_capture` starts `false` in every category, and a member must **request** the photographer role and an admin must **approve** it — member-requests / admin-approves, the opposite direction from the legacy admin-proposes / member-accepts billing flow, which stays parked. The change is decoupled from the billing licence (the [ADR-0012](0012-capture-eligibility-vs-billing-licence.md) eligibility-vs-licence split survives untouched). No crypto or key-rotation change. Carl's backward-compat call (recorded here as decided): grandfather everyone — keep all existing `can_capture = true` rows as-is and gate only new admissions going forward. Owes a new migration, a PROTOCOL §6.2 membership-state-machine delta (spec-first), a `data-model.md` §7.4 delta, and iOS `ApiClient` / `ApiTypes` / `ClickMembersSection` UI. Tracks feedback item #10 (decision A). Supersedes the admission-grant half of [ADR-0012](0012-capture-eligibility-vs-billing-licence.md).*

## Table of contents

1. [Context](#1-context)
   - [1.1 What ADR-0012 left us with](#11-what-adr-0012-left-us-with)
   - [1.2 Why silent auto-grant is wrong](#12-why-silent-auto-grant-is-wrong)
2. [Decision](#2-decision)
   - [2.1 Admission grants membership only](#21-admission-grants-membership-only)
   - [2.2 Request-and-approve, the opposite direction from the billing flow](#22-request-and-approve-the-opposite-direction-from-the-billing-flow)
   - [2.3 The request is a durable, declinable state](#23-the-request-is-a-durable-declinable-state)
   - [2.4 Decoupled from the billing licence](#24-decoupled-from-the-billing-licence)
3. [Backward compatibility — grandfather everyone](#3-backward-compatibility--grandfather-everyone)
4. [What does not change](#4-what-does-not-change)
5. [Consequences](#5-consequences)
6. [Affected artifacts](#6-affected-artifacts)
7. [Relates to](#7-relates-to)

## 1. Context

### 1.1 What ADR-0012 left us with

[ADR-0012](0012-capture-eligibility-vs-billing-licence.md) fixed a real dark-recognition bug by decoupling capture **eligibility** (an access-control question, answerable today) from the capture **licence** (a billing question, deferred). To light recognition up in the beta, it had `admit_member` (migration `0026`) set `can_capture` by the Click's category at the moment a pending member is flipped to active:

- **family** and **peer** (symmetric): `can_capture = true` for every admitted member.
- **school** (asymmetric): `can_capture = false` for admitted members; only the creator/admin is eligible, with staff capture granted later.

That was the right call to un-break recognition. But it carries a consequence that only became visible once the social flow was exercised end-to-end: **being admitted to a symmetric Click silently makes you a photographer.** The `can_capture = true` row is what puts a member's `can_capture` Clicks into the recognition union and lets them fire the shutter under that Click — i.e. it makes them a person who runs biometric face-matching against other people's children. ADR-0012's grant happens with no affirmative act by the admitted member; admission and photographer-hood are the same event.

### 1.2 Why silent auto-grant is wrong

The domain model has always said the capture role is a **two-sided grant** — "admin proposes, member must explicitly accept (legal correctness: admins can't drop people into biometric-processing roles without consent)" (CLAUDE.md, Member; founding brief §3). ADR-0012's category-shape auto-grant quietly violated that for symmetric Clicks: a member who accepts an invitation to a family or peer Click is, in the same breath and with no separate consent, made a biometric-processing photographer.

This matters because the photographer role is not a passive membership attribute. A photographer's identity is what computes the recognition universe; a `can_capture = true` member is someone the system will let run face recognition under that Click's roster. Putting an account into that role without an affirmative act is exactly the consent gap the two-sided-grant rule exists to close. The fix is to make the photographer role something a member **opts into**, not something admission confers.

## 2. Decision

### 2.1 Admission grants membership only

**Admission grants membership only. For new admissions, `can_capture` starts `false` in every category — family, peer, and school alike.** The one exception is the Click creator: `create_click` continues to mint the creator's own membership with `can_capture = true`, because the creator is affirmatively the photographer by construction (they made the Click, the act of creation is the affirmative act). Every other member — including admitted members of a family or peer Click, who ADR-0012 auto-granted — now joins as a non-photographer and becomes a photographer only by the request/approve flow below.

This restores the invariant the domain model always intended: **no account becomes a biometric-processing photographer without an affirmative act of its own.** For the creator that act is creation; for everyone else it is a request.

### 2.2 Request-and-approve, the opposite direction from the billing flow

The photographer role is granted by **member-requests / admin-approves**:

- A member **requests** the photographer role for a Click (a self-initiated act — the affirmative consent the two-sided-grant rule requires).
- An **admin approves** the request, which sets `can_capture = true` for that member in that Click. An admin may also **decline** it.

This is deliberately the **opposite direction** from the legacy `propose_capture` / `accept_capture` flow (migration `0007`), which is admin-proposes / member-accepts. That legacy flow stays **parked** exactly as ADR-0012 left it — it is the future billing overlay (an admin proposes a paid seat; the member accepts the licence). The two flows are not the same and do not collide: the request/approve flow added here governs the **consent to be a photographer at all** (free, an access-control act); the parked propose/accept flow governs the **future billing licence** to fire the shutter under a non-family Click. They are two distinct layers, and this ADR adds only the first.

User-facing copy calls this the **"photographer"** role throughout (request to be a photographer; approve a photographer request; a "Photographer" tag on members who hold it). The underlying `can_capture` / `canCapture` identifiers are **unchanged** — only the surface vocabulary is "photographer".

### 2.3 The request is a durable, declinable state

The request is not a fire-and-forget signal; it is a durable, declinable membership state so an admin can see and act on a queue, and a member can see where their request stands. A new `capture_request_state` per-membership column carries it, with four values:

- **`none`** — the member has not requested the photographer role (the default for a new admission).
- **`requested`** — the member has asked; the request sits in the admin's queue.
- **`approved`** — an admin approved; this is set in lockstep with `can_capture = true`.
- **`declined`** — an admin declined; the member is not a photographer and can see they were declined (and may request again).

The flow is served by enumerated SECURITY DEFINER RPCs (no direct DB access): `request_photographer_role(click_id)` (caller acts on their **own** membership — self-gated), `approve_photographer_role(click_id, account_id)` (`is_admin`-gated), a decline path (the symmetric `is_admin`-gated transition to `declined`), and `list_pending_photographer_requests(click_id)` (`is_admin`-gated — the admin's queue of `requested` memberships). The transitions are idempotent state-stamp moves, not exception-driven control flow.

### 2.4 Decoupled from the billing licence

This change is **decoupled from the billing licence**. The [ADR-0012](0012-capture-eligibility-vs-billing-licence.md) eligibility-vs-licence split survives untouched: `_licence_applies_to_click`, `apply_capture_licence`, `propose_capture`, and `accept_capture` are all left exactly as they are, as the deferred billing overlay. What ADR-0012 did was stop the **billing** licence from gating **eligibility**; what this ADR does is stop **admission** from auto-granting the **photographer role**. Those are independent moves. Eligibility is now neither billing-gated (ADR-0012) nor admission-granted (this ADR) — it is **requested and approved**.

## 3. Backward compatibility — grandfather everyone

**Decision (Carl's call, recorded here as decided): grandfather everyone. Keep all existing `can_capture = true` rows as-is; gate only new admissions going forward.** Every membership that currently holds `can_capture = true` — every account's own family, every peer Click member ADR-0012's backfill lit up — keeps it. The request/approve gate applies only to **new** admissions from the moment the migration ships. The new `capture_request_state` column is back-filled to `approved` for those grandfathered rows (they are, in effect, already-approved photographers) and to `none` for everyone else.

Rationale: we are pre-launch with a tiny test user base, the existing testers are mid-flow, and re-gating them would needlessly disrupt working recognition for no consent gain — consent is correctly gated from here on. The alternative — **revoke-and-require-request** (set every existing `can_capture` back to `false` and make all current photographers re-request) — was considered and **explicitly not chosen**. It is the more conservative posture and may be revisited before public launch, but for the beta the disruption is not worth it; grandfathering is the decided behaviour.

## 4. What does not change

- **No crypto or key-rotation change.** This is a membership-attribute semantics change at the RPC layer. The group-key hierarchy, the per-Click rotation rules, and the content-key model are all untouched. There is no crypto in this SQL.
- **`BackendRosterProvider` is unchanged.** It already filters the recognition union to rows where `can_capture == true` **and** `state == .active`. A member who has not been approved as a photographer simply has `can_capture == false` and is excluded from the union — the correct fail-closed behaviour, with no provider change needed.
- **The billing overlay is unchanged** (see §2.4).
- **The creator stays a photographer by construction** — `create_click` still mints `can_capture = true` for the creator.

## 5. Consequences

- **The two-sided-grant rule is honoured for every Click category.** No account becomes a biometric-processing photographer without an affirmative act — creation for the creator, an explicit request for everyone else. Symmetric Clicks no longer silently confer the role on admission.
- **A new admin surface: the photographer-request queue.** Admins of any Click now have a queue of pending photographer requests to approve or decline. For a family or peer Click this is light (a co-parent asks to be a photographer; the admin taps approve). For a school it slots naturally beside the existing asymmetric staff model.
- **A new member surface: request your photographer role.** A newly admitted member who wants to take photos under a Click now sees a "Request to be a photographer" affordance, and can see whether it is pending, approved, or declined.
- **A brief window where a new member recognises nobody under a freshly joined Click** until their request is approved — which is the correct, consent-first behaviour, not a regression. Their own family Click (where they are the creator or a grandfathered member) still works.
- **`can_capture` now means "approved photographer (or grandfathered/creator)," not "eligible by ACL shape."** A future reader of the column must know the request/approve gate, not the category shape, is what sets it for new members. The migration comments and this ADR are the record.
- **Fully reversible.** The grandfather back-fill is additive; re-coupling to the category-shape auto-grant (or to the billing licence) is a one-migration change.

## 6. Affected artifacts

- **A new migration** (the implementation; not part of this ADR's scope to write): redefine `admit_member` to set `can_capture = false` for all categories on new admissions (membership-only); add the `capture_request_state` column (with the grandfather back-fill — `approved` for existing `can_capture = true` rows, `none` otherwise); add `request_photographer_role(click_id)` (self-gated), `approve_photographer_role(click_id, account_id)` (`is_admin`-gated), the decline path, and `list_pending_photographer_requests(click_id)` (`is_admin`-gated). SECURITY DEFINER, empty `search_path`, EXECUTE granted to `authenticated` only. `create_click` is left as-is (creator stays `can_capture = true`).
- **`PROTOCOL.md` §6.2** (in the public myclick-protocol repo) — the membership state machine gains the request → approve / decline transition; landed **spec-first**, before the migration, per "protocol spec first, code second."
- **`data-model.md` §7.4** — the membership record gains `capture_request_state`; the prose notes that the photographer role is request/approve, not admission-granted.
- **iOS `ApiClient` / `ApiTypes`** — bindings for the four new RPCs and the `captureRequestState` field.
- **iOS `ClickMembersSection`** — a member's "Request to be a photographer" affordance and request status; an admin's approve/decline UI for the pending queue; a "Photographer" tag rendered on members who hold the role.
- **`BackendRosterProvider`** — **unchanged** (already filters `can_capture && active`).

## 7. Relates to

- **[ADR-0012](0012-capture-eligibility-vs-billing-licence.md)** — **superseded in part.** This ADR reverses ADR-0012's admission auto-grant (the `admit_member` category-shape grant of `can_capture = true`); a superseded-by note is added to ADR-0012. ADR-0012's eligibility-vs-billing-licence split — its core decision — survives untouched and remains in force as the deferred billing overlay.
- **[ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md)** — admission still distributes the group key (a keyed member is "active"); this ADR changes only what else admission does (no longer auto-grants the photographer role). Membership keying and the photographer role are now cleanly separate.
- **`data-model.md`** — §7.4 (membership record, gaining `capture_request_state`), §6.1 (the capture-licence rule, still the deferred overlay), §7.5 (the recognition union that filters on `can_capture`).
- **`PROTOCOL.md` §6.2** — the membership state machine the request/approve transition extends (public repo, spec-first).
- **CLAUDE.md** — the Member three-attribute model and the "two-sided grant … admins can't drop people into biometric-processing roles without consent" rule this ADR finally enforces for symmetric Clicks; the "no silent fallbacks / fail-closed" and "no direct DB access" ground rules.
