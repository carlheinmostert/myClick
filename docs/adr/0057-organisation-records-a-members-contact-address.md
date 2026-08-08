# ADR 0057 — An Organisation records the contact address it has on file for one of its members

*Status: **Accepted** (2026-08-08). Records the first time a **natural person's contact address** is
stored in the myClick application schema. `organisation_membership` gains `contact_email`, its
provenance, the date it was obtained, and the date the member objected to it being held. The
Organisation console's People screen has shown raw account UUIDs since it shipped — an administrator
looking at their own staff list reads `9727cd4c-15eb-47a4-b501-77b12e220a8a` — because
`organisation_membership` had no name column and `list_organisation_members` returned five fields
with no join to anything. **This is not a privacy boundary being crossed for the first time.** The
product already performs this exact read elsewhere: `get_click_member_verified_emails` resolves
`auth.users.email` and hands it to a school Click's admin under [ADR-0046](0046-school-admin-verified-email-exception.md).
What is new is that the value is **written down**. Three things are decided. **It is a SNAPSHOT, not
a lookup** (founder decision, 2026-08-06/08): the address is copied onto the membership row at a
named moment and deliberately does not follow a later change to the account, because a live read
would silently show an Organisation an address it was never given, whereas a stored value is a
historical fact about one relationship that carries a date, a provenance and an end. **There is no
consent ceremony** (founder decision): using an address for email and account purposes does not need
an in-app approval prompt — and the strength that gate would have provided lives instead in a
**member-side erasure right that binds**, `forget_my_organisation_email`, after which no
Organisation-side writer may record an address and only the member's own
`record_my_organisation_email` clears it. **Retention stops being "none"** and becomes the lifetime
of the membership: removal, account closure and the member's own objection each erase it in the same
transaction, because the 30-day hard delete that `close_account` promises **has never been built**.
Falsifies an unqualified sentence in [ADR-0046](0046-school-admin-verified-email-exception.md) §2.3 /
§3 / §5, [ADR-0056](0056-transactional-email-through-resend-a-named-sub-processor.md) §2.2 / §3 / §5
and `docs/legal/DPIA-note-818-admin-verified-emails.md` §9 / §12; those amendments ship with this
ADR. Reverses two of ADR-0046 §7's recorded rejections. Mechanism is migration `0112` plus four
canonical function files. Flagged for the DPIA.*

## Table of contents

