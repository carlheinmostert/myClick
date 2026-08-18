# ADR 0059 — Removing an Organisation member deletes the record

*Status: Accepted (2026-08-14). **Amended 2026-08-18 (founder decision A41): §4's limit 1 is
SUPERSEDED, and the alternative §7 rejected — writing the subject's address into `public.audit_log`
— WAS ADOPTED.** There is **one** audit log now. Migration `0133` merged `organisation_audit_log`
into `public.audit_log` under an `audience` column (`operator` | `organisation` | `click`) and
dropped the second table. Carl: *"there's only one audit log. I never approved a separate audit log
for an organization."* The structural reason is that audit is owed to accounts in **no** Organisation
at all — somebody who just bought a licence on Apple — and a table keyed on a NOT NULL
`organisation_id` can never hold that person's row, so an organisation-only log was the wrong shape
rather than merely a duplicate. A removed member's `subject_address` therefore lands in
`public.audit_log`, and the erasability distinction limit 1 rested on **was never real**: neither
table was ever erasable, and nothing has ever deleted an audit row in this schema. What justifies
retaining the address is the carve-out settled on 2026-08-17
([ADR-0057 §8](0057-organisation-records-a-members-contact-address.md#8-what-is-owed-the-members-own-view-of-it-and-their-erasure-right))
— erasure clears the **transactional** environment; the **audit** environment is retained for
child-safety traceability and is never used to contact anybody. The address is held
**indefinitely, until a retention policy is decided**: §5's obligation is undischarged, no period is
invented here either, and it is backlogged as A42. See
[§4.1](#41-amendment-2026-08-18-a41-the-two-logs-merged-and-limit-1-is-superseded).*

*Status note retained from:* **Accepted** (2026-08-14) — founder decision, taken in session as stack item A29. Removing
somebody from an Organisation **DELETES their `organisation_membership` row** instead of stamping
`state = 'removed'` and leaving it standing forever with a Reinstate button beside it. Carl: "It's a
UI menace. I want the record removed. It's easy enough to re-invite them." This **supersedes the
2026-07-27 terminal-removal decision**, whose enforcement mechanism — `accept_organisation_invitation`
refusing a `'removed'` account on any token — a deleted row cannot carry. What replaces it is that
**removal itself cancels every live invitation addressed to the address the Organisation had on
record**, in the same transaction; that guarantee is real but **not total**, and the copy says so.
`reinstate_organisation_member` is **retired** to an always-raise stub; re-admission is an ordinary
invitation. **The audit row keeps the person's name** — the subject's recorded address is captured at
write time onto `organisation_audit_log`, and onto nothing else — which is the second founder
decision here and the thing that makes the delete survivable. **A retention period for those audit
rows is OWED and deliberately not invented** ([§5](#5-what-is-owed)). Amends
[ADR-0057](0057-organisation-records-a-members-contact-address.md) §6, §8 and §9, and
[ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md)'s removal
semantics. Implemented by migration `0128` plus the canonical function files (ADR-0050). No key, no
ciphertext and no boundary moves; there is no `PROTOCOL.md` change.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 Removal deletes the membership row](#21-removal-deletes-the-membership-row)
   - [2.2 Removal cancels their live invitation, and that is not total](#22-removal-cancels-their-live-invitation-and-that-is-not-total)
   - [2.3 Reinstatement is retired](#23-reinstatement-is-retired)
   - [2.4 The second press raises](#24-the-second-press-raises)
   - [2.5 The vestigial column stays](#25-the-vestigial-column-stays)
3. [The one-shot purge, and why it is mandatory](#3-the-one-shot-purge-and-why-it-is-mandatory)
4. [The audit row keeps the person's name](#4-the-audit-row-keeps-the-persons-name)
   - [4.1 Amendment 2026-08-18 (A41): the two logs merged, and limit 1 is superseded](#41-amendment-2026-08-18-a41-the-two-logs-merged-and-limit-1-is-superseded)
5. [What is owed](#5-what-is-owed)
6. [What this costs](#6-what-this-costs)
7. [Alternatives considered and rejected](#7-alternatives-considered-and-rejected)
8. [Relates to](#8-relates-to)

---

## 1. Context

`remove_organisation_member` stamped `state = 'removed'` and `removed_at`, and left the row where it
was. [ADR-0057](0057-organisation-records-a-members-contact-address.md) §6 kept the recorded address
on it as well, on the reasoning that the removed row is the one an administrator reads to work out
who they just ejected. `reinstate_organisation_member` was the only way back, and the console rendered
removed people on the Members table specifically so that button had somewhere to live.

The result is that an Organisation's Members table accumulates, permanently, every person who has ever
been removed from it. A school that runs for three years and turns over its parent body has a roster
of people who are not in it, mixed into the roster of people who are, distinguished only by a Standing
word. Nothing prunes it and nothing ever will: there is no expiry, no archive view and no sweep.

That is the problem the founder named, and the fix he asked for is the simple one:

> "It's a UI menace. I want the record removed. It's easy enough to re-invite them."

The change is small in the database and large in what it removes from the design. Three things had to
move with it, and each is a decision rather than a mechanical consequence.

## 2. Decision

### 2.1 Removal deletes the membership row

`remove_organisation_member` keeps its admin gate, its organisation-row lock, its last-admin guard and
founder decision D1's seat sweep **verbatim**. The sweep still returns every organisation seat the
account held and still releases any sponsorship riding on one through the shared helper. What changes
is the final write: `delete from public.organisation_membership` where the row used to be updated.

The delete lands **after** the sweep. That is not a correctness requirement — the sweep and the release
helper read the account, never the membership row — but it keeps the row alive for every read that
precedes it, so a future guard added to either behaves the way its author expects.

Founder decision **D8** is unaffected. The active-membership guard in `sponsor_stream_seat` and in the
organisation arm of `assign_licence` reads `state = 'active'` **on a row that must exist**, so a
deleted row fails it exactly as a flagged one did. D1's sweep stays an invariant rather than a one-shot.

### 2.2 Removal cancels their live invitation, and that is not total

**This is the load-bearing half of the change, and skipping it would have been a security regression.**

The 2026-07-27 decision made removal terminal, and its whole enforcement was one branch in
`accept_organisation_invitation`: a `'removed'` membership row is refused on **any** token, however
fresh. A deleted row cannot carry that refusal. Without something in its place, a member who was
removed while still holding an unredeemed invitation to their own address simply presents it and is
readmitted — **with no admin act at all**, which is the exact outcome the 2026-07-27 decision exists
to prevent.

So `remove_organisation_member` now, in the same transaction, revokes every **live** invitation whose
`addressee_email` matches the address the Organisation had on record for that member. It delegates to
`revoke_organisation_invitation` rather than writing `revoked_at` itself: that is the one writer of
that column, so the cancellation is audited the way an admin's own Cancel is, and any seat held for
the invitation returns to the pool through `_organisation_invitation_is_live` going false — the same
predicate, not a second copy of it.

**It is not a total guarantee, and no copy anywhere may imply that it is.** The match is on the
**recorded** address. Two gaps follow directly and both are real:

- A member who joined with **no confirmed address** has nothing recorded, so there is nothing to match
  on and any invitation they hold survives the removal.
- A member invited at a **second address they also control** is not matched either.

The console's removal dialog names the first gap in words when the row says there is no address on
record — and, following the same discipline the seat count already uses, says nothing at all when the
row could not be read, because a reassurance reached by guessing is worse than one omitted.

Only **addressed** invitations can match, which is correct as well as incidental: a cohort link names
nobody, so it is not "their" invitation to cancel. A22 retired minting them and `0123` revoked the
live ones, so there are none left in any case.

### 2.3 Reinstatement is retired

`reinstate_organisation_member` becomes an always-raise stub, the same shape `create_organisation` and
`create_organisation_invitation` already use for retired functions: the signature is kept so a stale
client gets a sentence rather than "function does not exist", and the ACL is restated so retirement
cannot quietly widen it.

There is nothing left for it to do. There is no state to flip, no `removed_at` to clear, and no role to
normalise. Re-admission is `invite_organisation_members_by_email` — the same act as admitting anybody
else, with the same two-sided proof of the address, and it lands them as `member` by default, which is
the safe default reinstatement used to enforce by hand. A departed admin still cannot recover
governance by being let back in.

The console loses the Reinstate control, `reinstateMember`, `reinstateOrganisationMember` and the
`reinstate` dispatch branch. It **keeps** `AUDIT_ACTION_LABELS["organisation.member_reinstated"]`:
historic audit rows still carry that action, and the label lookup falls through to the raw action
string, so deleting the entry would render `organisation.member_reinstated` on screen. An act nobody
can perform any more is not an act that never happened.

### 2.4 The second press raises

Under the soft flag there were two prior states and they were treated differently: no membership row
raised, an already-removed member returned silently as an idempotent no-op. The delete collapses them
into one state, and **the raise is the arm that survives**.

A mistyped account id, an account belonging to a different Organisation, and a member somebody already
removed are now indistinguishable from inside the function, and the honest answer to all three is that
this call changed nothing. Returning success would let a mistyped id report a removal that never
happened, **with a corroborating audit entry** — a bug that hides itself. A caller wanting idempotence
reads the roster first.

### 2.5 The vestigial column stays

`organisation_membership.state`, `organisation_membership.removed_at` and the `'removed'` value of
`public.organisation_member_state` are **not dropped**. Dropping a value from an enum means recreating
a type used in a dozen predicates and in several functions' local declarations — real risk for a
tidy-up with no user-visible payoff.

They are documented as vestigial on the columns themselves (migration `0128`) and in every reader.
Every remaining branch that tests the enum stays **total** against it rather than assuming `'active'`:
`list_organisation_member_rows`' status CASE, the state filters in `assign_licence`,
`sponsor_stream_seat`, `set_organisation_member_licence` and `set_organisation_role`,
`accept_organisation_invitation`'s refusal, and `invite_organisation_members_by_email`'s
`previously_removed` outcome. A guard that only matters for residue is exactly the guard somebody
deletes and then needs, so each one carries a comment saying it is residue-only rather than being
quietly removed.

## 3. The one-shot purge, and why it is mandatory

Migration `0128` deletes every row already carrying `state = 'removed'`.

This is **not** housekeeping. Without it those people become permanently unreachable. The console no
longer renders a removed row and no longer has a Reinstate button, while
`invite_organisation_members_by_email` still answers `previously_removed` for their address — copy
pointing at a row nobody can see and a control that no longer exists. An administrator who wants them
back has no path at all.

Measured on staging before the migration was written: **exactly one** such row, holding **no**
organisation seat, with **no** live invitation to its address, and **no** live reusable cohort links
(0123 retired those). The purge is small; the guards in it are for every other database the chain
replays against.

Two of those guards are worth naming.

**A stranded seat is a fail-loud, not a silent delete.** Deleting a membership row does not touch
`public.licence`. A `'removed'` row still holding an organisation seat would leave that seat assigned
to an account with no membership at all — billed, invisible on the Members table, and outside every
guard that reads membership. The migration raises and names the remedy rather than guessing.

**The purge applies §2.2's rule to the backlog it deletes.** Every live invitation addressed to a
purged member's recorded address is revoked in the same migration. Staging matched zero; this is
prevention, not cleanup. It is written out rather than delegated to `revoke_organisation_invitation`,
because that function is admin-gated on `auth.uid()` and a migration has no authenticated principal —
and because a migration must not depend on a canonical function file that is applied **after** it.

## 4. The audit row keeps the person's name

**Amended 2026-08-18 (A41). The decision in this section stands — the audit row still carries the
subject's recorded address, and that is still the thing that makes the delete survivable. The TABLE
it names no longer exists, and limit 1 below is superseded.** Read
[§4.1](#41-amendment-2026-08-18-a41-the-two-logs-merged-and-limit-1-is-superseded) alongside it: every mention of
`organisation_audit_log` in this section is now `public.audit_log` at `audience = 'organisation'`.

**Founder decision, and it reverses earlier guidance.**

> "We definitely need the name. Nobody will accept an audit trail where things are just going up and
> down, but not for which person." — Carl, 2026-08-14

`_organisation_audit_append`'s header said addresses belong on membership rows that ADR-0057 can erase,
and nowhere else. The console followed that: it resolved an audit row's subject by joining `account_id`
to the **live** members table (`accountLabel` in `web/console/views.js`).

**That was always the defect.** An audit row is a record of what was true at the time; resolving its
subject against current state means the row changes its mind about who it is about. The delete does not
create the problem, it makes it visible — with the membership row gone the join finds nothing and the
row renders a bare UUID, on the one act that most needs a name on it.

So `remove_organisation_member` writes the subject's **recorded** address into the detail of its
`organisation_audit_log` row, captured at write time and never updated. Three limits are part of the
decision, not incidental to it:

1. ~~**Onto the monetary-impact log only.** `public.audit_log` is not erasable through any RPC, so an
   address written there would outlive every erasure ADR-0057 promises.
   `invite_organisation_members_by_email` and `accept_organisation_invitation` state the same rule for
   the same reason and neither is relaxed.~~
   **SUPERSEDED 2026-08-18 by A41 — [§4.1](#41-amendment-2026-08-18-a41-the-two-logs-merged-and-limit-1-is-superseded).**
   There is one log and the address is written into it. The premise was false when it was written:
   `organisation_audit_log` was not erasable either. The two comments named here are re-argued rather
   than left to go quietly false, and the rule they carry — an invitee's address never lands in the
   audit log — is **not** relaxed.
2. **Not on every audit action.** Widening the general detail blob would make this log a second address
   book. The small retained set is what makes the retention defensible. Today exactly one writer does
   it: the one act that destroys the record the console used to read.
3. **Null when there was nothing on record.** A member with no recorded address is a member the audit
   row cannot name, and it says nothing rather than something false.

**On "name".** `organisation_membership` has no name column and the Organisation holds no group key
with which to decrypt the E2EE name the Click surface uses — ADR-0057 §9 rejected storing a display
name for exactly that reason. The address **is** the name here, in the sense that it is the only
identifier this surface has ever had for a person.

### 4.1 Amendment 2026-08-18 (A41): the two logs merged, and limit 1 is superseded

**Founder decision, 2026-08-15, taken in session as stack item A41; implemented by migration `0133`.**

> "there's only one audit log. I never approved a separate audit log for an organization." — Carl,
> 2026-08-15

`public.organisation_audit_log` (0123) is merged into `public.audit_log` and **dropped**. `audit_log`
gains `organisation_id`, `invoice_number` and an `audience` enum — `operator` | `organisation` |
`click` — which is a ladder of reach rather than a label: the operator reads the table directly and
therefore sees every row at every audience, and the column widens who else may read a row without
ever withholding one. `_organisation_audit_append` is kept as an always-raise stub rather than
deleted, so a surviving caller fails with a sentence naming its replacement and the file stands
against the split being reintroduced. Historical organisation-shaped rows that had no partner in the
retired table are promoted to `audience = 'organisation'`, so an Organisation can at last see its own
first weeks; rows that HAD a partner stay operator-side, because the partner is already the
Organisation's copy and promoting both would show the same event twice.

**Why the merge, and why an organisation-shaped log was the wrong shape rather than a duplicate.**
Twelve functions wrote to both tables under the same action string, nine of them with byte-identical
detail — that is the visible half. The structural half is that audit is owed to accounts that are in
**no** Organisation at all: somebody who bought a licence on Apple and belongs to nothing. A table
keyed on a NOT NULL `organisation_id` can never hold that person's row, so the split guaranteed a
permanent hole rather than merely a redundancy. Five licence functions (`sync_subscription`,
`accept_licence`, `assign_licence`, `revoke_licence`, `transfer_licence`) had written nothing since
`0010` for exactly that reason, and gain their rows with this change.

**What that does to §4's limit 1, stated plainly.** `remove_organisation_member` still writes the
subject's recorded address, and it now writes it into `public.audit_log` at `audience =
'organisation'` — the very table limit 1 forbade. That limit's reasoning was that the address was
safe because it sat in a log ADR-0057's erasures could reach. **It never could.** Nothing has ever
deleted an audit row in this schema, in either table. So the merge did not remove a protection that
existed; it removed a distinction that was only on paper, and forced the real justification into the
open.

**The real justification, which is the carve-out and not the old sentence.** Erasure clears the
**transactional** environment. The **audit** environment is deliberately retained for child-safety
traceability and evidence, is never used to populate a list, and is never used to contact anybody —
[ADR-0057 §8](0057-organisation-records-a-members-contact-address.md#8-what-is-owed-the-members-own-view-of-it-and-their-erasure-right)
as amended 2026-08-17. `close_account` is still the only eraser, and its claim is now qualified to
that environment: closing an account clears the address from every Organisation the person is still a
member of, and does **not** delete the audit row.

**So the address persists.** A removed member's `subject_address` stays in the audit record
**indefinitely, until a retention policy is decided**. No period is invented here — see
[§5](#5-what-is-owed), which is not discharged by this amendment and is backlogged as A42.

**Limits 2 and 3 are untouched, and limit 2 is now doing more work, not less.** There is still
exactly **one** writer permitted to put a person's address in the audit log, and it is still
`remove_organisation_member` — the one act that destroys the record the console used to read. An
invitee's address does not land there, nor does an administrator's message text. The narrowness of
that set is what keeps the retention defensible now that the erasability argument is gone. Limit 3
stands as written: null when there was nothing on record.

**And the copy moved with the change rather than after it.** The console's removal dialog no longer
says the address "goes"; it scopes the deletion to the Members table, names the audit copy and says
what it is for. The Audit log room gained its first retention line. This is
[ADR-0057 §8](0057-organisation-records-a-members-contact-address.md#8-what-is-owed-the-members-own-view-of-it-and-their-erasure-right)'s
rule being obeyed — the console must never promise that anything is forgotten everywhere — and that
sentence was already breaking it.

## 5. What is owed

**Amended 2026-08-18 (A41): still owed, and now owed against a different table.**
`organisation_audit_log` no longer exists — the rows carrying a subject address are rows of
`public.audit_log` at `audience = 'organisation'` ([§4.1](#41-amendment-2026-08-18-a41-the-two-logs-merged-and-limit-1-is-superseded)).
Nothing else in this section is discharged: no period is set, no sweep exists, and no number is
invented. It is backlogged as **A42**, with a retention column of its own. One qualification to the
lawful-basis paragraph below: it was written about a log whose whole content was monetary impact, and
the merged table also carries operator and Click rows, so the financial-records ceiling bounds the
period **for these rows** rather than for the table. Of the two bullets below, the second is half
discharged: the DPIA line is written as of 2026-08-18
([the #818 note](../legal/DPIA-note-818-admin-verified-emails.md) §9 and §12), and the "what we
store" page does not exist yet and still owes one. The first — a sweep — is untouched.

**A retention period for `organisation_audit_log` rows carrying a subject address is OWED and is not
set.** `0123` said the log is "kept forever", which was a defensible thing to say about counts, ids and
products and is not a defensible thing to say about a natural person's contact address. A number is
deliberately **not** invented here.

The lawful basis for retaining it at all is the retention of **financial records**: this log is the
Organisation's monetary-impact audit, an audit trail of who moved paid seats and when, and the seat
movements are meaningless without the person they were about. That basis is what bounds the period —
whatever the applicable financial-records retention is, that is the ceiling, and the period must be set
against it rather than against convenience.

Two further things it owes:

- **A sweep.** A period nothing enforces is not a period. Nothing in the schema deletes audit rows
  today.
- **A line in the DPIA and in the eventual "what we store" page.** The list is short; this is now on it.

## 6. What this costs

**The record of the relationship is destroyed.** When they joined, what role they held, and the address
the Organisation had for them all go with the row.

**Original tenure is gone.** Founder decision D5 (2026-07-28) made `joined_at` mean *original tenure*
precisely so a readmitted member did not sort as a fresh joiner, and reinstatement was written to
preserve it. A re-invited member is now a fresh joiner. This was accepted deliberately, against a
console that would otherwise carry a permanent list of people who are not in the Organisation.

**Removal is no longer idempotent** (§2.4), which is a behaviour change for any caller that pressed it
twice and relied on silence. `reset_test_organisation` is the one in-repo caller and it enumerates rows
that exist, so it is unaffected.

**The invitation cancellation is incomplete by construction** (§2.2), and the honest statement of that
gap is now load-bearing copy rather than a footnote.

## 7. Alternatives considered and rejected

- **Leave the soft flag and hide removed rows in the console.** Rejected: the rows still accumulate,
  and a row nothing renders is a row nothing can ever tell you about. It also leaves
  `previously_removed` refusing re-invitation with no control anywhere to act on it.
- **Delete the row and leave `accept_organisation_invitation` as the only defence.** Rejected: it has
  no defence left. With no membership row there is no state to refuse on, and a departed member with a
  live invitation readmits themselves. §2.2 exists because of this.
- **Erase the recorded address on removal instead of deleting the row.** Rejected in 2026-08-08 by
  ADR-0057 §6, on two grounds that a delete answers and an erase does not: the erased row read
  identically to a member whose address was never held, and reinstatement re-read it straight back.
  See ADR-0057 §6.2.
- **Make removal idempotent by returning silently when the row is gone.** Rejected: §2.4. It makes a
  mistyped account id indistinguishable from a real removal, and writes an audit row corroborating it.
- **Drop `state`, `removed_at` and the `'removed'` enum value.** Rejected: §2.5. Recreating a type used
  in a dozen predicates is real risk for a tidy-up.
- **Store the subject's address on every Organisation audit row.** Rejected: §4, limit 2. The small
  retained set is what makes the retention defensible.
- **Store it on `public.audit_log` too, so the operator-level trail also names people.** ~~Rejected: §4,
  limit 1. That table is not erasable through any RPC.~~
  **ADOPTED 2026-08-15 by founder decision A41, and it is the only place it is stored now** —
  [§4.1](#41-amendment-2026-08-18-a41-the-two-logs-merged-and-limit-1-is-superseded). The rejection is kept as written
  because it is the reasoning that was in front of the decision at the time; it rested on
  `organisation_audit_log` being the erasable one, which it never was. Note what was **not** adopted:
  the operator-level trail does not name people in general. One writer stores one address, exactly as
  limit 2 requires.

## 8. Relates to

- [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) — the Organisation
  as a commercial entity; removal semantics and founder decisions D1 / D5 / D8.
- [ADR-0057](0057-organisation-records-a-members-contact-address.md) — §6 amended (removal deletes the
  record), §8 amended (a future erasure objection must not live on the membership row), §9 amended (the
  erase-on-removal rejection stands and never ranged over the delete).
- [ADR-0058](0058-addressed-invitations-and-per-photographer-flow.md) — addressed invitations, which is
  what §2.2 cancels and what re-admission now goes through.
- [ADR-0050](0050-canonical-function-files-one-file-per-function.md) — the canonical function files that
  carry the behaviour; migration `0128` carries only data and column comments.
- `supabase/migrations/0128_removal_deletes_the_membership_record.sql`
- `supabase/migrations/0133_one_audit_log.sql` — A41, the merge that supersedes §4's limit 1
  ([§4.1](#41-amendment-2026-08-18-a41-the-two-logs-merged-and-limit-1-is-superseded))
- `supabase/schema/functions/remove_organisation_member.sql`,
  `reinstate_organisation_member.sql`, `_organisation_audit_append.sql`
- `supabase/tests/0105_organisation_invitation.test.sql` (cases I / J / K / N),
  `0112_organisation_member_contact_email.test.sql` (cases G / H),
  `0114_addressed_invitations.test.sql` (cases A / A.1 / J),
  `0126_reset_test_organisation.test.sql`
