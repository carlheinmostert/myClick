# DPIA note — school-admin read of members' verified account emails (#818)

*Companion to [ADR-0046](../adr/0046-school-admin-verified-email-exception.md), which records the
decision this note assesses. Flagged for the DPIA; the school workflow is already in its scope.*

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

> **Amended 2026-08-08.** The "storing is a larger footprint than reading" argument stands **for this
> operation** and is not withdrawn: reading is less intrusive wherever the read is sufficient. It is
> not a general rule, and
> [ADR-0057](../adr/0057-organisation-records-a-members-contact-address.md) is the case where
> reading is *not* sufficient — a live resolution would silently show an Organisation an address the
> member never gave it, which is a worse outcome than a dated, visible stored value. Different
> operation, different balance, assessed separately.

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

**None, for this processing operation.** The read persists nothing: this function writes no email or
contact data to the application schema (no table, no column, no roster, no cache, no log). It is
STABLE and performs no write. The address exists only in the admin's session response. The underlying
auth record's retention is unchanged (account soft-delete 30 days, then hard delete cascading to all
application data).

> **Amended 2026-08-08.** The parenthetical above once read as a claim about the whole schema. It is
> now a claim about this function. A **separate** processing operation —
> [ADR-0057](../adr/0057-organisation-records-a-members-contact-address.md) — stores an
> Organisation member's address on `organisation_membership`, with retention equal to the lifetime of
> the **account**: closing the account erases it in every Organisation immediately; being removed
> from an Organisation does not. That operation is out of scope for this note, needs its own
> assessment, and **carries an unmet data-subject-rights obligation recorded in ADR-0057 §8**.

