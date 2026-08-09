# ADR 0055 — The Organisation is a commercial entity outside the encryption boundary; it pools the Flow pack and may sponsor receive licences

*Status: Accepted (2026-07-27). **AMENDED 2026-08-09 by founder decision — §2.3 IS REVERSED IN PART. The Organisation is no longer the pooling unit for the whole of Flow. Each assigned photographer seat's 200 GB belongs to the ACCOUNT HOLDING IT and no colleague can spend it; the organisation pools only the prepaid Flow Expansion Pack, as a single global balance with no per-photographer carve-outs. Exhaustion and ADR-0042 §2.5's warning-grace-pause ladder therefore run PER PHOTOGRAPHER: one teacher running out no longer stops the rest of the school publishing, and warnings address the person who can act on them. The two properties §2.3 previously "accepted rather than engineered around" — one photographer can exhaust the pool for everyone, and warnings are per-pool — are exactly what this reverses. The superseded paragraphs are retained inside §2.3. This changes no price, no metering point, and nothing in §2.1, §2.2, §2.4 or §2.5. It is a billing-model correction, not a boundary change, and no cryptography moves.** **Amended 2026-08-04 by [ADR-0042](0042-flow-pricing-photographer-metered.md) — §2.4's precedence list ends differently. The LATENT-TRIAL ARMS ARE GONE: `_stream_entitlement_admits` no longer admits an account with no `stream_entitlement` row, nor one sitting at `('none', null)`, and the lazy write in `fetch_stream_blob_ciphertext` that used to stamp a fresh 30 days on first receive is deleted with them. The list now reads: an own active subscription wins; otherwise sponsorship; otherwise the SIGNUP PHOTOGRAPHER LICENCE while its 30-day window is open (plus an in-window `trial` row, still honoured, though nothing writes one any more); and below that, NOTHING. A paid photographer seat also admits receive outright, since R99 includes R49. §2.4's own text and the sponsorship-writes-another-account's-entitlement posture are otherwise untouched, and `_release_sponsored_receive` still restores the pre-sponsorship snapshot exactly as founder decision D2 requires — see ADR-0042 §4 for why that restore is still right even though the floor it used to land on is gone.** Resolves the school/bulk seat pricing follow-up recorded as owed by [ADR-0042](0042-flow-pricing-photographer-metered.md), and gives schools a licensing home that survives the departure of any individual admin. Until now a `Subscription` was owned by one human account, so a school's entire licensing position hung off whichever Apple ID happened to buy it. This ADR introduces **Organisation** as a first-class commercial entity that is deliberately **not** a Click: a Click is group-keyed and server-blind by construction, whereas billing requires the server to read, invoice, and outlive individuals. The Organisation owns subscriptions, holds a **shared Flow pool** (the institutional replacement for Apple Family Sharing's six-person household pool, which a school structurally cannot use), and may **sponsor a parent's Streaming licence** through a new `org_sponsored` entitlement source — the first case in the system where one account's action writes another account's entitlement, and therefore the change requiring the tightest review. A seat remains the **licence to perform a role, never the grant of the role**: the per-Click request-and-approve flow of [ADR-0025](0025-photographer-role-request-and-approve.md) is untouched, so the portal can never make anyone a photographer of anyone's children. Sponsorship is **account-scoped, knowingly** — a school-funded Streaming licence covers the parent's whole myClick, not only the school's photos — because Click-scoped entitlements would be a materially larger build for a worse story. No cryptography changes: no key hierarchy, no group key, no rotation, no `PROTOCOL.md` change. The design that implements this is [organisation-portal-slice-1-design.md](../organisation-portal-slice-1-design.md).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 The Organisation is commercial, and sits outside the encryption boundary](#21-the-organisation-is-commercial-and-sits-outside-the-encryption-boundary)
   - [2.2 A seat licenses a role; it never grants it](#22-a-seat-licenses-a-role-it-never-grants-it)
   - [2.3 The Organisation pools the pack, not the allowance](#23-the-organisation-pools-the-pack-not-the-allowance)
   - [2.4 Sponsored receive, account-scoped by choice](#24-sponsored-receive-account-scoped-by-choice)
   - [2.5 Commission is a mutable assignment over an immutable ledger](#25-commission-is-a-mutable-assignment-over-an-immutable-ledger)
3. [Alternatives considered and rejected](#3-alternatives-considered-and-rejected)
4. [Consequences](#4-consequences)
5. [Relates to](#5-relates-to)

## 1. Context

[ADR-0012](0012-capture-eligibility-vs-billing-licence.md) decoupled capture eligibility from the billing licence so recognition could ship while monetisation stayed unresolved, and explicitly parked the question of what the paid tier gates. [ADR-0042](0042-flow-pricing-photographer-metered.md) answered that question for individuals — a R49 Streaming licence to receive, a R99 Photographer licence to shoot and publish with 200 GB of bundled Flow, prepaid Flow Expansion Packs at a flat R0.50/GB — and recorded school and bulk seat pricing as an owed follow-up.

That follow-up is now load-bearing, because schools are a v1.0 user type. The founding brief §5 asserted that a school "doesn't need special infrastructure, special pricing, or special engineering" and that its install is one Apple ID on a marketing iPad. Every part of that is false once a school has several photographers, a parent body to serve, and an invoice to pay:

- A `Subscription` is owned by a **single human account**. The school's licensing therefore dies with whoever bought it — a marketing officer who leaves takes the school's seats with them.
- Flow pools across a **household of up to six** via Apple Family Sharing. A school is not a household and routinely has more than six staff, so there is no mechanism by which a school's photographers can share an allowance.
- A parent needs a Streaming licence to receive photos at all. With no way for a school to fund that, the school's own photographs are invisible to the families they are of — which breaks the schools go-to-market thesis rather than merely inconveniencing it.

The instinct from the domain model is that everything is a Click. That instinct is wrong here, and the reason is the whole architecture: a Click exists to make the server blind. Billing exists to make the server able to charge. Forcing commercial data through a cryptographic boundary designed to prevent the server from reading it produces either a broken billing system or a leaky Click.

## 2. Decision

### 2.1 The Organisation is commercial, and sits outside the encryption boundary

**Organisation** is a new first-class entity: a plain, server-readable commercial record with a name, a billing email, an operator-set discount, a state, and an optional assigned salesperson. It owns `Subscription`s — `subscription` gains a nullable organisation owner alongside the existing account owner, with exactly one set, and the existing owner-immutability guard extends to cover it.

It has **no relationship to any Click**. It holds no group key, no ciphertext, no roster, and no premises. The server learns that Greenfield School pays for twelve photographer seats; it learns nothing about which children are in which class, and the boundary that guarantees that is unchanged.

Organisation membership is a thin `(organisation, account, role, state)` record. Belonging to an organisation is not the same as holding a seat.

### 2.2 A seat licenses a role; it never grants it

Seats reuse the existing `Licence` entity rather than introducing a parallel one, gaining a product axis (`photographer` or `streaming`) alongside the existing free-versus-paid `kind`. The existing assign, accept, revoke and transfer functions carry the whole lifecycle; only the ownership predicate changes, to admit an organisation admin acting for a licence their organisation owns.

The invariant that matters: **an organisation seat makes someone licensed to be a photographer, and nothing more.** Which Clicks they may actually shoot under is still the member-requests, admin-approves flow of [ADR-0025](0025-photographer-role-request-and-approve.md), inside the app, decided by whoever runs that Click. An organisation administrator — or a salesperson, or the operator — can never, through any portal action, cause a camera to recognise a child. That property is what makes it safe to give a commercial surface this much power over licensing.

### 2.3 The Organisation pools the pack, not the allowance

**AMENDED 2026-08-09 by founder decision. This section previously made the Organisation the pooling unit for the whole of Flow. It is not. The bundled allowance is per photographer; only the prepaid pack is shared.** The superseded text is preserved at the end of this section, because the two properties it accepted are exactly what this amendment reverses, and a reader who only sees the new rule cannot tell that the old one was chosen deliberately rather than overlooked.

**A photographer's 200 GB is theirs.** Every assigned photographer seat carries the 200 GB of [ADR-0042](0042-flow-pricing-photographer-metered.md) §2.2, metered against **the account holding the seat**, and no other photographer can spend it. An organisation seat changes **who pays for the licence**, not **whose allowance it is**. This is what §2.2's invariant looks like on the billing axis: the same way a seat licenses a role without granting it, a seat funds an allowance without collectivising it.

**The Organisation pools exactly one thing: the prepaid pack.** A photographer who spends their own 200 GB draws on the organisation's Flow Expansion Pack balance, and that pack is the only Flow anybody shares. It is a **single global pool with no per-photographer carve-outs**: whoever overflows first draws first, and an administrator cannot reserve a slice of it for a named member. A cap was considered and rejected in the same decision — it would require an administrator to predict a sports day in advance, and a wrong guess stops a photographer mid-event, which is precisely the outcome [ADR-0042](0042-flow-pricing-photographer-metered.md) §2.5 exists to prevent.

**Exhaustion is therefore per photographer, not per organisation.** ADR-0042 §2.5's ladder — warnings at ~80% and ~90%, a grace window, then only new publishing pauses — runs **against each photographer's own allowance plus whatever pack remains**, and pauses only that photographer. A school where one teacher shoots a gala and runs out does not stop its other teachers publishing. The warnings are per person, addressed to the person who can act on them, and the administrator sees every member's position on the console rather than one aggregate number that hides which of them is the heavy user.

The delivery meter, which ticks in `fetch_stream_blob_ciphertext` once per recipient per photo, resolves **whose allowance to debit and who funds the overflow**: always the publishing account's own allowance first, then the organisation's pack when the publisher holds an active organisation-owned photographer seat, then nothing. This remains the only hot-path change in the design and the one most able to do damage, since it either bills the wrong party or fails to bill at all.

**What this costs, stated plainly.** Pooling was the more generous reading for uneven usage: seven assigned seats pooled to 1400 GB meant a single heavy teacher could draw on six idle colleagues' allowances for free. Per photographer, that teacher has 200 GB and then buys pack. Schools with one dominant shooter therefore pay more under this model than under the old one, and that is intended rather than regretted — it is the same "you are metered only for what you control" principle from [ADR-0042](0042-flow-pricing-photographer-metered.md) §2.4 applied one level down, and it stops a school's quiet staff silently subsidising its loudest.

**Superseded text (2026-07-27 to 2026-08-09), retained for the record:**

> One pool per organisation: a bundled allowance derived from its assigned photographer seats, a prepaid pack balance drawn down after the bundle, and a consumption counter ticked by the delivery gate. The overflow behaviour of ADR-0042 §2.5 is inherited unchanged and is **not** re-decided here — warnings, a grace window, then new publishing pauses while capture keeps working and already-published photos stay live.
>
> The delivery meter, which ticks in `fetch_stream_blob_ciphertext` once per recipient per photo, must first resolve **which** pool to debit: an organisation's pool when the publisher holds an active organisation-owned photographer seat, otherwise their personal or household allowance as now. This is the only hot-path change in the design and the one most able to do damage, since it either bills the wrong party or fails to bill at all.
>
> Two properties are accepted rather than engineered around: Flow is consumed by the organisation, so one photographer can exhaust the pool for everyone; and the warnings are per-pool, so a multi-photographer school gets one shared signal rather than per-person ones.

### 2.4 Sponsored receive, account-scoped by choice

`stream_entitlement.source` gains `org_sponsored`, with the sponsoring organisation recorded. Precedence when several bases exist: an own active subscription wins (a parent who already pays is not downgraded, and the school is not billed for an existing customer); otherwise sponsorship makes the entitlement active; otherwise the existing trial and latent-trial arms apply unchanged. When sponsorship ends the entitlement falls back down that list, lapsing after a grace window with honest copy, and photos already downloaded remain the parent's — the forward-only rule stated everywhere else.

**This is the first place in the system where one account's action writes another account's entitlement.** `sync_stream_subscription` is self-scoped by construction; sponsorship is not. The new function is therefore gated on the caller being an admin of an organisation that owns an unassigned `streaming` seat, and writes only the entitlement of that seat's assignee. Nothing else about the entitlement table becomes third-party writable.

Sponsorship is **account-scoped, not Click-scoped**, and the consequence is accepted openly: a school-funded Streaming licence lights up the parent's entire myClick, including their own peer and family Clicks, not merely the school's photographs. Click-scoped entitlements were rejected (§3).

### 2.5 Commission is a mutable assignment over an immutable ledger

An account may be flagged as a salesperson by the operator, never self-serve. The flag carries exactly one privilege — creating an organisation and inviting its first administrator — and grants no visibility into any Click, roster, photo, or other organisation.

`organisation.salesperson_account_id` is **current state**; `commission_accrual` rows are **immutable history**, each recording the revenue and the rate at the time it was computed. Commission runs for as long as the organisation pays, at a platform default rate with a per-organisation override, on net revenue after processor fees and after the operator-set discount, applied to all organisation spend including Flow top-ups. Removing a salesperson stops future accruals without rewriting past ones; reassigning points future accruals elsewhere; an organisation with nobody assigned accrues to nobody.

## 3. Alternatives considered and rejected

- **Model the organisation as a Click.** Rejected: a Click is group-keyed and server-blind; billing requires the server to read and invoice. Forcing commercial data across that boundary yields either a broken billing system or a leaky Click.
- **Leave the subscription owned by a human account and let schools share an Apple ID.** Rejected: it is the status quo, it caps Flow sharing at a household of six, and a departing marketing officer takes the school's licensing with them.
- **Click-scoped receive entitlements, so a school funds only its own photographs.** Rejected: a materially larger build introducing a scoping mechanism that would have to be designed, enforced at the gate, and defended, in exchange for a worse customer story. "Your school's licence covers your whole myClick" is both simpler and better; the subsidised personal use is a rounding error at R49 a head.
- **A published volume discount curve for seats.** Rejected for now: no curve ships. A discount is a field only the operator can set, through a function granted to neither `anon` nor `authenticated`. Flow packs stay flat at R0.50/GB per [ADR-0042](0042-flow-pricing-photographer-metered.md) §2.6.
- **Selling organisation seats through Apple in-app purchase.** Rejected: Apple offers no institutional seat-management infrastructure. Organisations buy on the web under the enterprise-services carve-out for software sold directly to organisations for their staff; consumers continue to buy through in-app purchase, so a wrong call on that judgement is contained to the organisation flow.
- **Commission that survives only while the salesperson is active.** Rejected as the default: commission is justified by ongoing training and support, and continues while the organisation pays. The lever is reassignment or removal, which affects future periods only.

## 4. Consequences

- **A school's licensing outlives its people.** Seats belong to the organisation, not to whoever bought them.
- **Schools can fund their parent body**, which is what makes the schools go-to-market thesis work rather than stalling at "the photos are invisible to the families".
- **The recognition guarantee is untouched.** No portal action grants capture in any Click; [ADR-0025](0025-photographer-role-request-and-approve.md)'s two-sided flow is the only path, and no cryptography changes.
- **One self-scoped posture is deliberately loosened** (§2.4), and is the highest-review item in the implementation.
- **The delivery gate becomes pool-aware**, adding the first billing branch to the hot path of every photo delivery.
- **The shipped implementation contradicts the amended §2.3 and must be corrected before the console renders any of it.** What landed pools by organisation, exactly as the superseded text said: `_flow_debit` rolls every organisation photographer's bytes into a single `organisation_flow_period` row; `_organisation_flow_bundled_gb` returns assigned-seats × 200 as one organisation allowance; `get_organisation_flow_pool` returns one row for the whole organisation; and `_organisation_flow_reconcile_exhaustion` stamps one `exhausted_at` for everybody. Under the amendment the bundle stops being an organisation quantity: consumption is metered per account, the pack becomes the only organisation-level balance, and exhaustion is stamped per photographer. **The mitigant is that the per-account meter already exists** — publishers with no organisation seat have been metered individually since `0076_flow_delivery_meter.sql`, so this is re-routing organisation photographers onto machinery that is already there and making the pack the overflow, not building a second ledger. Per the house rule this ADR is amended **before** that work, not alongside it.
- **A per-member Flow reading becomes a console requirement, not a nicety.** With allowances private, an aggregate gauge cannot answer "who is about to run out", so the members table carries each photographer's own usage and their draw on the shared pack. That is a consequence of this decision rather than a separate design preference.
- **The founding brief owes a rewrite.** §5's "no special infrastructure, special pricing, or special engineering" is now false and must be restated; §14's revenue projection needs rebasing off R99 / R49 / sponsored parent seats / commission share.
- **The web becomes a first-class product surface**, with the portal served from the apex origin so the existing `myclick.camera` passkeys work without a new credential.

## 5. Relates to

- **[ADR-0042](0042-flow-pricing-photographer-metered.md)** — the two-sided pricing model and the Flow meter. This ADR closes its owed school/bulk seat pricing follow-up and adds the institutional **pack**; it does not change any price or the metering point. **Corrected 2026-08-09:** this line previously said it did not change the overflow behaviour either, which was true only because §2.3 had pooled the allowance and inherited ADR-0042 §2.5 wholesale at organisation scope. With §2.3 amended, the overflow behaviour is ADR-0042 §2.5 **as written** — per photographer — and the two ADRs now say the same thing rather than one silently widening the other's unit.
- **[ADR-0012](0012-capture-eligibility-vs-billing-licence.md)** — parked the billing overlay and the monetisation question. This ADR is where the organisation half of that overlay is switched on.
- **[ADR-0025](0025-photographer-role-request-and-approve.md)** — the member-requests, admin-approves photographer flow, deliberately untouched: a seat licenses the role, the Click still grants it.
- **[ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)** — the receive subscription that sponsorship funds, and the blind relay whose gate now resolves a pool.
- **[ADR-0050](0050-canonical-function-files-one-file-per-function.md)** — functions are canonical files, not migrations; the implementation follows it.
- **[organisation-portal-slice-1-design.md](../organisation-portal-slice-1-design.md)** — the design this decision authorises.
- **`docs/data-model.md` §6** — the commercial entities this extends.
