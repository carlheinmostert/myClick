# ADR 0061 — The invited address decides, and one invitation may be carried across a deliberate sign-out

*Status: **Accepted** (2026-08-15) — founder decision, taken in session as stack item A39. Two things,
and the second is only defensible because of the first. **(1)** For an **addressed** Organisation
invitation, `accept_organisation_invitation` now checks the **address FIRST**, ahead of the membership
read: **being a member — or an admin — does not change the answer.** That closes a traced defect in
which an account that was already the Organisation's active admin opened an invitation addressed to
somebody else and the app reported SUCCESS, having done nothing at all. **(2)** A refused invitee is no
longer dead-ended: the app **offers** to sign out and come back on the invited address, which means one
invitation token is deliberately carried across a sign-out. That is a **NAMED EXCEPTION** to the
invariant enforced in `AuthSessionModel.raiseGate()` and `MyClickApp` — "a pending invite is a
per-ACCOUNT bearer capability, not per-device state; it must not outlive the session that captured it."
The exception is implemented as a **separate one-shot Keychain slot**, not as a softening of that rule,
and it is safe precisely because decision (1) stops an addressed invitation being a bearer token at all.
An already-active member whose account address has since **moved** is **refused**, deliberately
([§2.3](#23-a-member-whose-address-has-moved-is-refused)). Unaddressed cohort links keep their original
guard order exactly. **No migration** — no signature change, canonical function file edited in place
(ADR-0050). Extends [ADR-0058](0058-addressed-invitations-and-per-photographer-flow.md)'s addressed
invitation; no key, no ciphertext and no boundary moves, so there is no `PROTOCOL.md` change.*

## Table of contents

1. [Context](#1-context)
   - [1.1 The defect: an admin was told it worked](#11-the-defect-an-admin-was-told-it-worked)
   - [1.2 The invariant the remedy collides with](#12-the-invariant-the-remedy-collides-with)
2. [Decision — the address decides](#2-decision--the-address-decides)
   - [2.1 The address check runs first](#21-the-address-check-runs-first)
   - [2.2 The already-member no-op survives for exactly one case](#22-the-already-member-no-op-survives-for-exactly-one-case)
   - [2.3 A member whose address has moved is refused](#23-a-member-whose-address-has-moved-is-refused)
   - [2.4 The unaddressed cohort link is untouched](#24-the-unaddressed-cohort-link-is-untouched)
   - [2.5 The refusal names the caller, and carries a stable token](#25-the-refusal-names-the-caller-and-carries-a-stable-token)
   - [2.6 The account pre-check travels with the guard](#26-the-account-pre-check-travels-with-the-guard)
3. [The named exception — carrying one invitation across one sign-out](#3-the-named-exception--carrying-one-invitation-across-one-sign-out)
   - [3.1 What the invariant is actually for](#31-what-the-invariant-is-actually-for)
   - [3.2 The three properties, all of which must hold](#32-the-three-properties-all-of-which-must-hold)
   - [3.3 A separate slot, not a softened rule](#33-a-separate-slot-not-a-softened-rule)
4. [The app half is an offer, never automatic](#4-the-app-half-is-an-offer-never-automatic)
5. [What this costs](#5-what-this-costs)
6. [Alternatives considered and rejected](#6-alternatives-considered-and-rejected)
7. [Relates to](#7-relates-to)

---

## 1. Context

### 1.1 The defect: an admin was told it worked

[ADR-0058](0058-addressed-invitations-and-per-photographer-flow.md) made an Organisation invitation
able to name its addressee, at which point **possession stops being the authorisation and proving
control of the address becomes it**. `accept_organisation_invitation` grew a guard that compared the
caller's GoTrue-confirmed address against `addressee_email` and refused a mismatch, naming the caller's
own address and never the addressee's.

That guard sat **after** the membership read. And the membership read opens with:

```sql
if v_prior_state = 'active' then
    return v_invitation.organisation_id;   -- already in: no-op, no redemption
end if;
```

So the guard was unreachable for anybody already inside the Organisation. Traced on 2026-08-15: an
account that was the Organisation's **active admin** tapped an invitation addressed to somebody else,
and the app reported success. Nothing happened — no exception, no redemption, `used_count` still 0 —
which is the worst available outcome, because a silent success is indistinguishable from a real one to
the person holding the phone. And the class of caller most likely to hit it is exactly an admin
checking whether the invitation link they just sent works.

The short-circuit was not a bug in itself. It is documented, deliberate, and load-bearing: an
already-active member re-presenting a single-use token they themselves spent must get a true no-op
rather than "invitation fully used", or a double tap burns the invitation. `supabase/tests/0105_organisation_invitation.test.sql`
case D pins that. What was wrong was its **position relative to the address**.

Worth stating plainly, because it is the shape of the lesson: **the defect was in the ORDER of two
correct guards, and a test had pinned the wrong order as correct.** 0105 case H asserted that the admin
above was answered successfully, and only checked that their role had not been rewritten. The test was
not wrong about what it observed; it was wrong about what should happen.

### 1.2 The invariant the remedy collides with

Refusing the wrong account is right, but a refusal alone leaves a real person holding a real invitation
with nothing to do. The remedy is to offer them the way through: sign out, sign in with the invited
address, and finish. That runs the ordinary passkey flow, so control of the invited address is
**proven** rather than asserted — the server's guard is still what finally decides.

But it means the invitation token has to survive the sign-out. And two files independently enforce and
explain the opposite:

- `AuthSessionModel.raiseGate()` calls `PendingOrganisationInviteStore.clear()`;
- `MyClickApp`'s gate transition drops the sheet's copy of it.

Both under the same reasoning: *a pending invite is a per-ACCOUNT bearer capability, not per-device
state. It must not outlive the session that captured it.* That rule exists because of a real,
silent cross-account leak — the next person to sign in on the device inherits a stranger's join flow —
and it is hooked at `raiseGate()` precisely so it is structural rather than dependent on whoever adds
the next sign-out call site remembering it.

So the remedy needs an exception, and an exception to a rule that was written to be exceptionless
needs a decision record. This is it.

## 2. Decision — the address decides

### 2.1 The address check runs first

For an invitation whose `addressee_email` is not null, the addressee guard runs **before the membership
read**, at the top of the function, immediately after the invitation row is first read.

> **Being a member — or an admin — must not change the answer.**

If the caller's confirmed address is not the addressee's, the accept is refused, whoever they are, and
it consumes no use. That last part is structural rather than positional: every refusal here **raises**,
which rolls the transaction back, so the `used_count` increment at the foot of the function cannot have
happened. One forwarded link, presented once by the wrong person, cannot burn the invitation the right
person is still waiting for.

The guard reads the **unlocked** first copy of the invitation row. That is still sound — but not for the
reason first given here, and the reason matters more than the conclusion does.

~~`organisation_invitation.addressee_email` has **no UPDATE path anywhere in the schema** — it is written
at insert by `invite_organisation_members_by_email` and never again — so the unlocked value is the locked
value.~~ **Corrected 2026-08-17: that sentence was already false on the day it was written.** It is kept
rather than deleted because believing it is exactly what let a second lane clear the column — from inside
this very function — without anybody noticing the guard above had been disarmed. Two writers existed at
the time. One was the retention sweep, `_sweep_dead_organisation_invitation_addresses`. The other was an
accept-time null, since removed by founder decision
([ADR-0058](0058-addressed-invitations-and-per-photographer-flow.md) §4, amended 2026-08-17). The sweep
remains, and always will, because it is how the retention promise is kept.

**The conclusion survives on a different argument, and that argument has two legs rather than one.**

**The writer that remains touches only invitations nobody can still redeem.** The sweep clears the address
thirty days after the invitation died — revoked, expired or spent. Any row it is willing to write to is
therefore a row the liveness guards below refuse anyway, well before the addressee decides anything. So
for every invitation a caller can actually redeem, the unlocked value is the locked value. That is a claim
about *when* the sweep runs, not a claim that nothing ever writes, and it is the weaker true version of
the sentence struck above.

**And the value is re-asserted against a properly locked copy before anything binds.** At the foot of the
liveness block the caller's address is compared against the addressee a second time, on the row read `for
update`, and a disagreement raises rather than binds. The original text mentioned this only as insurance
against somebody "ever adding a write path", which undersold it considerably. It is what turns the first
leg from an assumption into a checked invariant: if the value moves between the two reads, for any reason
at all, the accept fails loud instead of binding under an addressee nobody verified.

Taking the row lock earlier instead was still rejected: the lock is deliberately taken *after* the
membership short-circuit so an already-active member never blocks on the row, and hoisting it would trade
a real property for a theoretical one.

The sweep does have a downstream consequence, and it is recorded as a bounded, accepted limit in
[§5](#5-what-this-costs) — once an address has been swept, this guard stops arming at all.

### 2.2 The already-member no-op survives for exactly one case

The short-circuit is not deleted. It survives for **the right person re-tapping their own link**: the
address matches, the guard falls through, and the no-op returns exactly as before. Without it a double
tap on a single-use invitation raises "invitation fully used" at the one person it was written for.

0105 case D is that case, and it is unchanged. 0105 case H is now the other side of the same coin.

### 2.3 A member whose address has moved is refused

The open question this decision had to settle: an account that is **already an active member**, whose
sign-in address has **changed since they joined**, re-presenting the addressed invitation they
originally arrived on. Today they no-op. Under the address-first rule they are refused.

Address drift is real — `contact_email_provenance` exists because of it, and
`supabase/tests/0112_organisation_member_contact_email.test.sql` case B already models it. The decision
is nonetheless to **refuse**, for four reasons in descending order of weight:

1. **Nothing stored distinguishes drift from the defect.** The membership row records the address *as
   at joining*, not which invitation it was redeemed on. "The rightful addressee whose address moved"
   and "a member who simply is not the addressee" are the same row, read the same way. There is no
   predicate that admits the first and refuses the second.
2. **Excusing active members re-opens the bug in full.** The admin in §1.1 *was* an active member. Any
   carve-out phrased as "already active ⇒ no-op regardless of address" restores exactly the behaviour
   this ADR exists to remove.
3. **The refusal costs the drifted member nothing.** They are already in. Membership, role, seat and
   recorded address are all untouched, and no use is consumed. What they lose is a re-tap that was
   never going to do anything — the function's own header already records that an already-active
   member's re-accept writes nothing, whatever the token is.
4. **The refusal is the useful outcome.** It names their **current** address and tells them to ask the
   Organisation to invite them at it. That surfaces the drift to the party that needs to know instead
   of swallowing it. Silently succeeding taught nobody anything.

There is a fifth, structural reason worth separating out: refusing keeps **one rule with no
membership-dependent branch**, so "being a member does not change the answer" is a property you can
read off the code rather than an intention you have to trust. A branch that varied the *message* by
membership was considered and rejected on the same ground — it re-introduces a membership read into the
decision path, for a marginal gain in wording.

Asserted at `0112_organisation_member_contact_email.test.sql` case B.2, deliberately placed at the one
site in the suite that already reasons about drift, with case B.1 keeping the original no-op probe on
an unaddressed token so that property still has a guard.

### 2.4 The unaddressed cohort link is untouched

When `addressee_email` is null, **the guard order is exactly what it was**. There is no address to
arbitrate with, so membership is the only identity signal available, and changing anything there would
be change without a reason. In particular the account pre-check and the address resolution stay in their
original position — after every liveness guard — so the original claim that "a refused accept reads no
address at all" stays true for the path it was written about.

The two paths are separated by a single `addressee_email is not null` test and nowhere else.

Note for context, not as a load-bearing assumption: A22 retired the cohort mint, so
`create_organisation_invitation` raises and nothing reachable from a client creates an unaddressed
invitation today. The branch is kept working anyway, because rows predating A22 exist and because a
test hand-inserts one.

### 2.5 The refusal names the caller, and carries a stable token

The refusal continues to name the **caller's own** address and never the addressee's. Echoing the
caller's address discloses nothing to them; echoing the addressee would tell any link-holder which
address was invited, and forwarding-resistance is the entire thing an addressed invitation buys.

Both refusals now also carry a **stable machine token** — `wrong_address` and `no_confirmed_address` —
in Postgres `DETAIL` **and repeated in the message text**. That duplication is the house idiom, taken
from `authorize_stream_upload`'s `licence_lapsed`: `DETAIL` is the structurally correct place for a
machine key, but PostgREST serialises it under the JSON key `details` while supabase-swift's
`PostgrestError` declares `detail` with no `CodingKeys`, so the property is silently nil for every error
the app sees. The client therefore matches the token **in the message**, and never the sentence — the
sentence is copy and will be rewritten; the token is the contract. The app's offer in
[§4](#4-the-app-half-is-an-offer-never-automatic) is routed off `wrong_address`.

### 2.6 The account pre-check travels with the guard

The "this account has not been provisioned yet; `create_account` must run first" pre-check moves with
the addressee guard and stays **in front of** it. This is not tidiness. `_organisation_contact_email`
joins `public.account`, so an auth principal with a confirmed address and no account row resolves to
NULL and would otherwise hear the misleading "no confirmed address" sentence instead of the one that
tells them what to do. `0114_addressed_invitations.test.sql` case H asserts exactly that message; moving
the guard without dragging the pre-check is caught there.

Accept still must **not** provision the account itself: `create_account` mints the `free_personal`
signup trial and its own header calls that a billing-critical write. One provisioning entry point, and
a sentence when it has not been used.

## 3. The named exception — carrying one invitation across one sign-out

### 3.1 What the invariant is actually for

The rule is that a pending invite must not outlive the session that captured it. Read literally it
forbids the A39 flow. Read for its **purpose**, it forbids something narrower and different:

- an invite captured by **account A**,
- surviving a sign-out **A did not perform for that purpose**,
- and being presented, unasked, to **account B**, who is dropped into a stranger's join flow.

Every part of that is involuntary and silent. A39's carry is neither: it is written only by an explicit
tap on an offer whose own copy says it will sign the user out, and the destination account is the one
the user is deliberately going to fetch.

### 3.2 The three properties, all of which must hold

The exception is defensible only while all three of these are true. If any one stops being true, the
slot must be **removed**, not patched.

1. **The user asked for it.** The handover is written by one code path, reached by one tap, on an offer
   that states the consequence. Nothing writes it in the background; a plain sign-out from Settings
   writes nothing.
2. **The token is no longer a bearer credential.** This is the load-bearing one, and it is
   [§2.1](#21-the-address-check-runs-first) that supplies it. Whoever ends up signed in can redeem an
   addressed invitation only if their own confirmed address is the addressee's — and being a member, or
   an admin, does not change that. Every Organisation invitation mintable today is addressed. So
   carrying the token hands the next account **no authority it would not have had by tapping the link
   itself**. The carry moves a convenience, not a capability.
3. **It is bounded twice over.** The handover window is one hour, far shorter than the ordinary slot's
   fourteen days, because this is a journey in progress rather than an invitation in storage — and
   nothing is lost when it lapses, since the invitation is still in the invitee's inbox and re-tapping
   the link starts cleanly. And reading it **consumes** it, so one sign-out carries one token and a
   second finds nothing.

### 3.3 A separate slot, not a softened rule

The implementation is a **second Keychain item**, `handover`, beside the existing `pending` item.
`raiseGate()` still calls `clear()` and still clears the ordinary slot unconditionally — that line is
untouched, and the invariant it enforces is untouched with it.

This shape is the decision, not an implementation detail. A flag on the existing record ("keep me across
this one sign-out") would have made the ordinary slot's rule conditional, and a conditional invariant
is one somebody widens later by adding a second condition. Two slots means the general rule reads
exactly as it always did, and the exception has to be asked for by name.

`ios/MyClickTests/Clicks/OrganisationInviteHandoverTests.swift` asserts the separation in both
directions — clearing the pending slot leaves the handover standing, clearing the handover leaves the
pending slot standing — plus the one-shot bound and the window ordering.

## 4. The app half is an offer, never automatic

Nothing signs the user out on their behalf. Signing out costs them a re-authentication, and the account
they are on may well be one they want; that makes it their choice by definition. The card presents the
refusal, states plainly that switching signs them out of myClick on this device and that their
invitation is held while they do, and gives them **Switch account** beside **Close**.

Two copy rules bind this surface:

- **It may name the Organisation.** The peek already gives that to any link-holder.
- **It must never name the addressee's address.** The real recipient already knows which address it
  went to, so printing it tells them nothing they need — and would tell the wrong person something they
  should not have. The card names the **caller's own** address when the session has it, and degrades to
  an address-free sentence when it does not.

The same two rules bind the **sign-in gate**, which gained an Organisation variant for this flow.
Previously the gate took a Click-only `PendingInviteStore.PendingInvite`, so somebody who had just given
up a session on purpose landed on a bare prompt that said nothing about the journey they were in the
middle of — which reads as the sign-out having lost their invitation. The variant names the Organisation
and confirms the invitation is held. It is an **unauthenticated screen on a device that has just been
signed out**, which is the strongest reason of all not to print the invited address on it; a test
asserts structurally that no `@` reaches the headline.

The gate carries the variant rather than stacking a sheet on top of it, which is the routing decision
already recorded for the Click invite and is followed here unchanged.

## 5. What this costs

- **A wrong tap now fails where it used to appear to succeed.** For an admin testing a link, that is
  the point. For a member whose address has drifted, it is a refusal where there was silence
  ([§2.3](#23-a-member-whose-address-has-moved-is-refused)) — nothing is damaged, but it is a new
  message a support conversation can start from.
- **The web surfaces show the raw sentence.** `web/org-invite/index.html` and the console both render
  `error.message` verbatim, which now includes the `wrong_address` token alongside the human sentence.
  That is not new in kind — the message was already prefixed with the function name — but it is one
  more piece of machine text on a user-facing page, and those surfaces deserve a curated message of
  their own. **Owed, not shipped here.**
- **One security invariant now has an exception**, and exceptions are load-bearing knowledge that
  leaves with the person who wrote them. Mitigated by putting the reasoning on the type in
  `PendingOrganisationInviteStore`, by the tests in §3.3, and by this record.
- **A refused accept on an addressed token now reads the caller's address before knowing the token is
  live.** The old ordering claim — "a refused accept reads no address at all" — is retired for that
  path. What is read is the caller's own address, resolved for the caller's own request and returned to
  nobody else, so nothing is disclosed; the claim is retired out loud rather than left stale in a
  comment.
- **This guard disarms thirty days after an invitation expires, and that is accepted** (recorded
  2026-08-17). The retention sweep clears `addressee_email`, and the guard arms only while an address is
  present — so from expiry plus thirty days a swept invitation is indistinguishable from an unaddressed
  cohort link, and the address check is skipped entirely. One class of caller still reaches something by
  being let past: an **already-active member** presenting a swept link falls straight through to the
  membership short-circuit and is told it worked. That is the defect in
  [§1.1](#11-the-defect-an-admin-was-told-it-worked) returning on a delay. *It is expired by then* is not
  the answer it looks like — the short-circuit deliberately sits ahead of every liveness guard, so the
  expiry check never runs. Nobody else gets that far: a caller with no membership row drops to the locked
  re-read and is refused as revoked, expired or fully used. So it stays a misleading message rather than
  a wrongful join, which is the same boundary
  [ADR-0058](0058-addressed-invitations-and-per-photographer-flow.md) §4 draws — and it moves the same
  way if addressed invitations ever stop being single-use. Worth knowing for whoever tries: the table
  CHECK that guarantees single-use (`addressee_email is null or max_uses = 1`) stops constraining a row
  the moment its address is swept, and what holds the line afterwards is only that nothing anywhere
  rewrites `max_uses`. **Accepted, because every alternative is worse.** Holding an address forever
  purely to keep a guard armed would empty the retention promise of its content, and a retention rule has
  to win eventually; thirty days after expiry is where it does. It is also not new in kind — the sweep
  has cleared dead *unredeemed* invitations on this same clock since the day it shipped — so covering
  redeemed ones widens which invitations reach the window rather than adding a new way to fail.

## 6. Alternatives considered and rejected

- **Leave the order alone and fix it in the app.** The app could compare the signed-in address against
  the invitation before calling accept. Rejected outright: the authorisation decision belongs to the
  RPC, the console and the web page call the same function, and a client-side check is advice, not a
  gate.
- **Excuse already-active members.** [§2.3](#23-a-member-whose-address-has-moved-is-refused). It cannot
  be expressed without re-opening the defect, because the defect's protagonist was an active member.
- **Vary the refusal message by membership** ("you're already in this Organisation"). Rejected: it puts
  a membership read back into the decision path for a wording gain, and adds a second thing the refusal
  can disclose.
- **Take the invitation row lock before the membership read**, so the guard tests a locked row. Rejected:
  the lock's position after the short-circuit is deliberate — an already-active member must never block
  on the row. ~~And `addressee_email` has no writer, so the unlocked read is exact. The locked
  re-assertion in §2.1 covers the hypothetical at a cost of three lines.~~ **Corrected 2026-08-17: the
  column does have a writer, and always will** — the retention sweep. The rejection stands on its first
  reason together with the corrected argument in [§2.1](#21-the-address-check-runs-first): the sweep only
  reaches invitations that died thirty days ago, and the locked re-assertion is not covering a
  hypothetical but checking a live one on every addressed redemption.
- **Widen `peek_organisation_invitation` to return the licence**, so the sheet could name the product.
  Rejected, following the rationale already written down at `web/org-invite/index.html:62-77`: the
  function is anon-executable by design and widening it means a drop-and-recreate — the ACL act with a
  fourteen-migration scar behind it in this repo — for a sentence that carries its promise without it.
  The sheet lifts the web page's shipped sentence instead, so the two cannot drift.
- **A flag on the existing pending record** instead of a second slot.
  [§3.3](#33-a-separate-slot-not-a-softened-rule).
- **Sign the user out automatically on a wrong-address refusal.** Rejected: it spends the user's
  session and their re-authentication on an inference about which account they meant to be on.
- **Fix the sheet's height by shortening the copy.** Rejected because it was not the cause. Proved on
  the Simulator: re-seeding the detent at 600 with the copy unchanged rendered it in full. The
  measure-and-feed-back loop converges downward only, and the fix is `.fixedSize` on the card body so
  the next line of copy is measured honestly too.

## 7. Relates to

- [ADR-0058 — Addressed invitations and per-photographer Flow](0058-addressed-invitations-and-per-photographer-flow.md)
  — created the addressed invitation and its guard; this ADR moves the guard and states what it costs.
- [ADR-0059 — Removing an Organisation member deletes the record](0059-removing-an-organisation-member-deletes-the-record.md)
  — the other decision that reshaped `accept_organisation_invitation`'s guard block.
- [ADR-0057 — An Organisation records its members' contact addresses](0057-organisation-records-a-members-contact-address.md)
  — `contact_email_provenance`, and the snapshot semantics that make address drift a real state.
- [ADR-0055 — Organisation: a commercial entity outside the encryption boundary](0055-organisation-commercial-entity-outside-the-encryption-boundary.md)
  — the seat that binds on a genuine join.
- ADR-0050 — canonical function files, edited in place; this change needed no migration.
- ADR-0017 — the passkey flow the offer routes through, which is what keeps control of the invited
  address proven rather than asserted.
