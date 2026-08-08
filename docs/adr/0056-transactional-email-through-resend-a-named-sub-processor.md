# ADR 0056 — myClick sends transactional email through Resend, a named sub-processor

*Status: **Accepted** (2026-07-29) — **Carl signed off; this ADR is the sign-off artifact.**
**Amended 2026-08-08 by [ADR-0057](0057-organisation-records-a-members-contact-address.md) — §2.2,
§3 and §5 no longer hold as written. "No contact PII is stored in the app schema... No column, no
table, no roster" and "Retention: none in the app schema" are stated below WITHOUT QUALIFICATION and
are now false: `organisation_membership.contact_email` stores a natural person's contact address.
Everything this ADR decides about RESEND and about the OUTBOX is unchanged and still exactly true —
`account_notice_delivery` still holds no address, the drain still resolves one at claim time and
still writes nothing back, and it deliberately does not read ADR-0057's column, so a queued notice
cannot outlive the erasure of the record that caused it. Note that §2.2 carries the claim in prose
OUTSIDE §3, so a search for the §3 sentence alone misses it. See the numbered Amendment section at
the end of this document.**
myClick has never sent an email. There is no SMTP configuration anywhere in the repo, and the
passkey flow deliberately generates a magic-link token and consumes its hash programmatically so
that nothing is ever delivered — `passkey-login-finish` says so in as many words. That posture ends
here. The owed-notice drain that [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md)
left unbuilt has to tell a parent that their Organisation withdrew funding for their Streaming
licence, and there is no in-app channel that reaches a parent who may have no device registered —
which is exactly why migration 0108 made the outbox account-keyed and the channel `email`. Delivering
that email means reading the parent's address from `auth.users` with the service role and handing it,
plus the Organisation's plaintext name and the event, to **Resend**. Resend therefore becomes a
**sub-processor** — the first third party ever to receive a myClick user's real-world identifier.
Three things are decided. **What is disclosed:** the recipient's email address, the Organisation's
plaintext name, and the fact of a sponsorship withdrawal. The Organisation name is already outside
the encryption boundary by ADR-0055, so the **address is the new disclosure**. **What is not
disclosed:** any person's name, ever — the notice names the Organisation and never a human. Staff and
parent names are E2EE (`display_name_ciphertext`, `first_name_ciphertext`, `surname_ciphertext`) and
the server cannot read any of them, and `organisation_membership` carries no name column at all; the
only human-legible identifier the server could put in that sentence is another account's **email
address**, which would mean disclosing an administrator's address to a parent to satisfy a copy
requirement. The founder decision of 2026-07-27, recorded in migration 0108's header and carried by
its `actor_account_id` column, said the notice must say *who did it*; **this ADR narrows that to the
Organisation** because the architecture makes the original unachievable without a second, larger
disclosure. **Account posture:** a **separate Resend account for myClick**, not a shared tenant on
homefit.studio's — separate company, separate cap table, separate sending reputation. The domain
`myclick.camera` is verified, region **eu-west-1**, with open tracking and click tracking **off** and
required to stay off. Unconfirmed and closed accounts are never emailed; the row is marked `failed`
with an explicit reason rather than skipped silently. Flagged for the DPIA, and the sub-processor
list must name Resend. Precedented by [ADR-0012](0012-in-app-assistant-third-party-llm-bounded-by-tiered-consent.md)
(a third party called server-side from a blind edge function, never a client SDK) and by
[ADR-0046](0046-school-admin-verified-email-exception.md) (a named, disclosed exception to the
contact-PII posture).*

## Table of contents

