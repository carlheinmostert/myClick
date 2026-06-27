# ADR 0018 — Guardian opt-in is immediate and authoritative; the admin curates the roster by removal, not by pre-approval

*Status: Accepted (2026-06-27). A guardian opting their **own** child into a Click takes effect immediately — there is no admin pre-approval gate in front of it. The Click admin curates the recognition roster by **removal** (post-hoc), not by gatekeeping (pre-approval): a new `is_admin`-gated removal RPC lets an admin drop a recognised child from a Click, mirroring `opt_out_person`'s group-wrap cleanup but admin-gated. This **reverses** the `opt_in_person` (pending) → `approve_optin` (admin make-live) sequence as the default for cross-Click opt-in: `opt_in_person` now mints `state='approved'` directly. `approve_optin` is retained but becomes vestigial — the input side of an **optional, per-Click, off-by-default** "require approval for new children" gate that is **deferred** until a real institution needs it (not built here). Relates to [ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md) (membership key distribution rides on admin admission — the gate this decision keeps), [ADR-0015](0015-duplicate-child-enrolment-consent.md) (one canonical child per Click; the duplicate-check nudge runs at opt-in), [ADR-0012](0012-capture-eligibility-vs-billing-licence.md) and the `can_capture` two-sided grant (the pattern this decision distinguishes opt-in from), and the founding brief's [§5 "How we know who's really opting in"](../myClick_founding_brief.md). The normative `opt_in_person` / removal / `approve_optin` change is owed a `PROTOCOL.md` §6.2 update before code lands (protocol spec first, code second); the proposed delta is recorded for the public repo separately. Updates `data-model.md` §7.5.*

## Table of contents

