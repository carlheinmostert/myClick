# Organisation Portal — Slice 1 design

*Status: Draft for founder review (2026-07-27). Records the design agreed in the workshop session on the online organisation portal: an Organisation as a first-class commercial entity, bulk seats, a shared Flow pool, school-sponsored parent receive licences, and the salesperson commission relationship. Slice 1 is the data model and RPC surface only — no portal UI, no email delivery, no live payments. Closes the school/bulk seat pricing follow-up recorded as owed by [ADR-0042](adr/0042-flow-pricing-photographer-metered.md), and supersedes the founding brief §5 claim that a school "doesn't need special infrastructure, special pricing, or special engineering".*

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
| `assign_licence` / `accept_licence` / `revoke_licence` / `transfer_licence` | Owner-gated assign, assignee-gated accept, owner-gated revoke and re-assign. All idempotent. | The whole seat lifecycle. Almost no new code. |
| `stream_entitlement` | Per-account receive entitlement. `status` (`active` / `trial` / `lapsed` / `none`), `source` (`own_subscription` / `family_shared`), trial timestamps. | Gains a third source: organisation sponsorship. |
| `_stream_entitlement_admits` | The predicate the delivery gate consults. Admits active, in-window trial, or the latent-trial arm. Denies lapsed and expired-trial. | Unchanged in shape; the new source resolves to `active`. |
| `fetch_stream_blob_ciphertext` | The delivery gate. Per [ADR-0042](adr/0042-flow-pricing-photographer-metered.md) the Flow meter ticks here, once per recipient per photo, debited to the publisher. | Gains pool resolution: personal or organisational. |
| Passkey edge functions | Registration, login, listing, deletion, recovery. Relying party is locked to `myclick.camera`. | The portal's sign-in, unchanged. |

Two things genuinely do not exist. There is **no organisation concept anywhere** — a subscription is owned by a human account, so a school's licensing dies with whoever's Apple ID bought it. And there is **no outbound email** of any kind; the only push channel in the backend is Apple push notifications.

## 3. Decisions taken in this session

Recorded so the spec does not have to re-argue them.

1. **The Organisation is a commercial entity, outside the encryption boundary.** It is not a Click. A Click is group-keyed and server-blind by design; billing is the opposite — the server must read it, invoice against it, and survive the departure of any individual admin. Keeping them separate preserves the invariant that the server never learns who is in which class.
2. **A seat is the licence to perform a role, not the grant of the role.** An org photographer seat makes someone licensed to be a photographer. Which Clicks they may actually shoot under is still the per-Click request-and-approve flow of [ADR-0025](adr/0025-photographer-role-request-and-approve.md), inside the app, approved by whoever runs that Click. The portal never grants capture rights directly.
3. **Schools may sponsor their parents' receive licences.** A school can buy Streaming seats and assign them to parent accounts, using the same seat machinery as staff seats. Parents are invited from the portal.
4. **Sponsorship is account-scoped, and we accept the consequence.** The receive entitlement is per account, not per Click, so a sponsored parent's whole myClick receives — including their own peer and family Clicks, not only the school's photos. We are not building Click-scoped entitlements to prevent that. It is a much smaller build, and "your school's licence covers your whole myClick" is a better line than the alternative.
5. **The organisation is the Flow pooling unit.** [ADR-0042](adr/0042-flow-pricing-photographer-metered.md) pools Flow across a household via Apple Family Sharing, capped at six. A school is not a household and has more than six staff, so the pool has to be ours.
6. **No published price curve. A discount is a field only the operator can set.** Set through a backend function that is not granted to `authenticated`. Commission is calculated after the discount.
7. **Commission is a default rate with a per-organisation override, on net revenue after processor fees, applied to all organisation spend including Flow top-ups.** It continues for as long as the organisation pays.
8. **The salesperson is a mutable assignment.** Accrual records are immutable history; reassigning or removing a salesperson affects future periods only and never rewrites what has already been earned. An organisation with nobody assigned accrues to nobody.
9. **Organisation purchase happens on the web, not through Apple.** Consumers continue to buy through in-app purchase. The basis is Apple's enterprise-services carve-out for software sold directly to organisations for their staff. This is a judged position, not a certainty — see [Risks](#10-risks).
10. **Launch market is South Africa, in rand.** The recommended processor is Stripe, chosen for ZAR support and because Stripe Connect gives automated commission payouts later without building a payments system twice. Not implemented in slice 1.

## 4. The entity model

### 4.1 Organisation

A plain commercial record the server can read in full. No ciphertext, no group key, no relationship to any Click.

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
| `state` | `invited` / `active` / `removed` |
| `invited_at`, `accepted_at`, `removed_at` | Lifecycle stamps |

A member is not automatically a seat holder. Membership says you belong to the organisation; a seat says what you are licensed to do.

