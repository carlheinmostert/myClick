# ADR 0046 — A school Click's admin may read its members' verified account emails

*Status: **Accepted** (2026-07-16) — **Carl signed off; this ADR is the sign-off artifact.**
**Amended 2026-08-08 by [ADR-0057](0057-organisation-records-a-members-contact-address.md): §2.3,
§5 and §6's retention line asserted at schema scope that no contact PII is stored anywhere. That is
now true only of this RPC. An Organisation stores its members' addresses on the membership row; this
exception neither causes nor reads that.**
Records a deliberate, named exception to myClick's "we hold no contact PII" posture: the admin of a
**school** Click may read each member's **verified account email** (read on demand from the auth
layer), alongside the children that member guards in that Click, so the school can match those
emails against its own enrolment records and bind a child's opt-in to the guardian it already holds
on file (guardian-binding spec §5.2, [#781](https://github.com/carlheinmostert/myClick/issues/781) /
[#818](https://github.com/carlheinmostert/myClick/issues/818)). Be precise about what this does and
does not change. The server has **always** held the account email — it runs the auth layer, and the
email is the durable spine of [ADR-0017](0017-passwordless-passkey-authentication.md); that was never
a secret from us. Two narrower claims are what actually move: (1) "no email or phone is stored in the
app schema" is **unchanged and still true** — the RPC reads and returns, and persists nothing; (2)
"the RPC surface does not read the account's email, and no member ever sees another member's contact
details" is **what breaks**, under a named exception. The exception is **scoped** (school Clicks
only, admin only — peer and family refused, and every account admins its own family Click, so that
refusal is load-bearing), **verified-only** (an unconfirmed address is never emitted), **read-only**
(nothing is persisted, no roster table, no invite or delivery path — the existing primitives are
untouched), and **disclosed** (a member is told plainly, before it can happen, that a school Click's
admin can see their account email). It is **precedented**: [ADR-0040](0040-provenance-records-the-photographer-as-accountability.md)
already carved a named email exception for the photographer's address in provenance — same shape, same
reasoning, a legitimate accountability purpose for a controller who already holds the data. Mechanism
is one SECURITY DEFINER RPC, `public.get_click_member_verified_emails` (migration 0081), granted to
`authenticated` but hard-gated in its body; it raises on every unauthorised path rather than failing
soft. Flagged for the DPIA (POPIA / GDPR). This is the security-review focus for the staging → main
promotion. Owes a `PROTOCOL.md` §5 note (separate public `myclick-protocol` repo) and a
`docs/data-model.md` §7.4 / §8.2 addition, both landing with the feature per the triggering-feature
rule.*

## Table of contents

1. [Context — the binding needs a verified half](#1-context--the-binding-needs-a-verified-half)
2. [Decision](#2-decision)
   - [2.1 Scoped: school Clicks, admins only](#21-scoped-school-clicks-admins-only)
   - [2.2 Verified only — an unconfirmed address is never emitted](#22-verified-only--an-unconfirmed-address-is-never-emitted)
   - [2.3 It reads; it never stores](#23-it-reads-it-never-stores)
   - [2.4 Mandatory disclosure (load-bearing)](#24-mandatory-disclosure-load-bearing)
   - [2.5 The gates, and the order they fire in](#25-the-gates-and-the-order-they-fire-in)
3. [What is actually cracked — and what is not](#3-what-is-actually-cracked--and-what-is-not)
4. [The privacy trade-off, stated honestly](#4-the-privacy-trade-off-stated-honestly)
5. [POPIA / GDPR note for the DPIA](#5-popia--gdpr-note-for-the-dpia)
6. [Consequences](#6-consequences)
7. [Alternatives considered](#7-alternatives-considered)
8. [Relates to](#8-relates-to)

## 1. Context — the binding needs a verified half

POPIA s.34-35 and GDPR Art 8 both require that a child's processing rest on a guardian's consent. Today
myClick cannot show that it does. A Click invite is a **bearer token addressed to nobody** — a random
UUID the admin shares out-of-band, carrying no child, no contact, no guardian. Guardianship is
**self-asserted**: whoever enrols a child becomes their primary guardian, attested only by the
biometric floor (you physically had the child's face). Nothing ties a consent to the specific guardian
the school holds on record.

The bar we are aiming at is deliberately **school-attested, not KYC**. myClick does not build identity
verification; it rides the one source of guardianship truth the school already has — its enrolment
records. That leaves exactly one question: what does myClick contribute that the school cannot get
from its own filing cabinet?

The answer is the credential we have already verified. Every account authenticates against a real,
confirmed email (GoTrue; passkey-primary, email the durable spine — ADR-0017). A unique per-recipient
invite link would only prove "*some* account redeemed the link we sent", and a link is forwardable. A
**verified email** is stronger: the account holder has already proven, through our own auth, that they
control that address. If the school independently holds the same address for Sally's guardian, the
pairing — the school's record *(this email guards this child)* against our fact *(this verified-email
account controls this child's enrolment)* — binds the opt-in to the guardian the school knows.

But that email lives only in the auth layer. No email or phone is stored in the app schema, and the
RPC surface does not read it. So the binding is impossible without opening a door we deliberately
nailed shut. This ADR opens exactly that door, exactly that far.

## 2. Decision

Add one admin-gated `SECURITY DEFINER` RPC — `public.get_click_member_verified_emails(p_click_id)`
(migration 0081) — that returns, for a **school** Click, each active member's **verified account
email** plus the children they guard in that Click. The school matches on its own side. No roster
enters myClick; myClick sends nothing.

### 2.1 Scoped: school Clicks, admins only

The read is refused unless the caller is an **admin** (`is_admin`, which already requires an active
membership, so non-members and non-admin members fall to the same gate) **and** the Click's category
is **`school`**. Peer and family Clicks are refused outright.

The family refusal is not a formality — it is the widest exposure in the model. **Every account is the
admin of its own family Click.** Were the category gate absent or reversed, every user on the platform
would gain an email read over their own Click's members on day one. The gate is what keeps the
exception an exception.

The justification is category-shaped, and does not generalise. A school is an institutional
controller with a lawful basis, a legal duty to establish guardian consent, and enrolment records to
match against. A family or peer Click is none of those things: there is no roster to match, no duty
to discharge, and no reason a peer-cohort admin should hold their friends' contact details.

### 2.2 Verified only — an unconfirmed address is never emitted

Only `auth.users.email` where `email_confirmed_at is not null` is returned. An unconfirmed address is
returned as `NULL`.

The member is **still listed**, with their guarded children — we exclude the *email*, not the
*member*. The admin still needs to see that this person is in the Click and what they guard; they
simply have nothing to match on and must follow up out-of-band. An unverified address proves nothing
about who controls it, so surfacing it would add exposure and no evidence — the worst possible trade.

### 2.3 It reads; it never stores

> **Amended 2026-08-08 by [ADR-0057](0057-organisation-records-a-members-contact-address.md).**
> Everything in this section remains true **of this RPC**, which still writes nothing. What is no
> longer true is the unqualified schema-scope sentence that followed from it. An **Organisation** —
> not a Click — now stores its members' addresses on `organisation_membership`, as a dated snapshot
> readable only by that Organisation's admins. Read the two claims apart: this exception reads and
> forgets; that one records and keeps.

The RPC is `STABLE` and performs no write of any kind. **This RPC adds nothing to the app schema**:
no column, no table, no roster, no index. The email is read from the auth layer on demand, returned
to the admin, and forgotten. Retention **from this read** is **zero**, because there is no write.

The invite and join primitives are **untouched** — no unique per-recipient links, no in-app delivery,
no send path. The client is bound by the same rule, stated at the call site: display it for the
admin's match, then let it go. Do not cache it, write it to the local store, log it, or send it
anywhere.

### 2.4 Mandatory disclosure (load-bearing)

A member **must** be told, plainly and before it can happen, that in a school Click the admin can see
their account email for guardian verification. This can never be silent. This mirrors ADR-0040's
load-bearing disclosure at the photographer opt-in moment, and it is the same reasoning: we are
surfacing a person's real identifier to someone else, so the person learns about it from us, first,
in plain words — not by discovering it.

Founder-voice copy, to ship with the surface:

> In a school Click, the school's admin can see the email address on your account. It's how the
> school checks that the person opting a child in is the guardian they have on file. They can't see
> your password, your photos, or anything else — and we don't store your email alongside your
> children; we read it when the admin looks, and that's it.

### 2.5 The gates, and the order they fire in

The order is deliberate, and is part of the decision:

1. An authenticated principal exists.
2. The Click exists and is live — its category is read into a variable, but **not** branched on yet.
3. **`is_admin`** — refuses non-members and non-admin members alike.
4. **Category is `school`** — refuses peer and family.

The admin gate runs **before** the category branch so that a non-admin learns only "not an admin", and
never whether a given Click is a school Click. Reversing steps 3 and 4 would leak Click category to any
authenticated stranger who can guess a UUID.

Every refusal **raises** (`42501`). This read deliberately does **not** follow the fail-soft
empty-result convention of `list_click_members` / `list_pending_members`: for a PII surface, an empty
list is ambiguous — a client could render "no members" and never know it was refused. A refusal here
is a real error and says so. Fail loud, per the house rule.

Granting `EXECUTE` to `authenticated` (unlike ADR-0017's `get_account_id_by_email`, migration 0072,
which is `service_role`-only) is correct and is the deliberate difference: this is called by the
admin's own device, not by an edge function. `SECURITY DEFINER` runs the body as the owner, which can
read `auth.users`; the **grant** says who may knock, the **body** says what they may see.

## 3. What is actually cracked — and what is not

Be exact about this, because the loose version of the claim is wrong and would embarrass us.

**Not cracked — the server can now see your email.** It always could. We run the auth layer; the email
is the ADR-0017 spine and authenticates every session. This was never a secret from myClick, and this
ADR changes nothing about it.

**Not cracked *by this ADR* — "no contact PII is stored in the app schema."** Still true of this
RPC, which persists nothing: no table, no column, no roster. **No longer true of the schema**, as of
[ADR-0057](0057-organisation-records-a-members-contact-address.md) — an Organisation records its
members' addresses on the membership row. Nothing in *this* exception caused that, and nothing in it
reads that column, but the sentence must not be quoted unqualified any more.

**Cracked (1) — "the RPC surface does not read the account's email."** It now does, in exactly one
enumerated function, under the gates in §2.5.

**Cracked (2) — "no member ever sees another member's contact details."** This is the real change, and
the one a user would care about. In a school Click, the admin now sees members' verified emails. That
is a disclosure to *another person*, which is a materially different thing from a disclosure to the
platform, and it is why §2.4's disclosure is load-bearing rather than nice-to-have.

Unchanged throughout: **every name stays E2EE.** The member's own name and each child's name are
returned as ciphertext sealed under the Click group key / the child's content key, decrypted on the
admin's device with keys they already hold (identical crypto to `list_click_recognised_people`,
migration 0028). The server reads none of them. The verified email is the *only* plaintext PII on the
row — which is precisely what makes it auditable: there is exactly one field to point at.

## 4. The privacy trade-off, stated honestly

**What we get.** The one thing that makes the legal Help atom true — "the opt-in is bound to the
guardian contact the school already holds" — and with it POPIA s.34-35 / GDPR Art 8 defensibility for
the school-import workflow that is our v1.0 institutional wedge.

**What we pay.** A school admin can see the account emails of the parents in their Click. In a
300-family school Click that is 300 addresses visible to staff. We should not soften this: it is the
single largest concession in the product, and the only place a real-world identifier crosses between
users.

**Why we think it is worth it.** The school already holds every one of those addresses — that is the
entire premise of the match. We are not creating an exposure; we are letting a controller who already
holds the data confirm that a myClick account maps to the record they already have. The information
gain flows to the school about people whose contact details it already possesses. That is the same
test ADR-0040 passed for the photographer's email, and it is why the exception is defensible rather
than merely convenient.

**Honest limits.**
- **School-attested, not proven.** The binding inherits the accuracy of the school's roster. We verify
  the email is real and controlled — not that the school's record is correct.
- **The emails may not line up.** A parent's myClick account email can differ from the one the school
  holds. So the match is a **review helper for the admin, not an automatic gate** — the school
  confirms what matches and follows up on what doesn't. We can nudge a joiner toward the school
  address; we cannot guarantee it.
- **This proves the guardian, not the child.** That the enrolled biometric is really Sally is the
  sibling feature's job (biometric identity validation, #797), layered on top for compounding
  confidence.
- **Forward-only, like every revocation here.** An admin who has read an address has read it. Removing
  a member stops future reads; it cannot unsee what was seen. Same honesty as group-key revocation.

## 5. POPIA / GDPR note for the DPIA

Flagged for the DPIA; the school workflow is already in its scope.

- **Personal data:** an account holder's email address, plus the association *(this account guards
  this child in this school Click)*. No special-category data — the biometric stays E2EE and is not
  part of this read.
- **Lawful basis:** legitimate interest of the school as controller (POPIA s.11(1)(f) / GDPR Art
  6(1)(f)) in verifying that a child's opt-in came from a guardian it holds on record — a verification
  it is separately obliged to perform under POPIA s.34-35 / GDPR Art 8. myClick acts as operator /
  processor for the school Click.
- **Minimisation:** two columns (`email`, `email_confirmed_at`), only for active non-closed members of
  the one Click the caller admins, only when confirmed. No phone, no address, no name in plaintext.
- **Recipients:** the admins of that single school Click. Not other members, not other Clicks, not
  myClick staff (there is no internal console for it), not any third party — the surface has no send
  path.
- **Retention:** **none, from this read.** It persists nothing to the app schema; the email is not
  written, cached, or logged. It exists in the admin's session for as long as the screen is open. The
  auth-layer record's own retention is unchanged and governed by account lifecycle (soft-delete 30
  days, then hard delete cascades). Retention for the separate Organisation snapshot is the lifetime
  of the **account** and is governed by
  [ADR-0057 §6](0057-organisation-records-a-members-contact-address.md#6-removal-keeps-the-address-closing-the-account-erases-it),
  not by this ADR.
- **Transparency:** mandatory member-facing disclosure (§2.4) — the member is told before it can
  happen.
- **Data-subject rights:** unaffected. Erasure still cascades from the auth record; export is
  unchanged. Since nothing is stored, there is nothing extra to erase or export.
- **Residual risk:** a school admin, having seen an address, retains it out-of-band. Mitigated by
  scope (school only), disclosure, and the school's own DPA — not by anything technical. Stated as a
  residual, not solved.

## 6. Consequences

- The app can bind a child's opt-in to the guardian the school holds on record — the legal Help atom's
  row 1 becomes true, and the controller evidence view (#782) gets its input.
- We now maintain a **named exception** to the contact-PII posture. The public "what we store" page
  and the copy guide must carry it in plain words; the list stays short, but it is no longer "no
  contact data, full stop." Getting caught quietly widening this would cost more than the feature is
  worth.
- **One RPC in the surface returns plaintext PII.** It is therefore the standing focus of every
  security review, and any change to its gates, scope, or the columns it reads requires an ADR update
  and founder sign-off. Migration 0081's header and the pgTAP's CASE H exist to make a careless
  widening fail loudly.
- The client inherits a discipline it cannot enforce structurally: never cache, persist, or log the
  address. This is documented at the call site and is a code-review item, not a compiler guarantee.
  Named as a weakness.
- Multi-admin schools mean every admin sees every member's email. Acceptable for institutional Clicks
  (staff already hold the roster); it would not be acceptable in a peer Click, which is why the
  category gate exists.

## 7. Alternatives considered

- **Unique per-recipient invite links.** Rejected — a link is forwardable, so redemption proves only
  that *some* account opened the link the school sent. It also forces myClick to hold the recipient
  contact to address the link to, which is a *larger* PII footprint than reading a verified address on
  demand: it would mean **storing** contacts, not reading one. Strictly worse on both evidence and
  posture.
- **In-app delivery of invites to a contact.** Rejected — same storage problem, plus it makes myClick a
  sender, which we are not, and adds a whole delivery surface.
- **Upload the school's roster and match server-side.** Rejected outright — it imports a roster of
  children and contacts into myClick, which is the exact opposite of the posture. The whole design is
  "the school keeps its roster; we surface, they match."
- **Return a hash of the email so the school can match without seeing it.** Genuinely attractive, and
  rejected on honest grounds: an email hash is trivially brute-forced from a school's own list, so it
  provides the *appearance* of protection while disclosing the same information to anyone who already
  holds candidate addresses — which the matching school does by definition. It would let us make a
  claim we could not honestly defend. Worse: it fails when the addresses differ (§4), which is the
  common case the admin most needs to see and follow up on. We prefer the honest surface to a
  cryptographic fig leaf.
- **Show the email only for members whose child lacks a confirmed guardian.** Rejected for now as
  under-specified — "lacks confirmation" is exactly what the match is supposed to determine, so the
  filter is circular. Revisit once the match view (#819) has real usage; a narrower default would be a
  strict improvement if it can be defined without circularity.
- **Return the member's email to any member (not just admins).** Rejected — no purpose, no basis,
  enormous surface.
- **Do nothing; leave guardianship self-asserted.** Rejected — it leaves the POPIA s.34-35 / GDPR Art 8
  gap open and the school wedge undefended. The whole institutional thesis rests on closing it.

## 8. Relates to

- [ADR-0040](0040-provenance-records-the-photographer-as-accountability.md) — the precedent: a named,
  disclosed account-email exception for a legitimate accountability purpose. Same shape, same test.
- [ADR-0017](0017-passwordless-passkey-authentication.md) — the email spine this reads from.
- [ADR-0015](0015-duplicate-child-enrolment-consent.md) / the family-is-roster-source rule — where the
  structured names being matched are captured.
- [ADR-0018](0018-guardian-optin-immediate-admin-curates-by-removal.md) — the opt-in this binds a
  guardian to.
- `docs/design/guardian-binding-spec.md` §5.2 / §6 — the design this implements.
- The sibling — biometric identity validation (#797) — closes the "is this really the child" half.
- Feeds the controller evidence view (#782). Issues:
  [#781](https://github.com/carlheinmostert/myClick/issues/781) (parent),
  [#818](https://github.com/carlheinmostert/myClick/issues/818) (this slice),
  [#819](https://github.com/carlheinmostert/myClick/issues/819) (the match UI),
  [#813](https://github.com/carlheinmostert/myClick/issues/813) (structured surnames — the match UI's
  soft dependency).