1. [Context](#1-context)
   - [1.1 Three gates already protect a child entering the roster](#11-three-gates-already-protect-a-child-entering-the-roster)
   - [1.2 The fourth gate — admin pre-approval — added little unique protection](#12-the-fourth-gate--admin-pre-approval--added-little-unique-protection)
   - [1.3 The one real thing pre-approval did — and the discovery that complicates dropping it](#13-the-one-real-thing-pre-approval-did--and-the-discovery-that-complicates-dropping-it)
2. [Decision](#2-decision)
   - [2.1 Guardian opt-in is immediate and authoritative](#21-guardian-opt-in-is-immediate-and-authoritative)
   - [2.2 The admin gains a removal power — curation by removal, not gatekeeping](#22-the-admin-gains-a-removal-power--curation-by-removal-not-gatekeeping)
   - [2.3 The optional strict gate is deferred, not built](#23-the-optional-strict-gate-is-deferred-not-built)
3. [Honest limits](#3-honest-limits)
4. [Alternatives considered and rejected](#4-alternatives-considered-and-rejected)
5. [Consequences](#5-consequences)
6. [Legal / DPIA note](#6-legal--dpia-note)
7. [References](#7-references)

## 1. Context

A child enters a Click's recognition roster when their guardian opts them in. Until now that opt-in landed `pending` and only went live once a Click admin called `approve_optin` — a make-live state-flip (`data-model.md` §7.5; [ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md)). That is a real gate in the parent's path: a parent opts their own child into a class Click, and nothing happens until an admin gets round to approving it. We asked the plain question — *what is that gate actually protecting, and from whom?* — and the answer is "less than it looks."

### 1.1 Three gates already protect a child entering the roster

By the time a guardian can opt a child into a Click, three independent gates have already fired:

1. **You are a member.** An admin admitted you to the Click in the first place — membership key distribution rides on admin admission ([ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md)). A stranger cannot opt anyone into a Click they were never let into.
2. **You guard the child.** `is_guardian` is **server-enforced**: `opt_in_person` checks `is_guardian(person)` before it acts (`data-model.md` §7.5, the biometric self-protection rule), so no account can opt in a child it does not guard. You cannot opt in someone else's child. This is also the biometric floor described in the founding brief's [§5](../myClick_founding_brief.md): to opt a child in, that child must already be biometrically enrolled on your account — which in practice means you had physical access to that child for a fifteen-second face sweep.
3. **You consent.** The opt-in action *is* the guardian's consent. Opting in is not a request for someone else to grant something — it is the guardian exercising the lawful authority they hold over their own child's biometric.

### 1.2 The fourth gate — admin pre-approval — added little unique protection

Admin pre-approval (`approve_optin`) sat as a **fourth** gate in front of those three, and on inspection it protected almost nothing the first three did not:

- **It does not protect the child.** The child's protector is the guardian — who is the one acting. There is no party in the loop better placed than the guardian to decide whether their own child should be recognisable in this Click.
- **It does not protect the other members.** A guardian adding their own child to the roster is **the feature, not a harm** — that is precisely what a class or school Click is *for*. Adding a consenting child to a recognition roster they belong in does not expose or endanger the other members.
- **It does not stop abuse.** The abuse it might seem to stop — opting in a child you don't guard — is **already blocked** by `is_guardian` (gate 2), server-side, before `approve_optin` is ever reached.

It is worth being precise about why opt-in is *not* the same shape as the `can_capture` two-sided grant. The two-sided grant exists because `can_capture` puts a person into a biometric-**processing** role — and you must not be able to push someone into processing other people's biometrics without their explicit acceptance ([ADR-0012](0012-capture-eligibility-vs-billing-licence.md); the `is_admin` proposes / member accepts pattern). Opt-in is the **opposite direction of consent**: it is consent flowing **from** the guardian, about their **own** child. There is nothing for an admin to "accept" — the consenting party has already spoken. Modelling opt-in as a thing an admin grants inverts who holds the authority.

### 1.3 The one real thing pre-approval did — and the discovery that complicates dropping it

Pre-approval did do **one** real thing: it gave the admin **roster control**. Because `opt_out_person` is **guardian-only** (only a guardian can remove a child they guard — `data-model.md` §7.5), an admin who is *not* a child's guardian has, today, **no way to remove that child from the Click**. The only lever the admin held over the roster was the right to *refuse to let a child in*. Take the pre-approval gate away naively — just make opt-in immediate and change nothing else — and the admin is **stranded with no roster control at all**: a school could no longer remove, say, a departed student; only that student's parent could. That is a worse outcome than the gate we are removing.

So the decision below is deliberately **not** "drop the gate." Dropping the gate is half the change. The other half is giving the admin a removal power, so that curation moves from *before* the fact (gatekeeping) to *after* it (removal).

## 2. Decision

**A guardian opting their own child into a Click is immediate and authoritative — no admin pre-approval. The admin curates the recognition roster by removal (post-hoc), not by gatekeeping (pre-approval).**

Three parts.

### 2.1 Guardian opt-in is immediate and authoritative

`opt_in_person` mints `state='approved'` **directly**. The guardian's device, as an admitted keyed member, writes the per-person `.group` content-key wrap under the Click group key at the same moment (it already does this — the wrap was always written by the guardian at opt-in, never by the admin at approval; `data-model.md` §7.5). With the wrap written and the opt-in approved, the child is in the roster as soon as the call returns. There is no pending state for a guardian's own-child opt-in, and no waiting on an admin. The three gates of §1.1 are the whole consent story.

This applies to the cross-Click case (guardian ≠ admin) as well as the family-Click case (guardian = admin, which already auto-approved inline via `enrol_person` / the `EnrolmentBackendWriter` path). Both paths now reach `approved` without a separate admin step.

### 2.2 The admin gains a removal power — curation by removal, not gatekeeping

A **new `is_admin`-gated removal RPC** lets an admin drop a recognised child from a Click's roster. It mirrors `opt_out_person`'s cleanup — it removes the opt-in **and** the person's `.group` content-key wraps for that Click, and triggers the same group-key rotation a removal triggers — but it is **admin-gated** rather than guardian-only. This is the roster-control lever §1.3 showed the admin would otherwise lose: a school can remove a departed student; the admin who runs the Click can keep the roster accurate without needing each parent to act.

Removal is **forward-only**, the same honest limit as the rest of the system: removing a child rotates the key and STOPs future recognition and future shared copies for them within seconds, but it **cannot reach into copies already streamed or already in other members' Photos**. "I removed them" means "from here on," not "retroactively" — stated plainly in copy, as revocation already is.

The admin therefore curates the roster by **removal**, post-hoc. The default posture is permissive: a guardian's consenting opt-in goes live immediately, and the admin trims the roster afterward if something doesn't belong.

### 2.3 The optional strict gate is deferred, not built

There is exactly one thing removal cannot do that pre-approval could: **prevent a brief exposure window.** A child opted in by, say, a staff member for a non-student could appear in **one** streamed or captured photo before the admin notices and removes them. This is a contrived edge — it requires a *member* (already admin-admitted), opting in a child they *genuinely guard* (already past `is_guardian`), into a Click where they don't belong, in the seconds before an admin curates — but it is a real, if narrow, difference.

For the rare institution that wants the stricter posture, the design leaves room for an **optional, per-Click, off-by-default "require approval for new children" gate**: when a Click turns it on, a new child's opt-in lands `pending` and an admin must `approve_optin` to make it live — exactly today's behaviour, but opt-in per Click rather than the universal default. This is **deferred, not built**. We add it when a real institution asks for it, not before. `approve_optin` is retained as the input side of that future gate; it is vestigial until the gate exists.

## 3. Honest limits

- **The brief exposure window is real, if narrow.** Curation-by-removal cannot prevent a single pre-removal photo of a wrongly-opted-in child. We accept this for the default (permissive) posture and offer the optional strict gate (§2.3) to anyone who can't. We do not pretend removal is retroactive.
- **Removal is forward-only.** It cannot recall already-streamed or already-saved copies — the same limit as group-key revocation everywhere in the system.
- **The admin's removal power is real power over another family's child.** An admin can remove a child a guardian opted in. That is the intended roster-control lever, but it is asymmetric power and must be surfaced honestly: a guardian can re-opt-in (their consent is authoritative), and a removal-then-re-opt-in loop is a governance conversation between a family and a Click, not a technical contest. We are not building remove-lock or eviction policy here; if a Click needs that, it is a later, named slice.

## 4. Alternatives considered and rejected

- **Keep admin pre-approval as the default (the status quo).** Rejected: it adds a gate in the guardian's own-child path that protects nothing the three existing gates don't (§1.2), inverts who holds consent authority (the guardian, not the admin), and adds latency and a pending-limbo state to the most common, most legitimate action in the product. The legitimate use case (a parent adding their own child) and the gate's worst-case fraud (a parent adding their own child) produce the same outcome — so gating it by default is friction without protection.
- **Drop pre-approval and give the admin nothing (naive removal of the gate).** Rejected: strands the admin with **no** roster control, because `opt_out_person` is guardian-only (§1.3). A school could not remove a departed student. Strictly worse than what we have.
- **Make `opt_out_person` itself admin-callable (overload the existing RPC).** Rejected in favour of a **separate** `is_admin`-gated removal RPC: the guardian-only removal and the admin removal have different authorisation, different audit meaning ("a parent took their child out" vs "an admin curated the roster"), and should not be conflated on one RPC. A distinct RPC keeps the two acts legible. (No exception-driven control flow; idempotent, role-checked RPCs.)
- **Build the optional strict gate now.** Rejected as premature: no institution has asked for it, the edge it closes is contrived, and building unused governance machinery ahead of a real requirement is gold-plating. We leave the seam (`approve_optin` retained, a per-Click flag is a small additive migration when needed) and defer.

## 5. Consequences

- **Simpler UX — no pending state for own-child opt-in.** A guardian opts their child in and the child is in the roster immediately. The "waiting for the admin to approve" limbo disappears from the common path. This is a strictly better parent experience and matches the brief's "as frictionless as joining a class WhatsApp group" framing.
- **The admin gains a removal power.** Curation moves from before the fact to after it. The admin can keep a Click's roster accurate (remove departed students, trim mistakes) without depending on each guardian to act — closing the §1.3 gap that guardian-only `opt_out_person` left.
- **A new forward-only exposure edge.** A wrongly-opted-in child could appear in one pre-removal photo (§2.3, §3). Accepted for the default posture; the optional strict gate is the escape hatch for institutions that can't accept it.
- **`approve_optin` becomes vestigial/optional.** It is no longer in the default opt-in path. It survives as the input side of the deferred per-Click strict gate. Retained, not deleted — deleting it would mean re-adding it when the strict gate is built.
- **`opt_out_person` is unchanged; a new admin-remove RPC is added.** The guardian-only removal stays; the admin removal is additive (a new RPC + the group-wrap cleanup + rotation, `is_admin`-gated). No existing caller changes behaviour except `opt_in_person`'s landing state.
- **Protocol and copy debt owed by this change.** `PROTOCOL.md` §6.2 (the public repo, on hold) needs the opt-in-mints-approved + admin-remove + `approve_optin`-demoted delta; the founding brief's §5 "Layer 3" framing (admin approval as a soft pre-approval spot-check) is updated to the curate-by-removal model in the same change set (the triggering feature ships its own brand and protocol updates).

## 6. Legal / DPIA note

The lawful basis for a child entering a Click's recognition roster is **the guardian's consent for their own child** (POPIA s.11 special-personal-information consent / GDPR Art. 9 explicit consent, given by the holder of parental responsibility). The opt-in action is that consent; it does not require, and is not strengthened by, a third party's pre-approval. Server-enforced `is_guardian` is the technical guarantee that only a guardian can give it. This is consistent with the brief's [§5](../myClick_founding_brief.md) position that the biometric-plus-ACL self-protection model — not identity verification of the opting-in parent — carries the legal robustness, and that the rare adversarial case (custody disputes) is handled by the co-parent claim / biometric-pause flow, not by gating every opt-in.

The **optional institutional strict gate** (§2.3), where built, is the **school's controller-side record** — an institution that turns it on is recording its own duty-of-care review of who joins its roster, exactly the "soft spot-check, not authoritative verification" the brief already describes. It is the school acting as a controller over its own roster, not a consent gate over the guardian's own-child consent. The default product makes no such claim and asserts no such review.

## 7. References

- [ADR-0011 — Click membership key distribution rides on admin admission](0011-click-membership-key-distribution-rides-on-admin-admission.md) — the membership gate this decision keeps as gate 1.
- [ADR-0012 — Capture eligibility vs billing licence](0012-capture-eligibility-vs-billing-licence.md) — the `can_capture` two-sided grant this decision distinguishes opt-in from.
- [ADR-0015 — One canonical child enrolment per Click](0015-duplicate-child-enrolment-consent.md) — the in-Click duplicate-check nudge that runs at opt-in time.
- `data-model.md` §7.5 — opt-in / opt-out / roster RPC family (updated by this ADR).
- `docs/myClick_founding_brief.md` §5 "How we know who's really opting in" — the three-layer self-protection model (Layer 3 reframed by this ADR).
- `PROTOCOL.md` §6.2 (public myclick-protocol repo, on hold) — opt-in flow; the proposed delta is recorded for separate application.
