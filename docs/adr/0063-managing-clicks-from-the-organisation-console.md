# ADR 0063 — Managing Clicks from the Organisation console

*Status: **Proposed** (2026-08-18), **except Decision 1, which is ACCEPTED (2026-08-18).***

***DECISION 1 IS ACCEPTED 2026-08-18 BY FOUNDER DECISION — A CLICK'S NAME MAY BE SERVER-VISIBLE.** A
Click created or renamed from a surface that supplies a name in readable form has a readable name, and
myClick can read it. The earlier posture was over-caution that now needs correcting, and the real
damage to the privacy promise is trivial, because* "our mission is to protect children's faces from
public access, not protecting the name of the thing which manages that" *— and by accepting that
Clicks can be created from the portal,* "the naming of it (and access to the name) was implicitly
removed from any encrypted E2E promise." *Nothing else moves: photographs, faces, embeddings, member
names, the group key and recognition are all exactly as they were. It is **forward-only and cannot be
otherwise** — the server has never held the key that seals an existing Click's name, so no migration
can give an existing Click a readable one; an administrator opening the console will see existing
Clicks unnamed, and that is the decision working. This amends
[ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) at five places,
[organisation-portal-slice-1-design.md](../organisation-portal-slice-1-design.md) at two, and
`PROTOCOL.md` §5.1, §5.3 and §5.6 in the `myclick-protocol` repo. See [§3](#3-decision-1--can-the-company-read-a-console-managed-clicks-name).*

*The other five decisions are still open. Stack item A46 wants an Organisation to create and manage
Clicks from the web console, because a phone cannot marshal hundreds of people into groups. The
workshop settled the product shape; what it did not settle is that the console, as drawn, **could not
render the screens it was designed with** — which is what Decision 1 has now answered. Four more
questions sit behind it, each of which also changes something the product has promised in writing.
This ADR lays out six decisions, each with what the code does today, the options with their real
costs, and a recommendation. **The founder takes them; apart from Decision 1 nothing here is accepted,
and no code, migration or RPC has been written.** If accepted, the remainder further amends
[ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.1, §2.2 and §4,
and touches [ADR-0025](0025-photographer-role-request-and-approve.md)'s two-sided grant; the copy
guide, the public "what we store" page and `PROTOCOL.md` §6.2 all move with them, as part of A46
rather than after it.*

## Table of contents

1. [The six decisions, in one line each](#1-the-six-decisions-in-one-line-each)
2. [Context](#2-context)
3. [Decision 1 — Can the company read a console-managed Click's name?](#3-decision-1--can-the-company-read-a-console-managed-clicks-name) — **ACCEPTED 2026-08-18**
   - [ANSWER — Option A. Accepted 2026-08-18 by founder decision.](#answer--option-a-accepted-2026-08-18-by-founder-decision)
   - [3.1 What was true until 2026-08-18](#31-what-was-true-until-2026-08-18)
   - [3.2 The options that were weighed](#32-the-options-that-were-weighed)
   - [3.3 The decision, and what was weighed against it](#33-the-decision-and-what-was-weighed-against-it)
   - [3.4 What this does not move](#34-what-this-does-not-move)
   - [3.5 This is forward-only, and it cannot be otherwise](#35-this-is-forward-only-and-it-cannot-be-otherwise)
   - [3.6 Does the sealed name stay? — recommendation](#36-does-the-sealed-name-stay--recommendation)
4. [Decision 2 — How does the console name a person?](#4-decision-2--how-does-the-console-name-a-person)
5. [Decision 3 — Does a Click belong to an Organisation?](#5-decision-3--does-a-click-belong-to-an-organisation)
6. [Decision 4 — Can the console put somebody into a Click?](#6-decision-4--can-the-console-put-somebody-into-a-click)
7. [Decision 5 — Can the console make somebody a photographer without their agreement?](#7-decision-5--can-the-console-make-somebody-a-photographer-without-their-agreement)
8. [Decision 6 — What tells the member?](#8-decision-6--what-tells-the-member)
9. [What is not in question](#9-what-is-not-in-question)
10. [What each answer obliges, beyond code](#10-what-each-answer-obliges-beyond-code)
    - [10.1 The public claims Decision 1 touches, and where they live](#101-the-public-claims-decision-1-touches-and-where-they-live)
11. [Alternatives considered and rejected](#11-alternatives-considered-and-rejected)
12. [Relates to](#12-relates-to)

---

## 1. The six decisions, in one line each

| # | The question | Recommendation |
| --- | --- | --- |
| **1** | Can myClick's servers read the name of a Click a school manages from the console? | **ACCEPTED 2026-08-18 — YES.** A Click named from a surface that supplies a readable name has a readable name, and we can read it. Not a label standing next to the name: the name. Forward-only — existing Clicks stay unnamed to the console until somebody renames them from it, and no migration can change that. Photographs, faces, member names, the group key and recognition do not move. |
| **2** | How does the console show who a member is, when member names are sealed too? | **By the email address the Organisation already holds.** No new exposure at all — it was recorded, dated and disclosed when they joined. Do not add a server-readable member name. |
| **3** | Does a Click get an owning Organisation? | **Yes, but as a separate claim record, not a column on every Click.** One narrow, auditable place where the link exists, rather than an owner field on every family Click in the system. |
| **4** | Can the console place somebody into a Click? | **Yes, and this is the biggest change in the item — nothing in the system can do it today.** Place them *waiting*, never *joined*: an admin's phone still performs the step that actually lets them see anything. |
| **5** | Can the console make somebody a photographer without their agreement? | **Only for the school's own staff, and only with a notice they can undo in one tap.** A parent on the roster is never switched on from a console. |
| **6** | What tells a person any of this happened? | **A notification, on the rails that already exist.** Silence here would be the one thing the house rules forbid outright. |

Decisions 1 and 5 are the two that cost something real. Decisions 2, 3, 4 and 6 are cheap once 1 and
5 are settled. **Decision 1 is now settled** — the row above records the answer, not a
recommendation — and Decisions 2 through 6 remain open.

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
Photos" is asking for something the architecture forbade, and the honest options were to change what
the server stores, to change what the console shows, or to change where the decryption happens. That
is Decision 1 — **answered 2026-08-18: change what the server stores, for the Click name and for
nothing else.** Member names are untouched by that answer and are still sealed, so the member half of
this section stands as written and is Decision 2's problem.

**Evidence.** `supabase/migrations/0023_pii_click_name_ciphertext.sql:47` adds `name_ciphertext`;
`:53` records `click.name` as retired to a placeholder; `:90` makes `create_click` refuse a plaintext
name outright. `supabase/migrations/0024_click_name_no_plaintext_to_nonmembers.sql:16-22` replaces the
non-member reads with a derived stub. `supabase/migrations/0027_member_display_names.sql:9-17` seals
member names per audience.

---

## 3. Decision 1 — Can the company read a console-managed Click's name?

> **The question, in one sentence.** When a school makes a Click from the web console and calls it
> "Grade 3 Photos", may myClick's servers hold that phrase in readable form?

### ANSWER — Option A. **Accepted 2026-08-18 by founder decision.**

**A Click's name may be server-visible.** A Click created or renamed from a surface that supplies a
name in readable form has a readable name, and myClick can read it.

The founder's reasoning, in his own framing: the earlier posture was over-caution that now needs
correcting, and the real damage to the privacy promise is trivial, because *"our mission is to protect
children's faces from public access, not protecting the name of the thing which manages that"* — and
by accepting that Clicks can be created from the portal, *"the naming of it (and access to the name)
was implicitly removed from any encrypted E2E promise."*

**Decision 1 is Accepted. The ADR as a whole stays Proposed**, because Decisions 2 through 6 are still
open and still need the founder. Decision 1 does not wait for them, and nothing below reopens it.

### 3.1 What was true until 2026-08-18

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

That was the promise, made in the header, the decision, the rejected alternatives, the consequences,
and the database. The answer taken amends it, and the amendment is written down rather than absorbed
quietly: ADR-0055 now carries a dated amendment at its status header and at each of the five prose
places above, with every original sentence kept and this ADR named as the amendment.

**Evidence.** `docs/adr/0055-…md:36`, `:50`, `:136`, `:142`, `:153`;
`supabase/migrations/0104_organisation_foundation.sql:91-92`, the table comment on
`public.organisation`.

**Two corrections to that evidence, found while amending, and both worth having on the record.**

*The schema comment needs no change.* `public.organisation`'s comment — *"Never a Click; holds no key
and no ciphertext"* — was checked and stays true word for word: the readable name lives on the Click
record, not on the Organisation record, so the Organisation table goes on holding no key and no
ciphertext. It is called out here so nobody reads its absence from the amendment list as an oversight.

*The retired `click.name` column is not uniformly a stub.* A Click created before migration 0023 and
never renamed since still holds its **real** name in that column, in the clear. Migration 0024 left it
there on purpose — it is the only copy the server can hand back to a member's phone to be re-sealed —
and closed every read that could return it to a non-member. That leftover plaintext is not a route to
a console name, and §3.5 records why the console must never read it.

### 3.2 The options that were weighed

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

### 3.3 The decision, and what was weighed against it

**Option A. The name itself, in the clear — not a label standing next to it.**

This paper originally recommended Option C, the middle path: an Organisation-visible *label* that is
explicitly not the Click's name. The founder considered it and took the direct route instead. The
record of that argument stays above in §3.2, and the reasons it lost are worth writing down, because
they are the reasons a middle path is the wrong shape here rather than merely a slower one.

**Why the direct route.** Three things, in the founder's order.

1. **The mission is the faces, not the filing.** myClick exists to keep other people's children out of
   photographs. A group's name is the handle on the folder, not the thing in it. Spending the
   product's hardest engineering — key distribution, ratchets, per-audience seals — on a phrase like
   "Grade 3 Photos" buys very little protection and costs a console that cannot be used.
2. **The portal already conceded it.** The moment a Click can be created from a web page by an
   administrator typing into a text box, the name of that Click has left the encrypted world, because
   there is no key in the browser to seal it with. Option C did not avoid that; it renamed it. The
   §3.2 analysis of Option C says so in its own words — an administrator types the real name into the
   label box, and the operator ends up able to read it either way. Given that, the honest thing is one
   name that everyone knows is readable, rather than two names, a story about the difference, and the
   drift between them that a second name always produces.
3. **Over-caution has a price, and it was being paid.** The sealing of the Click name in migration
   0023 was a correct instinct applied one field too far. It is being corrected deliberately, in the
   open, with the consequences written down — which is a different act from letting it erode.

**What was weighed and accepted.** These are the costs of Option A as §3.2 stated them, recorded as
accepted consequences rather than as warnings:

- A school's group names — "Grade 3 Photos", "Gala Evening", "Under-9 Rugby Tour" — sit in readable
  form on infrastructure the company controls, and are readable by anyone who can read the database:
  staff, a subpoena, a breach.
- Group names are not neutral. A Click named for a support group, a remedial class or a religious
  cohort says something about the children in it. The name is the one field where that is true, and
  it is now readable wherever it was supplied in readable form.
- It is hard to walk back. Once a school's names are in the clear, re-sealing them is a migration
  nobody schedules.

**Option B** (change nothing) is rejected: it does not deliver the item, and a console listing forty
hex codes has no reason to exist. **Option D** (an administrator's phone decrypts and feeds the
browser) is rejected outright rather than parked: it reintroduces the phone as the bottleneck the
console exists to remove, and it fails for the most common Organisation administrator — a bursar or
office manager who is not a member of the Click at all and holds no key. **Option C** is rejected for
the reasons in point 2 above.

The honest sentence for the founding brief, the copy guide and the public "what we store" page is
roughly: *we can read the name of a group that was named from the web console. We cannot read the
photographs, the faces, or who is in the group by name — and a group named on a phone keeps its name
sealed, as it always has.*

### 3.4 What this does not move

Recorded precisely, because a name is the only thing that changed and a reader skimming the headline
will assume more:

- **Photographs, faces and embeddings are untouched.** Every biometric guarantee in `PROTOCOL.md` §5
  stands exactly as written. Nothing here lets the server see a child.
- **Member and person names stay sealed.** Migration 0027's per-audience seals are untouched. The
  console still cannot print "Nomsa Khumalo" — that is Decision 2, and it is still open.
- **The group key is untouched.** No key is created, moved, escrowed or given to a browser. The
  console still holds no group key and still cannot decrypt anything.
- **Recognition is untouched.** No console action causes a camera to recognise a child, and no child
  is opted in from a console. ADR-0055 §2.2 and §4 stand as written.
- **Rotation is untouched.** `PROTOCOL.md` §6.4's obligation to re-seal the sealed name on rotation
  goes on applying to every Click that still has a sealed name.
- **Every Click named on a phone keeps its sealed name.** Family Clicks and peer Clicks are not
  reached by this at all, because nothing in their flow supplies a name in the clear.

### 3.5 This is forward-only, and it cannot be otherwise

**Existing Clicks have no server-visible name and cannot be given one by a migration.** This is not a
scheduling choice or a phased rollout — it is a fact about the cryptography, and it will not change
later.

The only copy of an existing Click's name is `click.name_ciphertext`, sealed under that Click's group
key. The server has never held that key and cannot decrypt the field. There is no server-side
operation — no migration, no backfill, no batch job, no support action — that can turn an existing
sealed name into a readable one. The only party who could is a member's own phone, by choosing to send
the name again in the clear.

So a readable name exists **only** for a Click that was created, or renamed, from a surface that
supplies one. Everything else has no readable name, and will not acquire one by waiting.

**The consequence an administrator will meet on day one.** A school administrator who opens the
console for the first time, having already run its Clicks from phones, sees those Clicks **unnamed** —
short codes, not "Grade 3 Photos". That is the decision working correctly. It is not a bug, not a sync
delay, and not something a support ticket can fix. The path to a name is to rename the Click from the
console, which supplies one; the console should say so plainly at the moment the administrator is
looking at the blank.

**One detail found while verifying this, stated so it is never mistaken for a shortcut.** A Click
created before migration 0023 and never renamed since still holds its original name in the retired
`click.name` text column. Migration 0024 deliberately left it there — it is the only copy the server
can hand a member's phone to re-seal — and closed every read that could return it to a non-member,
replacing them with a derived short code. That leftover plaintext is **not** a source the console may
read. Reading it would put names on screen for Clicks whose members never chose to expose them, which
is precisely the thing this decision does not do. The console reads the readable-name field and
nothing else.

### 3.6 Does the sealed name stay? — recommendation

The question the founder still has to settle: with a readable name in play, does
`click.name_ciphertext` remain — so the name is held both ways — or does the readable name replace it?

**Recommendation: the sealed name stays, and the readable name is a new field beside it, empty by
default and never backfilled. Where a readable name exists, it is the Click's name on every surface;
where none exists, the sealed name is the Click's name, exactly as today.**

Four reasons, in order of how much they settle:

1. **Replacement is not available for the existing population.** The server cannot read
   `name_ciphertext`, so removing it does not migrate a name — it deletes one, irrecoverably, for
   every Click in existence. That single fact rules replacement out for anything already created.
2. **Replacement would go far wider than the decision.** Every family Click and every peer Click is
   named on a phone, and a phone seals what it writes. If the readable name replaced the sealed one,
   every family in the product would hand the server its group name. The decision taken is about
   Clicks named from a console, not about all Clicks, and the storage should not quietly widen it.
3. **The existing `click.name` column must not be reused for this.** It already holds real plaintext
   names for pre-0023 Clicks (§3.5). A new, empty, explicitly-named field means "has a readable name"
   is a property that can be counted, audited and reported honestly — and its default is nothing.
4. **Holding a name twice is only dangerous when two writers disagree, and one rule removes that.**
   The rule is precedence, not synchronisation: **a readable name, where one exists, is the name.**
   The console has no key and can only ever write the readable half; under this rule it does not need
   the other half, and the phone follows the same rule rather than a second one. A Click therefore has
   exactly one live name at all times, and which kind it is, is a visible property of the Click rather
   than a race between two writers.

Two mechanical consequences fall out of this and belong to whoever builds A46, not to a later sprint:

- `create_click` today **raises** on anything but a sealed name, by design. A console that creates a
  Click needs an entry point that accepts a readable name and no ciphertext. The existing function's
  refusal is not an obstacle to route around — it is the guard that keeps every phone-created Click
  sealed, and it should keep refusing.
- The phone's Click list must prefer a readable name when there is one. Until it does, a Click renamed
  from the console shows its old sealed name on a phone — which is the exact drift the precedence rule
  exists to prevent, so the two land together.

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
- **The console never holds a group key.** Decision 1's accepted answer leaves this untouched: a
  readable name is stored readable, so nothing needs decrypting in a browser and no key goes near one.
- **Revocation stays forward-only.** A former administrator's phone keeps the key it was given. The
  mock says this plainly and the copy must keep saying it.
- **A Click's name being readable does not make anything else readable.** Photographs, faces,
  embeddings, member names, rosters and premises are exactly where they were. Anyone building from
  Decision 1 who finds themselves widening a second field has left the decision behind (§3.4).

---

## 10. What each answer obliges, beyond code

Under the house rule that a feature ships its own brand and protocol updates, these land **with** A46
and not after it:

- **Decision 1 landed on Option A, and its obligations are discharged with this ADR** (2026-08-18),
  not left for A46 to remember:
  - [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) carries a dated
    amendment at each of the five places it stated the posture — the status header, §2.1, §2.2, §2.5,
    §3 and §4 — with the original sentence kept and marked superseded rather than rewritten, and this
    ADR named as the amendment.
  - [organisation-portal-slice-1-design.md](../organisation-portal-slice-1-design.md) carries the
    same amendment at its two statements (its opening principles, and its description of the
    Organisation record).
  - `PROTOCOL.md` in the `myclick-protocol` repo is amended at §5.1 (what the server holds), §5.3
    (what the server can therefore infer) and §5.6 (app-domain names are server-blind), **before** any
    implementation lands, per the house rule that the spec precedes the code.
  - The `public.organisation` table comment needs no change, and §3.1 records why.
  - The public "what we store" surface and the copy guide take the sentence in §3.3. The console says,
    at the point an administrator meets an unnamed Click, that we can read a name typed there and that
    existing Clicks stay unnamed until renamed (§3.5).
- **If Decision 3 lands on Option B**, `PROTOCOL.md` §6.2 and `docs/data-model.md` gain the claim
  record, and ADR-0055's boundary paragraph is restated as *an Organisation may claim a Click, and
  that claim is the whole of the relationship.*
- **If Decision 4 lands on Option A**, the data model records that a membership may now be created by
  an Organisation administrator, and that `admit_member` remains the sole writer of the joined edge.
- **If Decision 5 lands on Options C and D**, ADR-0025 is amended to record the staff-scoped
  exception, the DPIA scope gains it, and the console copy states the parent limitation rather than
  leaving an administrator to discover it.
- **The mocked screens are redrawn** before anybody builds them, with the readable name where the
  Click name was and addresses where people's names were. Building from the current mocks would
  produce a console that cannot be filled.

### 10.1 The public claims Decision 1 touches, and where they live

A full sweep of the marketing site, the Help content, the copy guide, the founding brief, the legal
notes and the app's own on-screen copy was run on 2026-08-18. The result is recorded here so nobody
has to run it again, and so nothing is quietly left false.

**First finding, and it matters: there is no "what we store" page.** It has been referenced as a
marketing asset in CLAUDE.md and the founding brief for months and has never been written. Its live
stand-in is `PROTOCOL.md` §5.1, which is why that section was amended (2026-08-18) rather than a
marketing page. When the page is eventually written, the sentence in §3.3 is the line it needs.

**Corrected in this repo, 2026-08-18:**

| Where | What it said | What was done |
| --- | --- | --- |
| `docs/adr/0055-…md` — status header, §2.1, §2.2, §2.5, §3, §4 | the no-Click-relationship / no-plaintext posture, in five places plus the header | amended in place, originals kept and dated |
| `docs/organisation-portal-slice-1-design.md` §3 principle 1 | *"the server never learns who is in which class"* | narrowed in place, original kept |
| `docs/organisation-portal-slice-1-design.md` §4.1 | *"No ciphertext, no group key, no relationship to any Click"* | annotated: still true of the record, no longer a promise about the company |
| `docs/copy-guide.md` | had no rule about names, and taught *"we never see the face data unencrypted"* as the exemplar | gains §8, the approved sentence, and retires *"our servers hold only ciphertext"* |
| `PROTOCOL.md` §5.1, §5.3, §5.6 (`myclick-protocol` repo) | *"a Click's name under the Click's group key"*; *"the server reads none of them"* | amended ahead of implementation; §5.6 retitled and the original opening kept |

**Owed, and deliberately not done here.** These are product code and published Help content, which do
not belong in a documents-only change and do not live on `main`. They ship with A46:

- **`myclick-help` repo — two published sentences are now false.**
  `atoms/myclick-and-the-law-on-childrens-photos.md` says *"our servers hold only ciphertext"* — an
  unqualified claim, in the section a school's data-protection officer reads. `atoms/provenance-stamp.md`
  says the Click ids in a photo's stamp resolve to names on your device *"so the names stay where they
  always were, with you"* — the mechanism is still true, the promise attached to it is not. Both are
  already in the built Help pack. A third line in the same atom calls the stamped Click ids *"opaque"*,
  which is now true of everyone except us. The repo has **no** atom about Click-name visibility, and
  should gain one.
- **The app's own copy repeats one formula in five places** — *"the server can't read any of it"* — in
  the opt-in, recognised-people, pending-queue and roster screens. Each is scoped by context to
  something that is still sealed, so none is flatly false; the opt-in screen is the sharp one, because
  it prints the Click's name in the same sentence. The join screen's *"you'll be a member and you'll
  see the Click's name"* implies a secrecy that no longer holds for a console-named Click.
- **`ios/MyClick/Crypto/help-contract.yaml`** states the crypto module's purpose as keeping
  *"private names"* unreadable to the service. Unqualified, and in this codebase's vocabulary that
  includes the Click name. It projects into published Help evidence, so it is user-facing.
- **The marketing tagline** *"On-device, end-to-end encrypted"* appears on the splash and on the two
  invite landing pages. Still fair — the photos and biometrics are — but it is the sentence most
  likely to be quoted back at us. `web/README.md` additionally claims *"no plaintext name touches any
  server"*, which is true of the join page and reads as a global promise.
- **The console currently makes no privacy claim at all**, and now owes two: at the point of typing a
  name, and at the point an administrator meets an unnamed existing Click (§3.5).
- **The DPIA scope** gains the readable Click name. `docs/legal/` holds one note today and no full
  DPIA; the note's own phrasing (*"all names in the response are ciphertext the server cannot read"*)
  is correct for the read it describes and is the pattern that must not be copied forward.

---

## 11. Alternatives considered and rejected

- **An Organisation label that is not the Click's name** (Decision 1, Option C). Rejected 2026-08-18
  by founder decision, after being the paper's own recommendation. It does not avoid the exposure — an
  administrator types the real name into the label box — it renames it, and buys a second name for one
  thing that will drift from the first. The full weighing is kept in [§3.2](#32-the-options-that-were-weighed)
  and [§3.3](#33-the-decision-and-what-was-weighed-against-it).
- **Show short codes and let the school keep a crib sheet** (Decision 1, Option B). Rejected: it does
  not deliver the item. A console listing forty hex codes has no reason to exist.
- **Have an administrator's paired phone decrypt names and feed the browser** (Decision 1, Option D).
  Rejected outright rather than parked: it reintroduces the phone as the bottleneck the console exists
  to remove, and it fails for the bursar or office manager who is not a member of the Click and holds
  no key.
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
  Organisation as a commercial entity outside the boundary. **Amended 2026-08-18 by Decision 1**, at
  its status header, §2.1, §2.2, §2.5, §3 and §4; each original sentence is kept and marked
  superseded, with this ADR named. It will be **further amended by every non-null answer** to
  Decisions 2 through 6. Its "no relationship to any Click" sentence is the thing this ADR exists to
  reopen deliberately rather than by accident.
- **`PROTOCOL.md` §5.1, §5.3 and §5.6** (the separate `myclick-protocol` repo) — what the server
  holds, what it can infer, and the server-blindness of app-domain names. Amended 2026-08-18 by
  Decision 1, ahead of any implementation.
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
