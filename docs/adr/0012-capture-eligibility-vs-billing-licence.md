# ADR 0012 — Capture eligibility follows the ACL; the billing licence is a deferred overlay

*Status: Accepted (2026-06-21). **Superseded in part by [ADR-0025](0025-photographer-role-request-and-approve.md) (2026-06-30):** the admission **auto-grant** half of this ADR — `admit_member` (migration `0026`) setting `can_capture = true` for every admitted member of a family/peer Click — is reversed. Admission now grants membership only; for new admissions `can_capture` starts `false` in every category, and a member becomes a photographer by an explicit request that an admin approves (member-requests / admin-approves). The **eligibility-vs-billing-licence split this ADR's core decision establishes survives untouched** and remains in force as the deferred billing overlay. **Amended 2026-08-04 by [ADR-0042](0042-flow-pricing-photographer-metered.md) — three things at once. (1) §6.1's rule that "`free_personal` is family-only; `paid` is any Click" NO LONGER HOLDS: `free_personal` is now the dated signup trial, granting ANY Click while its 30-day window is open and nothing once it closes; a `paid` PHOTOGRAPHER licence grants any Click, and a `paid` STREAMING licence grants none. There is no permanent free capture right any more. (2) §6's open monetisation question is DECIDED — the paid tier is the R99 Photographer licence with its Flow meter, and receiving is the R49 Streaming licence. (3) §3's deferred overlay has RETURNED, and it lands at the shutter's DISTRIBUTION end: the licence is checked on the functions that publish and upload a photo, never on `can_capture`, so a lapsed account still takes photos, still recognises its own people and still blurs strangers — only sending stops. The eligibility-vs-billing split this ADR establishes is untouched, and is exactly what let the overlay land without blurring a parent's own children over an unpaid invoice.** Original text follows. Building the recognition union end-to-end, the camera recognised NOBODY — even an account's own family — because `can_capture` was `false` on every membership in the database. The cause was that the only path that grants `can_capture` (`accept_capture`) was gated on a billing licence that no account ever holds, because no billing machinery is wired in the product yet. This ADR decouples capture ELIGIBILITY (who may be a capturer in a Click, by the Click's ACL shape) from capture LICENCE (a future billing gate on firing the shutter), so recognition lights up in the beta while the licence machinery stays in place untouched as the future billing overlay. Relates to [ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md), `data-model.md` §6.1 / §7.4, and migration `0026_capture_eligibility_by_acl.sql`.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [What stays in place (the deferred billing overlay)](#3-what-stays-in-place-the-deferred-billing-overlay)
4. [Consequences](#4-consequences)
5. [Reversibility](#5-reversibility)
6. [The open monetization question, deferred to the founders](#6-the-open-monetization-question-deferred-to-the-founders)
7. [Relates to](#7-relates-to)

## 1. Context

Recognition in myClick is the premises-scoped **union** of every Click the photographer can capture under (`data-model.md` §7.5; the founding brief's "recognition is computed from photographer identity, automatically"). On-device, `BackendRosterProvider` lists the caller's Clicks and keeps only the rows where `can_capture == true` **and** `state == .active`. A Click that contributes nothing because `can_capture` is `false` is silently excluded from the union, and its people are blurred — the correct fail-closed behaviour given the inputs.

Wiring the union up end-to-end, the camera recognised **nobody — not even an account's own family**. The roster was always empty. The root cause was in the data, not the provider: **`can_capture` was `false` for every membership in the database**, for two reasons, both introduced in migration `0007`:

1. **`create_click` hard-coded the creator's membership to `can_capture = false`.** Even the person who just made the Click — its owner and admin — was not a capturer under it.
2. **`accept_capture` only flips `can_capture = true` when `_licence_applies_to_click()` passes** — the deferred capture-licence rule (§6.1: a `free_personal` licence is valid only for the family Click; a `paid` licence is valid for any Click). **No billing, StoreKit, or licence machinery is wired in the product yet**, so no licence ever exists, so the predicate never passes, so `can_capture` was **never granted anywhere**.

The net effect: recognition was 100% dark. Every face — including a parent's own enrolled children in their own family Click — was blurred, because the photographer held no `can_capture` Click to recognise against.

The deeper problem is that **one column, `can_capture`, was carrying two different ideas at once**: "is this account *allowed* to be a capturer in this Click?" (an access-control question, answerable today) and "may this capturer *actually pay-gate fire the shutter* under a non-family Click?" (a billing question, deferred until there is a paid tier). Tying the first to the second meant the unbuilt billing gate silently switched off all of recognition.

## 2. Decision

**Split the two ideas. `can_capture` now reflects capture ELIGIBILITY — the Click's ACL shape — decoupled from the deferred billing licence.**

Capture eligibility follows the symmetric-vs-asymmetric Capturer ACL the domain model already describes (CLAUDE.md, "Capturer ACL"):

- **family** (symmetric): the creator/owner and any admitted adult member are eligible -> `can_capture = true`.
- **peer** (symmetric cohort — family parent group, braai crew, class-parent group): every active member (creator + admitted) is eligible -> `can_capture = true`.
- **school** (asymmetric institutional): the creator/admin is eligible -> `can_capture = true`; **other** admitted members are **not** eligible by default -> `can_capture = false`. Capture for selected staff is granted later via the two-sided propose/accept flow (an admin proposes, the member accepts) — out of scope for this change; those members stay `false` until then.

Concretely, migration `0026_capture_eligibility_by_acl.sql` makes three changes (and touches nothing else):

- **`create_click`** mints the creator's membership with `can_capture = true` for all categories — the creator is always the owner/admin, capture-eligible under their own Click whatever its ACL shape. (Based on the latest `create_click`, migration `0023`, which takes the name as base64 ciphertext.)
- **`admit_member`** sets `can_capture` by the Click's category when flipping a pending member to active: peer & family -> `true`; school -> `false`. (Based on the latest `admit_member`, migration `0017`.)
- **A backfill** grants `can_capture = true` to every active member of an existing family- or peer-category Click (idempotent; school memberships untouched), so already-created Clicks — every account's own family — light up immediately.

The result is an invariant the recognition union can rely on: **an active member of a symmetric Click is capture-eligible, and an account's own family Click always recognises its own people.**

## 3. What stays in place (the deferred billing overlay)

The capture-LICENCE machinery is **not deleted**. `_licence_applies_to_click`, `apply_capture_licence`, `propose_capture`, and `accept_capture` stay exactly as they are. They simply stop being the gate for capture **eligibility** in the beta.

They return as the **billing overlay** when a paid tier ships with StoreKit: a future gate on whether an *eligible* capturer may actually fire the shutter under a non-family Click (the §6.1 rule — `free_personal` is family-only; `paid` is any Click). Eligibility (an ACL question, answered now) and licensing (a billing question, answered later) are two distinct layers; this ADR establishes the first and parks the second.

This keeps the protocol-and-data-flow honest: nothing about the key hierarchy, group keys, or rotation changes; this is a membership-attribute semantics change at the RPC layer, recorded here per the "protocol spec first / decisions logged as ADRs" rule.

## 4. Consequences

- **Recognition lights up in the beta.** A parent's own family Click recognises their own children; a peer Click recognises its admitted members' opted-in children. The everyone-blurred dark state caused by the unbuilt billing gate is gone.
- **The school Click stays correctly asymmetric.** Admitting a parent to an 800-parent school Click does **not** make them a capturer. Only the admin (at create time) and admin-selected staff (via propose/accept) capture — the property that makes the large school Click safe.
- **`can_capture` now means "capture-eligible by ACL," not "licensed to capture."** Any future reader of the column must know the licence overlay is a separate, later gate. The migration comments and this ADR are the record.
- **No change to crypto or key distribution.** `admit_member` still only flips membership state (and now eligibility); the admin device still distributes the group key (ADR-0011). There is no crypto in SQL.

## 5. Reversibility

Fully reversible. The licence machinery is intact, so re-coupling eligibility to the billing licence is a one-migration change: have `admit_member` / `create_click` defer to `_licence_applies_to_click` again (or introduce a separate `can_capture_licensed` column and gate the shutter on it client-side), and stop the ACL-shape grant. No data is lost — `can_capture` having been set `true` by eligibility is a strict superset of what the licence gate would have granted, and a tightening migration can recompute it from category + licence at any time. The backfill is idempotent and additive; nothing it set is destructive.

## 6. The open monetization question, deferred to the founders

This ADR deliberately does **not** decide what the paid tier ultimately gates. It establishes only that **eligibility is free and follows the ACL**, and that **licensing is the future paid layer**. What the paid layer actually charges for is a product/monetization decision for Carl and Cat, not an engineering one. The candidate answers the licence overlay leaves open include:

- **The shutter under non-family Clicks** — family capture is free forever; capturing under a peer or school Click requires a paid seat (the closest reading of the current §6.1 rule).
- **Seats for institutions** — the school buys N paid seats and assigns them to staff (the §6.2 school flow), with parents free.
- **Capacity / features** rather than the capture act itself — e.g. number of Clicks, Mode B batch import, premises count — leaving all capture free and charging for scale.

Whichever the founders choose, it slots into the *licence overlay* this ADR preserves; none of them require re-coupling capture **eligibility** to billing. The decision is parked here so the beta can ship with recognition working and monetization unresolved.

## 7. Relates to

- **Migration** — [`supabase/migrations/0026_capture_eligibility_by_acl.sql`](../../supabase/migrations/0026_capture_eligibility_by_acl.sql) (the implementation; based on `create_click` from `0023` and `admit_member` from `0017`).
- **[ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md)** — admission distributes the group key; this ADR adds that admission also sets capture eligibility by ACL. "Active" already meant "keyed" (ADR-0011); it now also means "capture-eligible if the Click is symmetric."
- **`data-model.md`** — §6.1 (the capture-licence rule, now the deferred overlay), §7.4 (Click and membership), §7.5 (the recognition union that filters on `can_capture`).
- **CLAUDE.md** — the Capturer ACL (symmetric vs asymmetric) domain model this eligibility rule encodes; the "no silent fallbacks / fail-closed" and "decisions logged as ADRs" ground rules.