### 4.3 Seats

Seats reuse `licence` rather than introducing a parallel entity. The existing `kind` column carries the free-versus-paid axis (`free_personal` / `paid`), which is orthogonal to *what the seat entitles you to*, so a second column is added rather than overloading the first:

- `licence.product` — `photographer` (the R99 licence: shoot, publish, Streaming included, 200 GB of Flow contributed to the pool) or `streaming` (the R49 receive-only licence).

`assign_licence`, `accept_licence`, `revoke_licence` and `transfer_licence` need no behavioural change. What they need is an ownership predicate that understands organisations: `is_licence_owner` currently compares against `auth.uid()`, and must also admit an organisation admin acting for a licence its organisation owns.

Revoking a seat returns it to the organisation's unassigned pool, re-assignable the same day. This is already the behaviour of `revoke_licence`.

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

`stream_entitlement.source` gains a third value, `org_sponsored`, with a nullable `sponsoring_organisation_id`.

This is the one place in slice 1 that loosens an existing security posture, and it deserves the scrutiny. Today `sync_stream_subscription` is **self-scoped** — the caller writes its own entitlement and nobody else's. Sponsorship requires an organisation admin to light up a *different* account's entitlement. The new RPC must therefore be gated on the caller being an admin of an organisation that owns an unassigned `streaming` seat, and it must write only the entitlement of the account that seat is assigned to. Nothing else about the entitlement table becomes writable by a third party.

Precedence, when more than one basis exists:

1. An own active subscription wins. A parent who already pays is not downgraded to a sponsored seat, and the school is not billed for someone who is already a customer.
2. Otherwise organisation sponsorship makes the entitlement `active`.
3. Otherwise the existing trial and latent-trial arms apply unchanged.

When sponsorship ends — the school removes the parent, or stops paying — the entitlement falls back down that list. If the parent has their own subscription they never notice. If they do not, they lapse after a grace window, with copy that says so honestly. Photos they have already downloaded are theirs regardless; that is the forward-only rule the product states everywhere else.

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

**Opening an organisation.** A salesperson (or the operator) creates the organisation and invites the first administrator by email address. The invitation creates the organisation membership in `invited` state. Nothing else is provisioned until the administrator accepts.

**The administrator arrives.** They follow the invitation, sign in — passkey if they have one, emailed link if not, then offered a passkey — and their membership flips to `active`. They can now manage people, seats and billing.

**Buying seats.** The administrator chooses a photographer seat count and a streaming seat count. That reconciles the organisation's subscription through the existing idempotent path, which mints the seats. Surplus seats are reclaimed only if unassigned.

**Inviting staff.** The administrator invites a person by email, and assigns them a photographer seat. The person accepts the seat. They are now licensed. They are **not yet** a photographer in any Click — they request that inside the app and a Click admin approves it.

**Inviting parents.** The same invitation path, with a streaming seat. On acceptance their receive entitlement becomes active with source `org_sponsored`. Their child's enrolment and Click membership remain entirely in the app, on the parent's own phone, because Click admission distributes a group key from an admin device and the server cannot do it. This is the seam that must not feel like two separate onboardings — the invitation has to carry the parent through both halves or a meaningful share of them will drop out between the web and the app.

**Removing someone.** The administrator removes the membership. The seat returns to the pool. A photographer loses the licence but keeps whatever Click memberships they hold — those are governed by Click admins, not by the organisation, and removing them is a separate act with its own key rotation. A sponsored parent's entitlement falls back per the precedence list.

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
- **Outbound email.** Invitations exist as rows and tokens; delivering them needs an email provider that the backend does not have yet.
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

**Pool exhaustion by one person.** One enthusiastic photographer can pause publishing for an entire school. The warnings inherited from ADR-0042 are per-pool, not per-person, so a school with several photographers gets a single shared signal.

## 11. Implementation notes

- **Next free migration ordinal is 0099.** If work fans out across parallel agents, ordinals must be allocated explicitly per agent rather than each taking "the next free one".
- **Functions are canonical files, not migrations** ([ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md)). Tables, columns, types, indexes, policies and backfills go in a migration; every function is edited in place in `supabase/schema/functions/`. Rebuilding a function must start from its true latest definition, never from a stale one.
- **All access through `SECURITY DEFINER` RPCs**, empty search path, schema-qualified, execute granted to `authenticated` only — and for the operator-only functions such as setting a discount or flagging a salesperson, granted to neither.
- **Idempotent and state-stamped**, never exception-driven control flow. Two-sided grants stay propose-and-accept.
- **Spelling.** This document uses "organisation" to match the British forms already used across the codebase (`licence`, `recognise`). The site copy currently uses "organization", matching the existing landing page's meta description. Worth settling one way before either spreads further.