> **Amended 2026-08-18.** Two statements in the 2026-08-08 amendment above are no longer accurate.
> The first was overtaken four days after it was written and this note was not updated at the time;
> the second is a material change to the retention position and is the reason for this amendment.
>
> **The membership copy — corrected.** "Being removed from an Organisation does not [erase it]"
> ceased to be true on 2026-08-14, when
> [ADR-0059](../adr/0059-removing-an-organisation-member-deletes-the-record.md) made removal
> **delete the `organisation_membership` row outright**, taking the recorded address with it.
> Removal is now an erasure of that copy rather than the exception to one.
>
> **The audit copy — the material change.** The same change writes the removed member's recorded
> address into the **audit** record, so that the entry can still say who it was about once the
> membership row is gone. Since migration `0133` (founder decision A41, taken 2026-08-15) there is a
> single audit log, `public.audit_log`, and the address sits in the detail of the
> `organisation.member_removed` row at `audience = 'organisation'`. **Retention of that copy is not
> bounded by the lifetime of the account.** No RPC deletes an audit row, no scheduled job deletes
> one, and `close_account` does not reach the audit log. **The address is retained indefinitely,
> until a retention policy is decided.** That period is owed, is deliberately not invented, and is
> backlogged as A42 (ADR-0059 §5, as amended). Nothing in this note should be read as stating a
> period, because none has been set.
>
> **The basis for retaining it** is the carve-out settled by founder decision on 2026-08-17 and
> recorded in [ADR-0057 §8](../adr/0057-organisation-records-a-members-contact-address.md#8-what-is-owed-the-members-own-view-of-it-and-their-erasure-right):
> erasure clears the **transactional** environment; the **audit** environment is retained
> deliberately, for child-safety traceability and evidence, is never used to populate a list, and is
> never used to contact anybody. ADR-0059 §5 names the applicable financial-records retention as the
> ceiling against which the eventual period must be set, rather than convenience.
>
> **Scope of the audit copy, as built.** Exactly one function writes an address into the audit log
> (`remove_organisation_member`); no other audit action carries one, and an invitee's address does
> not land there. It is null where the Organisation had nothing on record. It is read by that
> Organisation's admins through `list_organisation_audit_log`, and by the operator, who reads the
> table directly. It is captured at write time and never updated.
>
> **A caution on the parenthetical in this section's opening paragraph.** "Account soft-delete 30 days, then hard
> delete cascading to all application data" describes an intended lifecycle, not a running one: no
> function, migration or scheduled job in this repository deletes an account row, so nothing triggers
> that cascade. `close_account` clears `organisation_membership.contact_email` in the same
> transaction that stamps `closed_at` for exactly that reason. This assessment should not lean on the
> 30-day hard delete until it exists.
>
> **This processing operation (#818) is itself unaffected.** The verified-email read still persists
> nothing; none of the above arises from it.

## 10. International transfer

No change from the existing hosting posture; the read introduces no new
processor or destination.

## 11. Transparency

Mandatory, non-silent member-facing disclosure before the exposure can occur: in a
school Click, the admin can see the account email, and why. Ships with the surface (ADR-0046 §2.4).

## 12. Data-subject rights

Unaffected **by this operation**. Erasure cascades from the auth record as today; export is
unchanged. Because this read stores nothing, there is nothing additional to erase, rectify, or export
on account of it.

> **Amended 2026-08-08.** This no longer generalises to the schema.
> [ADR-0057](../adr/0057-organisation-records-a-members-contact-address.md) stores an address, and
> a stored address does carry something to erase and to rectify. A member-facing erasure right for it
> is **owed and not yet built** (ADR-0057 §8); until it ships, the only erasure is closing the
> account, which clears the address in every Organisation immediately.

> **Amended 2026-08-18.** The amendment above described an erasure right as "owed and not yet built"
> and named closing the account as the only route. Both halves have moved, and a third fact has to be
> stated because it is the one a data subject would be misled by.
>
> **The mechanism, decided rather than deferred.** ADR-0057 §8 was **superseded on 2026-08-17 by
> founder decision**. Erasure of an Organisation-recorded address is **asked for, not self-served**:
> the member asks the Organisation and an administrator removes them, which since
> [ADR-0059](../adr/0059-removing-an-organisation-member-deletes-the-record.md) deletes the
> membership row and the address on it. There is no standing objection, no objection table and no
> write guard, and accepting a fresh invitation records the address again as consent freshly given.
> There is no member-facing console for any of it, because members do not get one. **The accepted
> limit is recorded in ADR-0057 §8 and is repeated here rather than softened: a member whose
> Organisation will not act has no in-product route today.** Closing the account remains available
> and still clears the address in every Organisation the person is still a member of, immediately.
>
> **The audit copy is outside every erasure route above, and that is deliberate.** Removal writes the
> member's recorded address onto the `organisation.member_removed` audit row (ADR-0059 §4, as
> amended); since migration `0133` that row is in `public.audit_log`. No RPC, no job and no account
> closure deletes it, so it is **retained indefinitely until a retention policy is decided** — owed,
> not invented, backlogged as A42. The basis is the transactional / audit carve-out set out in §9
> above. **Rectification** does not apply to it in the ordinary sense either: the value is captured
> at write time as a record of what was held then, and the log is append-only.
>
> **What must therefore be said to a data subject** exercising erasure against an Organisation is
> that the live record goes and the audit record does not, with the reason. ADR-0057 §8 makes this a
> rule on the product's copy: **it must never promise that anything is forgotten everywhere.**
>
> **This processing operation (#818) is itself unaffected**: it stores nothing, so it adds nothing to
> erase, rectify or export.

## 13. Residual risk (not solved technically, stated plainly)

An admin who has seen an address retains
it out-of-band; the disclosure is forward-only and cannot be recalled. In a large school Click this
means staff can view several hundred parent addresses — all of which the school already holds.
Mitigated by scope, disclosure, and the school DPA; not by a technical control. Accepted and recorded.

## 14. Reference

ADR-0046; precedent ADR-0040 (photographer's account email in provenance).
Design: docs/design/guardian-binding-spec.md §5.2 / §6.
