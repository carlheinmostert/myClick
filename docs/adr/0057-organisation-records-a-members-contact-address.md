# ADR 0057 — An Organisation records its members' contact addresses, as a dated snapshot

*Status: Accepted (2026-08-08). **Amended 2026-08-17 (founder decision): §8 IS SUPERSEDED.** Erasure
clears the **transactional** environment only — the audit record is deliberately carved out, retained,
and never used to contact anybody. It is **asked for, not self-served**: the member asks the
Organisation and an administrator removes them, which deletes the record. There is **no standing
objection, no objection table, no write guard and no fourth status value**, and accepting a fresh
invitation records the address again as consent freshly given. The member-facing view §8 called the
cheaper debt is **not owed to the console at all**, because members do not get one. The accepted limit
is stated plainly in §8: a parent whose Organisation will not act has no in-product route today. See
§8.*

*Status note retained from:* **Accepted** (2026-08-08) — **Carl signed off; this ADR is the sign-off artifact.**
`organisation_membership` gains `contact_email`, a provenance marker and a recorded-at date, so an
Organisation's console names a person instead of printing a raw account UUID. The value is a
**snapshot**, written once when the membership is created and deliberately never refreshed: a live
lookup would silently show an Organisation an address it was never given, whereas a stored value is
a historical fact about one relationship, carrying a date and a provenance. Only that Organisation's
admins can read it; a plain member of the same Organisation gets an empty result. It is not a
delivery source — transactional mail still resolves the recipient from the auth layer at claim time.
Removal from the Organisation does **not** erase it; closing the account does, immediately.
**Amended 2026-08-14 by [ADR-0059](0059-removing-an-organisation-member-deletes-the-record.md):**
removal now **deletes the membership row**, so the address goes with it — see
[§6](#6-removal-deletes-the-record-a29-and-closing-the-account-erases-what-survives).
**Amended 2026-08-18 (founder decision A41):** there is now **one** audit log, and the copy of the
address that removal writes onto the audit row persists in it **indefinitely, until a retention
policy is decided** — §6.2's two limits are corrected in place and neither promise survives as
written.
**Neither a member-facing view of the recorded address nor a member-facing erasure right is shipped;
both are owed** — see [§8](#8-what-is-owed-the-members-own-view-of-it-and-their-erasure-right).
Implemented by migration `0112`. Amends
[PROTOCOL.md §5.1/§5.9](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md)
(separate repo), [ADR-0046](0046-school-admin-verified-email-exception.md),
[ADR-0056](0056-transactional-email-through-resend-a-named-sub-processor.md), the
[#818 DPIA note](../legal/DPIA-note-818-admin-verified-emails.md),
[data-model.md](../data-model.md), [guardian-binding-spec.md](../design/guardian-binding-spec.md)
and [organisation-portal-console-design.md](../organisation-portal-console-design.md) — seven
carriers of an unqualified "no contact PII is stored in the app schema", enumerated in
[§10](#10-consequences).*

## Table of contents

1. [Context](#1-context)
2. [What was already in the schema, precisely](#2-what-was-already-in-the-schema-precisely)
3. [Decision: a snapshot, not a lookup](#3-decision-a-snapshot-not-a-lookup)
4. [Who may read it](#4-who-may-read-it)
5. [Write-once, enforced on the table](#5-write-once-enforced-on-the-table)
6. [Removal deletes the record (A29); closing the account erases what survives](#6-removal-deletes-the-record-a29-and-closing-the-account-erases-what-survives)
7. [No consent ceremony](#7-no-consent-ceremony)
8. [What is owed: the member's own view of it, and their erasure right](#8-what-is-owed-the-members-own-view-of-it-and-their-erasure-right)
9. [Alternatives considered and rejected](#9-alternatives-considered-and-rejected)
10. [Consequences](#10-consequences)
11. [Relates to](#11-relates-to)

## 1. Context

The Organisation console's People screen printed a column of account UUIDs. It did so honestly — the
shipped copy said "That is ugly and it is the truth; a made-up label would be worse" — but an
administrator cannot run an Organisation off identifiers. They cannot tell who holds a seat, who to
take one back from, or who they are about to remove.

The cause is structural rather than cryptographic. `organisation_membership` carries no name column,
encrypted or otherwise, because [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md)
made the Organisation a commercial record with no group key and no roster. And no
Organisation-scoped RPC resolved an address. It was never that the server *cannot* read the auth
layer — it can, and [ADR-0046](0046-school-admin-verified-email-exception.md) already lets a school
Click's admin do exactly that.

So the question was never "may an Organisation know its members' addresses". It was **how it should
come to know them**, and what it should be allowed to do with the knowledge.

## 2. What was already in the schema, precisely

This ADR is the first time the schema holds a column **as a natural person's contact address and
reads it as one**. That is a narrower claim than "the first contact address in the schema", and the
narrowing matters, because two columns already carry addresses and a reviewer finds both in minutes:

- **`account.auth_ref`** — `text not null` since migration `0001`. With `auth_provider = 'email'` it
  holds whatever reference the client registered with, which for most accounts is their address (on
  staging, three of five). It is an **authentication identifier**: unvalidated free text that keys
  the account to its provider. Two of those five staging rows hold the account's own UUID, which is
  what an unvalidated text column collects. Nothing reads it as a way to reach or to name anybody,
  and this feature deliberately does not read it either — the snapshot resolves from
  `auth.users.email`, which is validated and carries a confirmation stamp.
- **`organisation.billing_email`** — `text not null` since migration `0104`
  ([ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md)). A **business
  address on a commercial record**, of the kind an invoice goes to. The Organisation sits outside the
  encryption boundary by design, precisely so the server can bill it.

What is new is a value whose **stated purpose is to identify a particular human to another party**.
That is why it carries a provenance and a date: those are what a contact record needs, and what an
authentication key does not.

## 3. Decision: a snapshot, not a lookup

The obvious implementation is a join: resolve the address from `auth.users` at read time, store
nothing. It was rejected.

A live read shows whatever the account holds **right now**. If a member later changes their address,
every Organisation they belong to silently starts displaying the new one — an address that member
never gave to that Organisation, appearing on that Organisation's screens without anybody deciding
it should. The Organisation cannot tell that it happened, and neither can the member.

A stored value is a **historical fact about one relationship**: this is the address this account held
when this Organisation recorded it, on this date, obtained this way. It can be stale, and staleness
is visible — the console prints the date next to it, so an admin can judge for themselves.

Be honest about how strong this argument currently is. **Nothing in the shipped client can change an
account's address today**: there is no email-change RPC and no call site reaches GoTrue's
`updateUser`. Drift is a future risk, not a demonstrated one. The decision rests on the
historical-fact framing, which stands on its own, and should not be dressed up as fixing a live bug.

Three columns, written together or not at all (a `CHECK` enforces it):

| Column | Meaning |
| --- | --- |
| `contact_email` | The address, normalised to `lower(btrim(...))`. Only ever an address `auth.users` had **confirmed**. |
| `contact_email_provenance` | `snapshot` or `confirmed` — see below. |
| `contact_email_recorded_at` | When the Organisation obtained it. **Not** `joined_at`: the one-shot backfill recorded existing members' addresses long after they joined. |

`snapshot` means the address was read off the account; nobody proved anything to this Organisation.
Every address recorded today is a snapshot, because every join is by **bearer code** — the invitation
names nobody, so the address was never part of forming the relationship and the write goes and
fetches one after the fact. `confirmed` means the person proved control by redeeming an invitation
addressed to it; **nothing writes it yet**, and it ships now so invite-by-email is one `case`
expression rather than a migration. Both are addresses GoTrue confirmed. The difference is not
verified-versus-unverified; it is **who verified it for whom**, and the console copy must not blur
that.

An **unconfirmed** address resolves to null and nothing is recorded. The member still joins and still
lists, reading "No address on record". That is ADR-0046 §2.2's rule applied to a write instead of a
read: exclude the value, never the person.

Three writers, and no others: `create_organisation` for a founder, `accept_organisation_invitation`
for a joiner, and a one-shot backfill in `0112` for memberships that predate the column. The backfill
is **required, not convenient** — `accept_organisation_invitation` short-circuits on an already-active
member before the bind, so re-inviting somebody already in records nothing for them, however the
token is addressed.

## 4. Who may read it

One enumerated `SECURITY DEFINER` read, `list_organisation_members`, gated on the caller being an
admin of that Organisation. A plain member gets an **empty result**, not an error, matching the
existing roster reads. `anon` and `PUBLIC` cannot execute it and no client role can `select` the
table.

The read **does not touch `auth.users`, and must never start**. Adding a join there to "freshen" the
value would undo §3 entirely, so the test asserts it structurally against `pg_get_functiondef` rather
than only behaviourally.

It also returns `contact_email_status` — `on_record`, `none_recorded` or `account_closed` — from the
server rather than letting the browser infer it. `escapeHtml(null)` renders an empty string, so an
inferred state would produce a silently blank PII cell: a no-silent-fallback violation, and exactly
the "a made-up label would be worse" failure the shipped copy warns against. A closed vocabulary
makes every empty cell explain itself.

## 5. Write-once, enforced on the table

A `BEFORE UPDATE` trigger permits exactly two transitions on the record: nothing to something, and
something to nothing. **All three columns are covered** — the address, its provenance and its date
are one record and none of the three is editable in place.

The rule lives on the **table**, not inside any one function, so the next writer inherits it without
having read anything. It exists because an in-place edit produces a row whose `recorded_at` describes
a value that came from somewhere else, and because a silently rewritten provenance would make the
marker worthless — `confirmed` would stop meaning anybody proved anything. Erasure is never refused;
if it were, `close_account` could not close.

> **Corrected 2026-08-08, before this ever ran in CI.** The guard as first written compared only the
> address and the provenance, so an `UPDATE` touching **only** `contact_email_recorded_at` on a row
> already holding an address cleared the all-three early-out, cleared both null branches, and reached
> the final test with nothing to compare — and was accepted. Verified against a real database: the
> date moved to 2029 with no error. That is a third transition this section said did not exist, and
> it landed on the one column the console asks an admin to **trust** (the shipped copy tells them to
> check the date before acting on the address), so a stale snapshot could be silently re-aged into a
> fresh-looking one. The guard now tests `recorded_at` alongside the other two, in both the migration
> and the canonical file, and
> `supabase/tests/0112_organisation_member_contact_email.test.sql` case K asserts the refusal.

When invite-by-email needs to upgrade a `snapshot` to `confirmed` in place, that is a **named
exception** and belongs in its own ADR, not in a quiet loosening of this trigger.

## 6. Removal deletes the record (A29), and closing the account erases what survives

### 6.1 What this section said until 2026-08-14, and why

The first implementation erased the address when an admin removed a member. That was rejected, twice
over.

It **lied on the console**. An erased row read `none_recorded` — a raw UUID beside "No address on
record" — which is indistinguishable from a member whose address was never held, on the one row an
admin most needs to read correctly: the row they use to work out who they just ejected.

And it **was not a privacy control**. Reinstatement immediately re-read the address off the account,
so the erasure was one click deep against the only party it constrained. A control the constrained
party can undo by itself is a display bug wearing a policy's clothes.

So this section decided: removal leaves the record alone, the Standing column says the member is
gone, and reinstatement leaves it alone too — no erase, no re-read, no new date.

### 6.2 The third option, which §6 never considered

**Amended 2026-08-14 by [ADR-0059](0059-removing-an-organisation-member-deletes-the-record.md).**
Removal now **deletes the membership row**, and the address goes with it.

This is not a reversal of §6.1 — it is the option §6.1 did not have in front of it. Both of the two
objections above are objections to **erasing a column on a surviving row**, and neither survives a
delete:

| §6.1's objection | Why a delete answers it |
|---|---|
| The erased row read `none_recorded` — indistinguishable from a member whose address was never held | **There is no row to read wrong.** A removed person leaves the Members table entirely. Nothing renders a raw UUID beside "No address on record", because nothing renders anything. |
| Reinstatement re-read the address straight back off the account, so the erasure was one click deep | **There is no reinstatement.** `reinstate_organisation_member` is retired to an always-raise stub. Re-admission is an ordinary invitation, which records a fresh address by the ordinary rule in [§3](#3-decision-a-snapshot-not-a-lookup). |

What §6.1 was really protecting was the **admin's ability to work out who they had just ejected**,
and that reading has to survive the delete or the delete is not acceptable. It survives on the
**audit row**: `remove_organisation_member` captures the subject's recorded address at write time
onto `organisation_audit_log`. ADR-0059 §4 carries that decision and its cost. Two limits belong
here, because they are limits on *this* ADR's promises:

- ~~The audit copy goes to `organisation_audit_log` **only**, never to `public.audit_log`, which no RPC
  can erase and which would therefore outlive every erasure this ADR promises.~~
  **SUPERSEDED 2026-08-18 by founder decision A41.** Migration `0133` merged
  `organisation_audit_log` into `public.audit_log` and dropped it, so there is one audit log and the
  address is written into that one. The distinction this limit rested on **was never real**: nothing
  has ever deleted an audit row in this schema, in either table, so `organisation_audit_log` was not
  erasable and never had been. The merge did not take away a protection — it removed a distinction
  that existed only on paper. Carl's reason for merging is structural rather than tidiness: audit is
  owed to accounts in **no** Organisation at all — somebody who just bought a licence on Apple — and
  a table keyed on a NOT NULL `organisation_id` can never hold that person's row. See
  [ADR-0059 §4.1](0059-removing-an-organisation-member-deletes-the-record.md#41-amendment-2026-08-18-a41-the-two-logs-merged-and-limit-1-is-superseded).
- **A retention period for those rows is owed and is not set.** ADR-0059 §5 records it as an open
  obligation rather than inventing a number. **Still true on 2026-08-18, and now the whole of the
  answer.** No period has been decided and nothing sweeps audit rows, so a removed member's recorded
  address is **retained indefinitely until a retention policy is decided**; it is backlogged as A42.

  **What this ADR can and cannot promise about that copy, stated plainly.** This section's promise is
  scoped to the **transactional** environment. Removal deletes the membership row and the address on
  it; `close_account` clears the address from every Organisation the person is still a member of.
  Neither reaches the audit row, and no RPC does. That is not an oversight — it is the carve-out
  settled on 2026-08-17 and recorded in
  [§8](#8-what-is-owed-the-members-own-view-of-it-and-their-erasure-right): the audit environment is
  retained deliberately, for child-safety traceability and evidence, and is never used to populate a
  list or to contact anybody. §8's rule that this product must never promise that anything is
  forgotten everywhere is what these two paragraphs exist to obey.

### 6.3 What removal now destroys, stated plainly

The membership row was the record of the relationship: when they joined, what role they held, and the
address this Organisation had for them. Deleting it destroys all three. A re-invited member is a
**fresh joiner** — founder decision D5 (2026-07-28), which made `joined_at` mean *original tenure*
and which reinstatement was written to preserve, no longer has anything to preserve. That is a real
loss and it was accepted deliberately, against a console that would otherwise carry a permanent list
of people who are not in the Organisation.

`close_account` remains the only eraser **of a surviving row**, and the two now do different jobs:
removal ends the relationship and takes the record with it; closing the account erases the address
from every Organisation the person is **still** a member of. It clears that address immediately, in
the same transaction that stamps `closed_at`, rather than waiting for the 30-day hard delete — which
**has never been built**. The cascade is correct (`organisation_membership` → `account` → `auth.users`,
both `ON DELETE CASCADE`) and nothing triggers it: staging runs five `pg_cron` jobs and none purges
accounts. Anything left on a soft-closed row is left there forever. Nothing can re-record afterwards
either, because the resolver returns null for a closed account.

## 7. No consent ceremony

There is no in-app approval prompt before an Organisation records a member's address. Using an
address for email and for account operations does not need an approval ceremony, and a prompt nobody
can meaningfully refuse is theatre.

What replaces it is meant to be **transparency plus a date**. **In this change it is neither, for a
plain member, and that must be said plainly rather than assumed.**

What actually ships: the address appears on a member's row in the People table **of the admin
console**, with where it came from and when — and `list_organisation_members` is gated on
`is_organisation_admin`, so **only an admin ever reads that table at all**. A plain member of the
Organisation gets zero rows, not a redacted row
(`supabase/tests/0112_organisation_member_contact_email.test.sql` case F asserts exactly that), and
the console hides the entire `#admin-region` on the member surface (`web/console/main.js`;
`tests/console/member-surface.test.mjs` guards the structure). So:

- **An admin** — who is also a member — does see their own row, with the snapshot in the sub-line
  while the session bar above shows their live address. When those two strings disagree, that
  disagreement is the design, and that row is the only place **an admin** can discover it happened.
- **A plain member has no surface at all.** They cannot see the address their Organisation holds for
  them, where it came from, or when it was taken. There is nowhere in the product they can be told.

**So the transparency this section names as the replacement for a consent ceremony is, for the
majority of the people it concerns, not yet built.** That is a second debt alongside §8's erasure
right, arising from the same missing surface, and it is recorded here as **owed** — not as satisfied
by the admin console. It is tracked with the erasure right in §8, because whatever screen carries one
must carry the other: a member cannot exercise a right to erase an address they were never shown.

The strength a consent gate would have provided was meant to come from a member-facing erasure right.
That right is not in this change either — see §8 — so until both ship, this section is substantially
weaker than it reads. Recorded as such rather than glossed.

## 8. What is owed: the member's own view of it, and their erasure right

~~**Storing a natural person's contact address incurs two obligations toward that person — to show them
what is held, and to let them erase it (POPIA s.23–24 / GDPR Art 15–17, 21). This change ships
neither to a plain member. Both are deferrals, not rejections, and both are debts.**~~
**SUPERSEDED 2026-08-17 by founder decision — see immediately below. The obligations stand; the way
this section proposed to meet them does not.**

**Amended 2026-08-17 (founder decision). Erasure clears the TRANSACTIONAL environment, and it is
asked for rather than self-served.** Three rulings replace everything this section said was owed, and
each of the four numbered requirements below is struck by one of them.

**One — what erasure means.** A request to be forgotten clears the address from the live system. The
**audit** environment is deliberately out of scope: it is retained (today without a window — see
[ADR-0058](0058-addressed-invitations-and-per-photographer-flow.md) and the open retention question),
it is **never** used to populate an email list or to contact anybody, and it is kept because tracing
what happened is how the product protects children and answers for itself. That is a balancing of the
data subject's right against a legitimate interest, and the two things that make it defensible are
exactly those: a bounded purpose, and a hard rule that the audit record is never used to reach a
person. Note what follows for the console's copy — **it must never promise that anything is forgotten
everywhere**, because it is not.

**Two — the mechanism is manual, and there is no standing objection.** The member asks the
Organisation; an administrator removes them, which since
[ADR-0059](0059-removing-an-organisation-member-deletes-the-record.md) deletes the record outright.
There is **no objection table, no write guard, no fourth status word and no migration.** Requirement
2 below — that the objection bind the Organisation, live in its own table, and be withdrawable only by
the member — is reversed in full. So is the reading that made remove/re-invite/accept an *attack*:
accepting a fresh invitation at that address records it again, and that is **consent freshly given**,
not a loophole being exploited.

**The honest limit, stated because it is the strongest objection to this design.** An erasure this
shape is only as reliable as the school acting on the request, and nothing stops an administrator
recording the address again tomorrow. A parent who cannot get their Organisation to act has **no
in-product route today**. That is a real gap, it is accepted knowingly rather than overlooked, and
anyone who later argues for the binding objection this section originally specified should start
here rather than re-deriving it.

**Three — there is no member-facing surface to build, because members have no console.** Requirements
1, 3 and 4, and Owed (1) above, all assumed a plain member signing in to see and act on what is held.
They do not get one: the console is an administrator's tool. If self-service erasure is ever
automated it will be an action in the **app**, not a screen on the website, and it will be specified
then rather than pre-committed here.

**What is unchanged, and now permanent rather than provisional:**
`supabase/tests/0112_organisation_member_contact_email.test.sql` case M asserts that neither RPC and
no forgotten-at column exists. That assertion was a placeholder guarding a deferral; it is now simply
a statement of the design, and it should stay.

The superseded text is kept below rather than deleted, because the failure it describes — a
half-working erasure that tells a member their address is gone while the console still shows it — is
the reason this section refused to ship one, and that reasoning is still worth reading.

**Owed (1) — the member cannot see it.** §7 names transparency as what stands in for a consent
ceremony, but the only surface that renders a recorded address is the admin console's People table,
and `list_organisation_members` is admin-gated, so a plain member reads zero rows. There is nowhere
in the product a member is told their Organisation holds their address, where it came from, or when
it was taken. Until that surface exists, §7's replacement for consent is doing its work for admins
only. **This debt is the cheaper of the two and should ship first** — it is a read, it needs no new
write path, no objection state and no fourth status value, and the erasure right in the rest of this
section is meaningless without it: a member cannot ask to erase an address they were never shown.

**Owed (2) — the member cannot erase it.**

An implementation was written and cut. It had a member-facing "forget my address here" control and a
"let them have it again" restore path. The restore path did not work: recording again while the
member's objection stood required clearing that objection in the same statement, and the table's own
ratchet refused exactly that whenever the caller's address could not be resolved — which is precisely
the state a member who has just erased theirs is in. The function's header promised the opposite
behaviour in as many words, and nothing tested it.

It was cut rather than patched because the failure mode is worse than the absence. **A half-working
erasure tells a member their address is gone while the console still shows it.** Shipping that is a
stronger claim than shipping nothing and saying so.

What must be true when it does ship:

1. **The restore path must be reachable by the person who used the erasure.** That is the specific
   defect above, and it is the first thing to test.
2. **The objection must bind the Organisation**, not merely blank a cell — no Organisation-side writer
   may record an address over a standing objection, and only the member may withdraw it.

   **AND IT MUST NOT LIVE ON THE MEMBERSHIP ROW. Added 2026-08-14 with
   [ADR-0059](0059-removing-an-organisation-member-deletes-the-record.md); this is a hard constraint
   on whoever ships the erasure right, not a preference.** Since A29 the membership row is DELETED on
   removal, so an objection stored as a column on it is destroyed by any removal — and worse, the
   destruction is silent and the cycle that performs it is ordinary administration. Remove, re-invite,
   accept: `accept_organisation_invitation` mints a brand-new membership row and writes
   `contact_email_provenance = 'confirmed'` **over a standing objection that no longer exists to be
   consulted**. The member is told their address is forgotten and the console shows it again, which is
   precisely the half-working erasure this section refused to ship.

   So the objection needs **its own table, keyed to (organisation, account)**, outliving membership —
   which is also the honest data model for it: an objection is a fact about a person's relationship to
   an Organisation, not a property of a current membership. Every Organisation-side writer of
   `contact_email` must consult it, and only the member may clear it.
3. **The control must be reachable by a plain member.** The Organisation screen currently tells a
   member "there is nothing here for you to manage" and tells an admin of a suspended Organisation
   "the controls are hidden rather than shown broken". A member-facing control placed outside the
   admin region falsifies both. `tests/console/member-surface.test.mjs` now guards that structure, so
   whoever ships the control will be sent back to those two strings deliberately rather than
   silently. **Change the copy in the same change.**
4. **The status vocabulary gains a fourth value**, so a forgotten address does not read as an
   oversight. The console already renders an unrecognised status verbatim rather than blank, so a
   server-side addition looks odd rather than invisible.

`supabase/tests/0112_organisation_member_contact_email.test.sql` case M asserts that neither RPC and
no forgotten-at column exists, and names this section in the failure message. Re-adding one is
therefore a deliberate act that starts by reading this.

## 9. Alternatives considered and rejected

- **Resolve the address live from `auth.users` on every read.** Rejected: §3. It silently follows an
  address change the Organisation was never given, and neither party can tell.
- **Erase the address on removal from the Organisation.** Rejected: [§6.1](#61-what-this-section-said-until-2026-08-14-and-why).
  It made a removed member indistinguishable from one whose address was never held, and
  reinstatement undid it in one click. **Both objections are objections to erasing a column on a
  surviving row**, which is why [§6.2](#62-the-third-option-which-6-never-considered) could adopt a
  DELETE in 2026-08-14 without contradicting either: there is no row to read wrong and no
  reinstatement to undo it. The rejection stands as written; it simply never ranged over the third
  option.
- **Delete the membership row on removal.** ADOPTED 2026-08-14, [ADR-0059](0059-removing-an-organisation-member-deletes-the-record.md).
  Listed here because this ADR's §6 is the section a reader arrives at when asking what removal does
  to the address, and the answer changed.
- **An in-app consent prompt before recording.** Rejected: §7. Using an address for account purposes
  does not need a ceremony, and an unrefusable prompt is theatre.
- **Ship the erasure right as written.** Rejected: §8. Its restore path refused the caller it existed
  to serve. Deferred with the obligation recorded, not dropped.
- **Store a display name instead of an address.** Rejected: nothing collects one. `organisation_membership`
  has no name column and the Organisation holds no group key with which to decrypt the E2EE name the
  Click surface uses. An address is the only identifier that already exists and is already verified.
- **An index on `contact_email`.** Rejected: an index is a "which Organisations hold this address?"
  surface and nothing asks that question. The primary key covers the only access path.
- **A unique constraint per Organisation.** Rejected: two members of one Organisation may legitimately
  share a household address.

## 10. Consequences

- **The "no contact PII in the app schema" claim is now qualified rather than absolute.** It is
  carried, in one wording or another, in **seven** places, all amended in the same wave per the house
  rule that the triggering feature ships its own protocol and brand updates:

  | Carrier | The wording it carried |
  |---|---|
  | `PROTOCOL.md` §5.1 and §5.9 (separate `myclick-protocol` repo) | "no contact PII is stored in the app schema" |
  | [ADR-0046](0046-school-admin-verified-email-exception.md) §2.3 / §3 / §5 | "no column, no table, no roster" |
  | [ADR-0056](0056-transactional-email-through-resend-a-named-sub-processor.md) §2.2 / §3 / §5 | "no email column enters the app schema" |
  | [#818 DPIA note](../legal/DPIA-note-818-admin-verified-emails.md) §9 / §12 | "no table, no column, no roster, no cache, no log" |
  | [data-model.md](../data-model.md) — the `get_click_member_verified_emails` row | "'no contact PII in the app schema' is unbroken" |
  | [guardian-binding-spec.md](../design/guardian-binding-spec.md) — "Where we are today" | "no email or phone is stored in the app schema … myClick deliberately holds no contact PII" |
  | [organisation-portal-console-design.md](../organisation-portal-console-design.md) — the console gap list | "there is no email column in the app schema" |

  **The first four were this ADR's original enumeration, and it asserted a completeness it had not
  earned.** A sweep of `main` for the claim's several wordings (`no contact PII`, `no email column`,
  `no roster`, `no contact store`) found the last three, which the first pass missed — including one
  in this feature's *own* console design doc, describing the very gap this change closes. The finding
  is the enumeration itself: a claim repeated across seven documents is not tracked by memory, and the
  next posture-cracking change should start from the sweep rather than from a remembered list.

  Left alone, deliberately: ADR-0046's "**this RPC** adds nothing to the app schema" and ADR-0056's
  "no email column enters the app schema *because of email sending*" are scoped to their own path and
  remain true as written, as does the hedged "almost no contact PII" in
  [controller-evidence-view-spec.md](../design/controller-evidence-view-spec.md). Every other `no roster`
  hit on `main` refers to the **recognition** roster, which this change does not touch.
- **Retention for this data is the lifetime of the account**, not zero and not the lifetime of the
  membership. A removed member's address persists until they close their account. That is a
  deliberate choice (§6) and it is the strongest reason §8 is owed rather than optional.
- **The disclosure is between users, not to the platform.** The server always held the address; what
  is new is that an Organisation's admins can now see it on their own members. Like every disclosure
  in this system it is forward-only.
- **Invite-by-email lands on this, with no migration.** An addressed invitation writes the same three
  columns with provenance `confirmed`. **Amended 2026-08-13 (A22/A23):** the unaddressed Organisation
  cohort join link does **not** remain — it is retired ([ADR-0058 §2.2](0058-addressed-invitations-and-per-photographer-flow.md#22-organisation-cohort-join-links-are-retired));
  mint/list raise fail-loud and migration `0123` revokes live unaddressed invitations.
- **A staleness surface now exists and will eventually matter.** Once an email-change path ships, a
  recorded address can be wrong. The console prints the date so an admin can judge; nothing yet warns
  them.

## 11. Relates to

- [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) — the
  Organisation as a server-readable commercial entity outside the encryption boundary. This lives
  inside that entity and nowhere else.
- [ADR-0046](0046-school-admin-verified-email-exception.md) — the verified-email **read**, whose
  §2.2 verified-only rule this applies to a **write**, and whose §2.3 "it reads; it never stores" is
  amended to schema scope.
- [ADR-0056](0056-transactional-email-through-resend-a-named-sub-processor.md) — transactional email.
  Its outbox still stores no address and still resolves from the auth layer at claim time; this
  column is not a delivery source.
- [ADR-0050](0050-canonical-function-files-one-file-per-function.md) — why the resolver and the
  ratchet live in `supabase/schema/functions/` while the trigger binding and the backfill live in the
  migration.
- [organisation-portal-requirements-register.md §6.1](../organisation-portal-requirements-register.md#61-invite-by-email)
  — invite by email, which this is the storage half of.
- [PROTOCOL.md §5.9](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) in
  the `myclick-protocol` repo — the second named exception.
