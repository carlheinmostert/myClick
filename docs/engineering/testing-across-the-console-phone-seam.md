# Testing across the console-phone seam

> **This is a proposal, not an accepted decision.** Nothing here has been built, no
> code was written for it, and no test exists yet. It answers one question Carl
> asked — *would the UI test suite benefit from a simulator-driven user?* — and it
> exists so he can say yes, no, or yes-but-smaller. Every fact about what the
> code does today was read out of the tree on 2026-08-19 and is cited in
> [§11](#11-reference). Every recommendation is mine and is open to being wrong.

## Table of contents

1. [The short answer](#1-the-short-answer)
2. [What must not change: the console suite is right as it is](#2-what-must-not-change-the-console-suite-is-right-as-it-is)
3. [The gap nothing covers](#3-the-gap-nothing-covers)
4. [What we already have, and what it can honestly do](#4-what-we-already-have-and-what-it-can-honestly-do)
5. [The hardest practical question: two signed-in surfaces, one Organisation](#5-the-hardest-practical-question-two-signed-in-surfaces-one-organisation)
6. [The journeys, in priority order](#6-the-journeys-in-priority-order)
7. [What this costs, and where the line is](#7-what-this-costs-and-where-the-line-is)
8. [What should never be a simulator test](#8-what-should-never-be-a-simulator-test)
9. [Where they run, and what happens when one fails at 2am](#9-where-they-run-and-what-happens-when-one-fails-at-2am)
10. [What would have to be true before this is worth starting](#10-what-would-have-to-be-true-before-this-is-worth-starting)
11. [Reference](#11-reference)

---

## 1. The short answer

**Yes, but not the kind of simulator test the phrase usually means, and three of
them rather than a hundred.**

The suite does not need a simulated user clicking through screens. It needs a
small number of tests that follow **one act across both surfaces** — somebody
does a thing in the web console, and we check that the phone ends up in the
right state, or the other way round. Nothing tests that today. Not one thing.

The distinction matters because the obvious reading of "add simulator tests" is
"drive the product through a simulator instead of the fast tests we have", and
that would be slower, flakier and strictly worse. That is not what this
proposes. The existing console suite stays exactly as it is, keeps doing exactly
what it does, and remains the place where nearly all console behaviour is
proved.

There is also a piece of luck worth leading with: **most of the machinery this
needs already exists in the tree.** Both surfaces already have a way to sign a
test identity in without a human, and — this is the surprising part — it is
*the same mechanism on both sides*. That converts the hardest-sounding problem
in the whole idea into an afternoon's plumbing. [§5](#5-the-hardest-practical-question-two-signed-in-surfaces-one-organisation)
sets that out.

> **The recommendation, in one line.** Build **one** journey test — an
> administrator invites from the console, a parent accepts on the phone, the join
> appears in the Organisation's audit log — run it on demand rather than on every
> change, and decide about the other two once it has earned its keep. Before any of
> that, spend the twenty minutes it takes to put seats on the staging test
> Organisation, because the console's own licence test has been silently skipping
> for want of them for weeks, and that is the failure mode this whole proposal has
> to avoid repeating.

---

## 2. What must not change: the console suite is right as it is

Every test in the console suite today asks one question: **does this screen draw
correctly from the shape of data the server actually sends?** It answers that by
importing the real drawing code the shipped console uses, handing it a row in the
exact shape the database returns, and then measuring the result — how tall the
row came out, whether a second line was forced, whether a sideways scrollbar
would appear, whether a control that should be absent is absent.

(For precision: most of those measurements are made over the markup the drawing
code produces, plus the shipped stylesheet, rather than over a live browser
document. One helper does model containment properly, by parsing the shipped page
and honouring nesting, because the defect it was written for — a container that
detached every element inside it — could not be caught any other way. Neither
detail changes the argument; both are worth knowing before anyone proposes
"upgrading" to a browser.)

That is a **better** test than a simulated click, and it is worth being precise
about why, because the temptation to "upgrade" these to browser tests will come
back:

- **It is faster by three orders of magnitude.** The whole console suite — 555
  tests — runs in **4.4 seconds**, on a free Linux machine, with no browser, no
  database and no network. A simulator-driven equivalent of even a fraction of
  it would take minutes on a machine we only have one of.
- **It is deterministic.** No clock, no network, no shared environment. The same
  input gives the same answer today and in a year.
- **It yields numbers, not impressions.** "The row is 44 pixels and every row is
  the same height" is a fact. "It looked fine when I clicked it" is not. Several
  of the defects these tests were written for — a container that detached every
  element written into it after one failure, a table that wrapped to six
  monospace lines per row — are precisely the kind a human clicking through
  would shrug past.

**So: nothing in this proposal replaces, converts, or duplicates a single one of
those 555 tests.** If a question can be answered by feeding a row shape through
the drawing code and measuring the outcome, it should be, and it should stay
there. A journey test that re-checks a screen's layout is a journey test that has
misunderstood its job.

One honest caveat about that suite, because it bears directly on why the seam
needs covering at all. Its fixtures are **hand-copied** from the database
function definitions — the column names were transcribed out of the SQL, with a
comment saying each name is a contract with a file in the same commit. That is
disciplined, and it is still a copy. If the server's shape changes and the copy
does not, every one of the 555 tests keeps passing while the real console breaks.
Nothing in the console suite can catch that, by construction. Something that
touches the real server can.

---

## 3. The gap nothing covers

The console suite proves the console draws right. The database tests prove the
database behaves right. The phone's 4,367 tests prove the phone's own logic. Each
half is well covered.

**No test anywhere asks whether an act on one surface produces the right
consequence on the other.** I searched for one; there is nothing that starts a
browser and a simulator in the same run, and there is no UI test target in the
iOS project at all — not one — so there is not even a place such a test could
currently live. The two rigs that do exist are provably disjoint: the set of files
that drive a simulator and the set that drive a browser do not overlap by a single
file, and they even use two different reset functions against two different
families of test account.

### The shape of the risk: the two sides agree by hand-copied strings

It is worth naming *how* the seam fails, because it is the same way every time and
it is not the way people expect.

When the phone is refused permission to send a photo, the server raises an error
whose message contains a particular word. The phone decides what happened by
**searching the message text for that word**. Both sides are tested. The server
test checks that the server's message contains the word. The phone test checks
that the phone reacts correctly when handed a message containing the word — a
message a person typed into the test by hand. **Neither test has ever seen the
other side's string.** If somebody rewords the server's error, every test on both
sides stays green and the phone silently shows the wrong screen to the one person
who was about to pay us.

That is not an isolated case; it is the pattern:

- The console's fixtures are column names **transcribed by hand** out of the
  database function definitions.
- The Click-name field's wire key is asserted twice — once in the database test,
  once in the phone test — against **two separately typed literals**.
- The permission word above is matched in the message text on both sides,
  independently, because of a quirk in how errors deserialise that means the
  proper structured field arrives empty.

Every one of these is a contract held together by two people typing the same
string in two languages and nothing checking. That is exactly what a journey test
is for, and it is why a handful of them are worth more than their run time
suggests.

Three concrete proofs that this is a real hole and not a theoretical one:

**One — the single most important onboarding step in the product has never been
tested, and it never can be by either half alone.** There is a test on the board
that reads, in its own words: *"Have somebody accept an invitation to the
Organisation TODAY, then open the Audit log room as a school admin. The join
appears — once."* It is marked
Pending. Not failing. Pending, meaning it has never been run. The mechanism was
verified by reading the code, which is worth something, but the event has
literally never happened in a test. Accepting is a phone act; checking the audit
log is a console act. Neither suite can do both.

It is not alone. Of the 46 tests on that board covering the current console work,
**37 are Pending** — and a large share of them are Pending for exactly this
reason: they need a person, or two surfaces, or both.

**Two — a phone-side regression check that cannot be run without hardware.**
Another Pending item asks for a regression pass on the phone after a permissions
migration lands: sign in, recognise a face, publish to a stream. It sits unrun
because nobody has picked up a device to run it. I want to be straight about this
one, because it is easy to over-claim: **a simulator would not fix that
particular test.** It needs a camera and face recognition, which a simulator does
not have. What it does prove is the more general point — checks that need the
phone go unrun, indefinitely, because running them costs a human evening.

**Three — a rule was just created that spans both surfaces by definition, and
nothing tests it.** The founder accepted, on 2026-08-18, that a Click's name may
be readable by the server when it is named from a surface that supplies a
readable name. The storage half is written and sitting on an unmerged branch. The
rule it introduces is a **precedence rule**:

> Where a Click has a server-readable name, that *is* its name on every surface,
> including the phone's Click list. Where it has none, the sealed name is its
> name, exactly as before.

Read that again with testing in mind. "On every surface" is not a phrase either
suite can check. The console can only ever write the readable half — it holds no
key and never will. The phone must prefer the readable name when one exists, and
fall back to decrypting when it does not. If the phone's half of that rule
regresses, a Click renamed in the console keeps showing its old sealed name on a
parent's phone — which is the exact drift the rule exists to prevent — and every
test on both sides stays green. The ADR itself names this as the thing that must
land together with the storage change; it is the clearest case in the product of
an invariant that lives *in the gap*.

---

## 4. What we already have, and what it can honestly do

I want to be careful here, because the worst outcome of a document like this is
recommending infrastructure that turns out not to exist. Everything below was
read.

### 4.1 The console half — a real browser against real staging

There is a working Playwright harness. It drives a real browser against the real
console, signed in as a real administrator, against the **live staging
database**, and it runs on every pull request in **about 35 seconds**. It
currently holds three cases: sign in and read the overview; mint an invitation and
revoke it; allocate a licence and take it back.

Two things about it are unusually well judged and worth keeping:

- **It has three outcomes, not two.** Pass, fail, and *"nothing failed but a case
  never ran"*. That third one exists because a case used to record a skip as a
  pass, so a licence test that never ran was indistinguishable from one that
  worked. A skip now shows as green-with-a-warning and names what an operator has
  to clear. Any journey test must inherit this exactly — journey tests skip more
  often than most, because they depend on shared state.
- **It fails loud.** If the sign-in door is missing it throws with a sentence
  saying so, rather than quietly proceeding as a signed-out user.

**And one warning sign that matters directly to journey J2.** Of those three
cases, the licence one **has never actually run**. It skips on every single CI
run, every time, because the staging test Organisation owns zero spare seats and
nobody has minted any. The machinery is behaving perfectly — it says loudly that
the case did not run and names the operator action needed — and the operator
action has simply not been taken for weeks. That is the failure mode this whole
proposal has to design against: **not a test that goes red, but a test that
quietly never runs and is tolerated.** A journey test suite that depends on the
same shared staging seats will inherit exactly that fate unless the seat setup is
fixed first.

### 4.2 The phone half — two simulators, real sign-in, no compiled driver

This is the piece I expected to find missing and did not. There is a committed
**A-B rig**: scripts that create and boot two named simulators, install the debug
build on both, mint a real sign-in for each, relay files between the two
simulators' app containers, reset both accounts' server-side worlds, and build an
HTML report with screenshots and per-step verdicts. The choreography for each
flow lives in small declarative JSON files with a locked schema and a validator.

Crucially, **the app signs in for real**. The rig does not fake a session or stub
the backend; it hands the app a genuine sign-in token and the app's real sign-in
gate opens the honest way, then the real screens mount and make real calls. It
works on a device as well as a simulator, deliberately.

Now the honest limits:

- **There is no driver program.** The runbook says so in as many words: the
  orchestrator is Claude working through simulator tooling, replacing a human's
  hands. That means it cannot run unattended in CI today. It is a
  *semi-automated* rig, not an automated one.
- **Nothing in CI touches it.** No workflow mentions it.
- **The decision record it cites does not exist.** Both the runbook and the app
  source point at an architecture decision record for the sim-gated test sign-in.
  That file is not in the repository — the numbering skips it. The mechanism this
  whole proposal leans on is undocumented at the decision level. That is a small
  debt and it should be paid by whoever builds this, not deferred.

**Worth knowing: this proposal is not a new idea, it is the second half of one
already written down.** The A-B rig's own design document explicitly deferred a
compiled headless UI-test target for automated runs, on the grounds that it would
consume *the same* sign-in and seeding hooks the rig was building — "an
incremental future upgrade, not part of this scope". So the hooks were built
deliberately with this in mind. That is a good sign for cost, and it means the
question in front of Carl is narrower than it looks: not *should we build the
machinery*, but *is now the moment to use it*.

### 4.3 The invitation rig — a rendering probe, and only that

There is a debug rig that mounts the real Organisation invitation card over a
camera-less simulator, chosen into one of four states by a launch flag. It is
real: the shipped card, the shipped view-model, the real sheet-sizing machinery
it was built to prove.

**It cannot test the journey, and it is important not to mistake it for
something that can.** Its backend is a stub. The peek call returns nothing. The
accept call returns a made-up identifier and always succeeds — so pressing
"Accept invitation" in that rig flips the card to *accepted* without any
membership being created, any seat being taken, or any audit row being written.
It is a fake success, every time. Three of the card's seven states are
unreachable in it, and the "switch account" offer renders but does nothing.

It is an excellent layout probe and a poor journey test, which is exactly what it
was built to be. One small correction while I am here: its own documentation lists
a launch flag for the ready state that **no code reads** — passing it does
nothing, and the default happens to be the same state, so the mistake is
invisible.

### 4.4 What the two surfaces are worth together

Put plainly: we have a browser that can be signed in as an administrator and
driven, and two simulators that can be signed in as parents and driven. What we
have never done is **run them in the same test and assert across them**.

---

## 5. The hardest practical question: two signed-in surfaces, one Organisation

This is the question that decides whether the whole idea is cheap or expensive,
so it gets its own section. **It has a good answer, and the answer is that the
problem is already solved twice, by the same mechanism, and nobody noticed the
symmetry.**

The console's sign-in in production is a passkey — Face ID against a relying
party locked to the live domain. A test cannot do that: a virtual authenticator
on a local address cannot satisfy a server that insists on the real origin, and
the harness says so and refuses rather than pretending. So the console harness
instead uses a **test door**: it asks the authentication service, using the
administrative key, to generate a one-time sign-in token for a named address, and
hands the resulting hash to the console, which exchanges it for a genuine
session. Same exchange the passkey path performs at its final step. Real session,
real permissions, no ceremony.

The phone's sign-in in production is also a passkey. And the A-B rig solves it
**the same way** — a small script asks the same service, with the same
administrative key, for a one-time token for a named address, and passes the hash
to the app as a launch argument. The app exchanges it for a genuine session, and
its real sign-in gate opens.

So the answer to "how does a journey test get a signed-in console **and** a
signed-in phone for the same Organisation?" is:

> **Mint two sign-in tokens from the same call, against the same project, for two
> addresses that belong to the same Organisation. Give one to the browser and the
> other to the simulator. Both surfaces are then genuinely signed in, as different
> people, against the same data.**

Nothing needs inventing. Both halves already do this; they have simply never been
asked to do it in the same run. The test accounts already exist and are flagged
in the database as test accounts, and there is already a reset function that
refuses to touch anything not so flagged — so the destructive half of a repeatable
journey is already safe.

**Three caveats, stated rather than glossed:**

1. **The service key is powerful.** It can mint a sign-in for any address. It is
   already held by the automated test system for the console suite — a decision
   taken on 2026-08-13 — so this proposal adds no new exposure, but it does lean
   harder on that decision. It is worth a conscious re-affirmation rather than a
   silent inheritance.
2. **Both surfaces would share one staging environment, and it is already short
   of seats.** The console harness skips its licence case on every single run
   today for want of a spare seat. Two surfaces contending for the same
   Organisation will make that worse, not better. The skip machinery is honest;
   the seat supply is the problem, and it has to be fixed first — see
   [§10](#10-what-would-have-to-be-true-before-this-is-worth-starting).
3. **The two rigs currently reset different things.** The console harness resets an
   Organisation; the phone rig resets an account's world. They are separate
   functions guarding separate families of test account, and a journey leaves state
   in both. Joining them is real work — modest, but real, and it is the one piece of
   genuinely new plumbing this proposal needs.

Also worth knowing: the address a parent uses to accept **must** be the address the
Organisation invited — that is a deliberate product rule, and it is part of what the
test is proving, so the fixture has to be set up honestly rather than routed around.

**Unresolved:** nothing that blocks the first journey. The real unresolved piece
is not authentication at all — it is [§9](#9-where-they-run-and-what-happens-when-one-fails-at-2am),
the fact that we have exactly one machine that can run a simulator.

---

## 6. The journeys, in priority order

Each journey is stated as an act and its consequence, then what it proves, what
it completes or replaces, and roughly what it costs. "Cost" is wall-clock for one
run plus my honest guess at how fiddly it will be to keep alive.

### J1 — An administrator invites; a parent accepts; the Organisation sees the join

**Lead with this one, and if only one is ever built, build this one.**

The console mints an addressed invitation. The phone, signed in as that parent,
redeems it. The console's audit log then shows the join — once, in plain English,
with the historical joins still present and still not duplicated.

**What it proves.** The actual Organisation onboarding path. A closed-beta
Organisation does this on day one, four hundred times. It crosses the seam in both
directions in a
single run: an act on the web, a consequence on the phone, and then a second
consequence back on the web. It also exercises the thing the slice-1 design flags
as the product's most fragile moment, in the founder's own words — *the seam that
must not feel like two separate onboardings*.

**What it completes.** The Pending audit-log test described in
[§3](#3-the-gap-nothing-covers), which is unrunnable by any existing suite, plus
the plain-English audit wording check sitting beside it. It also finally exercises
the invitation card for real, which the rendering probe in
[§4.3](#43-the-invitation-rig--a-rendering-probe-and-only-that) structurally
cannot.

**One structural detail that shapes the test.** The phone cannot read the audit
log — there is no such call in the app at all, by design, because the log is an
Organisation-admin surface. So the third leg is checked back in the browser, not on
the phone. The journey is therefore console → phone → console, which is fine, and
worth knowing before anyone plans it as a phone-only assertion.

**Cost.** The highest of the set, because it is first and pays for the shared
plumbing. Once built, a run is roughly a simulator boot and app install, a
browser session, and a handful of steps — I would budget **six to ten minutes**
and expect it to settle nearer six. Maintenance: moderate. It touches invitation
copy and audit copy, both of which change.

### J2 — A licence granted in the console changes what the phone may do

The console allocates a photographer licence to a member. The phone, already
signed in as that member and already running, is checked: it may now send. The
console takes the licence back. The phone may no longer send — and, critically,
**can still see**: recognition still runs, its own people are still clear,
strangers are still blurred.

**What it proves.** The single most valuable invariant in the commercial model,
stated in the product as *money stops sending, never seeing*. It is the promise
that a lapsed payment never degrades a child-safety behaviour. It is currently
guarded by nothing that spans both sides.

**What it completes.** Two Pending board items that pair exactly — one asserting a
lapsed account still recognises and still blurs, one asserting a paid seat turns
sending back on without a reinstall or a sign-out. Both are written today as
human recipes requiring a device.

**The timing question has a clean answer, and it makes this cheaper than it
looks.** I expected to have to work out whether the phone polls, subscribes, or
refetches on waking. It does none of those. **The phone holds no licence state at
all.** There is no licence field in anything it fetches. The permission is checked
on the server at the exact moment of the act, so a licence granted in the console
takes effect on the very next attempt to send, and a licence taken away is
discovered on the next attempt and not before. There is no window where the phone's
screen and the server's answer disagree, because the phone's screen never claims to
know. So the test needs no waiting, no polling, no sleep-and-hope: allocate, try to
send, revoke, try to send. That is unusually testable.

**And this is where the hand-copied-string risk bites hardest.** The phone works out
that it was refused *for licence reasons rather than any other reason* by searching
the server's error message for a particular word. Server and phone each test that
word against their own separately typed copy. A journey test is the only thing that
can ever put the two in the same sentence.

**Cost.** Medium, and lower than I first estimated. Budget **four to eight
minutes**, with the real work being fixture setup rather than timing.

### J3 — A Click named in the console reads correctly on the phone

The console names a Click. The phone's Click list shows that name. A Click with no
readable name still shows its sealed name, decrypted on the device, unchanged.

**What it proves.** The precedence rule from
[§3](#3-the-gap-nothing-covers) — the newest cross-surface invariant in the
product, created by a decision three weeks old, and the only one I found that is
*definitionally* untestable from either side.

**What it completes.** Nothing existing, because nothing exists. It is net-new
coverage of a rule that currently has none.

**Cost.** Low, once J1's plumbing is built — it is a write on one surface and a
read on the other, with no timing subtlety and no money involved. **Three to five
minutes.** This is the cheapest genuine seam test in the set, and I would build it
second in practice even though it ranks third in value.

**Two honest dependencies.** First, the console entry point that creates or renames
a Click with a readable name **does not exist yet**. The storage is written; the
console half belongs to the portal work that has not landed. So J3 cannot be built
until that does — but it should be written *with* it, not after, exactly as the
house rule says.

Second, there is a known, deliberately-unresolved gap sitting immediately beside
this rule, and it is documented in the code rather than hidden. If somebody renames
a Click **from their phone** after it has been given a readable name, the phone
sends only the sealed half — so the readable name keeps winning, and the rename
appears on screen to have done nothing at all. That state is unreachable today
because no Click has a readable name yet. It becomes reachable the day the console
can name one. **J3 should either cover it or say plainly that it does not**, because
this is exactly the kind of thing that ships unnoticed.

### J4 — A member's licence lapses, and the phone degrades in the right direction

An Organisation stops funding a parent's licence. The parent's phone stops
receiving new streamed photos, and a notice goes out saying so.

**Scope it to withdrawal, not to a trial ending.** This is a correction to my own
first framing. A trial ending is not an event: there is no expiry column, no job
and no notification. The trial's end is worked out arithmetically from when the
account was created, every time somebody tries to do something. So there is
nothing to observe crossing the seam, and nothing for a test to wait for. A
*sponsorship withdrawal*, on the other hand, is a real state change with a real
notice attached, and that is the version worth testing.

**What it proves.** That the phone degrades in the correct direction for the
person who did nothing wrong. This is also the flow with a Pending board item
alleging the console and the notice currently **tell parents something untrue**
about what happens to a trial that is still running — a copy defect with a real
parent on the other end of it.

**What it completes.** Two or three Pending items around withdrawal and its notice.

**Cost.** Medium-to-high, and lower value than it looks, because the sharpest half
of it — *is the sentence true?* — is a reading task, not an automation task. Build
the state half; leave the wording to the copy checks. **Five to eight minutes.**

### J5 — An account is purged, and the phone behaves

**Do not build this. It cannot be built, and the reason is worth reading.**

I proposed this to myself before checking, and checking killed it. On the current
system, closing an account **purges nothing** — it stamps a date and clears one
contact address, and the thirty-day hard delete that the code comments refer to
has never been built. Nothing anywhere deletes an account. A purge does exist on an
unmerged branch, arrives disarmed behind two independent safety catches, and is
**entirely server-side** — it touches not one line of phone code.

And on the phone side there is nothing at all to test. The call that closes an
account exists in the app's code but **has no caller** — there is no screen that
invokes it. There is no handling for "my account was deleted out from under me": no
state for it, no local wipe, no honest failure. So a journey test here would not be
testing a behaviour; it would be asserting the absence of one.

**What to do instead.** Note it as a gap in the product, not the test suite. When
the purge lands and the phone grows a way to close an account and a way to react to
having been closed, *that* feature owns its own seam test — which is the house rule
anyway. Until then there is nothing here.

*(Not to be confused with deleting a **person**, which is a different and
much healthier story: it genuinely purges the server, and both halves are built and
tested, including the phone re-running the purge at launch until it takes.)*

### Ranked

| | Journey | Value | Cost | Build? |
|---|---|---|---|---|
| **1** | Invite, accept, audit log | Highest — the real onboarding path | High (pays for the plumbing) | **Yes, first** |
| **2** | Licence changes what the phone may do | High — the money-never-blinds rule, and the worst hand-copied-string risk | Medium | **Yes** |
| **3** | Click named in console reads on phone | High — the only definitionally-cross-surface rule | Low | **Yes, when the console can name a Click** |
| **4** | Sponsorship withdrawn | Medium | Medium-high | Yes, state only |
| **5** | Account purged | — | — | **No. Nothing to test yet** |

That is **three to build now and a fourth when the console grows the screen it
needs** — not a dozen, and nothing like a hundred. I opened by saying a dozen
journey tests would be worth having. On the evidence, a dozen do not exist: only
four real seams are testable today and one of those turned out to be empty. The
discipline is to stop at what exists rather than fill a quota, and to let each new
feature bring its own seam test as it lands.

---

## 7. What this costs, and where the line is

Simulator tests are the slowest and most fragile thing this repository owns, and
the numbers are not close:

| Suite | Where it runs | Tests | Wall clock |
|---|---|---|---|
| Console | A free Linux machine | 555 | **4.4 seconds** |
| Portal (real browser, real staging) | A free Linux machine | 3 live cases | **~35 seconds** |
| iOS | **Carl's own laptop** | 4,355 executed | **~4 min of tests, ~7 min of job** |
| Proposed journeys | **The same laptop** | 4 | **~20-30 minutes, estimated** |

Three cost facts do nearly all the work here, and the first is the one that
surprised me.

**One — there is no build machine.** The runner is labelled `chm-mac-mini`, and
there is no Mac mini. The label is historical; the process runs on Carl's own
MacBook, eight cores, the same machine he works on. So every minute a journey test
spends is taken directly from either his own build or another change's gate. There
is no elasticity and no cloud escape hatch — remote agents run Linux and cannot
boot an iOS simulator at all.

**Two — the suite is already serial because the machine could not take the load.**
Parallel simulator clones destabilised it badly enough that a *different random
subset* of tests failed each run while all of them passed in isolation. That
parallelism was given up deliberately, in exchange for reliability, and cannot be
taken back. Simulator-driven journey tests are strictly more demanding than the
unit tests that broke it.

**Three — it is already flaky under contention, and the flakiness is timing-based.**
There is an open issue, unresolved since July, describing async unit tests failing
the gate on changes that touch no app code at all, correlated with machine load
rather than with any regression. Two more open issues sit beside it in the same
family. Journey tests are the most wall-clock-sensitive kind of test there is;
adding them to a machine with a known timing-flake problem is adding fuel, and the
spec should say so plainly rather than hope.

The queueing is worse than the running. One recent change waited **ten minutes**
for the runner and then finished in nine seconds because no phone code had
changed. Another waited **over two hours** before its job even started. Adding
work to that queue is the real cost, not the four minutes of test execution.

**Where the line is.**

- **A dozen is the ceiling, four is the target.** Below about a dozen, each test
  is individually memorable — when one goes red, somebody knows what it means. Past
  that, they become a wall, and a wall gets waved through. This suite has already
  learned that lesson in a different form: a workflow comment in the tree
  explicitly refuses to let an unrelated upload failure report as a test verdict,
  on the grounds that it *"teaches readers to wave a red check away."* A hundred
  journey tests would teach exactly that.
- **One test per invariant, never per screen.** If two journeys would prove the
  same rule by different routes, build one.
- **A journey test earns its place only if neither existing suite could prove the
  thing.** That is the whole entry criterion, and it should be applied ruthlessly.
  If the answer is "the console suite could check this with a fixture", the console
  suite should check it with a fixture.
- **They run serially, after everything else.** They must never be the reason a
  fast check is slow to report.

---

## 8. What should never be a simulator test

Stated as rules, because the pressure to add "just one more" is what kills suites
like this.

1. **Anything about how a console screen looks.** Row heights, column order, text
   wrapping, whether a control is present, whether a scrollbar appears, whether the
   money reads correctly. All of it belongs in the fast console suite, all of it is
   already better tested there, and a simulator adds nothing but minutes.
2. **Anything a database test can assert.** If the question is "does this function
   refuse this caller", it is a database test. Journey tests must never become a
   slow way to check permissions.
3. **Anything needing a camera, a real face, or hardware-attested keys.** A
   simulator has no camera and no hardware secure element. Recognition quality,
   match scores, blur appearance, capture pipeline behaviour — these are
   device-only and always will be. **Automating them on a simulator would produce
   confident, wrong answers**, which is worse than leaving them Pending. This is
   already written down as the device-truth boundary and this proposal does not
   move it.
4. **Anything visual.** Does the blur look natural, does the animation feel right,
   does the iris breathe. The existing rig marks these as eye judgements and never
   auto-passes them. Keep that.
5. **Copy correctness.** Whether a sentence tells a parent the truth is a reading
   task. A test can assert a sentence is *present*; it cannot assert it is
   *honest*.
6. **Anything already covered.** Restated because it is the rule that will actually
   be broken.

---

## 9. Where they run, and what happens when one fails at 2am

### Not on every pull request

Every check in this repository today runs on pull requests and pushes to the main
branches. **There is no scheduled or nightly job anywhere, and no manually
triggered one either.** So "nightly" is not a thing that currently exists; choosing
it means building it.

My recommendation:

- **On demand, from the start.** Build them as something a person or an agent runs
  deliberately — before promoting a wave, and when the invitation, licence or Click
  naming code has been touched. This is also how the A-B rig already works, so it
  fits the grain of the tooling.
- **Then nightly, once they have been green for a fortnight without being fixed.**
  A nightly job for a test nobody trusts yet just produces a red badge people learn
  to ignore.
- **Never as a required check on every pull request.** They are too slow, they
  depend on shared staging, and a required check that skips on a seat shortage
  would block merges for reasons that have nothing to do with the change.

### When one fails at 2am

The honest answer is: **nothing should happen at 2am, because nothing should be
running at 2am that anybody is expected to respond to.** That is a feature.

Concretely, a journey failure must be handled by three rules:

1. **It is never a merge blocker.** A red journey test is information for a person,
   not a gate. If it were a gate, the first shared-staging hiccup would strand
   every merge at 2am with nobody able to clear it — and, because the staging gate
   is enforced against admins too, not even Carl could wave it through.
2. **It must distinguish "broke" from "could not run".** The console harness
   already has exactly this three-way verdict, and journey tests must inherit it
   unchanged. A journey that could not get a spare seat has told us nothing; it must
   not read as either a pass or a failure.
3. **It reports where the wave board already reports.** These tests are the
   automated form of items that already live on the board as Pending human recipes.
   A journey test flipping one of those from Pending to Pass, with a build number
   against it, is the same record-keeping already in use — no new dashboard, no new
   place to look.

### Two hazards worth naming rather than burying

**The gate on the staging branch is hard, and admins cannot override it.** A
required check blocks the merge for everybody, founder included. So a journey test
must never, under any circumstances, be added as a required check. If it were, a
shared-staging seat shortage at 2am would block every merge until somebody woke up
and minted a seat — and the house rule is that a flaky test gets one re-run, not an
override, which means there would be no legitimate way out.

**The machine is somebody's desk.** A journey test that starts while Carl is
building will be slow, and may be flaky, for reasons that have nothing to do with
the product. There is a recorded incident of exactly this: eight unrelated tests
"crashed" and the same commit passed cleanly once the machine was quiet. The
mitigation is scheduling discipline, not more retries — never run journeys
concurrently with the phone suite or a TestFlight deploy, and never on a machine
somebody is actively using.

---

## 10. What would have to be true before this is worth starting

Five things, in order. The first two are cheap; the third is the real gate.

1. **Two staging test accounts that belong to the same Organisation** — one as
   administrator, one as parent. The accounts and the flagging mechanism already
   exist; they need to be joined to a shared Organisation and left alone.
2. **Seats in the staging test Organisation, and a way to reset between runs.**
   The reset function exists and is used by the console harness, but it deliberately
   does **not** mint seats — and that is precisely why the existing licence case has
   never run once. Somebody has to provision seats on the staging test Organisation
   and keep them provisioned. **This is a prerequisite, not a detail:** journey J2
   would skip on day one for exactly the same reason the console's licence case
   skips today. Fixing it also fixes an existing test, which makes it the cheapest
   useful thing on this list and arguably worth doing whether or not any journey
   test is ever built.
3. **A decision about the driver.** This is the gate. The phone rig has *no
   compiled driver* — it is executed by an agent following a runbook. That is fine
   for a deliberate on-demand run and impossible for anything unattended. Either we
   accept that journey tests are agent-driven for now (cheap, works today, cannot be
   scheduled), or somebody writes a real driver (more expensive, unlocks nightly).
   **My recommendation is to accept agent-driven first, build J1 that way, and only
   write a driver if J1 proves its worth.** Writing a driver for a test nobody has
   run yet is the classic way to spend a fortnight on nothing.
4. **The missing decision record for the test sign-in door.** Both the phone rig
   and the app source cite an architecture decision record that does not exist. The
   mechanism this proposal depends on most heavily is the one with no written
   decision behind it. Whoever builds J1 writes it.
5. **For J3 only: a console that can name a Click.** It cannot today. The storage
   is written and unmerged; the console half has not been built.

---

## 11. Reference

Identifiers, paths and exact figures, kept out of the prose above. All read from
the tree on **2026-08-19**: code from `origin/staging` at `bf6afa25`, documents
from `origin/main` at `b60d348a`.

### Test suites and their measured cost

| Suite | Path | Runner | Count | Measured |
|---|---|---|---|---|
| Console | `tests/console/*.test.mjs` | `node --test`, `ubuntu-latest`, 5-min ceiling | 555 pass / 0 fail | **4.35 s** (run 2026-08-19) |
| Portal harness smoke | `tests/portal/harness/*.test.mjs` | `node --test` | 12 pass | 0.04 s |
| Portal live cases | `tests/portal/cases/` | `playwright-core`, `ubuntu-latest`, 20-min ceiling | 3 cases (2 pass, 1 perpetually skipped) | **32-41 s** job wall time |
| iOS | `ios/MyClickTests/` | `xcodebuild test`, self-hosted macOS | **4,367** `func test…` declared, in 344 test classes | **243 s** of tests; 5-7 min for the build+test step |

**Test count, reconciled.** `grep -rE "func test[A-Z_]" ios/` gives 4,545 across
the whole tree, of which only `ios/MyClickTests` (4,367) is in the scheme CI runs;
the remainder are package and bench tests CI never touches. The default test plan
`ios/MyClick.xctestplan` skips 11 hardware-dependent cases (issue #148), and the
actual CI log for the org-console promotion reads `Executed 4355 tests, with 2
tests skipped and 0 failures … in 243.222 seconds`. **The brief's "roughly 4,361"
is correct.** Note that `docs/engineering/test-baseline.json` records `executed:
3127` at commit `c6788e5a` — that is roughly four weeks stale and understates the
suite by about 1,230 tests; do not quote it as current.

**Measured build+test step durations** (GitHub Actions API, 2026-08-14 to
2026-08-18): 2m16s, 5m04s, 5m11s, 5m54s, 6m19s, 6m50s, 7m24s, and one
contention outlier of **14m28s**. Queueing is the larger cost: run `31878556521`
queued **10m44s** then completed in 9 seconds; run `32037634539` waited **2h10m**
before starting. Non-phone changes short-circuit in 20-45 seconds via the
change detector.

### Workflows

`.github/workflows/` holds nine files: `console-tests.yml`, `help-contracts.yml`,
`help-projection-sync.yml`, `ios-ci.yml`, `ios-deploy.yml`,
`migration-function-diff.yml`, `migration-hygiene.yml`, `portal-e2e.yml`,
`supabase-sql-tests.yml`. **None carries a `schedule:` or `workflow_dispatch:`
trigger.** Only two jobs use the self-hosted macOS runner: `ios-ci.yml`'s
`build-test` and `ios-deploy.yml`'s `deploy`.

A trap any new workflow must avoid: a required check that is `paths:`-filtered
never fires on an unrelated change, so it sits "Expected" forever and blocks the
merge permanently. That was **#419**, which stranded **#391** and **PR #418**. The
established fix is an unfiltered trigger plus in-job change detection, which both
`ios-ci.yml` and `supabase-sql-tests.yml` now use.

- `ios-ci.yml` — check name `Build & test (iOS simulator)`, **required by branch
  protection on `staging` with `enforce_admins: true`** (set 2026-06-11; `main` is
  deliberately unprotected). `runs-on: [self-hosted, macOS]`, `timeout-minutes: 30`,
  concurrency group per-ref only — two branches still contend for the one runner.
  Destination `platform=iOS Simulator,name=iPhone 17`; scheme default test plan;
  no caching anywhere in the repo. **`-parallel-testing-enabled NO`** — under
  parallel simulator clones the runner destabilises mid-suite, synthetic-frame
  decode starves with `CGImage [-62]`, and a *different* subset of
  `EnrolmentModelTests` flakes each run while all pass in isolation. That was
  **#280**, now closed by adopting serial execution.
- **The runner is not a Mac mini.** The label `chm-mac-mini` is historical. The
  `Runner.Listener` process runs on Carl's MacBook from
  `/Users/chm/github-runner/myclick/bin/` — verified 2026-07-20, after a proposal
  to "offload builds to the CI Mac" was corrected, because that would have added
  load to the same eight cores rather than splitting it. The same machine also runs
  `ios-deploy.yml`'s TestFlight job (recent runs: 14m44s to 57m31s), during which
  CI queues. Two workflow files say so in their own comments — `chm-mac-mini is not
  a spare machine — it is a working desktop that also hosts the runner`.
- `portal-e2e.yml` — `ubuntu-latest`, `timeout-minutes: 20`. Smoke always; live
  cases only when `PORTAL_SUPABASE_URL`, `PORTAL_SUPABASE_SERVICE_ROLE_KEY` and
  `PORTAL_ADMIN_EMAIL` are present (Carl allowed Actions to hold a staging secret
  on 2026-08-13). Exit codes are `0` pass, `1` fail, `2` *"nothing failed but a
  live case never ran"* — defined in `tests/portal/harness/outcome.mjs` as
  `EXIT_PASS` / `EXIT_FAIL` / `EXIT_SKIPPED`; exit 2 surfaces as a warning
  annotation plus a job summary, deliberately not red and deliberately not silent.
  A case skips by throwing a message containing a `SKIP_<REASON>` marker
  (`SKIP_NO_SEATS`, `SKIP_HELD_ELSEWHERE`). Absent secrets exits **0**, not 2, on
  purpose — overloading 2 would make the everyday run permanently amber.
  **Two stale claims to be aware of:** `tests/portal/README.md` §5 and the header
  of `harness/outcome.mjs` both assert that the live path never runs in CI. That
  has been false since at least 2026-08-15 — the secrets are set and the live half
  runs on every pull request against real staging. Anyone reading either file will
  form the wrong picture of what CI covers.
- **`licence-allocate-return` has never run.** Every CI run skips it with
  `SKIP_NO_SEATS` because the staging test Organisation owns zero streaming seats;
  `reset_test_organisation` deliberately does not mint seats, so an operator must
  do it via `sync_organisation_subscription`. Exit 2 is the current steady state on
  staging. A second skip condition, `SKIP_HELD_ELSEWHERE`, fires when the test
  account already holds a seat in any other Organisation, because `assign_licence`
  refuses a second seat regardless of payer and the reset only clears the test org.

### The known flakiness, cited honestly

| Issue | State | What it says |
|---|---|---|
| **#659** | **Open** since 2026-07-07 | *"Flaky async unit tests intermittently fail the CI gate under runner contention."* Async/timing tests fail on changes touching no app or test code at all; one such run took 21m52s against the usual few minutes. Diagnosis: *"the failures correlate with runner load/contention, not a real regression"*, arising from *"async/timing assumptions … sensitive to wall-clock scheduling on a loaded machine"*. Its own suggested mitigation is *"avoid overlapping deploy + CI jobs on the single self-hosted runner"*. Named offenders: two `StreamViewModelCacheTests` cases and one `ViewfinderModelTests` retry-budget case. |
| **#894** | Open | The same `ViewfinderModelTests` retry-budget case, isolated. Mechanism named exactly: a 60 ms drain window plus five 20 ms injected backoffs, *"not honoured"* on a loaded machine. Cites a recorded load average of 992 with 800+ simulator processes. |
| **#825** | Open | Something crashes the test host mid-run and kills an unrelated test. Its framing is the argument this document borrows: a test that reddens intermittently and points at the wrong file *"is exactly how a hard gate turns into a gate people learn to re-run until it goes green."* |
| **#280** | Closed | The parallel-simulator decode starvation that bought the current serial execution. |

Separately, a recorded contention incident on 2026-07-25: eight unrelated tests
reported as crashed with signal kill/term, `Build & test` taking 22-31 minutes
instead of 7-8, load average 330 on eight cores. The **same commit** passed in
7m49s once load fell. Contention, not code.

### The test doors

- **Console.** `tests/portal/harness/auth.mjs` → `signInViaTestDoor()`.
  `tests/portal/harness/db.mjs` → `mintTokenHash()` posts
  `{ type: "magiclink", email }` to `/auth/v1/admin/generate_link` with the
  service-role key and returns `hashed_token`. The browser exchanges it through
  `globalThis.__MYCLICK_PORTAL_TEST__.injectSession(hash)`, hung off the marker
  `web/console/env.js` creates when `__MYCLICK_PORTAL_E2E__` is set.
  `signInViaVirtualAuthenticator()` exists and **throws** unless
  `PORTAL_WEBAUTHN=1`, because the relying party is locked to `myclick.camera` with
  expected origin `https://myclick.camera`, which a virtual authenticator on
  `127.0.0.1` cannot satisfy. Note the door is **not** gated by environment —
  `env.js` ships to production — but it is inert unless `__MYCLICK_PORTAL_E2E__` is
  set before it executes (in practice, only via browser automation), and useless
  without a `hashed_token` that only the service-role key can mint.
  `harness/env.test.mjs` pins `env.js` at eight code lines or fewer and asserts its
  load order, so the hook cannot quietly grow.
- **The destructive side is hard-gated in the database, not the client.** Migration
  `0126` adds `organisation.is_test_rig`; `mark_test_organisation` and
  `reset_test_organisation` are `service_role`-execute only and raise rather than
  proceed on anything not flagged. Migration `0100` adds `account.is_test_rig` and
  backfills exactly two rig accounts by email, guarding
  `reset_test_account_world`. **Two rigs, two reset functions, two account
  families, never yet joined in one run.**
- **The phone's own auth**, for completeness: passkey first
  (`PasskeyService.signInWithPasskey` → `passkey-login-begin` → OS Face ID →
  `passkey-login-finish` returns a `token_hash` → `verifyOTP`), with an emailed
  magic link as the recovery rail. No passwords, no social sign-in, no anonymous
  auth; every RPC's principal is `auth.uid()` and `ApiClient` never passes an
  account id. The test door short-circuits only the ceremony, never the session.
- **Phone.** `scripts/ab-rig/mint-session.mjs` posts the **identical**
  `generate_link` request and prints the bare hash. `ios/MyClick/Debug/ABRig/ABTestConfig.swift`
  parses `-ABTestAccount <A|B>` and `-ABTestTokenHash <hash>` (plus `-ABRole`,
  `-ABBuildWorld`, `-ABClickName`, `-ABPersonName`, `-ABPeerEmail`,
  `-ABImportFixture`, `-ABRekey`). `ios/MyClick/Backend/AuthService.swift` →
  `signInWithTokenHash()` calls `verifyOTP(tokenHash:type:.email)`. Invoked from
  `ios/MyClick/MyClickApp.swift:744` inside `#if DEBUG`, **before** the launch
  gate reads the session.
  None of the `-AB…` flag names end in `Rig`/`Repro`/`Probe`, deliberately —
  `MyClickApp.debugRigActive` suffix-scans every launch-argument **value** as well
  as flag names and would suppress the real sign-in gate this rig depends on.

### The A-B rig

- `scripts/ab-rig/` — `boot-two-sims.sh` (creates/boots `ab-rig-A` and `ab-rig-B`,
  default `iPhone 17 Pro`, writes UDIDs to a gitignored `.sims.env`), `install.sh`,
  `mint-session.mjs`, `reset-world.mjs` (calls `reset_test_account_world`, which
  refuses any account not flagged `is_test_rig` by migration 0100),
  `stage-files.sh` (`push-roster`, `relay-handoff`, `push-fixture` via
  `xcrun simctl get_app_container`; the cross-simulator channel is A writing
  `Documents/ab-rig/handoff/invite.json` and the script copying it into B),
  `validate-sequence.mjs`, `build-report.mjs`.
- `ios/testbench/ab-rig/` — `RUNBOOK.md`, `FIXTURES.md`,
  `sequences/{SCHEMA.md,recognition.json,lighttable.json,rekey.json}`. Locked
  enums: `flow` ∈ {`recognition`, `lighttable`, `rekey`}, `actor` ∈ {`A`, `B`,
  `none`}, `check` ∈ {`tree`, `eye`}. A journey sequence would need a new flow
  value and a `console` actor.
- `RUNBOOK.md`: *"There is no compiled driver. This document is the executable
  spec."*
- **`docs/adr/0053-sim-gated-ab-test-auth-and-on-device-world-build.md` does not
  exist** on `main` or `staging` — `docs/adr/` jumps 0052 → 0054 — yet it is cited
  by `RUNBOOK.md` and by `ios/MyClick/MyClickApp.swift:736`.

### The invitation rig

`ios/MyClick/Dev/OrganisationInviteRig.swift`, 84 lines, entirely `#if DEBUG`,
mounted from `ios/MyClick/MyClickApp.swift:1071`. On `origin/staging`; **not on
`origin/main`**. Gate `-OrganisationInviteRig`; states `-OrgInviteWrongAccount`,
`-OrgInviteAccepted`, `-OrgInviteUnavailable`, default ready. **`-OrgInviteReady`
appears only in the header comment and is read by no code.** Backend is
`StubOrganisationInviteApi` — `peekOrganisationInvitation` returns `nil`,
`acceptOrganisationInvitation` returns a fresh `UUID()` and never fails.
`isSignedIn` is hardcoded `{ true }`. Organisation name hardcoded
`"Bellwood Preparatory School"`, role hardcoded `"member"`. The `.loading`,
`.needsSignIn` and `.failed` phases are unreachable. Nothing outside three Swift
files references any of its flags — no script, no workflow, no test.

### The five flows, traced

**J1 — invite and join.** Console `web/console/main.js` (`open-invite-modal`) →
`actions.js` → `api.js` → RPC **`invite_organisation_members_by_email`** (there is
no `create_invitation`; `create_organisation_invitation` still exists but *raises*,
because unaddressed cohort links were retired by A22). Delivery: `email_state` on
`organisation_invitation`, drained by pg_cron →
`private.dispatch_organisation_invitation_emails_from_cron` →
`claim_organisation_invitation_emails` → edge function
`send-organisation-invitations` → Resend, from `support@myclick.camera`. Link is
`https://myclick.camera/org-invite?invite=<uuid>`, served by `web/org-invite/`,
which peeks anonymously via `peek_organisation_invitation` and offers both
`myclick://` and `myclickdev://`. Phone: `MyClickApp.onOpenURL` and
`onContinueUserActivity` → `OrganisationInviteLinks.context(from:)` →
`PendingOrganisationInviteStore` (durable, one-shot handover) →
`OrganisationInviteView` / `OrganisationInviteViewModel` →
`ApiClient.acceptOrganisationInvitation`. Audit: `accept_organisation_invitation`
calls `_audit_append(… 'organisation.member_joined' … p_audience => 'organisation')`
into the single `public.audit_log`; read back by `list_organisation_audit_log`
(admin-scoped; non-admins get an empty result, not an error) and labelled
"Joined the Organisation" in `views.js`.

On the audit log's recent history: A41 (2026-08-15) collapsed two logs into one and
left `_organisation_audit_append` as a **raising stub** so an already-migrated
database fails with a sentence. `audience` is load-bearing — filtering on
`organisation_id` alone would double every historical row. Migration `0133` ended
the ship-forward-only posture by promoting the pre-A24 rows (21 on staging) and
repaired the last gap, where an Organisation could see joins that had already
happened and none after; that repair is pinned by
`supabase/tests/_member_joined_reaches_the_school.test.sql`.

**J2 — licence and the upload gate.** Table `public.licence`, columns `product`
(`photographer` | `streaming`), `assignee_id`, `held_for_invitation_id`. Console
RPC **`set_organisation_member_licence`**. The Apple / bring-your-own mark is
**not a server value** — it is a console-only pseudo-rung (`LICENCE_FLOOR_PRODUCT
= "own"`), deliberately off the ladder, and on the wire it is `p_product => null`.
Its own comment: reading a member's App Store account *"would leak their private
purchasing to their Organisation, and this console cannot and must not see it."*

**The phone holds no licence state.** No RPC it calls returns one; `list_my_clicks`
has no licence column; there are no realtime channels anywhere in the app; the
foreground sync fetches Click membership facts only, and short-circuits on an
unchanged revision that a licence change would not move. The gate is
`_licence_applies_to_click`, evaluated live inside `authorize_stream_upload` (and
again in `publish_stream_blob` as a backstop), raising with `errcode 42501` and the
token `licence_lapsed`. The phone reads that token out of the **message text** —
`SupabaseStreamRelayApiClient.uploadSlotForbiddenError` does
`text.contains("licence_lapsed")` — because the structured DETAIL field arrives
empty through the client library. Copy lives in
`LightTablePublishModel.failurePresentation`. `fix/upload-gate-licence-lapsed` is
**merged into staging**.

**J3 — the Click-name precedence rule.** Phone side, `ClickNameCache.resolveNames`
resolves in this order: family fixed string → **server-visible name** → decrypt the
sealed ciphertext → legacy plaintext backfill (re-seal, then `update_click`) → last
resolved name → nothing (fail-closed). A set-but-blank readable name falls through
to the sealed name rather than blanking the Click. `ClickRenameModel` gained only a
comment: the phone sends the sealed half only, so renaming a *published* Click from
a phone is a silent on-screen no-op — reachable only once the console can publish a
name, and explicitly left open for the portal feature to answer.

**J4 — lapse.** A trial ending fires nothing: `_signup_trial_window` returns
`interval '30 days'` evaluated at read time against `licence.created_at`, and there
is deliberately no expiry column (*"two copies of one date is how they come to
disagree"*), so the boundary is crossed silently. A sponsorship withdrawal *does*
fire: six callers reach `_release_sponsored_receive`, which restores the
pre-sponsorship snapshot rather than hard-coding "lapsed", and enqueues an
`account_notice_delivery` row of kind `sponsorship-withdrawn` only when no seat
survives in **any** Organisation. Drained by pg_cron → `send-account-notices` →
Resend. The notice table never stores an address; it is resolved at claim time.

**"Money stops sending, never seeing"** is enforced by an absence and pinned by a
test. `publish_stream_blob`: *"can_capture is left exactly as it was, so the DEVICE
keeps recognising and keeps obscuring… Gating eligibility instead would blur a
parent's own children because of an unpaid invoice, which is not a thing this
product will ever do."* The assertion in
`supabase/tests/0112_upload_gate_licence_lapsed.test.sql` checks
`membership.can_capture` is untouched, and names the failure it guards against:
*"a lapsed invoice silently switching off a parent's recognition roster, which is
what took recognition 100% dark in the beta."*

**J5 — account purge.** `close_account` stamps `account.closed_at` and clears the
Organisation contact address. That is all. Its own header: *"The 30-day hard delete
this comment refers to HAS NEVER BEEN BUILT… no function or job anywhere in the
repo deletes an account row."* `feat/account-purge-after-close` is three commits
ahead of staging, adds migration `0135` plus `purge_closed_accounts`,
`arm_account_purge`, `disarm_account_purge` and a 555-line test — and touches
**zero** files under `ios/` or `web/`. It ships disarmed behind two independent
catches (an explicit execute flag *and* an armed control that expires after an hour
and needs a confirmation phrase). On the phone, `ApiClient.closeAccount()` has **no
call site anywhere**, and there is no handling for a purged account.

Not to be confused with **person** deletion (ADR-0023, migration 0056), which is
built, shipped and tested on both sides — `delete_person` purges nine tables in
FK-safe order, and the phone tombstones locally *before* calling the server and
re-runs the idempotent purge at launch and on foreground.

### The board items this would complete

From `docs/engineering/integration-wave-board.json`, the `staging` lane, label
**A** (`feat/org-portal`) — **46 tests, 37 Pending, 9 Pass**.

| Id | Status | What it asks |
|---|---|---|
| A-T50 | Pending | A join accepted today appears once in the Organisation's audit log, historical joins still once each |
| A-T51 | Pending | Every audit line is in English — no raw identifiers showing through |
| A-T12 | Pending | A lapsed account still recognises its own people and still blurs strangers |
| A-T13 | Pending | A paid seat turns sending back on with no reinstall and no sign-out |
| A-T11 | Pending | The console and the withdrawal notice stop telling parents something untrue |
| A-T33 | Pending | Phone regression after migration 0132 — **needs a camera; not a simulator candidate** |

Note that A-T50 also exists in the July Light Table wave as an unrelated,
superseded item about a play glyph. The identifiers are per-wave and collide.

### The Click-name precedence rule

Branch `feat/click-server-visible-name`, commit `e38261ae`, **one commit ahead of
`origin/staging` and unmerged**. Adds `supabase/migrations/0134_click_server_visible_name.sql`
and its test, touching `create_click.sql`, `list_my_clicks.sql`, `update_click.sql`
and, on the phone, `ios/MyClick/Clicks/ClickNameCache.swift` and
`ClickRenameModel.swift`.

The rule, from ADR-0063 §3.6: *"a readable name, where one exists, is the name"* —
precedence, not synchronisation, because a console holds no group key and can only
ever write the readable half. `name_server_visible` is `NULL` for every existing
Click and there is **no backfill**, because the only server-side plaintext that
would serve as one is the retired `click.name` column, which for pre-migration-0023
Clicks still holds real names typed under the promise that the server could not
read them. Nothing that reads the new field may fall back to that column.
`create_click`'s sealed-name guard is deliberately **not** relaxed.

### Documents this relates to

- `docs/adr/0063-managing-clicks-from-the-organisation-console.md` — Decision 1
  accepted 2026-08-18; §3.5 forward-only, §3.6 the precedence rule.
- `docs/organisation-portal-slice-1-design.md` §5 — *"this is the seam that must
  not feel like two separate onboardings"*; §7 — passkey relying party locked to
  `myclick.camera`.
- `docs/test-scripts/2026-07-18-two-phone-cloud-test-plan.md` — the manual
  two-phone plan, including its own honest *"what two phones cannot test"* section.
- `docs/engineering/org-a19-portal-e2e-note.md` — what the portal harness landed
  with, and its empirical leftovers.
- `docs/superpowers/specs/2026-07-24-ab-two-sim-testing-rig-design.md` and
  `docs/superpowers/plans/2026-07-24-ab-two-sim-testing-rig.md` — the A-B rig's
  design and plan.
