# Organisation proof of concept, and the day billing starts

*Status: **DESIGN UNDER DISCUSSION**, not an accepted decision. Written 2026-08-18 to capture a
live design session before it evaporated. Seven points in [§3](#3-what-is-settled) are settled and
are written as decisions; four in [§8](#8-what-is-open) are open and are written as questions with a
recommendation attached. Nothing here has shipped, no migration ordinal is claimed, and no ADR is
amended yet. When this is accepted it will want an ADR of its own, because it changes when an
Organisation owes money — which [ADR-0062](adr/0062-an-organisation-seat-order-provisions-on-credit.md)
answered once already and answered differently.*

## Table of contents

1. [What this is](#1-what-this-is)
2. [The two things the operator sets, and why they are two](#2-the-two-things-the-operator-sets-and-why-they-are-two)
3. [What is settled](#3-what-is-settled)
4. [What the Organisation sees](#4-what-the-organisation-sees)
5. [The warning, and why billing waits on delivery](#5-the-warning-and-why-billing-waits-on-delivery)
6. [Where the invoice comes from](#6-where-the-invoice-comes-from)
7. [The nightly sweep](#7-the-nightly-sweep)
8. [What is open](#8-what-is-open)
9. [What exists today, and the four places this design was wrong about it](#9-what-exists-today-and-the-four-places-this-design-was-wrong-about-it)
10. [Questions this raised that nobody has asked yet](#10-questions-this-raised-that-nobody-has-asked-yet)
11. [Identifier reference](#11-identifier-reference)

## 1. What this is

An Organisation can run a **proof of concept** — a period during which it uses myClick in full and
is not billed. The period is not a fixed length. Some are a term, some are a month, some run until a
governing body meets. At the end of it, billing starts.

Separately, a handful of Organisations are **ours** — the test rigs, the demo accounts, the one we
show a prospect on a laptop. Those are never billed at all, and there is no end date to wait for.

Both are set by the operator — myClick staff, meaning Carl — and neither is something an
Organisation's own administrator can touch. Both surface on a settings card the Organisation can
read.

The whole of this document is about two facts on a commercial record and the machinery that has to
exist before either of them can safely turn into an invoice. It is not about pricing (that is
[ADR-0042](adr/0042-flow-pricing-photographer-metered.md)), not about what a seat buys
([ADR-0055](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md)), and not
about why seats go live before anyone pays
([ADR-0062](adr/0062-an-organisation-seat-order-provisions-on-credit.md)).

## 2. The two things the operator sets, and why they are two

The first is **a date**: the day this Organisation's free period ends. Empty for almost everybody,
because almost everybody is paying already.

The second is **a switch**: this Organisation is ours, and is never billed.

The temptation is to make them one thing — a single "not billed" flag with an optional date. Resist
it. They mean different things, they end differently, and one of them is already wired to something
frightening. That is [§3](#3-what-is-settled), decision 1.

## 3. What is settled

Seven points came out of the session settled. They are written here as decisions so the build does
not have to re-argue them.

### 3.1 Two separate flags, never one

There is already a switch on an Organisation that means "this one is ours". It is called
`is_test_rig`, it arrived in migration `0126`, and **the only thing in the entire codebase that
reads it is the function that wipes an Organisation back to nothing.** That is not incidental — it
is the point of the column. The wipe refuses to run against any Organisation where the switch is
off, which is precisely what stops a destructive reset ever touching a real customer.

So if we reused that switch to mean "exempt from billing", then the moment we marked a real school
billing-exempt for its proof of concept, **we would have armed the wipe against it.** One operator
mistake later and a real customer's Organisation is at baseline.

Billing exemption is therefore its own flag, on its own column, read by billing and by nothing else.
The two facts overlap in practice — our test Organisations are both — but they must never share
storage. A flag that authorises deletion is not a flag you spend on convenience.

### 3.2 A nullable date, not a new state

An Organisation has a state: `active`, `suspended`, or `closed`. It is tempting to add a fourth for
the proof of concept.

Do not. **An Organisation running a proof of concept is fully active.** Every door is open, every
seat works, every photograph is taken. The only thing that is different is that we have not started
charging yet, and that is a fact about money rather than a fact about access.

A fourth state would be worse than useless — it would be actively expensive. Every check anywhere in
the product that currently asks "is this Organisation active?" would have to learn about the new
value, and every one of those places is a place where forgetting means a working Organisation whose
console has gone dark. The date is a date. It sits beside the state and changes nothing about it.

### 3.3 The Organisation sees its deadline and cannot move it

This copies a pattern we already decided, on 2026-08-14, about the negotiated discount. The reasoning
was written down at the time and it transfers exactly:

> A negotiated discount the customer cannot see is not a discount — it is a surprise arriving on an
> invoice, and the first thing a bursar does with a surprise is telephone somebody.

The same is true of a deadline. An Organisation that discovers its free period ended when the invoice
lands has been ambushed, and being ambushed is the fastest route from customer to ex-customer. So the
date is **shown**, with a plain sentence beside it saying it was agreed with myClick and cannot be
changed from this console.

The mechanism for "operator only" already exists and does not need inventing. The discount setter is
granted to **nobody** — not to signed-in users, not to anonymous ones — which means the only way to
call it is with a service-role connection, which only we have. That is the whole mechanism. There is
no operator role to create, no new privilege tier, no admin flag on an account. Reuse it. Seeing a
number and being able to write it are separate grants, and this adds only the first.

### 3.4 Billing is fail-closed on delivery, not on configuration

The instinct was to make the deadline safe by demanding a billing contact before it could be set. It
turns out that adds nothing: an Organisation cannot be created without a billing email in the first
place — the column has been mandatory since `0104` and the creation function refuses an empty one.
Every Organisation already has one. Guarding on it is a check that can never fail.

The thing that can actually fail is **the warning email arriving.** So that is where the gate goes:

> **The deadline may only turn into an invoice if the warning was provably delivered. If it bounced,
> billing does not start. It holds, and it raises to the operator.**

This is the house rule — load-bearing things fail loud rather than degrading quietly — pointed at
the one place where degrading quietly means invoicing somebody who was never told.

**This is expensive, and it should be stated plainly: we cannot build this yet.** The strongest fact
the system can currently record about an email is `sent`, and our own
[ADR-0056](adr/0056-transactional-email-through-resend-a-named-sub-processor.md) is explicit that
`sent` means only that Resend accepted the handover — "nothing stronger", in its words, and
"operations must not treat 'we emailed them' as 'they know'". There is no bounce ingestion anywhere
in the repo: no webhook, no inbound endpoint, nothing that would ever learn a message came back.

So this decision creates a **hard dependency**. Bounce ingestion has to exist before the first
deadline is allowed to convert. Until it does, the sweep can warn and can raise, but the conversion
step stays manual.

### 3.5 The billing tool issues the invoice and its number

myClick does not generate invoices. A billing tool does. We store an **opaque reference** to the
invoice the tool issued, plus the name of the tool, mirror the status back, and render the list in
the console.

The reason is regulatory rather than architectural. A South African tax invoice is a prescribed
document — SARS specifies what must appear on it, and the numbering has to be sequential and gapless.
Getting that wrong is not a bug, it is a compliance failure. And issuing invoices immediately drags
in credit notes, because the moment you can bill someone you can bill them wrongly.

**The code has already noticed this hole.** The function that walks an order to `invoiced` and then
to `paid` refuses to walk it backwards, and says why in its own comment: un-paying an order is a
credit note, and no such document exists. That refusal is correct today because we have nothing to
issue. It stops being a limitation the moment a tool is holding the number.

Storing an opaque reference rather than modelling the invoice keeps the provider swappable. **No tool
has been chosen** — see [§8](#8-what-is-open).

### 3.6 Automatic billing is achievable without reversing decision 5

These two do not fight, and the session confirmed it. The sequence is:

1. The deadline arrives.
2. myClick calls the billing tool's API and asks it to raise an invoice.
3. The tool issues the invoice and mints its number.
4. myClick stores the reference against the order.

myClick automates the *trigger*; the tool retains the *issuing*. Nothing about the existing settle
function's locked-down access changes — it stays granted to nobody, and the automation reaches it the
same way an operator does, with a service-role connection. What moves is who decides *when*, not who
decides *what the number is*.

### 3.7 Shut-down Organisations are exempt from the sweep

The sweep skips anything whose state is not `active`. An Organisation that has been closed does not
get chased for money on a deadline that expired after it stopped existing.

*(This one is right in principle and currently unreachable in practice — see
[§9](#9-what-exists-today-and-the-four-places-this-design-was-wrong-about-it).)*

## 4. What the Organisation sees

A settings card, showing the deadline and the sentence that says where it came from. Something in the
register of *"Your proof of concept runs to 30 September 2026. Agreed with myClick; it cannot be
changed from this console, so ask your contact if it needs to move."*

Two things are worth saying about that card before anyone draws it.

**It has nowhere to live yet.** The Organisation console today has exactly three rooms — Licences,
Members, and the Audit log. There is no settings room. So this design is asking for a new surface,
not a new field on an existing one, and that is a larger piece of work than "add a card".

**The operator has no surface at all.** There is no staff console anywhere in the product; the
operator is a human with a service-role connection and a SQL client. That is survivable for one
person setting a date a dozen times a year, and it should be a deliberate choice rather than an
oversight discovered during the build.

## 5. The warning, and why billing waits on delivery

The deadline arrives on a day. Somebody has to be told before it does, or the first they hear of it
is a bill.

The shape of the warning — how far ahead, and whether it is one message or several — is **open**, and
is question 1 in [§8](#8-what-is-open).

What is settled is what the warning is *for*. It is not a courtesy. It is the **precondition**. The
deadline converts into an invoice only if the warning reached a human. If it bounced, the conversion
does not happen — the Organisation stays unbilled, and the operator gets told that an Organisation
which should have started paying has not, because we could not reach it.

That inverts the usual failure. Normally a bounced email is a nuisance we log. Here it is the brake.
The reasoning is that the alternative failure is worse in a way that is hard to recover from: an
Organisation that receives an unexpected invoice, having been told nothing, at an address we already
knew was dead. That is a conversation about trust, and it starts from behind.

There is an infrastructural detail worth recording, because it will otherwise be rediscovered. We
already run scheduled jobs against the database, and we already have a queue-and-drain pattern for
outbound email with retry and a locking claim step. The warning fits that pattern rather than needing
a new one. **What does not exist in any form is the inbound half** — nothing ever hears back from the
mail provider. That is the build.

## 6. Where the invoice comes from

The order record is already carrying most of what an invoice needs. It stores the rates it was quoted
at as well as the totals — the tax rate, the discount percentage, the unit prices — specifically so
that somebody can re-derive the bill line by line a year later, after the rates have moved. It stores
four money lines that are constrained to add up, so that the printed page sums correctly when a human
sums it with a pen. And it already has a place for an invoice number and the instant it was raised.

What it does not have, and deliberately, is an invoice. Getting from here to there means a tool that
issues one, and the fields to point at it: the reference, and which tool issued it.

The status mirroring runs one way. The tool is the authority on whether an invoice was paid; myClick
reflects that into the order's state so the console can render it. The console already has the copy —
it reads *"Invoice … sent — awaiting payment"* for an invoiced order and derives overdue from the
invoice date rather than storing it, because nothing in the schema runs on a clock and a flag nobody
flips reads "not overdue" forever.

## 7. The nightly sweep

Once a day, something looks for Organisations whose free period has ended.

It skips any Organisation that is billing-exempt, and it skips any Organisation that is not active
(decision 7). For each one left, it checks whether the warning was delivered. If it was, it triggers
the invoice. If it was not, it raises to the operator and leaves the Organisation alone.

The sweep writes what it did to the audit log. The log recently gained an **audience** — a row is
marked as being for the operator, for the Organisation, or for a Click — which means the same event
can be recorded once and shown to the right eyes. An operator moving a deadline has somewhere to be
recorded, and the Organisation can be shown its half without being shown ours. The log also carries
an invoice number, so the moment an invoice exists it is attached to the entry that caused it.

## 8. What is open

**These four are not decided.** Each carries a recommendation, which is a recommendation and not a
decision.

### 8.1 How much warning, and how many warnings

*Open.* One message or a ladder — thirty days, seven days, one day?

**Recommendation: a ladder of three, at 30 / 7 / 1 days.** A single warning is one email against one
spam filter with one chance, and the consequence of it being missed is the exact ambush the whole
design exists to prevent. Three messages at widening urgency is the shape every subscription anyone
has ever held uses, and the reason it is universal is that it works. The 30-day one gives a bursar
time to raise a purchase order; the 1-day one is the last chance to say "wait".

The delivery gate then attaches to **the first** one delivered, not all three — otherwise a single
bounce on the last message blocks billing an Organisation that read the other two.

### 8.2 The shock-invoice problem

*Open, and this is the sharpest of the four.*

An Organisation on a free proof of concept has every incentive to provision generously. It costs
nothing. Twelve photographer seats, because why not. Then the deadline arrives and it is billed at
whatever seat count it happens to be holding on the day — a number chosen when the number did not
matter.

That is a bad first invoice and an avoidable one.

**Recommendation: the warning states the figure.** Not "your proof of concept ends on the 30th" but
"your proof of concept ends on the 30th, and your first monthly invoice will be R1,188 for twelve
Photographer seats — you can change this on the Licences page before then." The console can already
compute that number exactly; it is what the billing read returns and what the Licences page renders
today. Showing it converts the warning from a notification into an action, and it gives the
Organisation the one thing it needs, which is the chance to right-size before the meter starts.

This is not free. The number in a warning sent 30 days out is a *forecast*, and the seat count can
move between the warning and the deadline. The honest framing is "at today's seats", with the final
figure repeated in the last warning.

### 8.3 Which billing tool

*Open. No tool has been chosen.* The design deliberately does not depend on the answer — an opaque
reference plus a provider name keeps the choice swappable.

**Recommendation: do not choose one until the first Organisation is actually about to be billed.**
The design is the part that had to be settled; the vendor is a decision that gets better with a real
invoice in front of it. Note that this repo already has a related decision on record —
[Financial plumbing](business/financial-plumbing.md) covers how money reaches myClick on the
organisation rail — and whatever is chosen should be reconciled against it rather than picked
independently.

### 8.4 Whether the billing contact stays an address or becomes a member

*Open.* Carl leaned toward "somebody in control of billing" — a person, not a mailbox.

**Recommendation: keep it an address.** A role mailbox — `finance@`, `bursar@` — survives the bursar
leaving. A pointer to a person goes stale at exactly the moment an invoice matters, which is the
moment the person left. And a member reference introduces a failure the address version does not
have: what the deadline does when that member is removed from the Organisation, which under our own
rules deletes the membership record outright.

If a named human is wanted — and there is a good reason to want one, because a proof of concept is
something a *person* agreed to — then **record who agreed to the proof of concept separately**, as
its own fact beside the date. That gets the accountability without making the invoice depend on
someone's continued employment.

## 9. What exists today, and the four places this design was wrong about it

Every claim the session leaned on was checked against the code. Most held. Four did not, and they
matter to the build.

### 9.1 The audit log's invoice number is older than we thought

The session credited the invoice number on the audit log to the recent one-audit-log work. It is
older than that: it arrived with the Organisation audit log itself, whose own column comment reads
*"Null until billing. A basket seat-change request is an Order and will carry an invoice number when
invoices exist."* The recent work carries that column onto the unified table verbatim, meaning and
all — it did not introduce it.

The **audience** — operator, Organisation, or Click — genuinely is new, and it is the half this
design needs. The correction matters only because it tells you the invoice-number column has been
sitting there waiting since long before the licences work, which is a small piece of good news: the
place to record an invoice against an audit entry is already built and already commented for exactly
this day.

### 9.2 Nothing can currently make an Organisation non-active

Decision 7 says the sweep skips Organisations that are not active. The rule is right. But the three
states exist as an enum and **nothing in the codebase ever writes to that column.** The only three
functions that update an Organisation at all set the salesperson, the test-rig flag, and the
discount. There is no suspend function and no close function; `suspended` and `closed` are reachable
only by hand-editing the row with a service-role connection.

So decision 7 is presently a guard against a condition that cannot arise. Keep it — it costs one
clause and it is right the moment closing an Organisation becomes possible — but nobody should
believe it is doing work today, and "shut the Organisation down" is not currently an available
response to anything.

### 9.3 The delivery fact this design needs is further away than one column

The system tracks an email through `pending`, `sending`, `sent`, `failed`, and a fifth state for
messages held back waiting on a seat. Not one of those means *delivered*. `failed` means the handover
to the provider failed — not that the message bounced. Nothing ever hears back.

So decision 4 is not "add a `delivered_at`". It is: an inbound endpoint, provider signature
verification, an event mapping, a new state on the email row, and a backfill decision for every row
already sitting at `sent`. That is a wave of its own, and the deadline feature is gated behind it.

### 9.4 The settings card, and the operator surface, do not exist

Covered in [§4](#4-what-the-organisation-sees). Restated here because it is the sort of thing that
gets discovered on build day: the console has three rooms and none of them is Settings, and there is
no staff-facing surface in the product at all.

### 9.5 What checked out exactly as described

For completeness, because knowing which half of a claim survived is as useful as knowing which half
did not:

- The test-rig switch is read only by the wipe, and written only by the function that marks an
  Organisation as a rig. No billing code touches it. The reasoning in decision 1 is sound as stated.
- The Organisation record carries all six fields the session listed: the discount, the salesperson,
  the commission override, the test-rig switch, the billing email, and the state.
- The billing email has been mandatory since the founding migration, and the creation function
  refuses an empty one — so decision 4's conclusion, that requiring a contact adds nothing, is right.
- The discount setter is granted to nobody, and the "sees it, cannot set it" reasoning is recorded
  both in the function's own header and in ADR-0055, dated 2026-08-14 as described.
- The order record carries an invoice number, an invoiced instant, and a forward-only progression
  from placed to invoiced to paid, with backwards refused for the credit-note reason quoted.
- The console really does render *"Invoice … sent — awaiting payment"* in its order list.

## 10. Questions this raised that nobody has asked yet

Three things surfaced while writing this that were not in the session and are not in
[§8](#8-what-is-open). They are recorded rather than answered.

**The word "trial" is already taken, and it means something else.** Every account in the product
holds a 30-day signup photographer trial — a migration opened one on every existing account — and
ADR-0055's own record notes that seats are pitched and priced on post-trial behaviour. A proof of
concept is a **third clock**, running on a different entity, for a different reason. If any copy
anywhere says "trial", an Organisation will read it against the per-account one, and a photographer
inside that Organisation will read it against their own. Whatever this is called in the console, it
should not be that word.

**What happens to orders placed during a proof of concept?** This is the sharpest of the three. An
Organisation that adds seats during its free period is not doing something cosmetic — it is writing a
real order row, with real money on it, which the schema enforces as immutable by trigger and which
has no delete path at all. There is no `waived` state and no `cancelled` state; the only exits are
`invoiced` and `paid`. So a proof of concept that ran for a term and changed its seat count four
times leaves four immutable priced orders that nobody intends to bill and nothing can retire.

Does the deadline suppress order creation? Does it produce orders at zero? Or does somebody have to
walk each one to a terminal state that does not exist? **This is the credit-note-shaped hole from
decision 5 arriving a second time, from a different direction** — and unlike the first one it is not
deferrable, because it happens on day one of the first proof of concept.

A related and smaller version of the same thing: the order record flags to the operator when an
order pushes the monthly commitment past a soft cap. A free Organisation provisioning generously will
trip that flag repeatedly, on orders nobody is chasing. The alert is right and the noise is real.

**Does commission accrue during a proof of concept?** Commission writes **one immutable row per
Organisation per period**, and re-running a period returns the existing row rather than correcting
it. The discount setter's own header warns about exactly this shape: *"An over-accrual is forever."*
So if anything ever accrues a proof-of-concept period at zero revenue — and a nightly sweep is
precisely the kind of thing that might — that period is frozen at zero and cannot be fixed. The
current answer is probably "nothing accrues, because accrual is invoked by hand with an explicit
revenue figure", but that is an answer that depends on nobody automating it, and this design is
about automating things.

## 11. Identifier reference

Kept short, and separate from the prose, so the body stays readable.

| Thing | Where it is |
| --- | --- |
| The Organisation record and its state enum | `public.organisation`, `public.organisation_state`, migration `0104` |
| The wipe-authorising flag (do not reuse) | `organisation.is_test_rig`, migration `0126` |
| The two functions that touch it | `mark_test_organisation` (writes), `reset_test_organisation` (reads, as its hard boundary) |
| The operator-only pattern to copy | `set_organisation_discount` — granted to nobody, service role only |
| The "sees it, cannot set it" precedent | `get_organisation_billing`, and [ADR-0055](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.1 (2026-08-14) |
| The order, its rates, its four money lines | `public.organisation_seat_order`, migration `0129` |
| The forward-only settle, and the credit-note refusal | `settle_organisation_seat_order` |
| The order list the console renders | `list_organisation_seat_orders`; copy in `web/console/views.js` |
| Email delivery states (none of them mean delivered) | `organisation_invitation.email_state`, migration `0125` |
| Why `sent` is weaker than delivered | [ADR-0056](adr/0056-transactional-email-through-resend-a-named-sub-processor.md) §4 |
| The audit log's audience and invoice number | `audit_log.audience`, `audit_log.invoice_number` — audience from `feat/one-audit-log`, invoice number inherited from migration `0123` |
| Scheduled-job and email-drain precedent | migrations `0092` and `0110`; `claim_organisation_invitation_emails` |
| Commission, and why an over-accrual is forever | `accrue_organisation_commission`, `public.commission_accrual` |

### Related documents

- [ADR-0055 — Organisation outside the encryption boundary](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md)
- [ADR-0062 — An Organisation seat order provisions on credit](adr/0062-an-organisation-seat-order-provisions-on-credit.md)
- [ADR-0056 — Transactional email through Resend](adr/0056-transactional-email-through-resend-a-named-sub-processor.md)
- [Organisation console — the Licences page](organisation-licences-page-design.md)
- [Financial plumbing](business/financial-plumbing.md)
