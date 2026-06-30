# ADR 0025 — The photographer role is request-and-approve, never auto-granted on admission

*Status: Accepted (2026-06-30). Fixing the everyone-blurred dark state ([ADR-0012](0012-capture-eligibility-vs-billing-licence.md)), migration `0026` over-corrected: admitting a member to a symmetric (family/peer) Click AUTO-GRANTED `can_capture = true`. That lit recognition up, but it also meant being **let into** a Click silently made you a photographer — running the biometric recognition pipeline under that Click — with no request and no consent step. The founding-brief domain model is explicit that the photographer role is a **two-sided grant** (a member must explicitly accept) precisely so admins cannot drop people into a biometric-processing role without consent. This ADR restores that boundary: admission grants **membership only** (`can_capture` starts `false` in every category, the `create_click` creator excepted), and the photographer role is **requested by the member and approved by an admin**. Existing grants are **grandfathered** — no migration revokes any current `can_capture`. The flow is **decoupled from billing**: it does not consult the licence gate, and `propose_capture` / `accept_capture` (the parked billing overlay from `0007`) are untouched. Relates to [ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md), [ADR-0012](0012-capture-eligibility-vs-billing-licence.md), `data-model.md` §6.1 / §7.4, `PROTOCOL.md` §6.2 (the membership state machine — owed follow-up, separate public repo), and migration `0058_photographer_role_request_and_approve.sql`.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [What `can_capture` means now](#3-what-can_capture-means-now)
4. [Grandfathering existing grants](#4-grandfathering-existing-grants)
5. [Decoupled from billing](#5-decoupled-from-billing)
6. [Consequences](#6-consequences)
7. [Reversibility](#7-reversibility)
8. [Relates to](#8-relates-to)

## 1. Context

The photographer role in myClick is `Membership.can_capture = true`: "this account takes photos **under** this Click." Capturing under a Click runs the on-device recognition pipeline — it processes faces, recognises the Click's opted-in people, and obscures the rest. It is a biometric-processing role, and the founding brief (CLAUDE.md, "Member") makes it a **two-sided grant** on purpose: *an admin proposes, the member must explicitly accept*, because "admins can't drop people into biometric-processing roles without consent" (the POPIA s.11 / GDPR legitimate-interest correctness hook).

[ADR-0012](0012-capture-eligibility-vs-billing-licence.md) was fixing a different, severe bug: recognition was 100% dark — even an account's own family — because the only path that set `can_capture` (`accept_capture`) was gated on a billing licence that no account holds (no billing is wired yet). To light recognition up, migration `0026` made `admit_member` set `can_capture` by the Click's category: peer & family (symmetric) → `true`, school (asymmetric) → `false`.

That worked for the dark-recognition bug, but it conflated two things. Being **admitted** to a Click (membership) and being a **photographer** under it (`can_capture`) became the same act for a symmetric Click. A parent admitted to a class peer Click silently became a photographer — no request, no consent moment, just a side effect of being let in. That is exactly the boundary the two-sided-grant rule exists to protect, and `0026` quietly crossed it.

## 2. Decision

**Admission grants MEMBERSHIP ONLY. The photographer role is request-and-approve.**

- **`admit_member`** flips `pending → active` and sets **nothing else**. `can_capture` starts `false` for **every** category — peer, family, school alike. Being let into a Click does not make you a photographer.
- **`request_photographer_role(click_id)`** — the **member** asks for the role (self-scoped, `is_member`-gated). Stamps `capture_request_state → requested`. It does **not** flip `can_capture`.
- **`approve_photographer_role(click_id, account_id)`** — an **admin** grants it (`is_admin`-gated): flips `can_capture = true` and stamps `capture_request_state → approved`. It grants **only** on an outstanding `requested` from an active member — an admin can approve a request that was made, never conjure the role onto a member who never asked (that would re-open the consent gap).
- **`decline_photographer_role(click_id, account_id)`** — an **admin** turns a request down: stamps `declined` **without** granting `can_capture`. The member may request again later.
- **`list_pending_photographer_requests(click_id)`** — the admin's approve/decline queue, `is_admin`-gated inside the query (a non-admin gets an empty result), returning each requester's group-key-sealed member-name ciphertext so the admin sees **who** is asking.

The **one exception** is unchanged from `0023`/`0026`: **`create_click` keeps the creator at `can_capture = true`.** The creator is the owner/admin of a Click they just made, a photographer under it by construction — there is no one to request from.

A durable `membership.capture_request_state` column (`none` | `requested` | `approved` | `declined`, default `none`) tracks the cycle so it survives reload, a member can't double-request while one is pending, and a declined member can ask again. `list_click_members` returns it so each surface — the member's own "requested, waiting" state and the admin's inline view of who's asking — reads the same source of truth.

## 3. What `can_capture` means now

After this ADR, `can_capture = true` means **eligibility AND the member's own consent to the role**: the member asked for it (`request_photographer_role`) and an admin granted it (`approve_photographer_role`). It is no longer something that happens *to* you when you're admitted.

It still does **not** mean "licensed to fire the shutter." That remains the separate, deferred billing overlay ([ADR-0012](0012-capture-eligibility-vs-billing-licence.md) §3): a future StoreKit gate on whether an *eligible* photographer may actually capture under a non-family Click. Two distinct layers stay distinct — **role** (this ADR: requested + admin-approved, free) and **licence** (the parked billing overlay, untouched).

## 4. Grandfathering existing grants

This migration **revokes nothing**. Every membership that already holds `can_capture = true` — every creator, and every peer/family member that `0026`'s admission and backfill made a photographer — **keeps it**. There is no destructive `UPDATE` anywhere in `0058`; it changes only the **forward** behaviour (new admissions no longer auto-grant) and adds the request/approve machinery.

This is deliberate. Re-deriving and revoking the grandfathered grants would surprise existing beta members mid-stream — a parent who has been a photographer in their class Click would suddenly find they aren't, with no action on their part. Tightening those grants is a separate, deliberate decision for the founders, not a silent side effect of this change. If they choose to, a later migration can recompute and reset `can_capture` for the affected memberships and ask those members to re-request — but that is its own named act with its own user-facing communication, out of scope here (see [Reversibility](#7-reversibility)).

## 5. Decoupled from billing

The request/approve flow does **not** call `_licence_applies_to_click` and does **not** touch any licence machinery. `propose_capture`, `accept_capture`, `apply_capture_licence`, and `_licence_applies_to_click` stay exactly as `0007` left them — the parked billing overlay ([ADR-0012](0012-capture-eligibility-vs-billing-licence.md) §3). Granting the photographer **role** is free; the **shutter-licence** gate returns later as a separate billing layer when a paid tier ships with StoreKit. Keeping the two apart is the whole point: a consent step (this ADR) must not be entangled with a payment step (deferred).

No crypto changes. The photographer role is a membership attribute; the key hierarchy, group keys, and rotation are unaffected. This is an RPC-layer semantics change, recorded here per the "decisions logged as ADRs" rule. The `BackendRosterProvider` recognition union is **deliberately untouched** — it already keeps only `can_capture && active` Click memberships, so it now simply excludes members who haven't been approved as photographers, which is the correct fail-closed behaviour.

## 6. Consequences

- **The consent boundary is restored.** A member is never a photographer without having asked and been approved. Being admitted to any Click — symmetric or asymmetric — grants membership, nothing more.
- **All categories are uniform.** Peer, family, and school admissions all grant membership only. The school Click's asymmetry is no longer special-cased at admission; *every* Click now requires the request/approve step to become a photographer (the creator excepted).
- **Recognition stays lit for existing members** because their grants are grandfathered. A freshly-admitted member must request + be approved before they recognise anyone under that Click — fail-closed and correct.
- **`can_capture` carries consent, not just eligibility.** Any reader of the column must know it now means "requested + admin-approved" (plus grandfathered legacy grants), and that the licence overlay is still a separate, later gate.
- **One new durable column** (`capture_request_state`) and four new RPCs; the existing billing RPCs are untouched and continue to exist as the parked overlay.

## 7. Reversibility

Fully reversible. To return to `0026`'s auto-grant-on-admission, a one-migration change re-adds the category-based `can_capture` set to `admit_member` and drops (or ignores) the request RPCs; the `capture_request_state` column can stay as a harmless additive column. No data is lost — `0058` never cleared a grant.

Conversely, to **tighten** the grandfather (revoke legacy auto-grants and require everyone to re-request), a later migration recomputes `can_capture` for the affected memberships, resets it to `false`, and stamps `capture_request_state = none` — a deliberate, communicated act, not part of this change.

## 8. Relates to

- **Migration** — [`supabase/migrations/0058_photographer_role_request_and_approve.sql`](../../supabase/migrations/0058_photographer_role_request_and_approve.sql) (the implementation; redefines `admit_member` and `list_click_members`, adds `capture_request_state` + the four request/approve/decline/list RPCs). **Not yet applied** to any database — Carl applies it to the Supabase staging branch after review.
- **[ADR-0012](0012-capture-eligibility-vs-billing-licence.md)** — capture eligibility vs the deferred billing licence. This ADR builds directly on it: `0012` decoupled eligibility from billing and (as a side effect) auto-granted on admission; `0025` re-separates the *role* from *admission* via request-and-approve, leaving `0012`'s billing overlay parked and untouched.
- **[ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md)** — admission distributes the group key. Admission still does that and now also grants **only** membership (no photographer role).
- **`PROTOCOL.md` §6.2** — the membership state machine. The request-and-approve transitions for the photographer role belong in the normative spec; that update is an **owed follow-up** in the separate public `myclick-protocol` repo (not in this worktree), per the "protocol spec first" rule recorded here.
- **`data-model.md`** — §6.1 (the photographer role is request-and-approve; `can_capture` means eligibility-and-consent) and §7.4 (the new RPC rows + `admit_member` granting membership only).
- **CLAUDE.md** — the "Member" domain model (the two-sided `can_capture` grant) this ADR restores; the "no silent fallbacks / fail-closed" and "decisions logged as ADRs" ground rules.
