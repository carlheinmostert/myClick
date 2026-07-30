# Organisation console — the write surface, and what I decided while you were out

## Table of contents

1. [What is live](#1-what-is-live)
2. [Two bugs that would have shipped](#2-two-bugs-that-would-have-shipped)
3. [Decisions I made on your behalf](#3-decisions-i-made-on-your-behalf)
4. [The one place I was wrong, and the build corrected me](#4-the-one-place-i-was-wrong-and-the-build-corrected-me)
5. [What the console still cannot do](#5-what-the-console-still-cannot-do)
6. [The database gap worth your attention](#6-the-database-gap-worth-your-attention)
7. [The test plan](#7-the-test-plan)
8. [What is owed](#8-what-is-owed)

---

## 1. What is live

**Build 2250 (`80cdf94f`)** at `myclick.camera/console`. The console is no longer read-only.

An administrator can now: mint, list and revoke invitations; assign and take back photographer
seats; sponsor and withdraw streaming seats; remove, reinstate and change the role of members.
A signed-in person with no Organisation can redeem a code. A plain member gets an honest screen
instead of a broken one.

**153 tests**, up from 49. No SQL was written and no migration was applied — the entire write
surface already existed in the database and was simply unreachable from a browser. Everything is
`web/console/` and `tests/console/`.

Six commits on `feat/org-console-tranche-a`. Nothing merged to staging, per your instruction.

The passkey canary was green on the deploy, and the splash, join and help pages are all still up.

## 2. Two bugs that would have shipped

**Every successful write would have been reported to you as a failure.** PostgREST returns an
empty body for a function that returns nothing, and the console's error handling treated an empty
response as a fault. Eleven of the fourteen writes return nothing. So removing a member,
revoking an invitation, assigning a seat and withdrawing a sponsorship would each have worked
perfectly and then told you they had failed — and the natural response to that is to press the
button again. This was found by reading the vendored SDK's response handling, before any of the
write code existed, and it is now the single most valuable test in the suite.

**A permission error that actually means something else.** When a seat no longer exists, the
ownership check returns false, so the database says `caller does not own licence …` — which reads
as "you are not allowed" when the truth is "that row is gone". The console now detects that the
row it acted on is absent from its fresh re-read and says *"that seat no longer exists — the list
has been refreshed"* instead.

## 3. Decisions I made on your behalf

Every one is reversible, and I have ordered them by how likely I think you are to disagree.

**3.1 — Invitations ship with a "join with a code" box.** *Most likely to be reversed.*

The invitation token is redeemable **nowhere** on any surface you have shipped. `web/join/` is
Click-only and its TestFlight link is still literally `PLACEHOLDER`. The iOS app contains **zero**
Organisation code — not stale code, none — and would in fact parse an Organisation token as a Click
token and fail. And `peek_organisation_invitation` is revoked from anonymous callers, so a
prospective member cannot even preview an invitation before signing in.

So mint-and-list alone would have been decorative. I added a redemption box on the screen a
signed-in person with no Organisation already lands on. That makes invitations real for anyone who
already has a myClick account, and the copy says plainly that parents cannot yet redeem one.

The cost: the console gains a small join surface, which is a product shape change. If you would
rather it did not, it is a few lines to remove.

**3.2 — The subscription reconcile is not exposed.** It mints seats, and it also **deletes**
unassigned ones. There is no read anywhere that returns the current subscription, so the console
cannot show you the state you would be overwriting — a form with no "before" value. And it changes
what the Organisation is recorded as paying for with no invoice behind it. It belongs on a payment
webhook.

**The consequence, which the console now states plainly on screen:** an administrator cannot buy a
seat from the console. That is the single biggest functional hole in this tranche and it is
deliberate.

**3.3 — Organisation creation is not exposed.** Any signed-in person can call it — it is
deliberately not gated on the salesperson flag. Putting a button on it would make self-serve
Organisation creation a shipped product decision, and that is yours.

**3.4 — No admin-typed labels, not even browser-local ones.** A label stored only in the admin's
own browser would have rescued the staff case and disclosed nothing. I did not build it: it puts
non-authoritative text beside real data, it does not survive a device change, and it is not shared
between two admins looking at the same roster. Easy to add later if you want it.

**3.5 — No Organisation name or billing-email editing.** There is no `update_organisation`
function and no read returns the billing email. It would need new SQL, which was outside the
premise that the write surface already exists.

**3.6 — Transfer and accept-licence are not exposed.** The first is redundant with assign; the
second is a no-op stub in v1.

**3.7 — The member-email read remains untouched**, exactly as you gated it. Not built, not stubbed,
not feature-flagged.

## 4. The one place I was wrong, and the build corrected me

I briefed that withdrawing a sponsorship "lapses a parent's entitlement and emails them", and told
it to write confirmation copy saying so.

**That is not what your server does.** Founder decision D2 means the release *restores* the parent
to whatever they had before the Organisation started paying — a parent who pays for themselves is
untouched, and a parent with a live trial goes back to that trial. The owed email is only enqueued
when something actually lapsed.

Confirmation copy promising a lapse would therefore have been wrong for some parents, and would
have generated support tickets for an outcome that did not happen. The build reported the
disagreement instead of implementing it, and wrote the accurate version:

> "drops back to whatever they had before you sponsored them — for somebody who does not pay for
> themselves, that is no streaming at all. They are emailed when their access actually changes"

There is a test named for it.

## 5. What the console still cannot do

- **Buy a seat.** See 3.2.
- **Show you who anyone is.** The People screen lists members by account id, with role, state and
  tenure. Your own row reads "You". Everyone else is a UUID. For a handful of staff this is
  survivable; for a parent cohort it is unusable, and there is no fallback — accepting an
  invitation records only that *someone* redeemed it, never who, so even a per-person invitation
  cannot be joined back to the member it admitted.
- **Let a parent redeem an invitation.** Blocked on an iOS deep-link branch that does not exist.
- **Rename an Organisation, or fix a typo in its billing email.**
- **Un-suspend an Organisation.** Nothing in the product can, today. An admin of a suspended
  Organisation now gets honest copy explaining that rather than a page of empty tables.

## 6. The database gap worth your attention

Your schema is unusually well defended against two admins acting at once. A strict lock order runs
through every writer, and almost every race refuses cleanly: two admins sponsoring from the same
seat, two admins removing the last admin, two people redeeming a single-use token — all serialised,
all with a legible refusal.

**One path does not.** Two admins can assign the same photographer seat to two different people and
**both calls report success.** The second silently wins. The losing admin sees a stale list and
believes their assignment stuck.

I have mitigated it in the interface — assigning onto an already-held seat goes through a
confirmation that names the current holder, and every write is followed by a re-read. But that is a
plaster over a database-level gap, and it is the kind of thing that produces a support call nobody
can reconstruct afterwards. Worth a proper fix rather than a UI one.

## 7. The test plan

At `myclick.camera/console`, signed in as `carlhein@me.com`. **The build stamp in the top bar must
read 2250 · 80cdf94f** — if it says anything else you are on a stale page.

Your test Organisation is Greenfield Preparatory: 2 photographer seats, 1 streaming seat, and two
members — you as admin and `carlhein@icloud.com` as a plain member.

| # | What to do | PASS |
|---|---|---|
| C1 | Open the console | People and Invitations sections appear alongside Seats and Flow. Build stamp reads 2250. |
| C2 | Look at People | Two rows. Yours reads "You" with role admin. The other is an id with role member. Copy states plainly that names are not available yet. |
| C3 | Assign the spare photographer seat to the other member | It succeeds and the seat table updates **without a page refresh**. No error appears. *(This is the void-write bug — before the fix it would have said it failed.)* |
| C4 | Watch the Flow gauge after C3 | The allowance moves, because the bundle follows the seat that has been handed out. |
| C5 | Take that seat back | Returns to Spare, no error. |
| C6 | Sponsor the other member on the streaming seat | Confirmation first, naming what happens to them. Then the seat shows as held. |
| C7 | Withdraw that sponsorship | Confirmation says they drop back to what they had before — **not** that they lapse. Seat returns to Spare. |
| C8 | Mint a single-use invitation | A code appears immediately, copyable, labelled a code and **not** presented as a working link. It also appears in the Invitations list. |
| C9 | Revoke it | Marked revoked. Revoke again — nothing happens and no error appears. |
| C10 | Try to remove yourself as the last admin | Refused, in the database's own words. |
| C11 | Sign out, sign in as `carlhein@icloud.com` | You see the Organisation with **no seat table and no Flow error** — a clean member view. *(Before this build, a member saw a failure notice.)* |
| C12 | While signed in as the member, look for admin controls | There are none. |

Two worth doing if you have a second device or browser:

| # | What to do | PASS |
|---|---|---|
| C13 | Open the console in light mode | Everything readable; blue buttons still carry white text; the tables stay monochrome. |
| C14 | Sign in somewhere with no Organisation | The join-with-a-code box appears, with copy saying a code only works for someone who already has a myClick account. |

## 8. What is owed

- **Your verdicts** on C1 to C14.
- **The member-email read**, still gated on your legal sign-off. It is now the single thing standing
  between this console and being usable by a real Organisation.
- **A decision on the seat-assignment race** (section 6) — UI mitigation is in place, the database
  fix is not.
- **Merging to staging**, which you asked me to hold.
- **Tranche B's second half**: web bootstrap, which needs the SMTP path exercised. The notice drain
  itself is live and has sent one real email end to end.
