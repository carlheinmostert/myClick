# Financial plumbing — how money reaches myClick, and how it reconciles

*Status: Accepted (2026-08-07). Records the financial architecture agreed in session: **two collection rails, one bank account, one ledger.** Consumers buy through Apple in-app purchase; Organisations buy on the web under Apple's enterprise-services carve-out ([ADR-0055](../adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §3). Both settle into a single rand business account, and the "one logical account" the founders asked for lives in the accounting ledger above the bank, not in the bank itself. **This document corrects a recorded decision:** [organisation-portal-slice-1-design.md](../organisation-portal-slice-1-design.md) §3.10 recommends Stripe for the organisation rail, on the grounds of ZAR support and Stripe Connect for automated commission payouts. Both grounds fail for a South African company — Stripe's own global availability page lists South Africa as "Extended network" served by Paystack rather than a directly supported country, and Connect platform accounts are consequently unavailable to a South African registrant. The replacement is **Paystack** (Stripe-owned, locally licensed, T+1 rand settlement, and Transaction Splits as the Connect analogue for commission). The entity decision that forces this is settled: **myClick Pty Ltd**, a South African company, signs Apple's Paid Apps Agreement and owns the banking relationship. Relates to [ADR-0042](../adr/0042-flow-pricing-photographer-metered.md) (the prices), [ADR-0055](../adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) (the Organisation as commercial entity, and the commission ledger), and the [Flow cost model](flow-cost-model.html) (the cost side this document is the revenue side of).*

## Table of contents

