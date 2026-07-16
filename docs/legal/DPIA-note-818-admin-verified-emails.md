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

## 10. International transfer

No change from the existing hosting posture; the read introduces no new
processor or destination.

## 11. Transparency

Mandatory, non-silent member-facing disclosure before the exposure can occur: in a
school Click, the admin can see the account email, and why. Ships with the surface (ADR-0046 §2.4).

## 12. Data-subject rights

Unaffected. Erasure cascades from the auth record as today; export is
unchanged. Because nothing is stored, there is nothing additional to erase, rectify, or export.

## 13. Residual risk (not solved technically, stated plainly)

An admin who has seen an address retains
it out-of-band; the disclosure is forward-only and cannot be recalled. In a large school Click this
means staff can view several hundred parent addresses — all of which the school already holds.
Mitigated by scope, disclosure, and the school DPA; not by a technical control. Accepted and recorded.

## 14. Reference

ADR-0046; precedent ADR-0040 (photographer's account email in provenance).
Design: docs/design/guardian-binding-spec.md §5.2 / §6.
