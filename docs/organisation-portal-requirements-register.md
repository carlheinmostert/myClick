# Organisation portal and licensing — requirements register

*Status: Live register, opened 2026-08-07. On 2026-08-06 Carl asked for every known outstanding
requirement in the Organisation-portal and licensing area to be scoped, planned and written down.
Four parallel scoping passes ran, read-only and evidence-based, and Carl then took twelve
decisions. This document is the durable record of that day: what is owed, what was decided, what
is deliberately not being done, and what is still open. It is a **register, not a plan** — it says
what each item is, why it matters, what was decided, and how big it honestly is. Where a scoping
pass produced deep detail, this summarises and points at where the detail lives rather than
reproducing it. Companion to [production-readiness-todo.md](production-readiness-todo.md), which
covers the same era from the other end — that document is the list of things that must be true
before the first production deploy; this one is the list of things that are owed regardless of
when we deploy. Neither duplicates the other; where they touch, they cross-reference.*

## Table of contents

1. [How to read this](#1-how-to-read-this)
2. [The twelve decisions, in one place](#2-the-twelve-decisions-in-one-place)
3. [Shipped in this wave](#3-shipped-in-this-wave)
4. [Correctness and integrity](#4-correctness-and-integrity)
5. [Billing](#5-billing)
6. [User-facing gaps](#6-user-facing-gaps)
7. [Process and tooling](#7-process-and-tooling)
8. [Deliberately not doing](#8-deliberately-not-doing)
9. [Still open — questions, not answers](#9-still-open--questions-not-answers)
10. [Waiting on Carl, not on work](#10-waiting-on-carl-not-on-work)
11. [Corrections this register makes](#11-corrections-this-register-makes)
12. [Relates to](#12-relates-to)

---

## 1. How to read this

Every item below has the same four parts: **what it is**, **why it matters**, **the decision** (or
a plain statement that it is open), and **size**. Sizes are honest guesses in working days, not
commitments, and they assume one person who already knows the code.

A word on vocabulary, because it matters here. A **photographer** is a person with the right to
take photos under a Click. That is the only word for the role — user-facing copy uses it, and so
does this document. An **Organisation** is the commercial entity that buys seats; a school is one
kind of Organisation, not the only kind, and the portal is not a "school portal".

Two things this register deliberately does not do. It does not schedule anything: the wave board
does that. And it does not restate the cryptographic contract: that lives in the protocol spec and
in the ADRs, and where an item below changes it, the item says so and names the ADR.

## 2. The twelve decisions, in one place

All taken by Carl on **2026-08-06**. Each is expanded in the section named alongside it.

| # | Decision | Where it lives |
|---|---|---|
| 1 | A bought photographer seat auto-assigns to its buyer | [4.1](#41-a-bought-seat-does-not-assign-itself-to-its-buyer) |
| 2 | The iOS Settings licensing row shows who is sponsoring you | [6.3](#63-the-licensing-row-in-settings) |
| 3 | An addressed invitation stops being a bearer token | [6.1](#61-invite-by-email) |
| 4 | The invitation email carries no one-tap sign-in credential | [6.1](#61-invite-by-email) |
| 5 | No in-app consent button for sharing an address with an Organisation | [6.1](#61-invite-by-email) |
| 6 | `assign_licence` stops being able to re-point an occupied seat | [4.2](#42-two-admins-can-assign-one-seat-twice) |
| 7 | The duplicate `0065` migration ordinal is closed as won't-fix | [8.1](#81-renaming-the-duplicate-0065-ordinal) |
| 8 | A working `supabase db reset` is no longer a goal | [8.2](#82-a-working-supabase-db-reset) |
| 9 | App Store Connect setup is not starting yet | [5.4](#54-the-deadline) |
| 10 | A customer in Apple's billing-retry grace period keeps working | [5.3](#53-the-grace-period) |
| 11 | Applied migrations are immutable except for comment-only edits | [4.4](#44-migration-immutability) |
| 12 | Trial dates become per-Organisation and operator-settable — **new, unscoped** | [5.5](#55-per-organisation-trial-dates-new-and-unscoped) |

## 3. Shipped in this wave

Recorded briefly, so the register starts from a known floor. All of the following are merged and
live on `staging`.

**One signup trial replaced the permanent free capture right.** Before this, an account carried a
permanent family-only capture right *and* a separate 30-day streaming trial, on two clocks that
could and did disagree. Now `_signup_trial_window()` is a single constant read by both gates, and
the free `free_personal` licence is a time-limited photographer licence measured from its own
`created_at`. There is deliberately no expiry column: the row already carries the date, and two
copies of one date is how they come to disagree.

**A paid photographer seat includes streaming.** One seat, both halves of the product. A streaming
seat still only receives.

**The licence gate landed at the shutter — and never on eligibility.** `publish_stream_blob` now
refuses to distribute without a licence. Recognition, obscuring and capture are untouched. The
function's own comment states the rule better than a summary can: gating eligibility instead
"would blur a parent's own children because of an unpaid invoice, which is not a thing this
product will ever do." **Money stops sending, never seeing.**

**Migration `0111` gave every existing account a fresh trial from 2026-09-01.** Enforcement
arriving is not the same event as a trial expiring, and the beta should not experience it as one.
Verified: the file carries the literal `timestamptz '2026-09-01 00:00:00+00'` and a
`created_at < constant` predicate, which is what makes it replayable and forward-only.

**The three subscription-sync functions were revoked from `authenticated`.** Verified: all of
`sync_subscription`, `sync_stream_subscription` and `sync_organisation_subscription` end in
`revoke all ... from public, anon, authenticated`, with no compensating grant. While they were
granted, any signed-in person could mint themselves paid seats.

**A CI path now applies canonical SQL functions and refuses to run ahead of a migration.** Part of
the [ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md) split.

## 4. Correctness and integrity

### 4.1 A bought seat does not assign itself to its buyer

**What.** Both minting paths — `sync_subscription` for personal purchases and
`sync_organisation_subscription` for Organisation purchases — insert paid `licence` rows with
`assignee_id` explicitly `null`. Nothing then assigns the seat to the person who just paid for it.

**Why it matters.** The two predicates disagree about owners. The send predicate,
`_licence_applies_to_click`, accepts `assignee_id = me OR owner_id = me`. The receive predicate,
`_stream_entitlement_admits`, accepts `assignee_id = me` only. So a solo buyer who never
self-assigns can publish and cannot receive — the exact split-brain that the one-clock trial work
was meant to end, arriving through a different door. Neither file comments on the discrepancy,
which suggests it was never a decision.

**Decision (2026-08-06).** A bought photographer seat **auto-assigns to its buyer** at mint time.
Fix it now, while nothing sells seats and the change cannot strand a live customer.

**Size.** Small — one or two days. Two function files, plus a test that a fresh purchase both
sends and receives.

### 4.2 Two admins can assign one seat twice

**What.** Two admins can assign the same seat to two different people, and both are told it
worked.

**Why it matters.** The diagnosis is the interesting part, and it is the opposite of the obvious
one. The row lock is present and correct — `assign_licence` takes `for update` on the licence row
in the same statement that reads `assignee_id`, and both calls genuinely serialise. What is
missing is the guard the lock exists to make sound: nothing refuses an already-assigned seat. The
second call simply re-points it and compensates by releasing the previous holder's sponsored
receive. The sibling function `sponsor_stream_seat` has exactly that guard, on the same table and
the same column, and raises when the seat is already assigned to somebody else. So the fix is not
a design question; it is copying a line that already exists eight files away.

**Decision (2026-08-06).** `assign_licence` **stops being able to re-point an occupied seat**.
Deliberate moves go through `transfer_licence`, which already exists and already does the release.
This mirrors the split the codebase already draws between creating an account and claiming an
identity key: one function to bring a thing into being, a different, explicit one to move it.

**Size.** Small — under a day today, because the seat RPCs have no live callers. Once the console
wires an assign button it also becomes a UI change, because the error has to be shown to somebody.

### 4.3 Paid licences cannot be revoked

**What.** The most serious finding of the day. `public.licence` has columns for kind, owner,
assignee, subscription and `created_at` — and nothing else. No status. No expiry. `public.subscription`
carries `renews_at` and `trial_ends_at`, but no gate reads either of them, and there is no status
column anywhere. Both predicates read a date only on the free-trial branch. A paid seat, once
minted, is true forever.

**Why it matters.** A refund could not be undone even if we knew about it. So anything that mints
a paid licence before this is fixed mints something permanent. Revocation exists today only as a
manual owner action — `revoke_licence` nulls the assignee — and nothing time-based or
billing-state-based ever lapses a seat on its own.

**Decision.** Open in the sense that no shape has been chosen, but it is not optional and it
precedes selling anything. Note that it is a **bigger change than the payment webhook**, because
it touches the two predicates that every capture and every delivery runs through, and those are
the hottest paths in the product.

**Size.** Medium to large — a week, with most of it in testing rather than writing. A wrong
predicate here does not fail loud; it silently stops a paying customer.

### 4.4 Migration immutability

**What.** Applied migrations become immutable, with a single exemption for comment-only edits,
enforced in CI.

**Why it matters.** The exemption is not a nicety. Three of three historical drifts between git
and the deployed database were comment-only, and two of those were **forced** by a different CI
gate that demanded them. A rule with no exemption would have made those two edits impossible and
the gate unsatisfiable at the same time.

**Decision (2026-08-06).** Adopted as stated: immutable except comment-only, enforced in CI. This
is also what makes [decision 8](#82-a-working-supabase-db-reset) unavoidable — see there.

**Size.** Small — a day or two. The repo already has the machinery (`migration-hygiene.yml`,
`migration-function-diff.yml`, `scripts/check-migration-ordinals.py`); this is one more check in
the same shape.

### 4.5 Live functions with no canonical file

**What.** The comparator that reconciles live database functions against
`supabase/schema/functions/*.sql` classifies an undeclared live function as `NOT-IN-GIT` and
prints it as *informational*. It never gates — the failure condition excludes that tier entirely,
even under `--require-clean`.

**Why it matters.** An undeclared function is a function nobody reviews. The correction here is
worth stating plainly: **the three orphans this was originally opened for are gone.** All the
`private.*` cron dispatchers now have canonical files. What survives is the checker weakness, not
a live inventory of unreviewed functions.

Also record the removal recipe and why the obvious move is wrong: **do not drop the function
first.** Dropping discards grants, and that is not hypothetical — it is how the account-provisioning
entry point sat open to anonymous callers for fourteen migrations. Redefine in place, verify the
grants, then remove.

**Decision.** Whether an undeclared live function should *fail* a staging deploy or only warn is
[still open](#9-still-open--questions-not-answers).

**Size.** Small — half a day to flip the tier into the failure condition, once the question above
is answered.

### 4.6 Two ADRs are both numbered 0012

**What.** `docs/adr/0012-capture-eligibility-vs-billing-licence.md` and
`docs/adr/0012-in-app-assistant-third-party-llm-bounded-by-tiered-consent.md` both exist. Every
cross-reference reading "ADR-0012" is ambiguous, and the licensing one is cited constantly in this
area.

**Why it matters.** It is small and it is corrosive: a reader following a citation lands on the
wrong document roughly half the time, and the two are about entirely unrelated things.

**Decision.** Not yet taken. The renumbering trap that killed the `0065` rename does not apply
here — an ADR has no apply order to preserve — so this one is genuinely cheap to fix.

**Size.** Small — half a day, mostly updating inbound references.

## 5. Billing

### 5.1 Billing verification

**What.** Apple must tell the **server**, not the phone. That means App Store Server Notifications,
signed by Apple, verified against Apple's own certificate chain.

**Why it matters.** Two traps are worth writing down, because both defeat an otherwise careful
implementation:

- **Verifying a signature correctly against a certificate the attacker supplied in the same
  message.** The JWS header carries the chain. Validating the signature against that chain proves
  only that whoever wrote the message can also sign it. Chaining to Apple's pinned root is the
  entire security of the mechanism, and skipping it produces code that passes every test you would
  think to write.
- **Accepting sandbox notifications in production.** Sandbox transactions are genuinely
  Apple-signed. Every signature check passes. The environment field is the only thing standing
  between a test purchase and a free production seat.

Three further findings to record. First, **two columns are missing** without which a notification
arriving at 3am cannot be attributed to any account: `subscription` has no stable Apple key
(`originalTransactionId`, which survives renewals where a per-transaction reference does not) and
no purchase-time account token (`appAccountToken`, the value the client attaches so Apple can tell
us *whose* purchase this is). Today `sync_subscription` sets the owner from `auth.uid()` — that is,
attribution depends on a live session, which a server-to-server notification does not have.
Second, **Organisations do not use Apple at all** and need a separate rail; see
[financial-plumbing.md](business/financial-plumbing.md), which settles the processor question.
Third, **edge functions are deployed by hand with no CI** — no workflow anywhere runs
`supabase functions deploy`, and the only occurrences in the repo are instructions inside handover
documents. The failure mode is documented and nasty: a function that was never redeployed keeps
running the old code and the symptom surfaces days later, far from the change that caused it.

**Decision.** Not yet taken beyond the two traps being recorded as mandatory.

**Size.** Medium — a week for the notification endpoint, the two columns and the verification, plus
whatever the edge-function CI path costs (small, but it is a prerequisite, not a nice-to-have).

### 5.2 Selling on the Organisation rail

**What.** Organisations buy on the web under Apple's Enterprise Services carve-out, not through
in-app purchase.

**Why it matters.** [financial-plumbing.md](business/financial-plumbing.md) (2026-08-07) settles
the processor — **Paystack, not Stripe**, because Stripe does not directly support South African
registrants and Stripe Connect, which was the whole reason Stripe was chosen, is unavailable to a
South African account. It also states the normative constraint the iOS app must obey for the
carve-out to survive review: no Organisation purchase interface in the app, and no call to action
pointing at the web purchase — not a link, not a QR code, not a support article whose destination
is the buy page. Seats arrive by sign-in, never by purchase.

**Decision.** Processor decided. Whether we **build** the rail for the closed beta or invoice beta
Organisations by hand is [still open](#9-still-open--questions-not-answers).

**Size.** Large if built (weeks). Near-zero if beta Organisations are invoiced by hand, which is
why the question is worth asking before anyone starts.

### 5.3 The grace period

**What.** Apple retries a failed card for up to sixty days. During that window the customer has not
cancelled — their bank declined a charge.

**Decision (2026-08-06).** A customer in Apple's billing-retry grace period **keeps capturing and
keeps receiving**, with an honest in-app notice. A failed card is not a cancelled customer, and
locking someone out of their own children's photos over a declined transaction is the wrong
instinct in a product whose entire pitch is that we behave decently by default.

The pattern already exists in the codebase: `_organisation_flow_grace_window` does the same job for
Flow overflow, and the copy discipline there — everything keeps working, already-published photos
stay live, nothing on any device is lost — is the tone to reuse.

**Size.** Small once [5.1](#51-billing-verification) exists, because grace state arrives in the
same notification. Effectively zero before that, since there is nothing to read it from.

### 5.4 The deadline

**What.** Every account's trial ends **2026-10-01**. Getting from here to "a real person can pay
and then capture" is three to four weeks of focused work.

**Decision (2026-08-06).** **App Store Connect setup is not starting yet** — recorded as a
deliberate deferral. The reasoning is that the Apple-side setup runs on Apple's turnaround rather
than ours, so starting it does not shorten the critical path the way the server work does.

State the consequence plainly and without alarm. If billing is not ready by 2026-10-01, the trial
is extended by a **new migration carrying a new literal date**. Never by re-running `0111`. Never
with a live timestamp. `0111`'s own header gives the reason: a migration stamps its clock when it
is *applied*, and this repo hand-relays SQL to staging, so `now()` would re-gift a fresh thirty
days on every accidental second paste. The literal is what makes the file a genuine no-op on
replay.

**Size.** The deferral costs nothing today. The extension migration, if needed, is under an hour.

### 5.5 Per-Organisation trial dates (new, and unscoped)

**What.** Carl expects to be able to **manage trial dates for any Organisation** — set them, move
them, per Organisation, as an operator.

**Why it matters, and why this is honest rather than easy.** Today the trial window is a single
global constant: `_signup_trial_window()` returns `interval '30 days'`, full stop. Its header
argues explicitly *against* a second copy of that date — "two copies of one date is how they come
to disagree" — and it is read by **both** licensing gates, `_licence_applies_to_click` for sending
and `_stream_entitlement_admits` for receiving, precisely so that the two halves of the product can
never expire on different clocks. Making the window per-Organisation and operator-settable changes
that function and both gates.

So this must be said plainly: **decision 12 revises a design shipped on 2026-08-06**, the same day.
That is not a criticism of either — the one-clock design was right for the problem it solved, and
an operator who cannot extend a pilot Organisation's trial is a real gap. But the revision has to
be made deliberately, preserving the invariant that both gates read the same clock for the same
person, rather than by quietly adding a column somewhere.

**Decision (2026-08-06).** Recorded as **owed and unscoped**. No shape chosen. It needs a scoping
pass of its own before anybody estimates it.

**Size.** Unknown. Do not guess until it is scoped — the surface is two hot predicates and a
function whose header is an argument against exactly this change.

## 6. User-facing gaps

### 6.1 Invite by email

**What.** The console's People screen shows raw account UUIDs. The design: an admin types an
address, an invitation is emailed, redeeming it confirms control of that address, and the address
is recorded on the membership row.

**Why it matters, and one correction.** The screen shows UUIDs because `organisation_membership`
has no name column and no Organisation-scoped RPC resolves an address — not, strictly, because the
server *cannot* read the auth layer. It can and does elsewhere: ADR-0046 already permits a school
Click's admin to read members' verified emails through a dedicated RPC. The shipped copy is
already honest about it ("That is ugly and it is the truth"), which is the right instinct and the
reason this is a gap rather than a bug.

Two findings from the scoping pass are worth carrying:

- **Membership rows carry a foreign key to an `account` row that only the iOS app ever creates.**
  `create_account` is the single provisioning entry point and nothing under `web/` calls it. A
  web-bootstrapped person would therefore fail on a raw foreign-key error. **The web path must
  create the account first.**
- **The cron dispatchers hard-code the staging project URL.** Correction to the original finding:
  it is not in migration `0110`, which contains no URL at all, and it is not one dispatcher. The
  literal lives in the canonical function files, and **all four** cron dispatchers carry it —
  account notices, approval notifications, stream notifications and the R2 shred drain. On
  production, all four would post to staging. Pre-existing, unrelated to invites, and it should be
  fixed in the same wave because it is cheap and it is a live footgun.

**Decisions (2026-08-06).**

- **An addressed invitation stops being a bearer token.** Accepting requires proving control of the
  address it was sent to. The cost is real and accepted: forwarding to a colleague no longer works,
  and a typo burns the invitation. The **unaddressed cohort link remains** for the forwarding case.
- **The invitation email carries no one-tap sign-in credential.** Otherwise any admin, by typing an
  address, could cause a working sign-in link for a stranger's existing account to be mailed to
  them. That is an account-takeover primitive dressed as a convenience.
- **No in-app consent button** for a member sharing their address with an Organisation. Using an
  address for email and for account operations does not need an approval ceremony. The consequence
  is concrete and should not be smoothed over: the **seven existing members** who joined by the old
  link get their address recorded by being **re-invited at it**, not by a consent prompt.

**This needs a new ADR**, because storing a member's address falsifies
[ADR-0056](adr/0056-transactional-email-through-resend-a-named-sub-processor.md)'s unqualified
claim — "No column, no table, no roster" — and because
[ADR-0046](adr/0046-school-admin-verified-email-exception.md) explicitly *rejects* both mechanisms
this design needs (unique per-recipient invite links, and in-app delivery of an invite), and is
scoped to school Clicks rather than Organisations. So the ADR is not a formality: it reverses two
recorded rejections and corrects a claim in a third document. Per the house rule, those updates
ship **with** this feature, not after it.

**CORRECTION AND STATUS, 2026-08-08.** That ADR is written and the storage half has SHIPPED:
[ADR-0057](adr/0057-organisation-records-a-members-contact-address.md), migration `0112`. The
column, its provenance, its date and the member's erasure right exist; **the addressed invitation
does not yet**, and this item stays open for it. Three corrections to the plan above:

- **The "re-invited at it" mechanism above is NOT implementable** against the shipped
  `accept_organisation_invitation`. It resolves the caller's prior membership before every liveness
  guard and returns at `if v_prior_state = 'active' then return v_invitation.organisation_id;` — so
  an already-active member re-presenting a token touches nothing, however the token is addressed.
  That short-circuit is correct and deliberate (it is what makes the documented idempotent re-accept
  true even on a spent single-use token) and it must not be quietly relaxed.
- **A BACKFILL is what stops the console showing UUIDs**, not re-invitation. Migration 0112 wrote
  the seven existing rows as provenance `'snapshot'` — the address the account held when the
  Organisation recorded it, which proves nothing about the member's intent, because joining is by
  bearer code and the address was never part of forming the relationship. The enum says so, so
  nobody later mistakes those rows for addresses somebody proved.
- **Re-invitation remains how an address becomes `'confirmed'`** — for somebody joining *fresh* on
  an addressed invitation. Upgrading an EXISTING ACTIVE member's `'snapshot'` to `'confirmed'` needs
  a **named exception** to the documented no-op above, and that exception belongs to the
  invite-by-email ADR, not to ADR-0057. It is flagged in the function's own header rather than
  smuggled in.

So the two mechanisms were never in competition: one exists (the snapshot) and one does not yet (the
addressed invitation), and **both write the same column**. When the addressed invitation ships, the
only change at the bind is two `case` expressions — write the proved address with provenance
`'confirmed'`, otherwise fall through to exactly what is written today, because the unaddressed
cohort link remains for the forwarding case. No migration, no second column, no backfill, and no
parallel write path.

**Nothing in this item touches iOS.**

**Size.** Medium — a week or so for the web path, the email, the redemption proof and the account
bootstrap. The ADR is a day. The cron URL fix is an hour. **Reduced by ADR-0057:** the column, the
constraints, the write-once ratchet, the erasure right and the console rendering are done; what
remains is the addressed invitation itself, the email, the redemption proof, and the
`create_account` web bootstrap.

### 6.2 The honest refusal message

**What.** A lapsed account is told "Not allowed" instead of why.

**Why it matters.** The good copy already ships. `publish_stream_blob` raises a proper sentence —
the trial has ended, sending needs a paid photographer seat, your camera and its blurring keep
working, nothing already sent is affected — and tags it with the stable token `licence_lapsed`,
carried in the message text precisely because the shipping client cannot read Postgres `DETAIL`.
The problem is ordering: the **upload gate fires first**, and `authorize_stream_upload` returns a
bare boolean that the edge function maps to a 403. iOS turns that into "Not allowed". The good
sentence is never reached.

Record the finding that avoids the dangerous fix. The licence check is **per-Click in name only** —
`_licence_applies_to_click` takes a Click id and, on the paid branch, never looks at it. So the
classification does not require adding a column to a table-returning function, which is where the
grant-loss hazard lives (a `create or replace` that changes a return type must drop first, and
dropping discards grants). Fixing this is a classification on a refusal, not a schema change.

**Decision.** Not formally taken; the shape is settled by the finding above.

**Size.** Small — a day or two, mostly test.

### 6.3 The licensing row in Settings

**What.** The iOS Settings licensing row must show **sending and receiving separately**, and must
**show who is sponsoring you**.

**Why it matters.** The two server predicates genuinely differ and can honestly disagree — see
[4.1](#41-a-bought-seat-does-not-assign-itself-to-its-buyer) for exactly how. A single "licensed:
yes" line would be a lie in at least one real configuration, and the lie would be invisible until
somebody could not receive a photo of their own child.

**Decision (2026-08-06).** The row shows both halves, and it **shows who is sponsoring you**. This
brushes a July decision that a sponsorship lapse is silent in-app and notified by email only. The
reconciliation is deliberate and worth stating: **a screen the user opened on purpose is not a
notification.** We are not pushing anything at anyone; we are answering a question they asked.

**Size.** Small — two or three days, mostly UI, once the server exposes both predicates separately.

### 6.4 The photographer-side correction flow

**What.** A parent files a stop; a photographer then either lets it stand, or re-blurs and
republishes.

**Why it matters.** The parent's half already works, and it can **never** be blocked by billing —
that is the same "money stops sending, never seeing" principle, applied to withdrawal. The
photographer's half has a real blocker: a photographer currently **cannot see the photo they are
being asked to fix**, because a withdrawal hides it from their own outbound view and the app then
shreds their local copy. So the flow, as specified, asks somebody to correct something they can no
longer look at.

**Decision.** Not taken. This one needs a design pass, not an estimate — the blocker is a genuine
tension between the retention posture and the correction flow, and resolving it by keeping a copy
around would be a protocol-level change.

**Size.** Unknown until designed. The design pass is the work.

## 7. Process and tooling

### 7.1 The recognition fix has no regression test

**What.** The recognition landmarks fix ships with no real regression test. Its accompanying
inpainting test never runs.

**Correction to the original finding.** The test does **not** hardcode absolute paths — no test
file in the repo contains one. It skips because it is gated on the environment variable
`MYCLICK_LAMA_MODEL`, and **nothing anywhere in the repo ever sets it**. The effect is the same as
the original claim (it always skips, in CI and locally), but the cause is a missing variable, not a
path, and the fix is therefore a CI wiring change rather than a code change.

**Size.** Small for the wiring. The real regression test for the landmarks fix is medium, and needs
bench fixtures.

### 7.2 Documents with no home in the Library

**What.** The original finding was "the rig runbook needs a Library entry." **No document under
that name exists**, on either branch. The real finding is broader and worth recording as the
actual item: **eleven markdown files on `main` are absent from `docs/library/library.json`**,
including — notably — one of the two duplicate ADR-0012 files, three specs under
`docs/superpowers/specs/`, two handover documents, and both diagram source files.

**Why it matters.** The house rule is that every document has a home in the Library. Eleven
orphans mean the rule is drifting rather than holding, and an orphaned ADR is worse than an
orphaned handover.

**Size.** Small — an hour to add the lines and rebuild, plus judgement on which of the eleven are
genuinely archive rather than live.

### 7.3 `main` still carries an older splash

**What.** `web/index.html` is 74 lines on `main` and 202 on `staging`. `main` is the placeholder —
a wordmark, one paragraph, "Coming soon". `staging` carries the real landing page, with the
headline, three feature sections and the honest-limits paragraph. The console, the help pages and
the web API exist only on `staging`.

**Size.** Trivial in itself; it rides the first `staging`-to-`main` promotion. Note the interaction
with [production-readiness-todo.md](production-readiness-todo.md) item 4 — landing `ios-deploy.yml`
on `main` arms a production deploy — so this is not a "just merge the web directory" change.

## 8. Deliberately not doing

### 8.1 Renaming the duplicate `0065` ordinal

**What.** Two migrations claim ordinal `0065`: `0065_revoke_capture.sql` and
`0065_stream_notification_delivery.sql`.

**Decision (2026-08-06). Closed as won't-fix.** The reasoning was established by a measured
from-zero replay of the whole chain on 2026-07-21 and is already encoded in the CI allowlist in
`scripts/check-migration-ordinals.py`, which prints the collision on every run and fails if the
allowlist entry ever goes stale. In short: the duplicate breaks only the Supabase CLI's ledger
insert, the existing filenames already sort into correct deployed order, a from-zero
`supabase db reset` cannot complete this chain anyway for an unrelated reason, and renumbering
either file would move it after migrations it originally ran before. The `00655_` style rename is
worse still — `5` sorts before `_`, so it would invert deployed order. Renaming buys **one
obstacle out of five**.

**What is owed instead.** The **three stale documentation lines** that still tell a reader to run
`supabase db reset` get fixed: `supabase/README.md`, `supabase/config.toml`, and the header of
`supabase/migrations/0039_streaming_consent_dials.sql`. Note that `supabase/README.md` also already
says, correctly, that `db reset` is unusable — so the document currently contradicts itself.

**Size.** Half an hour.

### 8.2 A working `supabase db reset`

**What.** Making `supabase db reset` work from zero.

**Decision (2026-08-06). No longer a goal.** This resolves a direct conflict, and the conflict is
the reason the decision had to be taken rather than drifted into: **two of its five blockers can
only be cleared by editing already-applied migrations**, which is precisely what
[decision 11](#44-migration-immutability) forbids. You cannot hold both. The immutability rule is
the more valuable of the two, by a wide margin.

**What is committed instead.** The **`psql` apply loop CI already uses** — `supabase-sql-tests.yml`
applies the chain in filename order and has done so successfully for months. That is the supported
from-zero path. It is not a workaround; it is the answer.

**Size.** Zero. It already works; this decision only stops us spending on the alternative.

## 9. Still open — questions, not answers

These have no decision. They are recorded as questions on purpose, and nobody should read an
implied answer into the wording.

1. **Per-Organisation trial dates.** [Decision 12](#55-per-organisation-trial-dates-new-and-unscoped)
   is entirely unscoped. What shape? Which gate reads what? How does one clock stay one clock?
2. **The second, rarer race.** Is it closed — two admins each deliberately transferring the same
   *occupied* seat, through `transfer_licence` rather than `assign_licence`? The
   [4.2](#42-two-admins-can-assign-one-seat-twice) fix does not obviously cover it.
3. **Operator identity.** Is a real operator identity built, or does "operator" continue to mean
   possession of a bearer key, with no record of who used it?
4. **The Organisation rail for the beta.** Paystack is decided as the processor. Is the rail
   *built* for the closed beta, or are beta Organisations invoiced by hand?
5. **Undeclared live functions.** Should one stop a staging deploy, or only warn?

## 10. Waiting on Carl, not on work

**Four pull requests, all green on checks.** Identity keys (#1090), the automated test rig (#1091),
the recognition fix (#1092), and the rig scripts (#1093). One correction: all four pass CI, but
**#1091 and #1093 are conflicting against their base** and need a rebase before they can merge. So
"four green PRs" is true about the checks and not quite true about the merge.

**Three device tests on build 2282.** Recorded as reported. Note that the build number could not be
corroborated from the tree — `docs/phone-build.json` still records build 291 from 2026-06-08 and
appears stale.

**Production's Organisation and test accounts** are deferred to
[production-readiness-todo.md](production-readiness-todo.md) item 8, which already carries the full
reasoning and the specific hazard. Not repeated here.

## 11. Corrections this register makes

Recorded so that a reader who saw the original scoping output knows what changed and why.

| Original claim | What the tree says |
|---|---|
| The cron that drains notices hard-codes the staging URL, in migration `0110` | `0110` contains no URL. The literal is in the canonical dispatcher function files, and **all four** cron dispatchers carry it |
| The three sync functions mint unassigned seats | `sync_stream_subscription` mints no `licence` rows at all. The two that mint are `sync_subscription` and `sync_organisation_subscription` |
| Three live functions exist with no file | Historical. All now have canonical files. The **checker** weakness is live: `NOT-IN-GIT` is informational and never fails |
| The recognition test hardcodes absolute paths, so it always skips | No test file contains an absolute path. It skips on an unset `MYCLICK_LAMA_MODEL`, which nothing in the repo sets |
| The rig runbook needs a Library entry | No such document exists. Eleven other markdown files on `main` are missing from `library.json` |
| Four green pull requests | Green on checks; two of the four are conflicting against base |
| A subscription has no status, no expiry, and no gate reads any date on it | It has `renews_at` and `trial_ends_at`. It has **no status**, and correctly, **no gate reads any of them** |
| The People screen shows UUIDs because the Organisation cannot read the auth layer | The server does read it elsewhere (ADR-0046). The cause is that `organisation_membership` has no name column and no Organisation-scoped RPC resolves an address |
| Whether Stripe is built for the Organisation rail | Superseded in part: [financial-plumbing.md](business/financial-plumbing.md) settles the processor as **Paystack**. What is open is whether the rail is built or beta Organisations are invoiced |

Two claims in the original scoping deserve explicit **confirmation**, because they were surprising
and they held: the seat lock in `assign_licence` genuinely is present and correct (the missing
piece is the guard, not the lock), and migration `0111` genuinely carries the literal
`2026-09-01` with a forward-only predicate.

## 12. Relates to

- [production-readiness-todo.md](production-readiness-todo.md) — the pre-production checklist. Item
  8 owns the production Organisation and test accounts; item 4 owns the deploy-arming hazard that
  the splash promotion in [7.3](#73-main-still-carries-an-older-splash) runs into.
- [business/financial-plumbing.md](business/financial-plumbing.md) — the two collection rails, the
  Paystack correction, and the normative constraint on the iOS app.
- [ADR-0042](adr/0042-flow-pricing-photographer-metered.md) — the prices and the signup trial.
- [ADR-0046](adr/0046-school-admin-verified-email-exception.md) — the verified-email exception, and
  the two mechanisms it rejects that [6.1](#61-invite-by-email) needs.
- [ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md) — canonical function files.
- [ADR-0055](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) — the
  Organisation as a commercial entity outside the encryption boundary.
- [ADR-0056](adr/0056-transactional-email-through-resend-a-named-sub-processor.md) — the
  no-contact-PII claim that [6.1](#61-invite-by-email) falsifies.
- [organisation-portal-console-design.md](organisation-portal-console-design.md) and the tranche
  plans — the console surface these requirements land on.
