# Organisation Portal — Slice 1 design

*Status: Draft for founder review (2026-07-27). Records the design agreed in the workshop session on the online organisation portal: an Organisation as a first-class commercial entity, bulk seats, a shared Flow pool, school-sponsored parent receive licences, and the salesperson commission relationship. Slice 1 is the data model and RPC surface only — no portal UI, no email delivery, no live payments. Closes the school/bulk seat pricing follow-up recorded as owed by [ADR-0042](adr/0042-flow-pricing-photographer-metered.md), and supersedes the founding brief §5 claim that a school "doesn't need special infrastructure, special pricing, or special engineering". **Amended 2026-08-13 (A22/A23):** Organisation cohort (unaddressed / reusable) join links are retired — see [Flows](#5-flows) "Inviting parents" and [ADR-0058 §2.2](adr/0058-addressed-invitations-and-per-photographer-flow.md#22-organisation-cohort-join-links-are-retired).*

## Table of contents

1. [What slice 1 is](#1-what-slice-1-is)
2. [What already exists and is reused](#2-what-already-exists-and-is-reused)
3. [Decisions taken in this session](#3-decisions-taken-in-this-session)
4. [The entity model](#4-the-entity-model)
   - [4.1 Organisation](#41-organisation)
   - [4.2 Organisation membership](#42-organisation-membership)
   - [4.3 Seats](#43-seats)
   - [4.4 The organisation Flow pool](#44-the-organisation-flow-pool)
   - [4.5 Sponsored receive entitlement](#45-sponsored-receive-entitlement)
   - [4.6 Salesperson and commission](#46-salesperson-and-commission)
5. [Flows](#5-flows)
6. [The metering change](#6-the-metering-change)
7. [Authentication on the web](#7-authentication-on-the-web)
8. [What is deliberately not in slice 1](#8-what-is-deliberately-not-in-slice-1)
9. [Documents this work owes](#9-documents-this-work-owes)
10. [Risks](#10-risks)
11. [Implementation notes](#11-implementation-notes)

## 1. What slice 1 is

An organisation — in practice a school — needs to buy licences in bulk under one payment relationship, invite its people, hand them seats, take seats back, top up its Flow, and have a salesperson earn a recurring share of what it spends.

That is at least five projects. Slice 1 is the foundation all of them stand on: **the Organisation entity, its membership, its seats, its Flow pool, and the sponsored receive arm — as data model and RPCs, exercised by tests rather than by a browser.** No portal screens, no outbound email, no live payment processor. Money is stubbed: an organisation's subscription is reconciled through the existing provider-agnostic path with the `web` provider and no card is charged.

The value of drawing the line here is that everything downstream — the portal UI, the invitation emails, the Stripe integration, the commission payouts — becomes a thin layer over a foundation that is already correct, rather than four features each inventing their own half of it.

## 2. What already exists and is reused

Substantially more of this is built than it first appears. The billing layer was designed and then deliberately parked by [ADR-0012](adr/0012-capture-eligibility-vs-billing-licence.md), which decoupled capture eligibility from the billing licence so recognition could ship while monetisation stayed unresolved. That parked machinery is what slice 1 switches on.

| Existing thing | What it already does | How slice 1 uses it |
|---|---|---|
| `subscription` | Provider-agnostic billing entitlement owned by one account. Carries `provider` (`apple_iap` / `web` / `invoice`), `external_ref`, `paid_seat_count`, `tier`, `renews_at`, `trial_ends_at`. Owner is immutable on conflict. | Gains an optional organisation owner. The `web` provider is the org path. |
| `sync_subscription` | Idempotent reconcile keyed on `(provider, external_ref)`; mints missing paid seats and reclaims surplus **unassigned** seats, never one in use. | Reused as-is for org seat counts, with an org-scoped sibling for admin callers. |
| `licence` | One assignable seat. `kind` (`free_personal` / `paid`), owned by the buyer, assigned to at most one assignee. | The seat. Gains a product axis (below). |
| `assign_licence` / `accept_licence` / `revoke_licence` / `transfer_licence` | Owner-gated assign, assignee-gated accept, owner-gated revoke and re-assign. All idempotent. | The whole seat lifecycle, and the signatures do not change. Three of the four gain one line: releasing the sponsorship riding on a seat when it is freed or re-pointed (§4.3). |
| `stream_entitlement` | Per-account receive entitlement. `status` (`active` / `trial` / `lapsed` / `none`), `source` (`own_subscription` / `family_shared`), trial timestamps. | Gains a third source: organisation sponsorship. |
| `_stream_entitlement_admits` | The predicate the delivery gate consults. Admits active, in-window trial, or the latent-trial arm. Denies lapsed and expired-trial. | Unchanged in shape; the new source resolves to `active`. |
| `fetch_stream_blob_ciphertext` | The delivery gate. Per [ADR-0042](adr/0042-flow-pricing-photographer-metered.md) the Flow meter ticks here, once per recipient per photo, debited to the publisher. | Gains pool resolution: personal or organisational. |
| Passkey edge functions | Registration, login, listing, deletion, recovery. Relying party is locked to `myclick.camera`. | The portal's sign-in, unchanged. |

Two things genuinely do not exist. There is **no organisation concept anywhere** — a subscription is owned by a human account, so a school's licensing dies with whoever's Apple ID bought it. And there is **no outbound email** of any kind; the only push channel in the backend is Apple push notifications.

## 3. Decisions taken in this session

Recorded so the spec does not have to re-argue them.

1. **The Organisation is a commercial entity, outside the encryption boundary.** It is not a Click. A Click is group-keyed and server-blind by design; billing is the opposite — the server must read it, invoice against it, and survive the departure of any individual admin. Keeping them separate preserves the invariant that ~~the server never learns who is in which class~~. **Amended 2026-08-18 by founder decision ([ADR-0063](adr/0063-managing-clicks-from-the-organisation-console.md) Decision 1):** the first three sentences stand; the last clause is narrowed. A Click created or renamed from a surface that supplies a name in readable form — the web console — carries that name readably, and a name like "Grade 3 Photos" does say something about which children are in which class. The server still never learns *who* is in it: member names, person names, faces, embeddings and photographs are all exactly where they were, and a Click named on a phone keeps its sealed name. The change is forward-only — the server cannot decrypt an existing Click's sealed name, so no migration can give an existing Click a readable one.
2. **A seat is the licence to perform a role, not the grant of the role.** An org photographer seat makes someone licensed to be a photographer. Which Clicks they may actually shoot under is still the per-Click request-and-approve flow of [ADR-0025](adr/0025-photographer-role-request-and-approve.md), inside the app, approved by whoever runs that Click. The portal never grants capture rights directly.
3. **Schools may sponsor their parents' receive licences.** A school can buy Streaming seats and assign them to parent accounts, using the same seat machinery as staff seats. Parents are invited from the portal.
4. **Sponsorship is account-scoped, and we accept the consequence.** The receive entitlement is per account, not per Click, so a sponsored parent's whole myClick receives — including their own peer and family Clicks, not only the school's photos. We are not building Click-scoped entitlements to prevent that. It is a much smaller build, and "your school's licence covers your whole myClick" is a better line than the alternative.
5. **The organisation pools the Flow pack, not the allowance.** *(Amended 2026-08-09. This principle previously read "the organisation is the Flow pooling unit"; [ADR-0055](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.3 was reversed in part and this follows it.)* [ADR-0042](adr/0042-flow-pricing-photographer-metered.md) pools Flow across a household via Apple Family Sharing, capped at six. A school is not a household and has more than six staff, so it needs something of ours — but that something is the **prepaid pack only**. Each assigned photographer seat's 200 GB belongs to the account holding it and no colleague can spend it; the organisation's pack is a single global balance drawn on after a photographer's own allowance runs out, with no per-photographer carve-outs. Exhaustion and the warning-grace-pause ladder are therefore per photographer. **The code written against the superseded principle pools by organisation and is now wrong** — see ADR-0055 §4.
6. **No published price curve. A discount is a field only the operator can set.** Set through a backend function that is not granted to `authenticated`. Commission is calculated after the discount.
7. **Commission is a default rate with a per-organisation override, on net revenue after processor fees, applied to all organisation spend including Flow top-ups.** It continues for as long as the organisation pays.
8. **The salesperson is a mutable assignment.** Accrual records are immutable history; reassigning or removing a salesperson affects future periods only and never rewrites what has already been earned. An organisation with nobody assigned accrues to nobody.
9. **Organisation purchase happens on the web, not through Apple.** Consumers continue to buy through in-app purchase. The basis is Apple's enterprise-services carve-out for software sold directly to organisations for their staff. This is a judged position, not a certainty — see [Risks](#10-risks).
10. **Launch market is South Africa, in rand.** The recommended processor is Stripe, chosen for ZAR support and because Stripe Connect gives automated commission payouts later without building a payments system twice. Not implemented in slice 1.

## 4. The entity model

### 4.1 Organisation

A plain commercial record the server can read in full. No ciphertext, no group key, no relationship to any Click.

*Amended 2026-08-18 ([ADR-0063](adr/0063-managing-clicks-from-the-organisation-console.md) Decision 1). The sentence above describes the Organisation **record**, and as a description of that record it stands unchanged — it still holds no ciphertext and no group key, which is what the `public.organisation` table comment says and goes on saying. What it must no longer be read as is a promise about the company: myClick can read the name of a Click that was named from the web console. Whether the Organisation record gains a link to a Click at all is ADR-0063 Decision 3, which is **still open**; if it is answered, this is the table it changes.*

| Field | Purpose |
|---|---|
| `id` | Primary key |
| `name` | Plain text. This is a business name, not PII of a child, and the server needs it to invoice |
| `billing_email` | Where invoices and receipts go |
| `discount_percent` | Operator-set, default zero. Applied to invoices before commission is computed |
| `salesperson_account_id` | Nullable. The currently assigned salesperson |
| `commission_rate_override` | Nullable. Falls back to the platform default rate |
| `state` | `active` / `suspended` / `closed` |
| `created_at`, `created_by` | Provenance. `created_by` is the salesperson or operator who opened it |

An organisation **owns subscriptions**. The existing `subscription.owner_id` (an account) stays for personal purchases; a nullable `organisation_id` is added, and exactly one of the two is set. The owner-immutability guard that already protects `sync_subscription` extends to the organisation column.

### 4.2 Organisation membership

One row per person in the organisation. Deliberately thinner than Click membership, because it carries no cryptographic meaning.

| Field | Purpose |
|---|---|
| `organisation_id`, `account_id` | The pair, unique |
| `role` | `admin` (manages people, seats, billing) or `member` |
| `state` | `active` / `removed` |
| `joined_at`, `removed_at` | Lifecycle stamps |

A member is not automatically a seat holder. Membership says you belong to the organisation; a seat says what you are licensed to do.

There is no `invited` state, and that follows from the invitation being a bearer token (§5). A token names nobody, so there is no account to write an `invited` row for — the membership row is minted at accept time from the authenticated caller. The question "who have we invited and not heard back from" is answered by the outstanding rows in `organisation_invitation`, not by half-joined members. For the same reason there is one `joined_at` stamp rather than an `invited_at` / `accepted_at` pair: for a token join those are the same instant.

### 4.3 Seats

Seats reuse `licence` rather than introducing a parallel entity. The existing `kind` column carries the free-versus-paid axis (`free_personal` / `paid`), which is orthogonal to *what the seat entitles you to*, so a second column is added rather than overloading the first:

- `licence.product` — `photographer` (the R99 licence: shoot, publish, Streaming included, 200 GB of Flow contributed to the pool) or `streaming` (the R49 receive-only licence).

All four seat functions need an ownership predicate that understands organisations: `is_licence_owner` currently compares against `auth.uid()`, and must also admit an organisation admin acting for a licence its organisation owns.

**They also need a behavioural change, and this was originally missed.** An earlier draft of this section said `assign_licence`, `accept_licence`, `revoke_licence` and `transfer_licence` need none. That was true only while every seat was a capture seat. Once a seat can fund a *receive entitlement*, freeing or re-pointing one has to free the entitlement riding on it — and none of those functions touches `stream_entitlement`, there is no trigger on `licence`, and the delivery gate's predicate reads entitlement `status` alone. Left alone, revoking a sponsored seat and re-sponsoring from it lets **one billed seat back an unlimited number of live entitlements**, and transferring one leaves the *old* assignee entitled as well as the new one. `assign_licence` re-pointing an already-assigned seat is the same hole.

So returning a seat to the pool is two facts, not one: the seat is unassigned, **and** the sponsorship riding on it is released. All four paths route through a single shared helper so there is one implementation of "the entitlement follows the seat" and no path can drift from the others.

The product axis has a second consequence that has to be closed in the same breath. The capture-licence rule grants capture on any `paid` seat assigned to an account, with no product predicate, and the accept half of the photographer role is granted to every authenticated caller and gated only on Click membership. The moment a `streaming` seat exists, a sponsored parent admitted to any Click could self-grant capture — a receive-only R49 licence buying the R99 photographer role. The predicate gains a `product = 'photographer'` requirement on its paid arm. Removing that line re-opens a privilege escalation; it is not tidying.

Once released, a revoked seat is re-assignable the same day.

### 4.4 The organisation Flow pool

One pool per organisation, replacing the household pool that Apple Family Sharing provides for consumers.

| Field | Purpose |
|---|---|
| `organisation_id` | The pool's owner |
| `period_start`, `period_end` | The current monthly window |
| `bundled_gb` | Derived: 200 GB per active, assigned photographer seat |
| `consumed_gb` | Ticked by the delivery gate |
| `pack_balance_gb` | Prepaid Flow Expansion Pack balance, drawn down only after the bundle is spent |
| `pack_expires_at` | The roughly twelve-month runway on packs |

The overflow behaviour of [ADR-0042](adr/0042-flow-pricing-photographer-metered.md) §2.5 is inherited without change and is not re-decided here: warnings at about 80% and 90%, then a grace window, then **new publishing pauses** — capture always keeps working, already-published photos stay live, and nothing on any device is lost.

Two properties matter and should be stated plainly, because both will surface as support questions. Flow is consumed by the *organisation*, so one photographer can exhaust the pool for everybody. And the pool is what the portal's most important screen shows — not the user list. A school publishing a sports day to four hundred parents will watch that number move.

### 4.5 Sponsored receive entitlement

`stream_entitlement.source` already carries `school_sponsored` — it was added in migration 0042, along with a `sponsoring_click_id` that was never used. No new enum value is needed. The only new column is a nullable `sponsoring_organisation_id`, because sponsorship is organisation-level rather than Click-level; `sponsoring_click_id` stays unused.

This is the one place in slice 1 that loosens an existing security posture, and it deserves the scrutiny. Today `sync_stream_subscription` is **self-scoped** — the caller writes its own entitlement and nobody else's. Sponsorship requires an organisation admin to light up a *different* account's entitlement. The new RPC must therefore be gated on the caller being an admin of an organisation that owns an unassigned `streaming` seat, and it must write only the entitlement of the account that seat is assigned to. Nothing else about the entitlement table becomes writable by a third party.

Precedence, when more than one basis exists:

1. An own active subscription wins. A parent who already pays is not downgraded to a sponsored seat, and the school is not billed for someone who is already a customer.
2. Otherwise organisation sponsorship makes the entitlement `active`.
3. Otherwise the existing trial and latent-trial arms apply unchanged.

When sponsorship ends — the school removes the parent, or stops paying — the entitlement falls back down that list. If the parent has their own subscription they never notice. If they do not, they lapse. Photos they have already downloaded are theirs regardless; that is the forward-only rule the product states everywhere else.

**How the parent finds out: silently in the app, and by email.** Founder decision, 2026-07-27. There is no interactive prompt, no modal, nothing that turns a school's administrative act into an interruption the parent has to dismiss. But something is owed to them — an explanation of what happened and who did it — and it goes by email, because the person whose school-funded receive licence just ended is exactly the person who may not have the app open, or installed.

Slice 1 has no email provider; none exists anywhere in the backend. So slice 1 does the honest half: when any path frees a sponsored seat, it **enqueues a durable owed-notice row** naming the account, the organisation, the seat and the actor. Slice 2's email delivery drains that queue. No SMTP call is invented in slice 1, and the requirement is not quietly dropped either. The outbox is a faithful copy of the two APNs outboxes already in the schema — the same lifecycle columns, states, indexes and re-arm-rather-than-duplicate semantics — with three deliberate differences: it is keyed on the *account* rather than a device (a device-keyed row would silently not exist for exactly the people who need this one), it carries a `channel` column constrained to `email` alone rather than pretending to support channels we cannot send, and it holds **no email address**. Resolving an address means reading `auth.users`, which is a posture decision with its own sign-off, and it belongs to the slice that actually sends.

The notice is owed only when something actually lapsed. A parent who pays for themselves keeps their own entitlement untouched when the school withdraws its seat, and telling them their sponsorship ended would be a support ticket we manufactured.

### 4.6 Salesperson and commission

A registered account can be flagged as a salesperson. That flag is operator-set, never self-serve.

| Entity | Shape |
|---|---|
| `salesperson` | `account_id`, `default_rate_percent`, `state`, `created_at` |
| `commission_accrual` | `organisation_id`, `salesperson_account_id`, `period_start`, `period_end`, `net_revenue`, `rate_percent`, `amount`, `created_at`. **Immutable once written** |
| `commission_payout` | `salesperson_account_id`, `period_covered`, `amount`, `paid_at`, `reference`, `method`. Manual in slice 1 by construction — there is no payment rail yet |

The accrual is a historical fact: it records the rate and the revenue at the time it was computed, so a later rate change or salesperson reassignment cannot retroactively rewrite it. `organisation.salesperson_account_id` is current state; accruals are the ledger. Removing a salesperson stops future accruals without touching past ones, and reassigning points future accruals at somebody else.

A salesperson may create an organisation and invite its first administrator. That is the only privileged act the role carries — it grants no visibility into any Click, any roster, any photo, or any other organisation.

## 5. Flows

**An invitation is a link, and the invitee does not need an account.** Founder decision, 2026-07-27. This is the same flow a Click invite already uses, and it is mirrored from that machinery rather than invented a second time: an admin mints an invitation scoped to one organisation and one offered role, and gets back a token. Whoever holds the link follows it, installs the app or opens the portal, **registers if they have not already**, and then presents the token. The invitation row names nobody — no email column, no account id, no `accepted_by` — and the binding happens exactly once, at accept time, from the authenticated caller.

That replaces an earlier design in which an admin invited an existing account by id. It could not express the case that matters most: a school inviting four hundred parents, most of whom have never installed myClick. There is nothing to point an account id at.

The mechanics carried over from the Click invite are the row id being the token, deny-all access through RPCs only, a silent preview and a loud accept that check the identical liveness rules, redemption counted only on a genuinely new join, and idempotent revoke. What is deliberately left behind is the Click's cryptographic scaffolding — sealed inviter names, identity-key wrap targets, the pending-name path, and the `Click <id-stub>` name placeholder. An organisation has no group key, and its name is plaintext business information, so the preview returns the **real** name. Two rough edges are fixed rather than inherited: an invitation defaults to single-use (the Click's equivalent field is enforced but never written), and minting and revoking carry the same admin gate, so nobody can create a link they cannot kill.

**It is still a two-sided grant.** The admin's act is minting a scoped invitation; the invitee's act is presenting the token. Nobody is dropped into a role without doing something themselves. What changed is only that the propose half no longer has to name a person who may not exist yet.

**Opening an organisation.** A salesperson (or the operator) creates the organisation and mints an invitation for the first administrator, then sends them the link. Nothing else is provisioned until they accept.

**The administrator arrives.** They follow the link, sign in or register — passkey if they have one, emailed link if not, then offered a passkey — and present the token. Their membership is created `active`. They can now manage people, seats and billing.

Because every RPC including the preview requires an authenticated caller, the token has to survive the sign-in detour. iOS already solves this for Click invites with a Keychain-backed pending-invite store; the portal needs the same durability in its own storage, or a meaningful share of invitees will lose the link between tapping it and finishing registration.

**Buying seats.** The administrator chooses a photographer seat count and a streaming seat count. That reconciles the organisation's subscription through the existing idempotent path, which mints the seats. Surplus seats are reclaimed only if unassigned.

**Inviting staff.** The administrator mints a single-use invitation and sends the link. Once the person has joined, the administrator assigns them a photographer seat and they accept it. They are now licensed. They are **not yet** a photographer in any Click — they request that inside the app and a Click admin approves it. A photographer seat is also the *only* seat that confers capture: a streaming seat never does, anywhere.

**Inviting parents.** The same path — an **addressed** invitation (not a reusable cohort link; those are retired as of A22/A23, 2026-08-13 — see [ADR-0058 §2.2](adr/0058-addressed-invitations-and-per-photographer-flow.md#22-organisation-cohort-join-links-are-retired)), and a streaming seat. On sponsorship their receive entitlement becomes active with source `school_sponsored`. Their child's enrolment and Click membership remain entirely in the app, on the parent's own phone, because Click admission distributes a group key from an admin device and the server cannot do it. This is the seam that must not feel like two separate onboardings — the invitation has to carry the parent through both halves or a meaningful share of them will drop out between the web and the app.

**Removing someone.** The administrator removes the membership. The seat returns to the pool — meaning both that it is unassigned and that any sponsorship riding on it is released. A photographer loses the licence but keeps whatever Click memberships they hold; those are governed by Click admins, not by the organisation, and removing them is a separate act with its own key rotation. A sponsored parent's entitlement falls back per the precedence list, silently in-app, with an email owed to them.

A removed account cannot walk back in on an old link. **Amended 2026-08-14 by [ADR-0059](adr/0059-removing-an-organisation-member-deletes-the-record.md) — the mechanism changed and the guarantee narrowed.** Removal now **deletes** the membership row, so there is no `removed` state left for `accept_organisation_invitation` to refuse on. What refuses the old link instead is that **removal cancels it**: every live invitation addressed to the address the Organisation had on record is revoked in the same transaction. That is **not total** — a member who joined with no confirmed address has nothing to match on, and their old link survives the removal. A fresh invitation, minted after the removal, is now the *only* way back — the administrator'''s act of minting it is the readmission decision, `reinstate_organisation_member` is retired, and the two-sided discipline still holds.

## 6. The metering change

Today the delivery meter debits the publisher. With an organisation pool it must first ask which pool the publisher draws from:

- If the publisher holds an active `photographer` seat owned by an organisation, the tick debits **that organisation's** pool.
- Otherwise it debits their personal or household allowance, exactly as now.

If a publisher somehow holds both, the organisation pool is debited when the photo is published into a Click that the organisation's seat is funding. The simple version — organisation seat wins — is what slice 1 implements, and the ambiguity is noted rather than engineered around.

This is a change to the gate RPC, not to the portal, and it is the single most delicate piece of slice 1. It sits on the hot path of every photo delivery, it must stay idempotent per recipient per photo, and getting it wrong either bills the wrong party or fails to bill at all.

## 7. Authentication on the web

The passkey relying party is locked to `myclick.camera`, with the expected origin `https://myclick.camera`, and the iOS app already declares that associated domain. A school administrator's phone passkey therefore signs them into the portal with no new credential and no new registration ceremony.

Two consequences. The portal should be served from the **apex origin** — a path such as `myclick.camera/portal` — rather than a subdomain, because a subdomain changes the origin and would need adding to the expected-origin allowlist even though the relying party ID would still cover it. And the sign-in screen cannot assume a passkey exists: creating one requires first proving identity, so the flow is passkey, or emailed one-time link, then an immediate offer to create a passkey on that device.

## 8. What is deliberately not in slice 1

- **Portal UI.** Slice 1 is exercised by tests.
- **Outbound email — the delivery only.** This is the line most easily misread, so it is worth being precise. Slice 1 ships **token invitations in full**: an admin mints one, gets a link back, and anybody holding that link can register and join. It also ships the **owed-notice queue** for a sponsorship lapse, with the row written at the moment the seat is freed. What slice 1 does not ship is the thing that carries either of them to a human inbox — there is no email provider in the backend at all. Until slice 2 adds one, an administrator copies the invitation link out of the portal and sends it themselves, and the notice queue accumulates rows that nothing drains.
- **Resolving an email address.** The owed-notice row keys on an account, never an address. Reading `auth.users` to find the address is the deferred delivery function's job, and it is a posture decision with its own sign-off rather than an implementation detail.
- **Live payments.** The subscription is reconciled with the `web` provider and no card is charged.
- **Commission payouts.** Accruals are computed and recorded; paying them is manual and outside the system.
- **Click-scoped entitlements.** Explicitly rejected in [decision 4](#3-decisions-taken-in-this-session).
- **A published volume price curve.** Operator-set discount only.

## 9. Documents this work owes

Under the project rule that a feature ships its own brand and protocol updates rather than deferring them, these belong to this work and land with it:

- **Founding brief §5** states that a school "doesn't need special infrastructure, special pricing, or special engineering" and that its install is one Apple ID on a marketing iPad. That is now false in every particular and needs rewriting to the organisation model.
- **Founding brief §14** revenue projection needs rebasing off the R99 photographer licence, the R49 streaming licence, sponsored parent seats, and the commission share.
- **[ADR-0042](adr/0042-flow-pricing-photographer-metered.md)** recorded school and bulk seat pricing as an owed follow-up. This design closes it.
- **A new ADR** — the next free number is 0055 — recording the organisation as a commercial entity outside the encryption boundary, the organisation Flow pool, and the sponsored receive arm. Per the protocol-spec-first rule this lands before the implementation.
- **`data-model.md` §6** gains the organisation entities alongside the existing commercial ones.

## 10. Risks

**Apple.** Selling organisation licences on the web that unlock capability inside an iOS app is judged to fall under the enterprise-services carve-out for software sold directly to organisations for their staff, with consumers continuing to buy through in-app purchase. This is a considered position and the founder has priced it in, but it remains an App Review judgement call that could cost a release. The mitigation is that the consumer path never leaves in-app purchase, so a wrong call is contained to the organisation flow.

**The web-to-app seam.** A parent invited from the portal is halfway onboarded — they have an account and a licence, but their child is not enrolled and they are not in a Click. If the invitation does not carry them across that seam, schools will report that parents "signed up but see nothing".

**The sponsorship write.** Letting one account light up another's entitlement is the first breach of a self-scoped posture. It needs the tightest review in slice 1.

**The seat and the entitlement drifting apart.** Every path that frees or re-points a seat has to release the sponsorship riding on it, and the first draft of this design assumed the existing seat functions already did. They did not, and nothing structural would have caught it: there is no trigger on the seat table, the delivery gate reads entitlement status alone, and each individual function looked correct in isolation. A single shared helper is the mitigation, but the risk is that a *fifth* path gets added later and forgets to call it. Anything new that writes `licence.assignee_id` goes through the helper.

**A bearer token is a live credential.** An organisation invitation is authorised by possession alone, so a leaked link is a way into the organisation until it expires or is revoked. The mitigations are the ones the Click invite already relies on — unguessable ids, an expiry, single-use by default, and an admin-gated kill switch — plus one specific to this write-up: the token is never placed in the audit log, which more eyes can read than the invitation itself.

**Pool exhaustion by one person.** One enthusiastic photographer can pause publishing for an entire school. The warnings inherited from ADR-0042 are per-pool, not per-person, so a school with several photographers gets a single shared signal.

## 11. Implementation notes

- **Migration ordinals run 0104 to 0109.** 0099 is the next *unused* number on this branch and is not free: `feat/a-b-automated-testing` already claims 0099 to 0101, is based on and targets `staging` exactly as this work does, and is unmerged, so both branches would land colliding ordinals in one directory. The ordinal checker fails the build on a duplicate and allowlists only the historical 0065 pair. 0102 and 0103 are left as headroom for that branch. If work fans out across parallel agents, ordinals must be allocated explicitly per agent rather than each taking "the next free one" — that is precisely how the collision this avoids gets created.
- **Functions are canonical files, not migrations** ([ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md)). Tables, columns, types, indexes, policies and backfills go in a migration; every function is edited in place in `supabase/schema/functions/`. Rebuilding a function must start from its true latest definition, never from a stale one.
- **All access through `SECURITY DEFINER` RPCs**, empty search path, schema-qualified, execute granted to `authenticated` only — and for the operator-only functions such as setting a discount or flagging a salesperson, granted to neither.
- **Idempotent and state-stamped**, never exception-driven control flow. Two-sided grants stay propose-and-accept.
- **Spelling.** This document uses "organisation" to match the British forms already used across the codebase (`licence`, `recognise`). The site copy currently uses "organization", matching the existing landing page's meta description. Worth settling one way before either spreads further.
