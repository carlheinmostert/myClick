# ADR 0063 — Managing Clicks from the Organisation console

*Status: **Proposed** (2026-08-18) — **this is a decision paper, not a decision.** Stack item A46
wants an Organisation to create and manage Clicks from the web console, because a phone cannot
marshal hundreds of people into groups. The workshop settled the product shape; what it did not
settle is that the console, as drawn, **cannot render the screens it was designed with**. A Click's
name is sealed under that Click's group key, the console holds no group key, and by the design of
[ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) it never will —
so a list showing "Grade 3 Photos" is not a small styling gap, it is a request to move the encryption
boundary. Four more questions sit behind it, each of which also changes something the product has
promised in writing. This ADR lays out six decisions, each with what the code does today, the options
with their real costs, and a recommendation. **The founder takes them; nothing here is accepted, and
no code, migration or RPC has been written.** If accepted, this amends
[ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.1, §2.2 and §4,
and touches [ADR-0025](0025-photographer-role-request-and-approve.md)'s two-sided grant; the copy
guide, the public "what we store" page and `PROTOCOL.md` §6.2 all move with it, as part of A46 rather
than after it.*

## Table of contents

1. [The six decisions, in one line each](#1-the-six-decisions-in-one-line-each)
2. [Context](#2-context)
3. [Decision 1 — Can the company read a console-managed Click's name?](#3-decision-1--can-the-company-read-a-console-managed-clicks-name)
4. [Decision 2 — How does the console name a person?](#4-decision-2--how-does-the-console-name-a-person)
5. [Decision 3 — Does a Click belong to an Organisation?](#5-decision-3--does-a-click-belong-to-an-organisation)
6. [Decision 4 — Can the console put somebody into a Click?](#6-decision-4--can-the-console-put-somebody-into-a-click)
7. [Decision 5 — Can the console make somebody a photographer without their agreement?](#7-decision-5--can-the-console-make-somebody-a-photographer-without-their-agreement)
8. [Decision 6 — What tells the member?](#8-decision-6--what-tells-the-member)
9. [What is not in question](#9-what-is-not-in-question)
10. [What each answer obliges, beyond code](#10-what-each-answer-obliges-beyond-code)
11. [Alternatives considered and rejected](#11-alternatives-considered-and-rejected)
12. [Relates to](#12-relates-to)

---

## 1. The six decisions, in one line each

| # | The question | Recommendation |
| --- | --- | --- |
| **1** | Can myClick's servers read the name of a Click a school manages from the console? | **A separate, optional, clearly-labelled Organisation label — not the Click's name.** The real name stays sealed; the label is understood and disclosed as operator-visible; a school that will not accept that leaves it blank and works from short codes. |
| **2** | How does the console show who a member is, when member names are sealed too? | **By the email address the Organisation already holds.** No new exposure at all — it was recorded, dated and disclosed when they joined. Do not add a server-readable member name. |
| **3** | Does a Click get an owning Organisation? | **Yes, but as a separate claim record, not a column on every Click.** One narrow, auditable place where the link exists, rather than an owner field on every family Click in the system. |
| **4** | Can the console place somebody into a Click? | **Yes, and this is the biggest change in the item — nothing in the system can do it today.** Place them *waiting*, never *joined*: an admin's phone still performs the step that actually lets them see anything. |
| **5** | Can the console make somebody a photographer without their agreement? | **Only for the school's own staff, and only with a notice they can undo in one tap.** A parent on the roster is never switched on from a console. |
| **6** | What tells a person any of this happened? | **A notification, on the rails that already exist.** Silence here would be the one thing the house rules forbid outright. |

Decisions 1 and 5 are the two that cost something real. Decisions 2, 3, 4 and 6 are cheap once 1 and
5 are settled.

---

## 2. Context

### 2.1 What the workshop settled

These are not reopened here. They are the frame the six questions sit inside:

- Adding somebody from the console confers **membership only** — the right to receive, with no
  acceptance step demanded of them.
- **A member's child is never opted in from the console.** Recognition is a parent's act on their own
  phone, always, without exception.
- The **photographer right is granted by an administrator from the console, one-sided.**
- **Hashtags are the input to a staged membership rule**, and a hashtag never moves anybody — it only
  proposes, and a person looks at the names before anything happens.
- **The last administrator of a Click cannot be switched off.**

### 2.2 What the mocked console assumes, and cannot have

Five views were drawn: the Click list, the inside of a Click, the state after applying a staged
change, creating a Click, and drawing premises. They read well, and the reason they read well is that
every screen names things: a Click called "Grade 3 Photos", members called "Nomsa Khumalo" and
"David Steyn", a leaver called "Johan Botha".

**None of those names exists anywhere the console can reach.**

A Click's name has not been stored in readable form since migration 0023. What the server holds is
`click.name_ciphertext` — the name sealed under that Click's own group key, the key every member
already holds and the server never does. The leftover `click.name` column was demoted to a
non-identifying stub of the form `Click 7QF2`, derived from an id the caller can already see, and
migration 0024 went further: it closed two reads where a non-member could still reach a legacy
plaintext name, and replaced them with that same derived stub, on the stated rule that a non-member
only ever sees the stub.

Member names went the same way in migration 0027. A person's name is sealed separately under each key
its audience already holds — under the group key for co-members, under the inviter's identity key for
somebody not yet admitted. The server reads none of them.

The console is not a member of any Click and holds no group key. So a console rendering "Grade 3
Photos" is asking for something the architecture currently forbids, and the honest options are to
change what the server stores, to change what the console shows, or to change where the decryption
happens. That is Decision 1.

**Evidence.** `supabase/migrations/0023_pii_click_name_ciphertext.sql:47` adds `name_ciphertext`;
`:53` records `click.name` as retired to a placeholder; `:90` makes `create_click` refuse a plaintext
name outright. `supabase/migrations/0024_click_name_no_plaintext_to_nonmembers.sql:16-22` replaces the
non-member reads with a derived stub. `supabase/migrations/0027_member_display_names.sql:9-17` seals
member names per audience.

---

## 3. Decision 1 — Can the company read a console-managed Click's name?

> **The question, in one sentence.** When a school makes a Click from the web console and calls it
> "Grade 3 Photos", may myClick's servers hold that phrase in readable form?

### 3.1 What is true today

The server holds ciphertext and a short code. `create_click` refuses to accept a plaintext name at
all — it raises rather than storing one — and a stranger holding an invite link is shown `Click 7QF2`,
never the real name. This was not incidental; it was a blocking privacy fix, made after two
adversarial reviews found real names still sitting in the old column.

[ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) then built the
Organisation on the opposite side of that line, and said so more than once:

1. §2.1 — *"It has no relationship to any Click. It holds no group key, no ciphertext, no roster, and
   no premises. The server learns that Greenfield School pays for twelve photographer seats; it
   learns nothing about which children are in which class."*
2. §2.2 — *"An organisation administrator — or a salesperson, or the operator — can never, through any
   portal action, cause a camera to recognise a child."*
3. §2.5 — a salesperson's flag *"grants no visibility into any Click, roster, photo, or other
   organisation."*
4. §3 — modelling the Organisation as a Click was **considered and rejected**, on the reasoning that
   forcing commercial data across a boundary built to keep the server blind yields *"either a broken
   billing system or a leaky Click."*
5. §4 — *"The recognition guarantee is untouched. No portal action grants capture in any Click."*
6. The schema itself carries it: the `organisation` table's comment reads *"Never a Click; holds no
   key and no ciphertext."*

That is the promise, made in the header, the decision, the rejected alternatives, the consequences,
and the database. Any answer here other than "nothing changes" amends it, and the amendment must be
written down rather than absorbed quietly.

**Evidence.** `docs/adr/0055-…md:36`, `:50`, `:136`, `:142`, `:153`;
`supabase/migrations/0104_organisation_foundation.sql` table comment on `public.organisation`.

### 3.2 The options

**Option A — make the name server-readable again.** Store the Click's name in the clear for Clicks an
Organisation manages.

*What it buys:* every mocked screen renders exactly as drawn, immediately, with no new machinery.

*What it costs:* a school's group names — "Grade 3 Photos", "Gala Evening", "Under-9 Rugby Tour" —
sit in readable form on infrastructure the company controls, and are visible to anyone who can read
the database: staff, a subpoena, a breach. Group names are not neutral. A Click named for a
support group, a remedial class, or a religious cohort says something about the children in it.
It also reverses the exact sentence the schema comment carries, so the promise becomes untrue at the
level of the data model rather than at the level of the console. And it is very hard to walk back:
once a school's names are in the clear, re-sealing them is a migration nobody will schedule.

**Option B — change nothing.** The console shows `Click 7QF2` and the school keeps its own crib
sheet.

*What it buys:* the promise stands, word for word, with zero work.

*What it costs:* the console is close to unusable at the scale it exists for. A school with forty
Clicks cannot pick one out of a list of hex codes; a staged membership change cannot be reviewed
against a group nobody can identify; the premises screen cannot say which ground belongs to which
group. This does not make A46 harder — it removes its reason for existing.

**Option C — an Organisation label, which is not the Click's name.** The Organisation may attach a
short label to a Click it manages. The label is stored in readable form, is explicitly not the
Click's name, and is disclosed in the console as something myClick can read. `name_ciphertext` is
untouched, the phone's view is untouched, and every Click not managed from a console — every family
Click, every peer Click, every Click made on a phone — is untouched. The label is **optional and
defaults to empty**; a school that will not have it works from short codes and loses nothing it had.

*What it buys:* the console becomes usable; the boundary moves once, in a named place, with a stated
scope, disclosed to the person typing.

*What it costs:* be blunt — an administrator will type "Grade 3 Photos" into that box, because that
is what the group is called. In practice the operator ends up able to read the names of Clicks a
school manages from a console. Calling it a label rather than a name does not change what the server
can read; what it changes is (a) the **scope**, which is Organisation-managed Clicks only and never a
family or peer Click, (b) the **default**, which is nothing, (c) the **disclosure**, which is on the
screen at the moment of typing rather than buried, and (d) the **thing itself** — the Click's real
name goes on being sealed, so the phone's guarantee, the invite-preview guarantee and every existing
Click's guarantee do not move by a line. It also creates two names for one thing, and they will
drift; the console must show the label and never claim it is the name.

**Option D — the administrator's phone decrypts, and feeds the browser.** The console holds no key;
an admin's paired phone decrypts names locally and supplies them to the browser for display, storing
nothing readable server-side.

*What it buys:* real names in the console with **no** change to what the server can read. The promise
survives intact.

*What it costs:* a build — a pairing channel, a session protocol, a spec change — and a dependency
that defeats the item's own premise. The console exists because a phone cannot marshal hundreds of
people; a console that only shows names while a phone is awake and paired has reintroduced the phone
as the bottleneck. It also fails for the most common Organisation administrator, who is often a
bursar or office manager who is not a member of the Click at all and therefore holds no key to
decrypt with.

### 3.3 Recommendation

**Option C, with the disclosure treated as load-bearing rather than as copy.**

The reasoning is the house's own precedent.
[ADR-0046](0046-school-admin-verified-email-exception.md) faced the same shape — an institution needed
to read something the privacy posture said we do not hold — and the answer was not to relax the
posture but to write a **named exception**: gated to school Clicks only, refused for family and peer
outright, with mandatory disclosure, and with the trade-off stated honestly in its own section rather
than argued away. That worked. This is the same move on a different field, and it should look the
same: scoped to Organisation-managed Clicks, never reachable for a family or peer Click, optional,
disclosed at the point of entry, and named in the public "what we store" page.

Option A is rejected because it makes the promise false in general in order to make one screen easy,
and because the thing it puts in the clear is precisely what §2.1 chose to protect — *which children
are in which class* is exactly what a Click's name tends to say. Option B is rejected because it does
not deliver the item. Option D is the answer if the promise turns out to matter more than the
calendar, and it should be recorded as the escape hatch rather than dismissed: if a school refuses
the label, D is the thing to build, and nothing in C forecloses it.

The honest sentence for the founding brief and the copy guide, if C is taken, is roughly:
*a Click you manage from the web console carries a short label so your staff can find it, and we can
read that label. The Click's own name, and everything inside it, we still cannot.*

---

## 4. Decision 2 — How does the console name a person?

> **The question, in one sentence.** The member table shows "Nomsa Khumalo" — but member names are
> sealed too, so what does the console actually print?

### 4.1 What is true today

Two facts sit next to each other and answer this cheaply.

A member's display name is sealed under the group key for co-members and under the inviter's identity
key before admission. The console holds neither.

But the Organisation **already holds a contact address for every one of its members**, recorded as a
dated snapshot with its provenance, readable by that Organisation's own administrators through a
single admin-gated read. That was decided deliberately in
[ADR-0057](0057-organisation-records-a-members-contact-address.md), with the retention and erasure
consequences worked through, and the console already prints it on the Members page today.

**Evidence.** `supabase/migrations/0027_member_display_names.sql:9-17`;
`supabase/migrations/0112_organisation_member_contact_email.sql:107`; ADR-0057 §3 and §4.

### 4.2 The options

**Option A — print the address.** "nomsa@example.com" where the mock says "Nomsa Khumalo".

*Cost:* the console is less warm to read, and two members from the same household with one shared
address are hard to tell apart.

**Option B — add a server-readable member name.** A second, plaintext name on the Organisation
membership row.

*Cost:* a new category of personal data the company holds about a person who never gave it for that
purpose, with its own retention, erasure and DPIA consequences — and ADR-0057 spent an entire section
establishing that a stored personal detail is a historical fact about one relationship that must be
dated, provenanced and erasable. A name added casually here reopens all of it.

**Option C — let the person supply an Organisation-facing name themselves**, on their phone, as a
deliberate act.

*Cost:* a build, and a blank column until people do it — which for a parent body is most of them,
most of the time.

### 4.3 Recommendation

**Option A.** Use the address the Organisation already holds, and do not introduce a second name.

It is the only option with no new exposure whatsoever: the address was obtained, dated, disclosed and
made erasable when the person joined the Organisation, and the console already shows it. Option B
trades a real privacy cost for a cosmetic gain in a table that is already legible. Option C is a
reasonable **later** refinement — a person naming themselves to their school is consent-shaped and
cheap once the rest of A46 exists — but it should not gate this item.

One consequence to accept openly: the console's member table will read as a list of addresses rather
than a list of people, and the mocked screens should be redrawn that way before anybody builds them.

---

## 5. Decision 3 — Does a Click belong to an Organisation?

> **The question, in one sentence.** How does the console know which Clicks are the school's?

### 5.1 What is true today

There is **no linkage at all.** Nothing in the schema connects an Organisation to a Click. The
`organisation` table holds a name, a billing address, a discount, a state and a salesperson; the
`organisation_membership` table holds an organisation, an account, a role, a state and two dates. No
column anywhere points from one world to the other, and ADR-0055 §2.1 says that in words.

So this is not a schema tweak — it is the creation of the first link between the commercial world and
the encrypted one. It is also unavoidable if the console manages Clicks at all: you cannot list a
school's Clicks without a record of which Clicks are the school's.

**Evidence.** `supabase/migrations/0104_organisation_foundation.sql:46-82` (both table definitions,
no Click reference); `docs/adr/0055-…md:36`.

### 5.2 The options

**Option A — an owning Organisation on every Click.** A nullable organisation column on the `click`
table.

*Cost:* every Click in the system — every family Click, every peer Click — grows a field describing
its relationship to a commercial entity. The field is null for almost all of them, which is harmless
in itself, but the shape of the data model now says *a Click may be owned*, and that is a statement
about the primitive rather than about schools. It also puts the link in the one table whose row for
every user is read constantly.

**Option B — a separate claim record.** A small table recording that an Organisation claims a Click:
the Organisation, the Click, when, by whom, and (if Decision 1 lands on Option C) the label.

*Cost:* one more table and one more join. Nothing else.

**Option C — derive it from the members.** Treat a Click as the school's if enough of its members
belong to the school.

*Cost:* wrong, and dangerously so. A school's parents belong to family Clicks, peer Clicks and other
schools' Clicks; a rule that infers ownership from overlap would hand a school's console a list
containing other people's private groups. This is not a cheaper option, it is a leak.

### 5.3 Recommendation

**Option B — a separate claim record.**

It puts the entire commercial-to-encrypted link in one named place that can be read, audited,
described in the protocol spec and revoked wholesale, instead of spreading a nullable owner across the
product's central primitive. It also makes the amendment to ADR-0055 sayable in one sentence — *an
Organisation may claim a Click, and that claim is the only thing connecting them* — which is a far
better sentence than *Clicks now have owners*. And the claim table is the natural home for the
Decision 1 label, the premises association, and anything else the console needs, so the boundary has
exactly one door rather than several.

Option C is rejected outright and should not be revisited.

---

## 6. Decision 4 — Can the console put somebody into a Click?

> **The question, in one sentence.** May an administrator, from a web page, cause a membership to
> exist for somebody else?

### 6.1 What is true today

**No RPC in the entire system can create a membership row for another account.** This is worth
stating plainly because the item files it under "membership only", which makes it sound like the
smallest part of the change. It is the largest.

Exactly two functions ever insert a membership, and both are the acting account's own:

- `create_click` mints the creator's own membership, keyed on the caller.
- `join_click` mints the caller's own membership, and only against a valid, unrevoked, unexpired,
  not-yet-exhausted invite token — self-scoped by the caller's identity throughout.

`admit_member` does not create anything; it flips an existing row from waiting to joined, and only
that row, and only if it is waiting. Migration 0101 made that edge single-writer on purpose, after
finding two functions that had been quietly activating members without an admin and therefore without
the group-key handover that makes membership mean anything.

So "membership only" is a new capability, not a smaller version of an existing one.

**Evidence.** `supabase/schema/functions/create_click.sql:48`;
`supabase/schema/functions/join_click.sql:196` and its token checks at `:153-166`;
`supabase/schema/functions/admit_member.sql:39-44`;
`supabase/migrations/0101_membership_activation_only_by_admit_member.sql:3`.

### 6.2 What makes it less alarming than it sounds

A membership row on its own is inert. Being in a Click does not let anybody see anything — the group
key is what does that, and the key is handed over by an administrator's **phone**, not by the server
and not by the console. The mocked console already draws this correctly: *"23 people are waiting for
their keys… this website never can, by design… Until then these members will see nothing, and that is
expected rather than broken."*

That paragraph is the strongest thing in the mock, and it is also the design constraint.

### 6.3 The options

**Option A — the console mints a waiting membership; an admin's phone admits.** The console can place
hundreds of people into a Click in one action; each lands *waiting*; the existing admission step, on
a phone, remains the sole path to *joined* and is what distributes keys.

**Option B — the console mints a joined membership directly.** Fewer steps for the school.

*Cost:* it breaks the single-writer rule that 0101 was written to establish, and it produces exactly
the failure 0101 fixed — members who are active, hold no key, and see nothing, with no state that
explains why. It also removes the last human act between a web page and somebody's presence in a
group.

**Option C — the console sends addressed invitations instead.** Reuse the Organisation's existing
addressed-invitation machinery ([ADR-0058](0058-addressed-invitations-and-per-photographer-flow.md),
[ADR-0061](0061-the-invited-address-decides-and-one-invitation-may-be-carried-across-a-sign-out.md)):
the console addresses 42 invitations, and each person's own tap creates their own membership, exactly
as today.

*Cost:* it contradicts what the workshop settled — membership without an acceptance step — and it
means a school's roster is only as complete as its parents' responsiveness, which is the problem the
console exists to solve. It is, however, the only option that leaves the "a membership is always the
account's own act" property completely intact, and it is worth Carl knowing it was available.

### 6.4 Recommendation

**Option A — waiting, never joined.**

It delivers what the workshop settled, and it costs nothing to keep the strongest existing invariant
intact: an administrator's phone stays the only thing that turns a placed person into a joined one,
because that is the step that hands over keys. The mock already describes this state and already
explains it to the administrator in good copy, so this is not an added concession — it is what the
design drew.

Option B should be rejected explicitly rather than allowed to happen by omission, because it is the
natural shortcut a builder will take when the waiting state feels like friction.

Option C is recorded as the more conservative fallback if the "placed without asking" property is
later found to sit badly with a school's own legal advice.

---

## 7. Decision 5 — Can the console make somebody a photographer without their agreement?

> **The question, in one sentence.** May an administrator, from a web page, switch on another
> person's right to take photographs that recognise children?

### 7.1 What is true today

This is the one the product has been most careful about, in the most places.

The project instructions call the photographer right a **two-sided grant** — an administrator
proposes, the member must explicitly accept — and give the reason: *administrators cannot drop people
into biometric-processing roles without consent.* That is a POPIA and GDPR hook, not a UX preference.

The code says the same thing, repeatedly and deliberately:

- The single carve-out that exists — an administrator granting the role **to themselves** — carries a
  comment saying it is self-scoped, that it has no target-account parameter to abuse, and that
  granting to somebody else *"still requires that member's own outstanding request plus
  `approve_capture` — this carve-out does not widen that path by one inch."*
- The withdrawal function is deliberately **not** administrator-gated, and its comment gives the legal
  citation: *"no admin approves it and no admin can block it, because a consent its subject cannot
  withdraw is not a consent (POPIA s.11(2)(b) / GDPR Art. 7(3))."*
- ADR-0055 promised the console could never do this, in five separate places (§3.1 above).

There is also a piece the item does not appear to know about, and it changes the shape of the answer.
**The administrator-initiated half of the two-sided grant already exists.** `propose_capture` is
administrator-gated, takes a target account, may bundle a licence — and deliberately does not flip the
right on. The member's own `accept_capture` does that, and enforces the licence rule when it does.
What is missing is only that the proposal records nothing durable and notifies nobody, so today the
member has no way to learn a proposal was made. The code says so itself, and says what should replace
it: *"When the durable proposal record lands, this becomes `approved` and this comment goes with
it."*

Note also the existing asymmetry: **taking the right away is already one-sided.** An administrator can
revoke another member's photographer right on their own. Only granting requires two parties.

**Evidence.** `supabase/schema/functions/self_grant_capture.sql:17-20`;
`supabase/schema/functions/relinquish_capture.sql:62` (the POPIA/GDPR citation);
`supabase/schema/functions/propose_capture.sql:14-21`;
`supabase/schema/functions/accept_capture.sql:60-67`;
`supabase/schema/functions/revoke_capture.sql:32-40`; `docs/adr/0055-…md:50`, `:153`.

### 7.2 Why a school roster makes this harder than it looks

A school Click's members are **not** all employees. The mocked Click list shows a "Whole School" Click
with 318 members tagged `#parent`, beside a "Staff Photography" Click with 12. A one-sided grant that
is entirely reasonable for a member of staff — the school is their employer, has a lawful basis, and
carries the controller's duty — is a different thing entirely when the account on the other end is a
parent. Switching a parent into a biometric-processing role from a web page, with no act of theirs, is
the precise scenario the two-sided rule was written for.

The distinction is available cheaply, because the Organisation already knows who its own people are:
an active Organisation membership is exactly the staff relationship, and the predicate that reads it
already exists.

**Evidence.** `supabase/schema/functions/is_organisation_admin.sql`;
`supabase/migrations/0104_organisation_foundation.sql:63` (`organisation_membership`).

### 7.3 The options

**Option A — a plain one-sided grant.** The console switches the right on for any member of a
console-managed Click.

*Cost:* overrules the two-sided rule, the "not by one inch" carve-out, ADR-0025, and five sentences of
ADR-0055 — and removes the consent hook the compliance story rests on, for parents as well as staff.

**Option B — propose from the console; the phone accepts.** The console presses the existing
proposal; the member's phone completes it. Requires building the durable proposal record and the
notification the code already asks for.

*Cost:* a school cannot switch a teacher on from the console alone, which is the specific thing the
workshop asked for. If the teacher does not open the app, the gala is not shot.

**Option C — one-sided, narrowed to the Organisation's own people.** The console may switch the right
on only for an account with an active membership of that Organisation. Everybody else — every parent
on the roster — still goes through the two-sided flow.

*Cost:* a school that wants a parent volunteer to shoot sports day must route that person through the
phone flow. That is a real limitation and should be named in the console copy rather than discovered.

**Option D — any of the above, plus a notice and a one-tap undo.** The person is told, in the app,
that they were made a photographer of a named Click by a named Organisation, with the withdrawal
control in the same place.

*Cost:* essentially nothing. The withdrawal function already exists, is already self-scoped, and
already carries the legal reasoning; the notification rail already exists and already carries an
almost identical message when a request is approved.

### 7.4 Recommendation

**Option C together with Option D — narrowed to staff, and always announced.**

This is the answer that keeps Carl's intent and the consent hook at the same time. His intent is that
a school can staff a shoot from a laptop without chasing teachers around a building; C delivers that
for every person the school employs, which is every person it actually needs to staff a shoot with.
The consent hook survives where it was written to matter — a parent is never switched into a
biometric-processing role by somebody else's console action — and the compliance story stays sayable
in one sentence: *the only people a school can make photographers from its console are its own.*

D is what makes C defensible rather than merely narrow. A right granted without an act, that its
subject is not told about and cannot find, is the shape of thing that reads badly in a DPIA and worse
in a newspaper. A right granted without an act, announced at the moment it happens, with the undo
beside it, is an ordinary employment instruction. The difference is one notification and one button,
both of which exist.

Option A is rejected: it buys the parent case, which is the case nobody actually asked for, at the
price of the consent hook. Option B is rejected as the primary path because it does not deliver the
item — but its missing half should be built anyway, because Option C leaves the two-sided flow as the
route for every parent, and that flow currently has no durable proposal and no notification, which is
a defect the code has been complaining about in a comment for some time.

---

## 8. Decision 6 — What tells the member?

> **The question, in one sentence.** When the console places somebody in a Click or makes them a
> photographer, what does that person see?

### 8.1 What is true today

The photographer right is not decorative. On a phone it decides two things at once: which people the
camera is allowed to recognise, and which Clicks appear as places the photographer can publish to.
Both read the same flag, a few lines apart.

So a right granted from a console lands as a change in what somebody's camera does, and what their
publishing screen offers, with no event in between.

The good news is that the rail already exists and is already used for exactly this kind of message.
When a member asks for the photographer right and an administrator approves it, the member is sent a
content-light notification saying so. Joining and admission both notify as well.

**Evidence.** `ios/MyClick/Backend/BackendRosterProvider.swift:695` (the recognition set) and `:736`
(the publish destinations); `supabase/schema/functions/approve_capture.sql` (the approval
notification); `supabase/schema/functions/admit_member.sql:46-53`.

### 8.2 Recommendation

**Reuse the existing notification rail; do not build a new one, and do not ship any of this silent.**

A portal-minted membership and a portal photographer grant should each enqueue a content-light
notification, in the same shape as the ones that already fire. Silence would be a silent fallback in
the exact sense the house rules forbid: a load-bearing change to what a person's camera does, arriving
with no signal. It would also make Decision 5's Option D unimplementable, since a notice the person
never receives is not a notice.

One correction to the framing worth recording: the system is **not** silent on this today. The
two-sided approval path notifies the member. It is only the *proposed new one-sided path* that has no
notification, precisely because it does not exist yet — which means this is a thing to build in, not a
gap to fix.

---

## 9. What is not in question

Recorded so nobody relitigates them while building:

- **A child is never opted into recognition from the console.** Not by an administrator, not by a
  hashtag, not by a bulk action, not by an import. Recognition is a parent's act on a phone. Nothing
  in any of the six decisions touches this, and any design that appears to should be stopped.
- **A hashtag never moves anybody.** It stages a proposal that a person reviews by name before
  anything happens. The mock's two distinct waiting markers — one that is the administrator's move,
  one that is a phone's — are the correct model and should survive into the build.
- **The last administrator cannot be switched off.** A Click with no administrator can never again be
  synced or managed, because only an administrator's phone can hand over keys.
- **The console never holds a group key.** Every option in Decision 1 except the rejected Option D
  leaves this untouched, and Option D moves the decryption to a phone rather than the server.
- **Revocation stays forward-only.** A former administrator's phone keeps the key it was given. The
  mock says this plainly and the copy must keep saying it.

---

## 10. What each answer obliges, beyond code

Under the house rule that a feature ships its own brand and protocol updates, these land **with** A46
and not after it:

- **If Decision 1 lands on Option C**, the public "what we store" page gains a line, the copy guide
  gains the disclosure sentence, and the console shows it at the point of typing. ADR-0055 §2.1's
  "no relationship to any Click" is amended in place, with this ADR named as the amendment — not
  reinterpreted.
- **If Decision 3 lands on Option B**, `PROTOCOL.md` §6.2 and `docs/data-model.md` gain the claim
  record, and ADR-0055's boundary paragraph is restated as *an Organisation may claim a Click, and
  that claim is the whole of the relationship.*
- **If Decision 4 lands on Option A**, the data model records that a membership may now be created by
  an Organisation administrator, and that `admit_member` remains the sole writer of the joined edge.
- **If Decision 5 lands on Options C and D**, ADR-0025 is amended to record the staff-scoped
  exception, the DPIA scope gains it, and the console copy states the parent limitation rather than
  leaving an administrator to discover it.
- **The mocked screens are redrawn** before anybody builds them, with labels where names were and
  addresses where people's names were. Building from the current mocks would produce a console that
  cannot be filled.

---

## 11. Alternatives considered and rejected

- **Give the console a group key.** Rejected. It makes a browser a key-holder, which is the single
  change most likely to turn the privacy story from an architecture into a claim — and it does not
  even work for the common case, because the Organisation administrator is frequently not a member of
  the Click and holds no key to be given.
- **Model the Organisation as a Click after all**, so everything is inside the boundary. Rejected
  already by ADR-0055 §3, for reasons that have not changed: the server must read and invoice
  commercial data, and forcing it through a boundary built to prevent that yields either a broken
  billing system or a leaky Click.
- **Infer a school's Clicks from its members' memberships.** Rejected in §5.2 — it would surface other
  people's private groups in a school's console.
- **Let the console opt children in when a parent has "already consented on paper".** Rejected without
  qualification. Paper consent held by a school is not the guardian act the recognition model is built
  on, and this is the one line in the product that has no exception.
- **Ship the one-sided photographer grant unnarrowed and add the consent story later.** Rejected. The
  consent hook is the thing that makes the whole institutional posture defensible; adding it back
  after a school has been onboarded means changing what a school was told it could do.

---

## 12. Relates to

- **[ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md)** — the
  Organisation as a commercial entity outside the boundary. **Amended by every non-null answer
  above**; its "no relationship to any Click" sentence is the thing this ADR exists to reopen
  deliberately rather than by accident.
- **[ADR-0025](0025-photographer-role-request-and-approve.md)** — the two-sided photographer grant.
  Decision 5 is entirely about whether, and how far, this bends.
- **[ADR-0046](0046-school-admin-verified-email-exception.md)** — the precedent for a named,
  category-gated, disclosed exception to the privacy posture. Decision 1's recommendation follows its
  shape.
- **[ADR-0057](0057-organisation-records-a-members-contact-address.md)** — the addresses the
  Organisation already holds, which is what makes Decision 2 cheap.
- **[ADR-0058](0058-addressed-invitations-and-per-photographer-flow.md)** and
  **[ADR-0061](0061-the-invited-address-decides-and-one-invitation-may-be-carried-across-a-sign-out.md)**
  — the addressed-invitation machinery that Decision 4's Option C would reuse.
- **[ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md)** — key
  distribution rides on admission, which is why Decision 4 keeps the admitting step on a phone.
- **[ADR-0018](0018-guardian-optin-immediate-admin-curates-by-removal.md)** — guardian opt-in is the
  parent's act, which is why no console decision here touches recognition.
- **[organisation-portal-slice-1-design.md](../organisation-portal-slice-1-design.md)** — the design
  that states, in its opening principles and again in its description of the Organisation entity,
  that the Organisation has no relationship to any Click. It needs the same amendment as ADR-0055.
