# ADR 0062 — An Organisation seat order provisions on credit, not on a verified receipt

*Status: **Accepted** (2026-08-15) — founder decision, taken in session while agreeing the Licences
page. An Organisation administrator may now **mint paid seats for their Organisation with no receipt
anywhere in the system**. `place_organisation_seat_order` provisions immediately and records an
order; an invoice follows out of band and is payable on terms. This is the first time anything in
this schema hands out a billed entitlement without a payment provider having been checked, and it
**reverses the posture `sync_organisation_subscription` was revoked to protect** — without weakening
that function's ACL, which is untouched and still granted to nobody. What makes it safe is not a
gate: it is that seats are minted **against an order**, a durable, priced, immutable row naming who
placed it, at what rates, and what it left the Organisation committed to a month. Seats and a record
of what is owed for them arrive in one transaction or neither does. Implemented by migration `0129`
plus the canonical function files ([ADR-0050](0050-canonical-function-files-one-file-per-function.md)).
Amends [ADR-0055 §4](0055-organisation-commercial-entity-outside-the-encryption-boundary.md), which
prescribed widening `get_organisation_dashboard` where a new function shipped instead. Supersedes the
copy mandate in [ADR-0058 §](0058-addressed-invitations-and-per-photographer-flow.md) that the console
button must read "Request these changes". No key, no ciphertext and no boundary moves; there is no
`PROTOCOL.md` change.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 An order provisions immediately and is invoiced on terms](#21-an-order-provisions-immediately-and-is-invoiced-on-terms)
   - [2.2 The order is what makes it safe](#22-the-order-is-what-makes-it-safe)
   - [2.3 An order is immutable once placed](#23-an-order-is-immutable-once-placed)
   - [2.4 Three states, and overdue is derived](#24-three-states-and-overdue-is-derived)
   - [2.5 The soft cap is an alert, not a brake](#25-the-soft-cap-is-an-alert-not-a-brake)
   - [2.6 The discount is seats only](#26-the-discount-is-seats-only)
   - [2.7 Placing an order carries the counts the page was showing](#27-placing-an-order-carries-the-counts-the-page-was-showing)
3. [One copy of the arithmetic](#3-one-copy-of-the-arithmetic)
4. [Non-payment does not use suspension](#4-non-payment-does-not-use-suspension)
5. [What this costs](#5-what-this-costs)
6. [What is owed](#6-what-is-owed)
7. [Alternatives considered and rejected](#7-alternatives-considered-and-rejected)
8. [Relates to](#8-relates-to)

---

## 1. Context

Until this change, nothing an Organisation administrator could reach minted a seat.

`sync_organisation_subscription` is the function that reconciles an Organisation's seat counts, and
it is granted to **nobody**. Its header says why, in capitals: it *"RECONCILES A SUBSCRIPTION'S STATE
AND VERIFIES NO RECEIPT"*. It takes an external reference and two seat counts on the caller's word
and mints that many paid seats; the admin gate does not help, because `is_organisation_admin` only
asks *whose* seats these are, never whether anybody paid for them. While it was granted to
`authenticated`, anyone who could create an Organisation — which is any signed-in person — could call
it straight over PostgREST with an invented reference and mint themselves unlimited seats.

What the console had instead was `request_organisation_seat_change`: a function that records an
intention, charges nobody, and mints nothing. Its own header instructed the console to read
**"Request these changes"** and never Buy, Pay, Purchase or Checkout, on the reasoning that *a button
that says Buy over a function that records an intention is a lie told to somebody spending money,
which is the worst place in the product to tell one.*

That reasoning is correct, and this ADR does not argue with it. It makes it false in the other
direction.

The problem is what the request framing does to the person using it. An administrator assembled a
basket, pressed a button, and was told that nothing had been charged and nothing had changed and that
we would come back to them. That is an accurate description of the code and it is a gesture nobody
buying anything anywhere else recognises. A school administrator adding three teacher seats expects
to add three teacher seats.

## 2. Decision

### 2.1 An order provisions immediately and is invoiced on terms

Seats go live the moment the administrator commits. There is no payment step, no receipt and no hold;
the invoice follows out of band and is payable in thirty days.

**This is the decision most worth defending, because "take the money first" is the instinct.**

The alternative is holding seats until payment clears. Consider what that means in a school. An
administrator adds a Photographer seat on Friday because a teacher is shooting the gala on Monday.
Finance runs its payment batch on Thursday. **The teacher cannot shoot.** Not because anybody doubted
the school's money, and not because of any technical constraint — purely because we chose to make
provisioning wait on a treasury process that has nothing to do with us and that we cannot speed up.

Schools do not pay by card. They pay on invoice, on terms, through a finance office, on a cycle.
Designing the licensing around a card-checkout mental model imports a latency that the customer
experiences as the product being broken.

So: **provision immediately, invoice on terms.** The risk we accept is an Organisation that takes
seats and never pays, and the mitigation is the ordinary commercial one — an invoice, a due date, and
a conversation. It is not a technical gate.

**`sync_organisation_subscription` stays revoked.** This is not a relaxation of that ACL and the test
asserts it: `place_organisation_seat_order` is a *new* function with a *narrower* contract, and the
receipt-free reconcile remains reachable only with the service role.

### 2.2 The order is what makes it safe

The difference between this and simply granting the reconcile is the row it writes.

`public.organisation_seat_order` records, in one transaction with the seats:

- **both ends of the change** — what was held before and what is held after, so the delta is derivable
  and neither figure has to be trusted alone;
- **the quoted rates, not only the quoted totals** — the VAT rate, the negotiated discount and every
  unit price, because `_vat_rate_percent()` is a bare constant with no date argument and a stored rate
  is the only thing that lets the row still be explained line by line after a statutory change;
- **four monthly lines that add up by CHECK constraint** — `subtotal − discount = net` and
  `net + VAT = total` are properties of the row, not of the function that wrote it;
- **who placed it, and when.**

A seat minted with no such row is a seat nobody can invoice for. A seat minted with one is a
commercial fact, and the whole of the risk we are accepting is visible in a single table.

This is also why the order is a **new table** rather than money added to
`organisation_seat_change_request`. That table's own test fails the build if a column matching
`price|amount|currency|cost|invoice|charge|payment` ever appears on it, and that guard is not obsolete
now that money exists — it is precisely what stopped a request quietly becoming a purchase in a later
wave without anybody deciding to. Both tables are real history: one records what an Organisation
*wanted* while there was no way to give it to them, the other records what it *bought*.

### 2.3 An order is immutable once placed

Only the invoice's progress may move — `state`, `invoice_number`, `invoiced_at`, `paid_at`. Everything
else is refused, and a DELETE is refused outright.

Enforced by a trigger on the table rather than only inside the functions, for the reason 0112's
recorded-address ratchet is: **a rule that lives in a function is a rule the next function forgets.**
The guarantee this row carries is commercial — *this is what was agreed, on that day, at those rates*
— and it has to survive an operator at a psql prompt as well as an RPC nobody has written yet.

The delete refusal is the stronger half. An order edited leaves a diff somebody can argue about; an
order deleted leaves nothing, and what it deletes is the record of seats that are still live and still
being paid for. **Reducing seats is a separate act under the same floor rules** — a corrective order,
which is a new row — not an edit of what was already bought.

A later change to `organisation.discount_percent` therefore never restates an order already placed.
This is the same discipline `commission_accrual` already follows, and for the same reason.

### 2.4 Three states, and overdue is derived

`placed` → `invoiced` → `paid`. Forward only; walking an order back is a credit note, which is a
document that does not exist yet.

**Overdue is not a fourth state.** It is derived at read time from `invoiced_at` plus
`payment_terms_days`, because a stored flag would need something to flip it and **nothing in this
schema runs on a clock**. There is no scheduler that walks unpaid orders; the crons that exist drain
queues and dispatch notices, and none of them is a billing sweep. A stored overdue flag would read
"not overdue" forever — a wrong answer with the authority of a column. Derived, it is right the
instant the day passes, with nothing running.

For the closed beta the invoice itself is produced **out of band by a human**
(`settle_organisation_seat_order`, granted to nobody). Building invoice generation before an
Organisation has paid us anything is the expensive half and the most-likely-wrong half. An
admin-gated version of that function would let a customer mark its own invoice paid, which is the one
sentence that makes the whole page worthless.

### 2.5 The soft cap is an alert, not a brake

An order that takes the monthly **gross** commitment past R5 000 still provisions. It is flagged on
the row and appends its own audit action for an operator to find.

A cap that blocked would make "seats go live at once" false in exactly the case where the money is
largest and the customer most valuable — the school adding forty seats before a photo day. What a
large order genuinely needs is a human looking at it, which is what the flag is.

It is measured on the gross because credit exposure is what the customer is invoiced; measuring it on
the net would silently raise the real threshold by the tax. It is monthly, and a Flow Expansion Pack
is deliberately outside it: a one-off compared against a recurring threshold would trip the alert on a
purchase that recurs never.

### 2.6 The discount is seats only

This settles the question
[`docs/organisation-licences-page-design.md` §12 q7](../organisation-licences-page-design.md) left
genuinely open. A negotiated discount reaches the **seats** and not a Flow top-up.

Pack pricing is flat and strictly proportional at R0.50/GB with no volume curve
([ADR-0042 §2.6 and §3](0042-flow-pricing-photographer-metered.md) refuse a regressive per-GB rate in
as many words), so a pack line is size × rate and nothing else. There is deliberately no
`pack_discount` column anywhere: a column that is always zero is a question, and the answer is no.

It is also what keeps the top-up history honest. The Licences page prints a "Paid" column against each
past purchase, and with a flat, undiscounted rate that figure is exactly `gb × 0.50` — derivable from
the audit row that already exists, with no stored amount and no schema change. A discount that reached
packs would have made it non-derivable and forced the credit path to grow a money column.

### 2.7 Placing an order carries the counts the page was showing

Seat figures are **absolute targets**, not deltas — 0115's reasoning, kept: a delta recorded against a
moving inventory goes stale, and an operator reading the row a week later could not tell what it meant.

The design document named the consequence and left it open (§12 q4): an order placed from a stale page
overwrites whatever happened in between. While the button merely *recorded* a request that was worth an
open question. It stops being one here. The same absolute target now provisions immediately and the
order is immutable, so a stale page **silently retires seats a colleague bought ten minutes ago** and
there is nothing to withdraw afterwards.

So the caller sends the counts the page was showing, and `place_organisation_seat_order` refuses —
loudly, with `errcode 40001`, which the console already reads as *"nothing was written, read again and
try again"* — if the inventory moved underneath it. **The arguments have no default**, because a caller
that could omit them is a caller that can overwrite blind, and a required argument is the only version
of this guard that the next screen cannot forget.

## 3. One copy of the arithmetic

The Licences page prints two totals side by side: what the Organisation pays today, and what it would
pay if a pending order were placed. The first was already a server figure. The second is a
**hypothetical**, and nothing in the schema had ever computed one.

The tempting shortcut is to let the console multiply the unit price it already has on screen by the
number in the stepper. That is wrong for a reason that only shows at some discounts: the rounding is
**chained**, each figure derived from the *rounded* figure above it, which is what makes
`subtotal − discount = net` and `net + VAT = total` hold exactly at two decimals. A reimplementation
that rounds in parallel gets every line individually right and the total out by a cent — and the page
would then quote one figure while the order recorded another, on the one screen in the product built
for somebody spending money.

So `_quote_organisation_seat_money` owns the whole calculation and is granted to nobody.
`get_organisation_billing` **delegates to it**, `quote_organisation_seat_order` publishes it under an
admin gate, and `place_organisation_seat_order` records what it returned. The test proves the quote
reproduces the billing read column by column at the current counts, at a discount chosen to force
rounding at every step.

**The console renders and never computes.** That is the rule the whole money half of the page rests on,
and it costs a round trip per stepper press. It is paid knowingly: it is what makes the number on the
button the number on the invoice.

## 4. Non-payment does not use suspension

`organisation.state` carries `suspended`, and it is the wrong lever.

`is_organisation_admin` requires `state = 'active'`. Suspending an Organisation therefore blanks its
entire console — every management read returns nothing — **including the very invoice being chased**.
An unpaid customer would lose the ability to see what they owe, which is the opposite of what a
collections process needs.

The console shows an overdue order and nothing more. Whatever the eventual refusal is — a
publish-refusal token is the shape most likely to be right, since it stops new spend without hiding the
debt from the debtor — it is not one that blanks the screen, and it is not decided here.

## 5. What this costs

- **Ordinary commercial credit risk.** An Organisation can take seats and not pay. That is accepted
  deliberately and is the price of the Friday-gala case in §2.1.
- **A round trip per stepper press**, for the reason in §3.
- **A price change needs a deploy**, since the rate card is a canonical function rather than a table
  ([ADR-0042 §2.8](0042-flow-pricing-photographer-metered.md)). Accepted: there are four prices, they
  are set by the founders, and they have moved zero times.
- **`_vat_rate_percent()` still has no date argument.** Orders store the rate they were quoted at, so
  a rate change cannot restate history — but the function itself will need the date and jurisdiction
  arguments its own header anticipates before a second jurisdiction exists.

## 6. What is owed

1. **The collections ladder.** How long, what warnings, and what the eventual refusal actually is
   (§4). This is a policy question with consequences for parents, not only for a bursar, and it should
   not be answered by whatever the code happens to do.
2. **Invoice generation.** Deliberately out of scope for the beta; an operator raises the invoice and
   `settle_organisation_seat_order` records that they did.
3. **Whether an order can be withdrawn.** Today the answer is a corrective order under the same floor
   rules. A withdraw-before-invoice window is arguable and is not built.
4. **A retention position on `organisation_seat_order`.** It is commercial rather than personal data,
   but it names an account, and the same obligation
   [ADR-0059 §5](0059-removing-an-organisation-member-deletes-the-record.md) records is not discharged
   here.

## 7. Alternatives considered and rejected

**Grant `sync_organisation_subscription` to `authenticated`.** The shortest path and the worst one: it
verifies no receipt, takes an external reference on the caller's word, and would let anybody who can
create an Organisation mint unlimited seats over PostgREST. Rejected outright, and the test asserts it
stayed revoked.

**Hold the seats until payment clears.** §2.1. Rejected because it imports a latency the customer
experiences as the product being broken, in the one case that matters most.

**Widen `organisation_seat_change_request` with money columns.** Rejected: its own test fails the build
if one appears, correctly — that guard is what stopped a request pretending to be a purchase.

**Widen `get_organisation_dashboard` with the money**, which is what
[ADR-0055 §4](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) prescribed.
Rejected on implementation: widening a granted function's `RETURNS TABLE` is a drop-and-recreate,
`scripts/sql_functions.py`'s lint refuses a DROP inside a canonical file, and 0018 is the scar — a
recreate reset an ACL and left `create_account` anon-executable for fourteen migrations. A **new**
function has no ACL to lose. `get_organisation_billing` shipped instead, and this ADR amends §4 to say
so. The cost is that seat counts are read by two functions; the test asserts they agree.

**A hard cap that refuses a large order.** §2.5. Rejected because it breaks the page's central promise
in exactly the case where the money is largest.

**A fourth `overdue` state.** §2.4. Rejected because nothing would ever flip it.

**Per-pack FIFO for Flow**, so each top-up has its own balance and expiry. Examined and rejected in the
design document §9 once the model was understood: it needs per-purchase rows *and* a draw-down pointer,
which is the second, finer ledger [ADR-0042 §4](0042-flow-pricing-photographer-metered.md) refuses.
What ships is the label beside the accumulator — immutable purchase history, read out of the audit log,
with nothing computing an entitlement from it.

## 8. Relates to

- [ADR-0042 — Flow pricing, photographer-metered](0042-flow-pricing-photographer-metered.md) — the
  prices, the flat pack rate, the VAT posture, and the refusal of a second finer ledger.
- [ADR-0050 — Canonical function files](0050-canonical-function-files-one-file-per-function.md) — why
  every function here is a file edited in place.
- [ADR-0055 — Organisation as a commercial entity](0055-organisation-commercial-entity-outside-the-encryption-boundary.md)
  — the operator-set discount, and §4, which this amends.
- [ADR-0058 — Addressed invitations and per-photographer Flow](0058-addressed-invitations-and-per-photographer-flow.md)
  — whose "Request these changes" copy mandate this supersedes.
- [The Licences page design](../organisation-licences-page-design.md) — the page this exists to make
  true.