1. [Context — the console shows UUIDs, and the reason is narrow](#1-context--the-console-shows-uuids-and-the-reason-is-narrow)
2. [Decision](#2-decision)
   - [2.1 A snapshot, never a lookup](#21-a-snapshot-never-a-lookup)
   - [2.2 Two provenances, and the distinction is load-bearing](#22-two-provenances-and-the-distinction-is-load-bearing)
   - [2.3 No consent ceremony — an erasure right that binds instead](#23-no-consent-ceremony--an-erasure-right-that-binds-instead)
   - [2.4 Where it is written, and where it is erased](#24-where-it-is-written-and-where-it-is-erased)
   - [2.5 The backfill, and why it was necessary rather than convenient](#25-the-backfill-and-why-it-was-necessary-rather-than-convenient)
   - [2.6 Write-once, on the table](#26-write-once-on-the-table)
3. [What is actually cracked — and what is not](#3-what-is-actually-cracked--and-what-is-not)
4. [The containment argument](#4-the-containment-argument)
5. [POPIA / GDPR note for the DPIA](#5-popia--gdpr-note-for-the-dpia)
6. [Consequences](#6-consequences)
7. [Alternatives considered](#7-alternatives-considered)
8. [Owed](#8-owed)
9. [Relates to](#9-relates-to)

## 1. Context — the console shows UUIDs, and the reason is narrow

The Organisation console at `myclick.camera/console` lists an Organisation's people. Every row that
is not the signed-in administrator's own reads as an account UUID. The shipped copy is honest about
it — "That is ugly and it is the truth; a made-up label would be worse" — and that instinct was
right, which is why this is a gap rather than a bug.

The cause is narrower than it looks. `organisation_membership` has no name column, encrypted or
otherwise, and `list_organisation_members` returns exactly five fields (`account_id`, `role`,
`state`, `joined_at`, `removed_at`) with no join to anything. It is not that the server *cannot*
read an address. It can, it does, and it already hands one to a human being: migration 0081's
`get_click_member_verified_emails` resolves `auth.users.email` for the admin of a school Click,
under a named exception ([ADR-0046](0046-school-admin-verified-email-exception.md)) with its own
sign-off artifacts.

**So the question was never "may the server read it". It was "may the app schema hold it".**

### Be precise, or be caught

The claim being falsified has to be stated exactly, because the loose version is wrong and a
reviewer finds the counter-example in ninety seconds.

`public.organisation.billing_email` has been `text not null` since migration 0104. There has been a
contact address in the application schema since the day Organisations shipped. What was true — and
what changes here — is the narrower and more important claim: **no natural person's contact address
was stored.** `billing_email` is a business address on a commercial record, which is exactly the
distinction [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md)
already leans on when it puts the Organisation outside the encryption boundary. This is a person's.

## 2. Decision

`public.organisation_membership` gains four columns:

| Column | Meaning |
|---|---|
| `contact_email` | The address this Organisation has on record for this member. Normalised, and only ever an address the auth layer had **confirmed**. |
| `contact_email_provenance` | `'snapshot'` or `'confirmed'` — how it got here. |
| `contact_email_recorded_at` | When the Organisation obtained it. **Not** `joined_at`. |
| `contact_email_forgotten_at` | The **member's** own objection. Set only by their own acts. |

Three CHECK constraints hold the shape: all three of value/provenance/date are present or all three
are absent; the value is lower-cased, trimmed and could plausibly be an address; and a value and a
standing objection are mutually exclusive.

### 2.1 A snapshot, never a lookup

The founder decision, in his own words: *"if they are allocated a licence on a given email, that is
pretty much it."*

A live resolution — a join to `auth.users` inside `list_organisation_members` — would have been one
line and no migration. It was rejected because it shows whatever the account holds **right now**. If
a member later changes their address, the Organisation's screen silently follows it, and the
Organisation is looking at an address it was never given, in a row it believes it has held all
along. A stored value is a historical fact about **one relationship**. It has a date, it has a
provenance, and it has an end.

**Drift is a future risk, not a present one, and this ADR will not overstate it.** A search across
`ios/**/*.swift`, `web/console/*.js`, `web/join/*` and `supabase/functions/**` for GoTrue's
`updateUser` / `UserAttributes` returns nothing: there is no email-change path in the shipped
client, so no address can drift today. The decision rests on the historical-fact framing, which
stands on its own without a hypothetical.

The read is therefore forbidden from touching `auth.users`, and that is asserted **structurally** —
`supabase/tests/0112_organisation_member_contact_email.test.sql` case N checks the shipped
`pg_get_functiondef` of `list_organisation_members` does not mention `auth.users`. The tempting
"fix" is a one-line join, and it would undo the whole decision quietly.

### 2.2 Two provenances, and the distinction is load-bearing

`'snapshot'` means the address the account held when the Organisation recorded it. It proves
**nothing** about the person's intent toward this Organisation, because joining an Organisation is
by **bearer code**: migration 0105's invitation names nobody, the admin mints a link, whoever holds
it joins, and the address never enters the transaction. A snapshot goes and fetches one after the
fact.

`'confirmed'` means the person proved control of the address by redeeming an invitation **addressed
to it** (requirements register §6.1). **Nothing writes this value yet.** It ships now so that
invite-by-email is one `case` expression rather than a second migration and a second column.

**Both are addresses the auth layer confirmed.** `_organisation_contact_email` refuses an
unconfirmed one at every write, applying ADR-0046 §2.2's verified-only rule to a *write* rather than
a read, so the two surfaces cannot come to disagree about which addresses are usable. The difference
between the two provenances is therefore **not** verified-versus-unverified; it is *who verified it
for whom*. The console says so in words on every row, and the copy must never blur it.

The provenance is **never a gate**. Nothing refuses an action because a provenance reads `'snapshot'`
— otherwise the members backfilled by 0112 become second-class for a reason nobody decided.

### 2.3 No consent ceremony — an erasure right that binds instead

Carl ruled out an in-app approval prompt (2026-08-06). That is right: using an address for email and
for account operations does not need a ceremony, and a modal asking permission to know something the
service already knows is theatre.

But the strength a consent gate would have provided has to come from somewhere, and it comes from
the other end:

- **`forget_my_organisation_email(organisation default null)`** — any member erases what an
  Organisation holds for them, in one Organisation or in all of them. It erases the value and stamps
  `contact_email_forgotten_at`. While that stamp stands, **no Organisation-side writer may record an
  address**: not `accept_organisation_invitation`, not `reinstate_organisation_member`, not a future
  one, because the mutual-exclusion CHECK means recording over a standing objection requires
  clearing it in the same statement.
- **`record_my_organisation_email(organisation default null)`** — the way back. It is the **only**
  function in the repo permitted to assign `contact_email_forgotten_at = null`, which makes the rule
  greppable: a reviewer searches for that assignment and finds exactly one caller, the member's own.

So the ceremony is not up front and blocking; it is available, self-service, and one-way against the
party that would otherwise decide alone. **That is the rectification and erasure hook** (POPIA s.24 /
GDPR Art 16–17, 21) that the read-only ADR-0046 design had no need of and therefore no equivalent to.

It is reachable in practice, not only in principle: the console signs in ordinary members, and the
control sits **outside** the admin region — otherwise the right would be unreachable by exactly the
people it exists for, since everything below that point on the screen is admin-only.

Without `record_my_organisation_email` the objection would be a one-way door with no handle: the
only other thing that clears it is an addressed invitation, and
`accept_organisation_invitation`'s active-member short-circuit means an existing member can never
reach that path. A design whose undo is unreachable while the copy implies otherwise is worse than
no undo at all.

### 2.4 Where it is written, and where it is erased

**Written** at exactly four moments, all of which resolve the value through the single helper
`public._organisation_contact_email` — the only reader of `auth.users` anywhere in the Organisation
surface, and one function to audit rather than a predicate copied four times that drifts on the
fifth:

| Function | What it records |
|---|---|
| `create_organisation` | The founder's own address. Their membership row is minted here and no other writer will ever fill it. |
| `accept_organisation_invitation` | The joiner's address, as a `'snapshot'`. This is where invite-by-email lands. |
| `reinstate_organisation_member` | Re-records after a removal erased it — **always `'snapshot'`, never `'confirmed'`**. |
| `record_my_organisation_email` | The member volunteering it, or withdrawing an earlier objection. |

**Erased** at three:

| Function | Why, and what it does with the objection stamp |
|---|---|
| `remove_organisation_member` | The relationship ends and the purpose for holding the address ends with it. Erased in the same statement, so there is no window and no sweep. It deliberately does **not** stamp the objection: that stamp is the member's, this is the Organisation's housekeeping, and reinstating stays open. |
| `close_account` | Immediately, across every Organisation, **and** it stamps the objection so nothing can read the address back out of the auth layer afterwards. |
| `forget_my_organisation_email` | The member's own act. |

`reinstate_organisation_member` downgrading a spent `'confirmed'` to `'snapshot'` is the deliberate
and tempting bug. That confirmation was proof about a redemption the removal spent; an admin
readmitting somebody unilaterally has proved nothing about an address. Downgrading is the truthful
move.

**The address never enters `audit_log`.** The audit rows say that an address was recorded or
forgotten and for whom; they never carry the value. `audit_log` is not erasable through any RPC, so
a copy there would outlive every erasure this ADR promises.

### 2.5 The backfill, and why it was necessary rather than convenient

Migration 0112 backfills the existing membership rows — seven of them on staging, across two
Organisations and five accounts, all seven satisfying every guard and none needing normalisation.

The requirements register §6.1 originally recorded that the existing members "get their address
recorded by being **re-invited at it**". **That is not implementable against the shipped function.**
`accept_organisation_invitation` resolves the caller's prior membership before every liveness guard
and returns at:

```sql
if v_prior_state = 'active' then
    return v_invitation.organisation_id;   -- already in: no-op, no redemption
end if;
```

An already-active member re-presenting a token — however the token is addressed — touches nothing.
That short-circuit is correct and deliberate (it is what makes the documented idempotent re-accept
true even on a spent single-use token) and it must not be quietly relaxed. So the backfill is not a
convenience that races a better mechanism; it is the **only** mechanism, and without it those
members stay UUIDs indefinitely.

Upgrading an existing active member's `'snapshot'` to `'confirmed'` on an addressed redemption is a
**named exception** to that documented no-op. It belongs to the invite-by-email ADR, not to this
one, and it is flagged in the function's own header rather than smuggled in.

The backfill is honest about what it is: those members joined by bearer code, so no address was ever
part of forming the relationship, and this goes and fetches one after the fact. `'snapshot'` is
precisely that claim, and the provenance column exists so nobody later mistakes these rows for
addresses somebody proved.

### 2.6 Write-once, on the table

A `BEFORE UPDATE` trigger, `organisation_membership_contact_email_ratchet`, enforces three rules, so
the next function somebody writes inherits them without having read this document:

1. **Erasure is never refused.** `close_account`, `remove_organisation_member` and
   `forget_my_organisation_email` all travel that branch and none may ever be blocked by a rule
   about writes.
2. **...but an erasure may not withdraw the member's objection.** Only a statement that *records* an
   address may clear the stamp.
3. **A `'confirmed'` address is never overwritten by a `'snapshot'`,** and **an existing value is
   never edited in place** — erase and record again, so every non-null value in the column has a
   single dated origin and `recorded_at` never describes a value that arrived from somewhere else.

The rule lives on the table rather than inside a function because the alternative is a convention,
and Carl's "a historical fact cannot drift" deserves an invariant.

## 3. What is actually cracked — and what is not

**Not cracked — the server can now see your address.** It always could. myClick runs the auth layer
and the address is the [ADR-0017](0017-passwordless-passkey-authentication.md) spine that
authenticates every session. Unchanged.

**Not cracked — an administrator can now see a member's address.** ADR-0046 already decided that,
for a school Click's admin, in 2026-07-16. What changes is *which* surface and *where the value
lives*, not whether one human sees another's address.

**Not cracked — "no contact PII in the app schema."** That sentence was already imprecise:
`organisation.billing_email` has been `text not null` since 0104.

**Cracked (1) — "no NATURAL PERSON's contact address is stored in the app schema; no column, no
table, no roster."** It is now, in one column on one table, and this is the first time. ADR-0046 §3,
ADR-0056 §3 and the DPIA note §9 all state it unqualified and are amended accordingly.

**Cracked (2) — "retention in the app database is zero, because there is no write."** Retention is
now the lifetime of the membership row, or until removal, closure or objection — whichever comes
first. §5 restates it.

**Cracked (3) — ADR-0046 §7 rejected "unique per-recipient invite links" and "in-app delivery of
invites to a contact" partly *because they would require storing contacts*.** That objection is
overtaken. The storage happens here, deliberately, with an erasure right attached. (The second
rejection was already half-reversed on 2026-07-29 by ADR-0056 making myClick a sender; this reverses
the storage half of both.)

**Not cracked — every name stays E2EE.** No plaintext name of any person is stored, sent or
resolvable. `organisation_membership` still has no name column and this ADR does not add one. The
console names a person by their **address**, which is a contact identifier, not a name.

**Not cracked — no member sees another member's address.** The roster read stays hard-gated to
admins of the Organisation, which is ADR-0046 §7's explicitly rejected "return a member's email to
any member — no purpose, no basis, enormous surface". A plain member gets zero rows.

## 4. The containment argument

ADR-0046's exception is scoped by a **category gate**: school Clicks only, peer and family refused,
and since every account admins its own family Click that refusal is load-bearing. The Organisation
surface has no analogue. `create_organisation` is granted to `authenticated` with no salesperson
check and no operator approval — "admin of an Organisation" is **self-service**.

That sounds worse than it is, and the reason is worth writing down rather than assuming.

**An Organisation only ever learns the addresses of accounts that chose to redeem its own
invitation.** Minting an Organisation buys you nobody's address. There is no directory read, no
lookup by address, no enumeration: `list_organisation_members` is keyed on one `organisation_id` and
gated on being an admin of it, and the only way a row appears in it is that a human held that
Organisation's invitation code and pressed Join. Deliberately, there is **no index** on
`contact_email` — an index is a "which Organisations hold this address?" surface, and nothing asks
that question.

The containment is therefore the invitation, not a category. That is a different shape of argument
from ADR-0046's and it is weaker in one specific way — an Organisation is easier to create than a
school Click is to be recognised as — and stronger in another: joining is an affirmative act by the
person whose address it is, whereas a school Click's members did not individually agree to the
admin's read.

## 5. POPIA / GDPR note for the DPIA

Flagged as a new line item. `docs/legal/DPIA-note-818-admin-verified-emails.md` §9 and §12 are
amended in the same change.

- **Personal data:** the account holder's email address, the Organisation it is held by, the date it
  was obtained, and how. No special-category data — no biometric, no photograph, no child's name,
  nothing E2EE.
- **Data subjects:** members of an Organisation. Today that is administrators and staff; when
  Organisations sponsor parents, parents.
- **Lawful basis:** legitimate interest (POPIA s.11(1)(f) / GDPR Art 6(1)(f)) in an Organisation
  being able to identify the people whose seats it pays for and to contact them about them;
  arguably also contractual necessity (Art 6(1)(b)) for the seat relationship itself. **No consent
  basis is claimed and none is needed** — which is precisely why the founder decision to skip a
  consent ceremony is defensible, and why the *objection* right in §2.3 is the thing that has to
  work.
- **Necessity and proportionality.** The DPIA note's existing balancing test argues that storing
  contacts is *more* intrusive than reading them, and that argument is not absorbed here, it is
  **answered**. Reading on demand is less intrusive **only where the read is enough**. It is not
  enough here: a live read would show an Organisation an address it was never given (§2.1), and it
  would make the record undatable, so there would be nothing to attach a retention period or an
  erasure to. What the stored design adds over the read-only one is exactly the machinery that
  makes those enforceable — a date, a provenance, three erasure triggers and a binding objection —
  none of which the read-only design had, or needed, or could offer.
- **Minimisation:** one address per membership. No phone, no postal address, no name, no index, no
  unique constraint, and no second copy anywhere — in particular not in `audit_log`, which is not
  erasable through any RPC.
- **Access control:** `list_organisation_members` is `SECURITY DEFINER`, revoked from `public` and
  `anon`, granted to `authenticated`, and gated inside the body on `is_organisation_admin` — which
  itself requires an **active** membership in an **active** Organisation. The table is deny-all RLS
  with zero policies. The `auth.users` resolver is `SECURITY INVOKER` with every client grant
  revoked, so a leaked grant would *fail* rather than let anyone enumerate an address by uuid.
- **Recipients:** the admins of that one Organisation. Not other members, not other Organisations,
  not any third party. There is no send path attached to this column, and
  `claim_account_notice_deliveries` deliberately does not read it — an outgoing notice still
  resolves the address from `auth.users` at claim time, so a queued email cannot outlive the erasure
  of the record that caused it.
- **Retention: the lifetime of the membership** — and shorter than that in three cases, each
  immediate and in the same transaction as the event: admin removal, account closure, and the
  member's own objection. It is **not** "none", and this ADR does not pretend otherwise.
  - The FK cascade `auth.users → public.account → organisation_membership` is correct (both
    `ON DELETE CASCADE`, migrations 0012 and 0104) — and **nothing ever triggers it.** Staging runs
    five `pg_cron` jobs and none purges accounts; no function or job in the repo deletes an account
    row. The 30-day hard delete `close_account`'s own comment refers to has never been built. That
    is why `close_account` erases this column **now** rather than relying on the window, and it is
    recorded as owed in §8.
- **International transfer:** none introduced. The value never leaves the database.
- **Transparency:** the console states, on the People screen and in the member's own address block,
  what is held, that it is a snapshot, where it came from, and that the member can have it forgotten
  and only they can put it back.
- **Data-subject rights:** access (it is on their own screen), rectification and erasure
  (`forget_my_organisation_email`, immediate and binding), objection (the same act, and it forecloses
  future recording). Erasure still cascades from the auth record as before, for whatever a future
  hard delete reaches.
- **Residual risk:** an administrator who has seen an address retains it out-of-band, and erasure is
  forward-only — it removes our copy, not theirs. Mitigated by scope, disclosure and the
  Organisation's own DPA; not by a technical control. Recorded, not solved.

## 6. Consequences

- **The console names people.** Four UUID sites move together — the People table, the Seats table,
  the assignee menu and the confirmation dialogs — because fixing only the first would leave "Remove
  9727cd4c-… from Greenfield?" on the same screen that shows an address, which reads as a bug and is
  the one place a wrong address removes the wrong person.
- **The account id stays reachable on every row** as a `title` attribute. The seat table and the
  audit trail speak in ids, and the shipped instruction to cross one against the other must stay
  executable.
- **An empty cell explains itself.** `list_organisation_members` returns `contact_email_status` —
  `on_record` / `none_recorded` / `forgotten_at_member_request` / `account_closed` — from the server
  rather than letting the browser infer it, because `escapeHtml(null)` renders `""` and a silently
  blank PII cell reads as a rendering fault.
- **Your own row can now disagree with the session bar.** The bar shows the live address from your
  session; the row shows the snapshot. If they differ, that disagreement **is** the design, and this
  row is the only place anybody can ever discover it happened.
- **Three documents were carrying a claim that is now false** and are amended in the same change.
  Per the house rule, the feature that triggers a brand-spirit or protocol change owns and
  implements that change.
- **Row semantics of the roster read are unchanged.** No closed-account filter, no state filter: a
  closed account still lists and a removed member still lists, because an admin must see who holds a
  seat in order to take it back, and reinstatement is only reachable from that row. Quietly starting
  to hide rows would be a visible behaviour change smuggled in with an email column.
- **`list_organisation_members` had to be dropped and recreated** to widen its return type, which
  resets the ACL to the PostgreSQL default — and Supabase's default privileges grant EXECUTE to
  `anon` on every new function in `public`. Migration 0018 did exactly this to `create_account` and
  it was executable by public and anon until 0032 repaired it. 0112 restates the posture in the same
  statement block **and asserts the outcome inline**, so a regression fails the deploy rather than
  only a test.

## 7. Alternatives considered

- **A live join to `auth.users` in `list_organisation_members`.** One line, no migration, no
  retention question. Rejected as the founder decision: it silently follows an address change the
  Organisation was never given, and it leaves nothing to date, retain or erase. It is also the
  change a future maintainer will reach for, which is why case N asserts against it structurally.
- **An in-app consent prompt before an Organisation may hold the address.** Rejected by Carl. Using
  an address for email and account operations does not need a ceremony, and a prompt asking
  permission for something with a legitimate-interest basis invites a "no" the product would then
  have to ignore or honour badly. The objection right in §2.3 carries the weight instead, and
  carries it better: it is exercisable at any time rather than once, at the moment somebody is
  trying to get on with something else.
- **Record the address by re-inviting the existing members at it.** The register's original plan.
  Rejected because it is **not implementable** against the shipped `accept_organisation_invitation`
  (§2.5) — the active-member short-circuit returns before the bind.
- **A name column instead of an address.** Rejected: every name in myClick is ciphertext the server
  cannot open, and adding a plaintext one to the Organisation surface would be a materially larger
  crack than an address for a smaller benefit. The address is also the thing an administrator
  actually matches against their own records.
- **Store a hash so the Organisation can match without seeing it.** Rejected for the reason ADR-0046
  §7 already gives: an address hash is trivially brute-forced by a party that holds candidate
  addresses, which the Organisation does by definition. It would let us make a claim we could not
  defend.
- **Erase on a schedule instead of on the event.** Rejected. A sweep is a thing that can fail to
  run, and this repo already has one 30-day sweep that never got built (§5). Erasing inside the
  transaction that ends the relationship has no window and nothing to monitor.
- **Set `contact_email_forgotten_at` on admin removal too.** Rejected. The stamp means "the data
  subject objected". An Organisation ejecting somebody is not that person objecting, and conflating
  the two would make reinstatement-then-re-record impossible for a reason nobody chose.

## 8. Owed

- **The disclosure notice.** ADR-0046 §2.4 makes member-facing disclosure mandatory and independent
  of any consent question, so the member should be **told** when an Organisation records their
  address. It is **not built in this change**, deliberately: it needs two allow-lists widened, not
  one — the guard inside `_enqueue_account_notice` **and**
  `account_notice_delivery_kind_check check (kind in ('sponsorship-withdrawn'))` at
  `supabase/migrations/0108_organisation_sponsored_receive.sql:110`. Widening only the function
  raises **23514 at insert time, inside the transaction recording the address**, so the record
  itself would fail. It also needs a `buildOrganisationAddressRecordedEmail` in
  `supabase/functions/_shared/email-core.mjs`, its switch case, its test case, and the kind in
  `email.ts`. The console states the position in copy on the screen itself in the meantime, and for
  the seven rows the 0112 backfill wrote — five of them the myClick team's own seed, two Greenfield
  — **disclosure is a manual founder act**, recorded here as such.
- **The 30-day account hard delete.** It has never existed (§5). Until it does, this column is the
  first account-holder contact PII whose *complete* erasure depends on a job that has never run.
  The three RPC erasures are what make erasure real today.
- **`create_account` is iOS-only.** A web-bootstrapped invitee still hits a raw foreign-key error.
  Out of scope here — nothing on this change mints a membership from the browser — but on the
  critical path for invite-by-email.
- **A CI workflow for `tests/console`.** There is none, so the console's escaping tests do not block
  a merge. Four lines of YAML; it changes what blocks a merge, so it is Carl's call.
- **All four cron dispatchers hard-code the staging project URL.** Unrelated to this ADR, cheap, and
  it will bite on production.

## 9. Relates to

- [ADR-0046](0046-school-admin-verified-email-exception.md) — the precedent and the document this
  most directly amends. Same shape of argument, applied to a write instead of a read; §7's
  rejections of per-recipient invite links and in-app delivery are reversed in their storage half.
- [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) — the
  Organisation as a commercial record outside the encryption boundary. The business-versus-person
  distinction in §1 is the one it already relies on.
- [ADR-0056](0056-transactional-email-through-resend-a-named-sub-processor.md) — §2.2/§3/§5's
  "the row still holds no address" is amended; the outbox itself still holds none and still resolves
  at claim time.
- [ADR-0050](0050-canonical-function-files-one-file-per-function.md) — why the function bodies live
  in `supabase/schema/functions/` and only the columns, constraints, trigger binding and backfill
  are in migration 0112.
- [ADR-0017](0017-passwordless-passkey-authentication.md) — the address spine this snapshots from.
- `docs/legal/DPIA-note-818-admin-verified-emails.md` §5/§9/§12 — amended.
- `docs/organisation-portal-requirements-register.md` §6.1 — invite-by-email, which this converges
  with rather than competes against. Both write the same column.
- Migration `supabase/migrations/0112_organisation_member_contact_email.sql` and test
  `supabase/tests/0112_organisation_member_contact_email.test.sql`.