1. [Context — the notice has no channel](#1-context--the-notice-has-no-channel)
2. [Decision](#2-decision)
   - [2.1 Resend is a named sub-processor, called server-side only](#21-resend-is-a-named-sub-processor-called-server-side-only)
   - [2.2 What crosses the boundary — and what the row still refuses to hold](#22-what-crosses-the-boundary--and-what-the-row-still-refuses-to-hold)
   - [2.3 The notice names the Organisation, never a person](#23-the-notice-names-the-organisation-never-a-person)
   - [2.4 A separate Resend account, on myclick.camera, in eu-west-1](#24-a-separate-resend-account-on-myclickcamera-in-eu-west-1)
   - [2.5 Tracking is off, and staying off is part of the decision](#25-tracking-is-off-and-staying-off-is-part-of-the-decision)
   - [2.6 An unconfirmed or closed account is never emailed — and fails loud](#26-an-unconfirmed-or-closed-account-is-never-emailed--and-fails-loud)
3. [What is actually cracked — and what is not](#3-what-is-actually-cracked--and-what-is-not)
4. [The privacy trade-off, stated honestly](#4-the-privacy-trade-off-stated-honestly)
5. [POPIA / GDPR note for the DPIA](#5-popia--gdpr-note-for-the-dpia)
6. [Consequences](#6-consequences)
7. [Alternatives considered](#7-alternatives-considered)
8. [Relates to](#8-relates-to)
9. [Amendment, 2026-08-08 — the app schema now stores a contact address](#9-amendment-2026-08-08--the-app-schema-now-stores-a-contact-address)

## 1. Context — the notice has no channel

[ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) let an Organisation
sponsor a parent's Streaming licence, which made the reverse event real: an Organisation can withdraw
that funding, and the parent's ability to receive photographs changes without the parent doing
anything. The founder decision of 2026-07-27 was that this is **silent in-app** — no interactive
prompt, no modal ambush — but that the parent must still be **told**. Migration 0108 built the
durable half of that: `account_notice_delivery`, a faithful copy of the existing outbox idiom, with
one deliberate difference that is the whole reason this ADR exists.

> Both existing outboxes have `push_token_id NOT NULL`, so an account with no registered device gets
> **zero** owed rows. The parent whose sponsorship lapsed is exactly the person who may have no
> device — which is why the channel is email.

The migration then stopped, on purpose, and said why: `claim_*` / `mark_*` and the edge function
"are deliberately absent: they are the surface that must read `auth.users.email`, and that is a
posture decision outside slice 1's scope." **This ADR is that posture decision.**

The posture being decided against is not a small one. **myClick has never sent an email at all.**
There is no SMTP configuration anywhere in the repo and the Supabase config has no auth section. The
passkey flow does not merely avoid email — it goes out of its way to avoid it, calling
`auth.admin.generateLink({ type: 'magiclink' })` purely to obtain a token hash it consumes
programmatically, with `passkey-login-finish` carrying the comment "No email is ever sent". Every
notification myClick has ever delivered went through APNs as a **content-free, identity-free** poke
([ADR-0029](0029-live-photo-notifications-stream.md) / [ADR-0030](0030-notification-crypto-bridge-cached-group-key.md)),
where Apple is a blind relay that learns a device token and a wake-up and nothing else.

Email cannot be that. An email address **is** the identifier; there is no version of delivering one
where the provider does not learn who the recipient is. So the choice is not "how do we send this
blindly" — it is whether we send it at all, and to whom we concede the address. We send it, because
a parent discovering by absence that their photographs stopped arriving is worse than a parent being
told plainly by the party that caused it.

## 2. Decision

Transactional email is sent through **Resend**, called from a Supabase edge function with the service
role. Resend is recorded as a **sub-processor** of myClick and named as one wherever sub-processors
are listed.

### 2.1 Resend is a named sub-processor, called server-side only

The call is **server-side, from an edge function**. There is no Resend SDK in the iOS app, no client
library in `web/`, and no browser ever talks to Resend. This is the shape [ADR-0012](0012-in-app-assistant-third-party-llm-bounded-by-tiered-consent.md)
established for the in-app assistant's third-party model call and it is what keeps the "no
third-party SDKs, no analytics, no tracking" rule intact and honest: the rule has always been about
what ships **inside the product**, and a server-to-server API call from an enumerated function is a
different thing from an SDK embedded in a user's device. That distinction is load-bearing, so it is
written down rather than assumed.

The drain follows the existing outbox idiom of `send-approval-notifications` and
`send-stream-notifications` — claim a batch, attempt, mark `sent` or `failed`, back off — with the
one new step being the address resolution. That resolution is **service-role only**, matching
[ADR-0017](0017-passwordless-passkey-authentication.md)'s `get_account_id_by_email` (migration 0072)
and deliberately unlike [ADR-0046](0046-school-admin-verified-email-exception.md)'s RPC, which is
granted to `authenticated` because a human admin's own device calls it. Nobody calls this one. No
user, no admin, no browser — only the drain, and the drain runs as the platform.

### 2.2 What crosses the boundary — and what the row still refuses to hold

Exactly three facts reach Resend:

| Fact | Status before this ADR |
|---|---|
| The recipient's email address | **New.** Never previously left myClick. |
| The Organisation's plaintext name | Already server-readable, and already outside the encryption boundary by [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.1. |
| The event — a sponsorship was withdrawn | New as an external disclosure, but it is the entire purpose of the message. |

**The address is the new thing.** The Organisation name is not: ADR-0055 decided that an Organisation
is a plain, server-readable commercial record precisely because billing requires the server to read,
invoice and outlive individuals. Sending that name onward to a mail provider widens its audience by
one processor; it does not cross a boundary that was previously intact.

The stored row still holds **no address**, and that is unchanged by this ADR. `account_notice_delivery`
keys on `target_account_id`, and `_enqueue_account_notice`'s header states the rule in capitals —
"NEVER STORES AN ADDRESS. The row keys on `target_account_id`; `auth.users` is the only holder of an
email address". The address is **resolved at claim time, used once, and not written back**. This
preserves the [ADR-0046](0046-school-admin-verified-email-exception.md) §2.3 posture exactly: no email
column enters the app schema, no roster is built, retention in the app database stays zero because
there is no write. What changes is only that the resolved value is now handed to a processor instead
of being rendered on an admin's screen.

### 2.3 The notice names the Organisation, never a person

The email says that **Greenfield School** withdrew funding for the parent's Streaming licence. It
never says which administrator did it, and it never names any human at all.

This is a deliberate narrowing of the 2026-07-27 founder decision, which said the notice must tell the
parent "what happened and who did it" — a requirement the schema still carries in
`account_notice_delivery.actor_account_id`, whose comment reads "Who did it. The founder decision
requires the notice to say so." Carl decided on **2026-07-29** that it will not.

The reason is architectural, not editorial. **There is no readable human name to put in that
sentence.** `organisation_membership` has no name column at all — not encrypted, absent. Every name
myClick holds anywhere is ciphertext the server cannot open: `display_name_ciphertext`,
`first_name_ciphertext` and `surname_ciphertext` on a person, `member_name_ciphertext` sealed under a
Click group key on a membership. An edge function running as the service role can read none of them,
and that is the guarantee, not an inconvenience to route around.

So the only identifier the server could actually resolve for the acting administrator is **their
email address**. Naming the actor would therefore mean showing one user another user's real-world
contact details — the exact disclosure ADR-0046 treats as the single largest concession in the
product, taken there only under a scoped, disclosed, legally-grounded exception with a matching
purpose. There is no comparable purpose here: a parent does not need to know which member of staff
clicked the button in order to understand that their Organisation stopped paying, and the Organisation is
the accountable party either way.

Recording it this way round matters. The original decision was not wrong to want accountability; it
was written before it was known that satisfying it required a new PII disclosure. **The architecture
made the original unachievable, and the narrower version is the honest one.** `actor_account_id` stays
in the schema — it is a legitimate internal audit fact, and it costs nothing to keep — but nothing
renders it to a user.

### 2.4 A separate Resend account, on myclick.camera, in eu-west-1

myClick gets its **own Resend account**. It does not share homefit.studio's, and it does not become a
second domain inside a tenant that belongs to another company.

The reasoning is boring and decisive. myClick is a **separate company with a separate cap table**, and
a shared mail tenant entangles the two in the ways that hurt later: one billing relationship, one set
of API keys, one audit surface, one support contact, and one legal entity on the processor agreement
that is not the entity actually processing the data. It also entangles the thing that is hardest to
undo — **sending reputation**. Deliverability accrues to a sending domain inside an account, and
moving a domain between accounts means re-verifying DNS and starting the reputation warm-up again.
The moment that would happen is the moment myClick has real volume and a real Organisation pipeline
to protect, which is precisely the worst possible time. Paying the separation cost now, at zero
volume, is free; paying it later is not.

The sending domain is **`myclick.camera`** — the product's primary domain, the passkey `RP_ID`, and the
origin the console already runs from — verified as of 2026-07-29. The region is **eu-west-1**, chosen
for two reasons that point the same way: **latency to the South African launch market**, and a
**defensible data-residency story under POPIA**. South Africa's cross-border transfer rules (POPIA
s.72) are easier to answer for a European processor operating under GDPR-equivalent protection than
for a US one, and "the mail leaves from Ireland, not Virginia" is a sentence an Organisation's
governing body can act on. Neither reason alone would settle it; together they do.

### 2.5 Tracking is off, and staying off is part of the decision

Open tracking and click tracking are **disabled**, verified off on the domain, and **must stay off**.

This is not a default we inherited — it is the decision. **Open tracking works by embedding a tracking
pixel** in every message, which is a remote image fetch that reports back when and where a person read
their mail. **Click tracking works by rewriting every link** in the message to route through the
provider's domain first, so the provider observes each click and the recipient sees a URL that is not
the one we wrote. Both are, in plain terms, analytics on a user's behaviour performed by a third party.

myClick's public posture is "no analytics, no crash reporters, no tracking", and the "what we store"
page is a marketing asset *because* the list is so short. Turning either of these on would make that
claim false in the most embarrassing available way — silently, through a provider dashboard toggle,
with no code change and no review. So it is written here: **flipping either switch requires an ADR
update and founder sign-off**, exactly as widening ADR-0046's RPC does. A configuration setting that
carries a product promise is a decision, not a preference.

### 2.6 An unconfirmed or closed account is never emailed — and fails loud

The drain sends only to an address where `email_confirmed_at is not null` and the account is not
closed. This inherits [ADR-0046](0046-school-admin-verified-email-exception.md) §2.2's verified-only
rule for the same reason it existed there: an unconfirmed address proves nothing about who controls
it, and sending a notice about someone's licence to an address nobody has proven they own is a
disclosure to a stranger.

When the check refuses, the row is marked **`failed` with an explicit reason** — not deleted, not
left `pending` to be retried forever, and **not skipped silently**. This is the house rule ("no silent
fallbacks — load-bearing features fail loud") applied to a path where the failure is otherwise
invisible: an owed notice that quietly evaporates leaves a parent uninformed and leaves us believing
they were told. A `failed` row with a reason is a thing an operator can find, count and act on. The
state already exists — migration 0108 shipped all four states so the drain would need no `ALTER` —
and the partial unique index is scoped to `('pending','sending')` precisely so `failed` history is
retained and never blocks a genuinely new later notice.

## 3. What is actually cracked — and what is not

Be exact, because the loose version of this claim would be wrong in both directions.

**Not cracked — the server can now see your email.** It always could. myClick runs the auth layer and
the email is the [ADR-0017](0017-passwordless-passkey-authentication.md) spine that authenticates
every session. Unchanged.

**Not cracked — "no contact PII is stored in the app schema."** Still true, unqualified. The outbox row
holds an account id; the address is read at claim time and not written back. No column, no table, no
roster.

**Not cracked — every name stays E2EE.** No plaintext name of any person is sent, held, or resolvable.
The email names an Organisation, which is a company, not a person.

**Not cracked — no analytics, no tracking.** Open and click tracking are off (§2.5), and there is no
client SDK anywhere near this path.

**Cracked (1) — "myClick has never sent an email."** It has now. This is a first, and it is the reason
this document exists rather than a line in a build report.

**Cracked (2) — "no user data leaves the boundary to a third party other than a blind relay."** Apple
receives content-free pokes; Cloudflare R2 ([ADR-0041](0041-encrypted-blobs-on-cloudflare-r2.md))
receives ciphertext it cannot open. **Resend receives cleartext personal data it can read.** That is
categorically different from every processor relationship the product has had, and it is what makes
Resend a sub-processor in the legal sense rather than dumb infrastructure.

**Cracked (3) — the disclosure is durable in someone else's system.** Unlike ADR-0046's read, which
persists nothing anywhere, an address handed to a mail provider lands in that provider's sending logs
and, on a bounce or complaint, in its suppression list. We do not control that retention. §4 says so
plainly rather than implying otherwise.

## 4. The privacy trade-off, stated honestly

**What we get.** A parent whose Organisation stops paying finds out from us, in words, at the moment
it happens — rather than discovering it as a mysterious absence of photographs weeks later. It is also
the unlock for the whole of tranche B: web bootstrap for an administrator with no iPhone, invitations,
and every future account-addressed message. Without a mail path, the Organisation portal serves only
people who already have the app.

**What we pay.** A third party learns that a specific real person uses myClick, is associated with a
named Organisation, and had a sponsored licence withdrawn on a given date. That inference is small but
it is not nothing, and it is permanent in a system we do not own.

**Why we think it is worth it.** The alternative is not "no disclosure" — it is "no notice", which
means a parent is materially affected by someone else's commercial decision and is never told. Between
conceding an address to a mail processor under a DPA and leaving a person uninformed about a change to
their own account, the first is plainly the lesser harm. It is also the ordinary, expected shape of the
transaction: people expect a service to be able to email them, and a service that structurally cannot
is not more private in any way the user experiences — it is simply worse at telling them the truth.

**Honest limits.**
- **The provider's retention is theirs, not ours.** Sending logs and suppression entries live in
  Resend for as long as Resend keeps them. Our own retention is zero because we write nothing.
- **Forward-only, like every revocation here.** An email that has been sent has been sent. Account
  deletion stops future sends; it cannot unsend or reach into a provider's logs.
- **Deliverability is not a guarantee.** A message can be filtered, bounced or ignored. `sent` means
  we handed it to the provider and the provider accepted it — nothing stronger. Copy and operations
  must not treat "we emailed them" as "they know".
- **One provider is one dependency.** If Resend is down, notices queue as `pending` and drain late.
  That is the correct failure — late is acceptable, lost is not — but it is a dependency the product
  did not previously have.

## 5. POPIA / GDPR note for the DPIA

Flagged for the DPIA as a new line item. The Organisation workflow is already in its scope; the mail
sub-processor is not, and must be added.

- **Personal data:** the account holder's email address, the name of the Organisation associated with
  them, and the fact and date of a sponsorship withdrawal. No special-category data — no biometric,
  no photograph, no child's name, nothing that is E2EE.
- **Lawful basis:** legitimate interest (POPIA s.11(1)(f) / GDPR Art 6(1)(f)) in informing a data
  subject of a change to their own service, arguably also contractual necessity (Art 6(1)(b)) since
  the notice concerns the licence under which the service is provided. Transactional, not marketing —
  no consent basis is claimed and none is needed, and this must never be used as a channel for
  anything that would need one.
- **Sub-processor:** Resend, acting as processor for myClick. A processor agreement / DPA must be in
  place before the first production send, and Resend must appear by name on the published
  sub-processor list.
- **Minimisation:** one address, one Organisation name, one event. No person's name, no child, no
  Click, no photograph, no device identifier, no behavioural data — and no tracking pixel or link
  rewriting (§2.5), so no reading or clicking behaviour is collected at all.
- **Recipients:** the data subject themselves, plus Resend as processor. Not other members, not the
  Organisation's administrators, not any other third party.
- **Retention:** **none in the app schema** — the address is resolved at claim time and not written
  back. Resend's own retention of sending logs and suppression entries is the processor's and is
  governed by the DPA, not by us. Stated as a known limit (§4), not as a solved problem.
- **International transfer:** sending region **eu-west-1**. For POPIA s.72 the recipient operates under
  GDPR, which is the "adequate level of protection" argument; for GDPR, processing stays within the
  EEA. This is a deliberate part of the decision (§2.4), not an accident of defaults.
- **Transparency:** the sub-processor list and the "what we store" page must say plainly that myClick
  sends transactional email through a third-party provider and that the provider therefore learns the
  recipient's address. Same discipline as ADR-0046 §2.4 — the user learns it from us, first.
- **Data-subject rights:** unaffected in myClick. Erasure still cascades from the auth record; nothing
  extra is stored here to erase or export. An erasure request that must also reach the provider's logs
  is a DPA obligation, and belongs on the operational checklist.
- **Residual risk:** a mail provider holds a durable record that a named individual is a myClick user
  associated with a named Organisation. Mitigated by minimisation, tracking being off, the DPA and the
  EEA region — not eliminated. Recorded as residual.

## 6. Consequences

- **The owed-notice drain becomes buildable.** ADR-0055's sponsorship-withdrawal notice — enqueued by
  slice 1 and delivered by nothing — finally has a channel, and tranche B has its foundation.
- **A DPIA line item is owed.** The mail sub-processor is new scope. §5 is the input; the DPIA
  consultancy engagement must carry it.
- **The sub-processor list must name Resend.** myClick has not previously needed such a list in any
  meaningful sense; it does now, and a list that omits the one processor receiving cleartext personal
  data would be worse than no list.
- **A parent's address now exists in a third party's logs and suppression lists.** Permanently, outside
  our control, on a retention schedule we do not set. This is the honest cost and it should be stated
  in the same breath as the benefit whenever the feature is described.
- **A "what we store" line is owed — but no page exists yet to carry it.** There is no standalone
  "what we store" page in any of the three repos; it remains a planned marketing asset, and its live
  equivalent today is `PROTOCOL.md` §5.1 "What the server holds" in the public `myclick-protocol` repo
  (see `docs/design/what-we-store-and-help-atom-812.md`). **When that page is written it must carry the
  mail line.** Deliberately not edited here.
- **Two provider settings now carry product promises.** Open tracking and click tracking being off is a
  claim, not a configuration. Changing either requires an ADR update and founder sign-off, and there is
  no code review that would catch it — it is a dashboard toggle. Named as a weakness.
- **"No third-party SDKs, no analytics, no tracking" needs its precise form.** The rule is about what
  ships inside the product; server-side processors are a different category and myClick now has two
  (Resend, and the assistant's model provider under ADR-0012). The copy guide and the public claims
  should say that clearly rather than leaving a reader to discover the distinction.
- **The founding brief and the copy guide inherit an edit.** "myClick has never sent an email" appears
  as a supporting fact in the portal design and reads as a posture claim; it is now historical and
  should be restated where it appears.

## 7. Alternatives considered

- **Do not send the notice at all; let the parent notice.** Rejected. It is the status quo by
  omission, and it means a person is materially affected by a third party's commercial decision and is
  never told. Every other honesty commitment in the product argues against it.
- **In-app only, via the existing APNs path.** Rejected on the exact ground migration 0108 already
  recorded: both existing outboxes are device-keyed, so an account with no registered device receives
  **zero** rows — and the parent whose sponsorship lapsed is precisely the person most likely to have
  no device. An in-app-only notice would reliably fail for the population it exists to serve.
- **Share homefit.studio's Resend account.** Rejected (§2.4). It is faster today and entangles two
  separate companies' billing, keys, audit surface and legal entity on the processor agreement; and it
  puts the sending domain in a tenant it would later have to leave, at the cost of re-verification and
  a reputation reset at the worst possible moment.
- **Self-host SMTP.** Rejected. It removes the sub-processor and replaces it with deliverability
  engineering — IP warm-up, SPF/DKIM/DMARC, blocklist management, bounce handling — which is a
  specialism myClick has no reason to acquire. It would also not remove the disclosure so much as move
  it: the address still leaves the database, and the receiving mail systems still see it. Worse on
  effort, no better on posture.
- **Name the acting administrator in the notice**, per the original founder decision. Rejected
  (§2.3). Every human name in the system is ciphertext the server cannot open, so the only resolvable
  identifier is the administrator's **email address** — meaning the only way to say "who did it" is to
  disclose one user's contact details to another. That is a materially larger disclosure than the one
  being made, with no purpose that justifies it.
- **Include the parent's name in the greeting.** Rejected for the same reason and with no upside: the
  server cannot read it, so it would require either a plaintext name column (a schema change in the
  wrong direction) or client-side rendering of an email, which is not a thing.
- **Send the email from the app on the parent's device.** Rejected as incoherent — the parent is the
  recipient, and a device that is offline or absent is the failure case the whole design exists for.
- **Leave open and click tracking on, since they are the provider's defaults.** Rejected (§2.5). An
  open pixel and a link rewriter are analytics on a user's behaviour by a third party, which the
  product publicly says it does not do. A default is not a decision.
- **Use the mail channel for anything beyond transactional notices.** Rejected pre-emptively and stated
  here so it is not decided by drift. Marketing or product email would need a consent basis, an
  unsubscribe regime and a contact store — all three of which this design deliberately avoids.

## 8. Relates to

- **[ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md)** — the
  sponsorship this notice reports, and the reason the Organisation's name is already outside the
  encryption boundary. Its owed-notice outbox is what this ADR gives a channel.
- **[ADR-0046](0046-school-admin-verified-email-exception.md)** — the direct precedent: a named,
  scoped, disclosed exception to the contact-PII posture, with the verified-only rule (§2.2) and the
  reads-never-stores rule (§2.3) both inherited here.
- **[ADR-0012](0012-in-app-assistant-third-party-llm-bounded-by-tiered-consent.md)** — the precedent
  for a third party called server-side from a blind edge function rather than as a client SDK, and for
  reconciling that with the no-third-party-SDKs rule.
- **[ADR-0017](0017-passwordless-passkey-authentication.md)** — the email spine the address is read
  from, and the flow that deliberately generates a magic-link token without ever delivering it.
- **[ADR-0029](0029-live-photo-notifications-stream.md)** / **[ADR-0030](0030-notification-crypto-bridge-cached-group-key.md)**
  — the content-free, identity-free push path this contrasts with; email cannot meet that bar, and
  saying why is half of §1.
- **[ADR-0041](0041-encrypted-blobs-on-cloudflare-r2.md)** — the other external processor, which
  receives only ciphertext. The difference between that relationship and this one is the whole of §3.
- `docs/organisation-portal-console-design.md` §4 and §5 — where "myClick has never sent an email" is
  recorded, and where tranche B is defined as the email infrastructure this decision unblocks.
- `docs/organisation-portal-console-tranche-a-build-report.md` §8 — lists the drain as still owed.
- `supabase/migrations/0108_organisation_sponsored_receive.sql` and
  `supabase/schema/functions/_enqueue_account_notice.sql` — the outbox and the enqueue helper, both of
  which deliberately hold no address.
- `docs/design/what-we-store-and-help-atom-812.md` — records that no standalone "what we store" page
  exists yet, and that `PROTOCOL.md` §5.1 is its live equivalent.
- **[ADR-0057](0057-organisation-records-a-members-contact-address.md)** — amends §2.2, §3 and §5;
  see below.

## 9. Amendment, 2026-08-08 — the app schema now stores a contact address

[ADR-0057](0057-organisation-records-a-members-contact-address.md) records an Organisation member's
contact address on `organisation_membership`. **Every decision this ADR makes about Resend stands
unchanged**: the sub-processor relationship, the separate account, `myclick.camera` in `eu-west-1`,
tracking off, the unconfirmed-and-closed refusal, and the notice naming the Organisation and never a
person. What changes is three places where this document asserts something about the **whole app
schema** while describing the outbox.

1. **§2.2, "The stored row still holds no address, and that is unchanged by this ADR... The address
   is resolved at claim time, used once, and not written back. This preserves the ADR-0046 §2.3
   posture exactly: no email column enters the app schema, no roster is built, retention in the app
   database stays zero because there is no write."** The first half is **still exactly true and is
   the point**: `account_notice_delivery` holds no address, `_enqueue_account_notice` writes none,
   and `claim_account_notice_deliveries` resolves one from `auth.users` at claim time and persists
   nothing. The generalisation in the second half is what breaks. An email column HAS now entered
   the app schema — `organisation_membership.contact_email` — and schema-wide retention is no longer
   zero.

   **The drain deliberately does not read it.** Resolving from `auth.users` at claim time, rather
   than from the recorded snapshot, is now a deliberate choice rather than the only option: it means
   a queued notice cannot outlive the erasure of the record that caused it, and it keeps the
   delivery path and the roster path from disagreeing about which address is current. That reasoning
   is written into `claim_account_notice_deliveries`' own header.

2. **§3, "Not cracked — 'no contact PII is stored in the app schema.' Still true, unqualified. The
   outbox row holds an account id; the address is read at claim time and not written back. No
   column, no table, no roster."** The claim about the OUTBOX ROW is unchanged and remains true. The
   schema-wide claim is **false as of migration 0112**, and it was already imprecise when written:
   `public.organisation.billing_email` has been `text not null` since 0104. The narrower claim that
   actually held — no **natural person's** contact address is stored — is the one ADR-0057 is the
   first to break.

3. **§5, "Retention: none in the app schema — the address is resolved at claim time and not written
   back."** True of this path. Schema-wide, retention is now the lifetime of the membership row, and
   shorter in three cases that each erase in the same transaction as the event: admin removal,
   account closure, and the member's own objection. ADR-0057 §5 is the current statement.

4. **§5, "Data-subject rights: unaffected in myClick... nothing extra is stored here to erase or
   export."** True of this path; superseded schema-wide. `forget_my_organisation_email` is the
   erasure and objection mechanism, and it binds: while a member's objection stands no
   Organisation-side writer may record an address.

**One consequence lands directly on this ADR's owed work.** ADR-0057 §8 specifies a disclosure
notice of kind `organisation-address-recorded`, and records the landmine: it needs **two**
allow-lists widened, not one — the guard inside `_enqueue_account_notice` **and**
`account_notice_delivery_kind_check check (kind in ('sponsorship-withdrawn'))` at
`supabase/migrations/0108_organisation_sponsored_receive.sql:110`. Widening only the function raises
**23514 at insert time, inside the transaction recording the address**, so the record itself would
fail.
