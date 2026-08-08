# DPIA note — school-admin read of members' verified account emails (#818)

*Companion to [ADR-0046](../adr/0046-school-admin-verified-email-exception.md), which records the
decision this note assesses. Flagged for the DPIA; the school workflow is already in its scope.*

> **Amended 2026-08-08 by [ADR-0057](../adr/0057-organisation-records-a-members-contact-address.md).**
> This note assesses a **read** that persists nothing, and that assessment is unchanged — the RPC it
> covers still writes nothing anywhere. But §9 (Retention) and §12 (Data-subject rights) both answer
> "none" and "nothing to erase" as facts about **myClick**, and that is no longer true of the
> product: `organisation_membership.contact_email` now stores an Organisation member's contact
> address. §5's balancing test also turns partly on storing being *more* intrusive than reading, and
> ADR-0057 answers that argument rather than ignoring it. The corrections are inline below, marked
> **AMENDED**. A separate DPIA line item is owed for the Organisation-side processing; ADR-0057 §5 is
> its input.

## Table of contents

1. [Processing operation](#1-processing-operation)
2. [Personal data processed](#2-personal-data-processed)
3. [Data subjects](#3-data-subjects)
4. [Lawful basis](#4-lawful-basis)
5. [Necessity and proportionality](#5-necessity-and-proportionality)
6. [Minimisation](#6-minimisation)
7. [Access control](#7-access-control)
8. [Recipients](#8-recipients)
9. [Retention](#9-retention)
10. [International transfer](#10-international-transfer)
11. [Transparency](#11-transparency)
12. [Data-subject rights](#12-data-subject-rights)
13. [Residual risk (not solved technically, stated plainly)](#13-residual-risk-not-solved-technically-stated-plainly)
14. [Reference](#14-reference)

## 1. Processing operation

On demand, at an admin's request, myClick reads each active member's
verified account email from the authentication layer and returns it to the admin of a **school**
Click, alongside the children that member guards in that Click. Purpose: to let the school match those
addresses against its own enrolment records and confirm that the account controlling a child's opt-in
belongs to the guardian it holds on file.

## 2. Personal data processed

Email address of an account holder (`auth.users.email`), and its
confirmed/unconfirmed status (`email_confirmed_at`). Plus the association *(this account guards this
child in this school Click)*. No special-category data: the child's biometric is E2EE and is not part
of this read; all names in the response are ciphertext the server cannot read.

## 3. Data subjects

Adult account holders who are members of a school Click (typically parents and
staff). Children are affected only indirectly, via the association — the operation exists to protect
them.

## 4. Lawful basis

Legitimate interest of the school as controller (POPIA s.11(1)(f) / GDPR Art
6(1)(f)) in verifying guardian consent for a child's biometric processing — a verification it is
separately obliged to perform (POPIA s.34-35 / GDPR Art 8). myClick is operator / processor for the
school Click. The balancing test favours processing: the school already holds every address being
matched, the alternative designs are more intrusive (they require *storing* contacts), and the
purpose is the protection of children's data.

## 5. Necessity and proportionality

The verified email is the minimum sufficient evidence. Alternatives
were assessed and rejected: unique invite links prove only that some account opened a forwardable
link, and require myClick to *store* contact data (a larger footprint); a roster upload imports
children's contact data wholesale; an email hash is trivially brute-forced by a party already holding
candidate addresses, so it offers no real protection while creating a misleading claim.

**AMENDED 2026-08-08.** The clause "and require myClick to *store* contact data (a larger footprint)"
still holds **for this processing operation** — the guardian binding needs evidence, not a durable
contact list, so reading is genuinely sufficient here and storing would genuinely be a larger
footprint for no gain. It should not be read as a general finding that reading always beats storing.
[ADR-0057](../adr/0057-organisation-records-a-members-contact-address.md) answers the general form
directly: a live read is less intrusive **only where the read is enough**, and for the Organisation
roster it is not — a live read shows an Organisation whatever the account holds now, including an
address it was never given, and it leaves the record undatable, so there is nothing to attach a
retention period or an erasure to. What the stored design adds over the read-only one is precisely
the machinery that makes those enforceable: a date, a provenance, three erasure triggers, and a
member-side objection that binds. This note's finding and that one are consistent because they assess
different operations, and the difference is whether a read alone answers the question.

## 6. Minimisation

Two columns only (`email`, `email_confirmed_at`). Scoped to active, non-closed
members of the single Click the caller administers. Unconfirmed addresses are never emitted (returned
NULL). No phone number, no postal address, no plaintext name.

## 7. Access control

Enforced server-side, fail-closed, in a single enumerated `SECURITY DEFINER`
function (`public.get_click_member_verified_emails`, migration 0081). Refused unless the caller is an
active **admin** of the Click **and** the Click's category is **school**. Peer and family Clicks are
refused (material: every account administers its own family Click). Non-members and non-admin members
are refused. Every refusal raises an error; there is no silent empty result. Enforcement is regression-
tested (supabase/tests/0081), including the structural properties (SECURITY DEFINER, STABLE, pinned
search_path, no anon EXECUTE).

## 8. Recipients

The admins of that one school Click. No other member, no other Click, no third party,
and no myClick staff console. The operation has no send path — myClick delivers nothing to anyone.

## 9. Retention

**None.** The read persists nothing: no email or contact data is written to the
application schema (no table, no column, no roster, no cache, no log). The function is STABLE and
performs no write. The address exists only in the admin's session response. The underlying auth
record's retention is unchanged (account soft-delete 30 days, then hard delete cascading to all
application data).

**AMENDED 2026-08-08.** "None" is still correct **for this read**. Two clauses around it are not.

- **"no table, no column, no roster"** is written as a fact about the application schema. It is now
  false of the schema: `organisation_membership` carries `contact_email`, its provenance, the date
  it was obtained and the date the member objected
  ([ADR-0057](../adr/0057-organisation-records-a-members-contact-address.md), migration 0112).
  Retention there is the lifetime of the membership row, and shorter in three cases that erase in
  the same transaction as the event — admin removal, account closure, and the member's own
  objection. There is deliberately no index on the address and no second copy: in particular it
  never enters `audit_log`, which no RPC can erase.
- **"account soft-delete 30 days, then hard delete cascading to all application data"** describes a
  job that **has never been built**. The FK cascade is correct (`auth.users` → `public.account` →
  `organisation_membership`, both `ON DELETE CASCADE`) and nothing triggers it: five `pg_cron` jobs
  run on staging and none purges accounts, and no function in the repo deletes an account row. That
  is why `close_account` was changed to erase the Organisation-held address **immediately**, in the
  same transaction that stamps `closed_at`, rather than relying on a window that never closes. The
  hard delete is recorded as owed in ADR-0057 §8.

## 10. International transfer

No change from the existing hosting posture; the read introduces no new
processor or destination.

## 11. Transparency

Mandatory, non-silent member-facing disclosure before the exposure can occur: in a
school Click, the admin can see the account email, and why. Ships with the surface (ADR-0046 §2.4).

## 12. Data-subject rights

Unaffected. Erasure cascades from the auth record as today; export is
unchanged. Because nothing is stored, there is nothing additional to erase, rectify, or export.

**AMENDED 2026-08-08.** Unaffected **by this read**, which still stores nothing. Product-wide there
is now something to erase, and there is a mechanism for it, which is the substantive change a DPIA
reader should note:

- **Access.** The address an Organisation holds for a member appears on that member's own console
  screen, with its provenance and its date, whether or not they are an admin.
- **Rectification and erasure.** `forget_my_organisation_email(organisation default null)` — one
  Organisation or all of them. Immediate, in-transaction, and it stamps the objection.
- **Objection (POPIA s.11(3) / GDPR Art 21).** The same act, and it is **binding forward**: while
  the stamp stands, no Organisation-side writer may record an address for that member — not an
  invitation accept, not an admin reinstatement, not a future writer, because the constraint makes
  recording over a standing objection require clearing it in the same statement, and only the
  member's own `record_my_organisation_email` may do that. This is deliberately the mechanism that
  carries the weight an in-app consent ceremony would otherwise have carried; the founder decision
  of 2026-08-06 was that no such ceremony is needed for using an address for email and account
  purposes.
- **Erasure also happens without the member asking**, at the two moments the purpose ends: an admin
  removing them, and the member closing their account.

Export (`export_my_data`) does not yet include this column. Noted as owed rather than claimed.

## 13. Residual risk (not solved technically, stated plainly)

An admin who has seen an address retains
it out-of-band; the disclosure is forward-only and cannot be recalled. In a large school Click this
means staff can view several hundred parent addresses — all of which the school already holds.
Mitigated by scope, disclosure, and the school DPA; not by a technical control. Accepted and recorded.

## 14. Reference

ADR-0046; precedent ADR-0040 (photographer's account email in provenance).
Design: docs/design/guardian-binding-spec.md §5.2 / §6.