1. [The shape](#1-the-shape)
2. [The consumer rail — Apple](#2-the-consumer-rail--apple)
3. [The organisation rail, and the constraint it puts on the app](#3-the-organisation-rail-and-the-constraint-it-puts-on-the-app)
4. [The processor question, and a correction](#4-the-processor-question-and-a-correction)
5. [Do we need a processor per region?](#5-do-we-need-a-processor-per-region)
6. [Reconciliation — gross is revenue, net is a bank line](#6-reconciliation--gross-is-revenue-net-is-a-bank-line)
7. [The accounting package](#7-the-accounting-package)
8. [Commission payouts](#8-commission-payouts)
9. [Exchange control and the entity](#9-exchange-control-and-the-entity)
10. [What the accountant answers, not us](#10-what-the-accountant-answers-not-us)
11. [Relates to](#11-relates-to)

## 1. The shape

Three layers, and only the middle one is a bank.

The **collection layer** has several members and always will. Apple collects from parents. A processor collects from Organisations. Some Organisations will simply pay an invoice by EFT and no processor is involved at all. These cannot be collapsed into one, because each is a different commercial counterparty on its own settlement schedule, and trying to force them into one is what produces the sprawl of accounts the founders wanted to avoid.

The **settlement layer** has exactly one member: a single rand business account at a South African bank. Apple pays into it. The processor pays into it. Direct EFTs land in it. That is the whole of the "I don't want bank accounts all over the place" requirement, and it is met.

The **ledger layer** also has exactly one member, and this is where the single logical account genuinely exists. The accounting package pulls a bank feed from the one account, and each payout arrives as a single line — one line per Apple fiscal month, one per processor settlement. The counterparties' own reports are what those lines reconcile *against*; the reports explain what is inside each lump.

The rule to hold onto: **reconciliation happens in the ledger, never in the bank.** A bank account is a place money rests. It is not an accounting system, and asking it to behave like one is the mistake.

## 2. The consumer rail — Apple

Apple is not our payment processor. Apple is the shop.

In substantially every territory Apple is the **merchant of record**: Apple sells the licence to the parent, Apple takes the card, Apple charges and remits that country's VAT or GST, and Apple carries the chargeback. We never touch the customer's money, and we do not register for VAT in the European Union or the United Kingdom on App Store sales. For a company of this size selling into six launch jurisdictions, that is worth a great deal and it is the single strongest argument for keeping consumer billing on Apple's rails even where the guidelines would permit otherwise.

What arrives is **one wire, once a month**, roughly 33 days after Apple's fiscal month closes. Apple's fiscal months are a 4-4-5 calendar and do not align with calendar months, so a given month's earnings land more than a month later and never on a predictable calendar date. It is a single consolidated payment covering every storefront, converted by Apple at Apple's own rate into the one currency nominated in Agreements, Tax and Banking. Apple supports over forty payout currencies.

Two operational facts that shape the first year:

- **There is a minimum payment threshold.** Earnings below it do not pay out; they roll forward and accumulate. Early months will show revenue in App Store Connect and nothing in the bank. This is normal and is not a fault.
- **Commission is 30%, or 15% under the Small Business Program** for under one million dollars of annual proceeds. We qualify. Enrolment is **not** automatic and must be applied for.

What sells on this rail is [ADR-0042](../adr/0042-flow-pricing-photographer-metered.md)'s two licences — the Photographer licence at R99 a month (shoot, publish, Streaming included, 200 GB of bundled Flow) and the Streaming licence at R49 a month (receive) — plus Flow Expansion Packs as consumable in-app purchases at R0.50 a gigabyte. The household shares one licence across up to six people through Apple Family Sharing.

## 3. The organisation rail, and the constraint it puts on the app

[ADR-0055](../adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) established that an Organisation is a commercial entity outside the encryption boundary and that it buys on the web rather than through in-app purchase, because Apple offers no institutional seat-management infrastructure. That decision is recorded there as a rejected alternative. What it did not state is the **positive rule the app must obey** for the decision to survive review, and this section is that rule.

Apple's App Review Guideline **3.1.3(c), Enterprise Services**, permits payment methods other than in-app purchase for apps "sold directly by you to organizations or groups for their employees or students", and names classroom management tools as the example. myClick's Organisation tier is squarely inside that carve-out. Individual, single-user and family sales are explicitly excluded and must stay on in-app purchase, which is exactly where [ADR-0042](../adr/0042-flow-pricing-photographer-metered.md)'s two consumer licences already sit.

The carve-out is conditional on the app's behaviour, so the constraint is normative:

1. **No purchase user interface for the Organisation tier anywhere in the iOS app.** No price, no plan picker, no seat counter that leads to a checkout, no "contact sales" form that functions as a purchase step.
2. **No call to action pointing at the web purchase.** Not a link, not a URL in body copy, not a QR code, not a support-article deep link whose destination is the buy page. This is the specific condition apps most often fail on.
3. **Seats arrive by sign-in, never by purchase.** An administrator buys on the portal; staff and parents open the app, authenticate, and their entitlement is simply already there. The app reads entitlement state; it never originates the transaction.
4. **Consumer purchase surfaces stay untouched.** The R99 and R49 licences and the Flow packs continue to use StoreKit. Nothing in this section applies to them, and mixing the two flows on one screen is what would put the consumer rail at risk.

The seat itself remains what [ADR-0055](../adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.2 says it is: a licence to perform a role, never the grant of the role. No purchase on any rail can make anyone a photographer of anyone's children; that is still the per-Click request-and-approve flow of [ADR-0025](../adr/0025-photographer-role-request-and-approve.md).

## 4. The processor question, and a correction

[organisation-portal-slice-1-design.md](../organisation-portal-slice-1-design.md) §3.10 records the decision: *"Launch market is South Africa, in rand. The recommended processor is Stripe, chosen for ZAR support and because Stripe Connect gives automated commission payouts later without building a payments system twice."*

Both stated grounds fail, and they fail because of the entity decision rather than anything about Stripe.

**Stripe does not directly support South African registrants.** Stripe's own global availability page lists South Africa under "Extended network", linking to Paystack's South African pricing rather than to a Stripe signup. Reporting on South African businesses that do transact through Stripe describes rand settlement at T+7 or worse, because Stripe routes rand through its global infrastructure rather than a local clearing licence, and describes Checkout and Connect as unavailable to South African accounts. Connect being unavailable removes the second ground entirely: the automated commission payout that justified the choice is the thing a South African Stripe account cannot do.

This is a direct consequence of incorporating **myClick Pty Ltd** in South Africa. A United Kingdom or Delaware parent would have full Stripe access. That trade was made deliberately and is not reopened here; the processor simply has to follow it.

**The replacement is Paystack**, and it is a better fit than Stripe would have been even if Stripe were available:

- **Stripe owns it** (acquired 2020), so this is not a bet against the Stripe ecosystem, and a later migration to Stripe proper — should we ever incorporate offshore — is within one company.
- **It holds the local licences** and settles to a South African bank account in rand at **T+1**, against Stripe's T+7.
- **It speaks the payment methods institutional buyers actually use.** Its channels include `card`, `eft`, `bank_transfer`, `capitec_pay`, `apple_pay`, `ussd` and `qr`. EFT is how a South African school bursar pays a R60,000 annual invoice; a card is not.
- **It has a native subscriptions API** for recurring seat billing.
- **Transaction Splits and Subaccounts are the Connect analogue** — a single customer transaction settling across more than one bank account, with the subaccount's share paid directly to them and the residual to our main account, on an auto (T+1), weekly, monthly or manual payout schedule. This is precisely the mechanism §3.10 wanted Connect for. See §8.

**We should not buy a processor yet.** The closed beta is a handful of South African schools. A bursar wants a VAT invoice, a purchase-order number, thirty-day terms and an EFT — that is the accounting package and the bank account, and nothing else. A processor earns its place when Organisation signup goes self-serve and there are twenty renewals a month to chase, not three. Slice 1 already reflects this: the subscription reconciles through the `web` provider with no card charged.

## 5. Do we need a processor per region?

No. Nothing in the six launch jurisdictions forces a local processor. The things that normally force one — a domestic acquiring requirement for tolerable approval rates, or a local licensing regime — do not apply to the European Union, the United Kingdom, Australia, New Zealand or Canada. The honest ceiling is **two collectors, never six**: one for home, one for the rest of the world.

The complication is that the natural "rest of the world" answer for most companies is Stripe, and §4 has just removed it. So the international Organisation rail, when it arrives, is a choice between three routes:

- **A merchant of record — Paddle or similar.** Paddle becomes the seller of record the way Apple already is on the consumer rail: it is registered in over a hundred jurisdictions, it handles VAT and GST registration and remittance, it collects a buyer's VAT identification number at checkout and applies the cross-border business-to-business reverse charge, and it pays us one net amount. Architecturally it is the Apple relationship again, which means the reconciliation story in §6 stays identical rather than gaining a third shape. It costs roughly five percent against a processor's three, and that premium buys the disappearance of five tax registrations. **This is the recommended route**, and the recommendation is stronger than it would be for a company that had Stripe available.
- **Invoice in rand and let them wire it.** Entirely viable for the first several international Organisations, and it costs nothing to build. A school's finance office is perfectly capable of paying a foreign invoice; they do it for textbooks.
- **Paystack takes the international card.** It accepts international cards and settles to us in rand, so one processor technically can take a British school's money. In practice cross-border card acceptance means worse approval rates, an FX markup landing on the customer, no access to the local bank-transfer methods institutions prefer, and no help at all with the buyer's VAT. Workable as a stopgap, wrong as a plan.

A note that materially reduces the fear here: **business-to-business is far easier than business-to-consumer for tax.** Cross-border digital services sold to a VAT-registered business are generally reverse-charged, meaning we do not charge VAT and the buyer self-assesses it. That is why the merchant-of-record argument is overwhelming on the consumer rail (where Apple already handles it) and merely strong on the Organisation rail. The caveat is real and belongs to the accountant, not to us: education is frequently a VAT-exempt supply, and an exempt school may hold no VAT number, in which case the reverse charge does not apply and local VAT may be chargeable. See §10.

None of this is a decision we owe today. It is owed the first time a non-South African Organisation wants to pay us.

## 6. Reconciliation — gross is revenue, net is a bank line

**Every counterparty on both rails pays net.** One bank line of R84,000 from Apple is thousands of transactions, less commission, less refunds, less the consumption tax Apple already remitted, converted at Apple's rate. A Paystack settlement is the day's transactions less fees and less any split already paid away to a subaccount.

Booking the net figure as turnover is the most common accounting error in an app business and it is not cosmetic. It understates revenue, which distorts the VAT registration threshold, every investor metric, and the commission base in §8 — which [ADR-0055](../adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.5 defines as net revenue *after processor fees*, a figure that can only be computed if gross and fees are recorded separately in the first place.

The discipline, therefore:

- **Gross is revenue. Commission and processor fees are expenses. Refunds are contra-revenue.** Three numbers, never one.
- **Apple's monthly financial report is the source document** for the Apple line, and it breaks out region, currency, commission and tax withheld. It reconciles to the bank line; it does not replace it.
- **Do not open a second bank account to hold foreign currency.** A customer foreign currency account at the same bank is legal for a services exporter and would save a point or two of Apple's exchange spread. It also doubles the reconciliation work and the audit surface, for a saving that is immaterial at current volumes. Revisit when the spread is costing real money, not before.

## 7. The accounting package

**Xero.** It is the only candidate that satisfies both constraints at once — being genuinely native to South Africa, and being drivable by an assistant over the Model Context Protocol.

On the South African side, Xero is configured for local VAT with the correct rates, prepares the VAT201 return from live data and files it to SARS eFiling, and carries bank feeds from the South African banks. The local bookkeeper and accountant population knows it well, which matters more than any feature: the package has to be one a South African accountant can be handed without friction.

On the assistant side, Xero publishes an **official MCP server** (`@xeroapi/xero-mcp-server`, maintained in Xero's own GitHub organisation). It is self-hosted rather than a remote endpoint — it runs locally over stdio, authenticated with an OAuth2 custom connection using our own client credentials, which is the right posture for financial data in any case. It exposes contacts, invoices, bank transactions, credit notes and the chart of accounts, plus profit-and-loss and trial-balance reporting.

The alternatives, and why not:

- **Sage Business Cloud Accounting** is the South African incumbent and every local bookkeeper knows it, but there is no official MCP server, which fails the hard requirement outright.
- **QuickBooks Online** has a South African presence and Intuit shipped an official MCP server in late 2025 covering the API broadly. It loses on local depth — Xero's direct VAT201-to-SARS filing path and the South African accountant base are the deciding margin — and Intuit is currently restructuring its accountant-facing products, which is avoidable uncertainty for a first ledger.

One integration gap to plan for rather than be surprised by: Xero has a first-party Stripe connector and **no first-party Paystack connector**. Bringing Paystack settlements in will need either Paystack's webhooks writing to Xero through the API, a Zapier bridge, or a periodic settlement-report import. At beta volumes the import is fine. It is a small build, not a blocker, and it is worth doing properly before Organisation volume arrives rather than after.

## 8. Commission payouts

[ADR-0055](../adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.5 makes a salesperson's commission an immutable accrual ledger over a mutable assignment, computed on net revenue after processor fees and after the operator-set discount, running for as long as the Organisation pays. The org-portal design leaves the actual payment manual by construction — `commission_payout` rows are recorded, and paying them happens outside the system, because there was no payment rail.

Paystack supplies two candidate rails when we are ready to automate:

- **Transaction Splits with a subaccount per salesperson**, where the commission share is settled directly to their bank account at transaction time and never passes through our balance. Clean, but it computes commission at collection time on a percentage basis, which does not match the ADR's model of an accrual computed after discount and fees.
- **The Transfers API**, paying accrued amounts to South African bank accounts on our own schedule. This matches the ADR's model exactly: accrue immutably, compute per period, pay the total.

**Transfers is the right one**, precisely because the ADR made commission an accrual over a ledger rather than a cut of a transaction. Splits would force the commission calculation back into the payment moment and lose the discount-and-fees adjustment. Nothing here is owed until commission payouts stop being manual.

## 9. Exchange control and the entity

**myClick Pty Ltd**, a South African company, is the legal entity. It signs Apple's Paid Apps Agreement, holds the bank account, and owns the Paystack relationship. This must be settled before the first paid build ships: Apple pays whoever signed the agreement, and moving an App Store account between legal entities afterwards is possible but painful. It must not be signed by Carl personally, and it must not sit under the homefit entity.

Money arriving from Apple and from foreign Organisations is an inbound cross-border receipt, which South African banks report to the Reserve Bank against a Balance of Payments category code as a matter of routine. For a software and services exporter this is ordinary and largely automatic once configured, but it should be set up correctly by the accountant on the first receipt rather than improvised on a call with a bank consultant.

## 10. What the accountant answers, not us

These are outside the competence of this document and should go to the accountant in one sitting, with this document attached:

1. The correct Balance of Payments category for App Store proceeds and for foreign Organisation invoices, and how the bank should be instructed.
2. The SARS treatment of Apple's net remittance — specifically how gross proceeds, Apple's commission and Apple-remitted foreign consumption taxes are presented in the South African return.
3. Whether and when myClick Pty Ltd must register for South African VAT, and how the App Store consumer rail interacts with that threshold given Apple is the merchant of record.
4. Whether a VAT-exempt school in the European Union or the United Kingdom breaks the business-to-business reverse charge assumption in §5, and what that implies for the timing of a merchant-of-record decision.
5. Whether commission accruals under [ADR-0055](../adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §2.5 are payable to a salesperson as an invoiced service or as employment income, which determines the payout rail in §8 as much as the technology does.

## 11. Relates to

- **[ADR-0042](../adr/0042-flow-pricing-photographer-metered.md)** — the prices this document moves: the R99 Photographer licence, the R49 Streaming licence, Flow packs at R0.50/GB, and the 30-day signup licence.
- **[ADR-0055](../adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md)** — the Organisation as a commercial entity, the web purchase path, and the commission ledger this document supplies a payout rail for.
- **[ADR-0025](../adr/0025-photographer-role-request-and-approve.md)** — the request-and-approve flow that no purchase on any rail can bypass.
- **[organisation-portal-slice-1-design.md](../organisation-portal-slice-1-design.md)** — §3.10's Stripe recommendation, corrected in §4 above; §8's deferral of live payments and commission payouts, which §4 and §8 above endorse.
- **[Flow cost model](flow-cost-model.html)** — the cost side. This document is the revenue side of the same picture.
- **CLAUDE.md** — "the triggering feature ships its own brand and protocol updates"; this document is the commercial half that the Organisation portal work triggered.
