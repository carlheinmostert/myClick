# Guardian binding — design spec (#781)

Prove a child's consent came from a guardian the school knows — using the account email we already verify, matched against the school's own records.

## Table of contents

1. [Status](#status)
2. [What this makes true](#what-this-makes-true)
3. [Legal drivers](#legal-drivers)
4. [Where we are today](#where-we-are-today)
5. [The model](#the-model)
   - 5.1 [The binding is a verified-email match](#51-the-binding-is-a-verified-email-match)
   - 5.2 [The school keeps its roster; we surface, they match](#52-the-school-keeps-its-roster-we-surface-they-match)
   - 5.3 [Structured names, captured at the family](#53-structured-names-captured-at-the-family)
6. [The privacy-posture exception](#the-privacy-posture-exception)
7. [Honest limits](#honest-limits)
8. [Data model](#data-model)
9. [What ships with this feature](#what-ships-with-this-feature)
10. [The open five percent](#the-open-five-percent)
11. [Connections](#connections)

---

## Status

Design workshopped and settled with the founder on 2026-07-15. ~95% design certainty; open details in [The open five percent](#the-open-five-percent). Implementation is a separate, later piece of work.

One of the five features that make the POPIA / GDPR legal Help atom true. It is the "who consented is a real guardian" half; its sibling — biometric identity validation + verified status (`docs/design/biometric-identity-validation-spec.md`) — is the "and the enrolled child is really that child" half. Both feed the controller evidence view (#782).

## What this makes true

Legal Help atom, row 1:

> "The opt-in is bound to the guardian contact the school already holds."

## Legal drivers

- POPIA s.34-35 — a child's processing needs a competent-person/guardian's consent.
- GDPR Art 8 — a child's consent given or authorised by the holder of parental responsibility.

The bar is deliberately **school-attested, not KYC**: myClick does not build identity verification. It rides the one source of guardianship truth the school already has — its enrolment records.

## Where we are today

- A Click **invite is a bearer token addressed to nobody** (`public.invite`, migrations 0016/0017/0027): a random UUID that is the token, plus `click_id`, `created_by`, expiry, `used_count`, `revoked_at`. It carries no child, no contact, no guardian. The admin shares the link **out-of-band** (email/WhatsApp — a `ShareLink`); there is no server-side delivery. Redeeming (`join_click`) mints only a **pending account↔Click membership** — it associates no child, no guardian, no roster.
- **Guardianship is self-asserted.** Whoever enrols a child (`enrol_person`, 0036) becomes their primary guardian; co-guardians confirm each other through two-sided handshakes (`propose_guardian`/`accept_guardian`, 0030; `request_guardianship`/`accept_guardianship_request`, 0034). No external verification — the standing "attestation" is the biometric floor (you physically had the child's face to enrol).
- **The account is already email-anchored and verified.** Every account authenticates against a real, confirmed email (GoTrue; passkey-primary, email the durable spine — ADR-0017). But that email lives only in the auth layer; **no email or phone is stored in the app schema**, and the RPC surface does not read it. myClick deliberately holds no contact PII, no roster, and has no way to send an invite *to* a contact.

  > **Amended 2026-08-08.** The two sentences above were written at **schema scope** and are no longer true at that scope. Two later changes crack them, neither on this path: [ADR-0046](../adr/0046-school-admin-verified-email-exception.md) made one enumerated RPC **read** a verified address out of the auth layer, and [ADR-0057](../adr/0057-organisation-records-a-members-contact-address.md) / migration `0112` made `organisation_membership` **store** an Organisation member's contact address on the membership row. Read as a statement about the **Click** surface and the invite/join primitives — which is what this section is about — they still hold: no Click-side table stores a contact, and there is still no server-side delivery path to one.

So today there is nothing tying a consent to the specific guardian the school holds on record.

## The model

### 5.1 The binding is a verified-email match

We do not build unique per-recipient invite links or in-app delivery. We lean on the credential we have already verified: **the account's confirmed email.**

A unique link only proves "*some* account redeemed the link we sent" — and a link is forwardable. The verified email is stronger: the account holder has already proven, through our own auth, that they control that email. If the school independently holds that same email for Sally's guardian, a match proves *the account controlling Sally's enrolment is the guardian the school knows* — a verified identity the school already has, not a forwardable token.

### 5.2 The school keeps its roster; we surface, they match

The roster never comes into myClick, and myClick sends nothing.

- The school invites and delivers exactly as today — the admin shares the Click link through its own channels.
- For a Click, myClick surfaces, **to the admin**, each member's **verified account email** alongside **the children they guard** in that Click.
- The school matches those emails against its own enrolment records and sees, per member, whether the account controlling each child's enrolment is the guardian it holds on file. The match happens on the school's side; myClick provides the verified half.

The binding is the pairing: *the school's record (this email guards this child)* + *myClick's fact (this verified-email account controls this child's enrolment)*. The opt-in is thereby bound to the guardian contact the school already holds — via the verified email — without myClick storing a contact, a roster, or sending a thing.

### 5.3 Structured names, captured at the family

For an admin to find and match anyone in a large Click, first names are not enough — five Sallys in a 300-child roster are indistinguishable. So myClick captures **structured first name + surname** for both the **enrolled person** (the child) and the **account holder** (the guardian/member).

Crucially, a person is captured **once, in the family Click** — the family is the roster source (biometric + name). School and peer Clicks the child joins **inherit** that person; they never re-capture. So the surname a school needs is captured at the **family** enrolment. A verification-required school Click that finds a missing surname prompts the **guardian**, who fills it on the **family record**, and it propagates outward. The school never captures; it inherits. (See [[project_family_is_roster_source]].)

Names stay E2EE exactly as today — we structure the ciphertext (two fields, not one blob), the server still cannot read a name — and the capture rides the inline-edit rule (no blank forms; sensible defaults, edit in place). The surname is only *required* where it is earned: when a person enters a verification-required school Click.

## The privacy-posture exception

Surfacing account emails to admins is a deliberate crack in the "we hold no contact PII" posture, and it is treated as an exception, not a default:

- **Scoped** — school Clicks only, admin-only. Not peer or family Clicks.
- **Disclosed** — members are told plainly that in a school Click the admin can see their account email for guardian verification.
- **Precedented** — ADR-0040 already carved a consented-email exception (the photographer's email in provenance). This is the same shape: a named, disclosed PII exception for a legitimate accountability purpose the controller already holds the data for.
- Technically it is a new admin-gated SECURITY DEFINER RPC that reads the member accounts' emails from the auth layer and returns them scoped to the admin's Click. It needs its own ADR + a `PROTOCOL.md` note before code.

## Honest limits

- **School-attested, not proven.** The binding inherits the accuracy of the school's roster; myClick verifies the email is real and controlled, not that the school's record is correct.
- **The emails may not line up.** A parent's myClick account email can differ from the email the school holds (they signed up with a personal one). So the match is a **review helper for the admin, not an automatic gate** — the school confirms what matches and follows up on what doesn't. We can nudge a joiner toward the school's email, but cannot guarantee it.
- **This proves the guardian, not the child.** That the enrolled biometric is really Sally is the sibling feature's job (biometric identity validation), layered on top of this for compounding confidence.

## Data model

Names to be finalised in implementation:

- **Structured names** — first name + surname as separate encrypted fields on the person (child) and the account/member, replacing the single display-name blob. Captured at the family; inherited by other Clicks; surname required only where a verification-required Click needs it.
- **Member-email surfacing** — a new admin-gated RPC returning, for the admin's Click, each member's verified email (read from the auth layer) + the children they guard. No storage of contact PII in the app schema; the email is read on demand and shown to the admin. Scoped to school Clicks.
- No roster table, no invite change, no delivery path — the existing invite/join primitives are untouched.

## What ships with this feature

Per the triggering-feature rule:

- **ADR** — the account-email-to-admin exception (scope, disclosure, the read-from-auth RPC).
- **PROTOCOL.md** — a note on the member-email surfacing (what is read, by whom, scoped how).
- **Data model** — `docs/data-model.md`: structured names; the family-is-capture-point rule; the member-email RPC.
- **Copy** — the member disclosure ("in a school Click, the admin can see your account email for guardian verification"); the surname prompt copy.

## The open five percent

- The exact admin UI for the email-match review (a per-member list; match/mismatch surfacing).
- The joiner nudge toward the school email (how strong, where).
- Field/table/RPC names, and how the member-email RPC reads the auth layer safely.
- How co-guardianship (two guardians, one child) shows in the match view.

## Connections

- The sibling — biometric identity validation + verified status ([#797](https://github.com/carlheinmostert/myClick/issues/797), `docs/design/biometric-identity-validation-spec.md`) — closes the "is this really the child" gap and layers on this for compounding confidence.
- Feeds the controller evidence view (#782).
- Structured names ride the family-is-roster-source rule ([[project_family_is_roster_source]], ADR-0015, #496).
- Precedent for the PII exception: ADR-0040 (photographer-email in provenance).
- Issue: [#781](https://github.com/carlheinmostert/myClick/issues/781).
