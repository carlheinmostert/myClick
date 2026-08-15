# Organisation console — the Licences page

*Status: **BUILT** (2026-08-15) — the page described here ships as designed, with the four money lines and the gross total of decision 10, the live-and-explain floor of §7, and the order of §5. Five of §12's seven open questions are answered in the build; §10 is rewritten from "what does not exist yet" into what shipped, with the original kept as §10.1. The one thing this document did NOT anticipate is how large the decision in §5 actually is: provisioning before payment is a move from receipt-verified to credit-extended and needed an ADR of its own, [ADR-0062](adr/0062-an-organisation-seat-order-provisions-on-credit.md). Originally: Draft for founder review (2026-08-14). **Updated later the same day by three founder decisions, all of which land on the money in §4: prices are exclusive of VAT, so the invoice block gains a tax line and "Total a month" becomes the gross; prices live in a canonical SQL function rather than a table, which settles [§12](#12-open-questions) question 1; and an Organisation administrator SEES the discount while still being unable to SET it, which is a new decision rather than a reading of [ADR-0055 §3](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md). The first two are recorded in [ADR-0042 §2.8](adr/0042-flow-pricing-photographer-metered.md), the third in [ADR-0055 §2.1](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md); this document carries what they do to the page.** Records the design settled in conversation for the Organisation console's **Licences** page: what an Organisation owns, what it is committed to paying, and how an administrator adds to it and sees the new commitment before committing. It supersedes the Licences room described in [organisation-portal-console-design.md §9](organisation-portal-console-design.md) and the "Request these changes" framing that tranche A built, which is rejected here as unfamiliar to the people using it. Pricing is [ADR-0042](adr/0042-flow-pricing-photographer-metered.md)'s and is not re-decided. The operator-set discount is [ADR-0055 §3](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md)'s and is not re-decided either. **The largest thing to know before reading: none of the money in this design exists yet.** There is no payment rail, no price table, no invoice, and the RPC behind the button mints nothing — see [What does not exist yet](#10-what-does-not-exist-yet).*

## Table of contents

1. [What the page is for](#1-what-the-page-is-for)
2. [The reference mock](#2-the-reference-mock)
3. [Decisions taken in this session](#3-decisions-taken-in-this-session)
4. [The page, region by region](#4-the-page-region-by-region)
   - [4.1 What you own](#41-what-you-own)
   - [4.2 The discount and tax lines](#42-the-discount-and-tax-lines)
   - [4.3 Flow](#43-flow)
   - [4.4 Add to it](#44-add-to-it)
   - [4.5 The order](#45-the-order)
5. [Why an order provisions before it is paid](#5-why-an-order-provisions-before-it-is-paid)
6. [A cart on the surface, absolute targets underneath](#6-a-cart-on-the-surface-absolute-targets-underneath)
7. [The floor is explained on contact](#7-the-floor-is-explained-on-contact)
8. [Explanations live in hints, not paragraphs](#8-explanations-live-in-hints-not-paragraphs)
9. [Flow packs keep the merged runway](#9-flow-packs-keep-the-merged-runway)
10. [What existed, and what shipped](#10-what-existed-and-what-shipped)
    - [10.1 The gap, as it stood on 2026-08-14](#101-the-gap-as-it-stood-on-2026-08-14)
11. [Where the code contradicts this design](#11-where-the-code-contradicts-this-design)
12. [Open questions](#12-open-questions)

## 1. What the page is for

Three jobs, in this order, and nothing else:

1. **Show clearly what licensing the Organisation currently owns.** How many Photographer seats, how many Streaming seats, how much Flow.
2. **Show what their current financial commitment is.** One number, arrived at honestly, that a bursar can put in a budget.
3. **Give an easy way to add to it, and immediately see what the new commitment would be.** Before committing, not after.

Everything on the page earns its place against one of those three. Anything that does not is on the Members page or the Audit log.

The framing this replaces was **"Request these changes"** — an administrator assembled a basket, pressed a button, and was told that nothing had been charged and nothing had changed, and that we would come back to them. That is an accurate description of what the code does today (§10), and it is the wrong thing to show a person spending money. Nobody buying anything anywhere else recognises the gesture. A school administrator adding three teacher seats expects to add three teacher seats. So the page is built as an **order**: you add to what you own, you see the new monthly figure, you place it, and it is invoiced.

## 2. The reference mock

The agreed design is a working interactive mock at:

`/Users/chm/.cursor/projects/Users-chm-dev-myclick-org-portal/canvases/licences-page-mock.html`

It lives outside the repository and stays there. It is a design artefact, not a build target — it carries a copy of the console's design tokens so the two look like one product, but it holds no real data, talks to no server, and its arithmetic runs on constants in a script tag at the bottom of the file.

Everything described in §4 can be clicked in it: the steppers move, the floor message appears and fades, the hints answer to hover and to tap, the pending lines and the new total recompute on every change, and placing the order flips the page into its placed state.

## 3. Decisions taken in this session

Recorded so the build does not have to re-argue them.

1. **Pricing is [ADR-0042](adr/0042-flow-pricing-photographer-metered.md)'s and is not re-opened here.** Streaming R49 a month; Photographer R99 a month, which includes Streaming and carries 200 GB of Flow per holder per month; Flow packs flat at R0.50 a GB. **All of those are net of VAT** — see decision 10. **No seat volume curve ships** — [ADR-0055 §3](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) considered one and rejected it, and ADR-0042 §4 records the same follow-up as closed on those terms. The page therefore has no tier table, no "from R—", and no bulk band to explain.

2. **The discount is operator-set, shown to the administrator, and the page renders it invoice-style — list prices with a discount line beneath.** ADR-0055 §3 puts the *setting* behind a function granted to neither `anon` nor `authenticated`. That the administrator nonetheless **sees** the number is a separate decision, taken 2026-08-14 and recorded in [ADR-0055 §2.1](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) — §3 constrained setting and was always silent on seeing, so this design was relying on a decision nobody had taken. Carl's words: *show list, then a discount line, like a normal invoice.* That is the shape every person who has ever read an invoice already knows, and it keeps the negotiated number visible without implying it is a control. **If there is no discount, there is no discount line** — a row reading "Discount R0.00" invites the question "how do I get one?", which is a sales conversation, not a console.

3. **No large "commitment" banner.** An earlier sketch put the monthly total in a big block at the top of the page. Rejected: the figure is already obvious from the table that produces it, and a big number is not the right way to scare people. The total sits where a total belongs, at the foot of the rows it is the sum of.

4. **An order provisions immediately and is invoiced on terms.** Seats go live the moment the administrator commits; the invoice follows and is payable in 30 days. See [§5](#5-why-an-order-provisions-before-it-is-paid) for the reasoning, which is the strongest in this document.

5. **For the closed beta, invoices are issued out of band by the operator.** The console shows the order and its state — "invoiced, awaiting payment" — and does not generate the invoice. Building invoice generation before a school has paid us anything is the expensive half and the most-likely-wrong half.

6. **A cart on the surface, absolute targets underneath.** The stepper edits a total; the pending line renders a difference. See [§6](#6-a-cart-on-the-surface-absolute-targets-underneath).

7. **The floor is explained on contact, not permanently.** The minus button stays live at the floor and says why when pressed, rather than sitting disabled and silent. See [§7](#7-the-floor-is-explained-on-contact).

8. **Explanations live in hints, not paragraphs.** Carl: *avoid having masses of text to explain things on the pages directly.* See [§8](#8-explanations-live-in-hints-not-paragraphs).

9. **Flow packs keep the merged runway.** Per-pack FIFO with a start and an end date per purchase was asked for, examined, and rejected once the model was understood. See [§9](#9-flow-packs-keep-the-merged-runway).

10. **Prices are exclusive of VAT, so the page prints four lines and not two** (founder decision, 2026-08-14; [ADR-0042 §2.8](adr/0042-flow-pricing-photographer-metered.md)). R99, R49 and R0.50 a GB are net figures. The money block therefore reads subtotal, discount, tax, total — and **"Total a month" is the gross**, because the gross is what the school's finance office pays and what a bursar budgets. A page that summed net prices and labelled the result the monthly commitment would be understating the bill by the tax, on the one screen in the product built for somebody spending money. The **rate is not written into this document** and must not be typed into the console: it is statutory, it moves, and it lives beside the prices as one value (decision 11).

11. **Prices live in a canonical SQL function, not in a table** (founder decision, approved 2026-08-14; [ADR-0042 §2.8](adr/0042-flow-pricing-photographer-metered.md)). This settles [§12](#12-open-questions) question 1, which asked where prices live. A table needs a writer function and an admin surface, and nobody is going to build either for four numbers — so a price change would in practice be a migration or an operator hand-editing production, neither of which has a diff or a reviewer. A canonical file under `supabase/schema/functions/` ([ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md)) changes through a pull request and the CI gate, which is the review a price deserves. The mock's hard-coded constants (§2) are replaced by a read of that function, not by a second copy of the numbers in JavaScript.

## 4. The page, region by region

Four regions and a placed-order block, in the order a reader meets them.

### 4.1 What you own

A table, one row per product, columns: **Licence, Owned, Assigned, Available, Each, A month.**

| Licence | Owned | Assigned | Available | Each | A month |
|---|---:|---:|---:|---:|---:|
| Photographer | 8 | 6 | 2 | R99.00 | R792.00 |
| Streaming | 20 | 17 | 3 | R49.00 | R980.00 |

A table rather than the stat-tile cards the console uses today, because this is the one place in the product where somebody is comparing quantities against money, and a table is what comparison wants.

Two things worth stating because they will be asked. **The monthly figure is computed from what is owned, not from what is handed out** — an Organisation pays for the seat it bought whether or not a person is sitting in it, which is exactly what makes "Available: 2" a number worth showing rather than a curiosity. And **"Available" must mean genuinely spare**, which is not the same as owned minus assigned; a seat reserved for somebody who has been invited but has not yet arrived is out of the pool too (§11).

The Licence column carries the one piece of product doctrine this page is responsible for repeating, in a hint rather than in prose: *a licence is the right to a role, never the grant of it.* Assigning a Photographer seat does not make anybody a photographer of anyone's children — they still ask, and the Click's admin still approves ([ADR-0025](adr/0025-photographer-role-request-and-approve.md), and [slice 1 §3](organisation-portal-slice-1-design.md) decision 2). This is the single most expensive misunderstanding available on this page and it gets one sentence, on demand.

### 4.2 The discount and tax lines

Beneath the rows, four lines in the invoice idiom:

```
Subtotal              R1 772.00
Discount, 10%          -R177.20
VAT                     R239.22
Total a month         R1 834.02
```

**The prices in the table above are net of VAT** ([ADR-0042 §2.8](adr/0042-flow-pricing-photographer-metered.md), decision 10), so the tax is its own line and the total beneath it is the gross. That ordering is not cosmetic: tax is charged on the discounted amount, so the discount line has to sit above it. The figures above are worked at 15% for illustration — **the rate is not a constant of this design.** It is statutory, it changes, and it is read from the same canonical function as the prices (decision 11); nothing in the console or in this document should carry a second copy of it.

The tax line is labelled and never folded into the total, because a school reclaims it and a finance office needs to see it separately. If myClick is not a registered VAT vendor on the day a school is first invoiced — an accountant's question, deliberately unanswered in ADR-0042 §2.8 — then the rate is zero, **the line is not rendered at all**, and the total equals the discounted subtotal. That is the same rule the discount line already follows, for the same reason: a line reading "VAT R0.00" is a question, not information.

The discount line carries a hint: *Agreed with myClick. It cannot be changed from this console — ask your contact if it needs to.* That sentence does two jobs at once. It tells the truth about where the number came from, and it forecloses the support ticket asking where the control is. That the administrator sees the number at all is [ADR-0055 §2.1](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md)'s decision of 2026-08-14; that they cannot set it is ADR-0055 §3's, unchanged.

When `discount_percent` is zero the discount line is not rendered at all, and the tax is computed on the plain subtotal.

### 4.3 Flow

A bar, a balance, and a runway date:

> **320 GB left** of 600 GB — runway ends 2 August 2027

Then a **top-up history** table — each purchase with its date, its size, what was paid, and the runway as it stood at the time:

| Top-up | Size | Paid | Runway ran to |
|---|---:|---:|---|
| 2 August 2026 | 100 GB | R50.00 | 2 August 2027 |
| 12 March 2026 | 500 GB | R250.00 | 12 March 2027 |

This is the shape the merged runway forces, and §9 explains why. One balance, one date, and the history sitting underneath to answer "what did we buy and when" without pretending each purchase still exists as a separate thing — because it does not.

Two hints carry the Flow model, which is the most confusing thing on the page. The heading hint: *each Photographer licence carries 200 GB a month, private to its holder; a pack is bought once, shared across the Organisation, and drawn on only after a photographer has spent their own 200 GB.* That is ADR-0042 as amended on 2026-08-09 and [ADR-0055 §2.3](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) as amended to match — the bundle is per person, the pack is the only pooled thing. The runway hint: *top-ups merge into one balance, and the newest carries the whole balance with it, so nothing you have bought expires while you keep topping up.*

That second sentence is true and it has a limit that should be said out loud rather than discovered: it holds **while you keep topping up**. A balance allowed to run past its expiry is gone, and the next top-up starts from what was still live at the time, not from what was ever bought. The hint is honest as written; the page should not be tempted into implying the balance is immortal.

### 4.4 Add to it

A bordered block, three rows.

- **Photographer seats** — R99.00 each, a month. A minus, the target, a plus. Under the number, in small muted text, the standing fact that constrains it: *6 assigned*.
- **Streaming seats** — R49.00 each, a month. The same control.
- **Flow top-up** — R0.50 a GB, flat. A row of pack buttons: None, 100 GB, 250 GB, 500 GB, 1 TB. Not a stepper, because a pack is a purchase rather than a level, and because ADR-0042 §2.6 already sells them as round packs at those exact sizes.

Beneath the three rows, the pending order, which appears only when something has changed:

```
+3 Photographer seats  (8 to 11)
250 GB Flow top-up  -  R125.00 once

New total R2 141.42 a month incl. VAT, plus R143.75 once
```

**The figures a reader can check, since somebody will.** Eleven Photographer seats at R99 and twenty Streaming seats at R49 is R2 069.00 net; less the 10% discount, R1 862.10; plus tax at the illustrative 15%, **R2 141.42**. The 250 GB pack is R125.00 net, R143.75 with tax. *(The pack is shown here at list — whether a negotiated discount reaches a Flow top-up as well as a seat is [§12](#12-open-questions) question 7, and it is genuinely undecided.)* The figure this replaces read "R1 861.65 a month", which was 45 cents short of its own arithmetic before any tax was added; it is corrected here rather than left to be found on an invoice.

Both halves of the line are gross, and deliberately: a person deciding whether to place an order is deciding whether to spend the gross. The net and the tax are visible immediately above, in §4.2's block, for the reader who needs to split them.

and the button, with the terms beside it rather than buried:

> **Update licences** — Seats go live at once. We invoice afterwards, payable in 30 days.

The button is disabled until something has actually changed, so it cannot be pressed into a no-op.

### 4.5 The order

Once placed, a block confirming what happened and what happens next:

> **Updated 14 August.** Your new seats are live.
> *Invoice to follow — awaiting payment.*

Two facts, deliberately separated. The seats are live *now* — that is the thing the administrator needs in order to go and assign them. The invoice is a separate, later, slower thing, and saying so plainly is what stops somebody waiting for a payment step that is not coming.

## 5. Why an order provisions before it is paid

This is the decision most worth defending, because "take the money first" is the instinct.

The alternative is holding seats until payment clears. Consider what that means in a school. An administrator adds a Photographer seat on Friday because a teacher is shooting the gala on Monday. Finance runs its payment batch on Thursday. **The teacher cannot shoot.** Not because anybody doubted the school's money, and not because of any technical constraint — purely because we chose to make provisioning wait on a treasury process that has nothing to do with us and that we cannot speed up.

Schools do not pay by card. They pay on invoice, on terms, through a finance office, on a cycle. Designing the licensing around a card-checkout mental model imports a latency that the customer experiences as the product being broken.

So: **provision immediately, invoice on terms.** The risk we accept is a school that takes seats and never pays, and the mitigation is not a technical gate but the ordinary commercial one — an invoice, a due date, and eventually a suspension. `organisation.state` already carries `suspended` for exactly this ([slice 1 §4.1](organisation-portal-slice-1-design.md)).

**The order records the price as quoted at that moment, with the discount already applied.** A later change to `organisation.discount_percent` therefore never restates an order that has already been placed. This is the same discipline `commission_accrual` already follows — an accrual records the rate and the revenue at the time it was computed, precisely so that a later rate change cannot rewrite history ([slice 1 §4.6](organisation-portal-slice-1-design.md)). An order is history in the same sense: it is what was agreed, on the day, and it stops being a function of current settings the instant it is placed.

Worth distinguishing this from the rule ADR-0042 §4 lays down against storing derived totals. That rule refuses a **second accumulator** — a running total that summarises rows and goes stale when they change underneath it. A quoted order price is the opposite: it is not derived from anything current, it is a recorded fact about a past moment, and its whole value is that it does *not* track. Storing it is required, not forbidden.

## 6. A cart on the surface, absolute targets underneath

`request_organisation_seat_change` takes **absolute targets**, not deltas, and this design does not change that. From its header in `supabase/schema/functions/request_organisation_seat_change.sql`:

> `-- ABSOLUTE TARGETS, NOT DELTAS, for both seat products. A delta recorded against a`
> `-- moving inventory goes stale the moment anything else changes, and an operator`
> `-- reading the row a week later could not tell what it meant.`

That reasoning is sound and is kept. Flow is the deliberate exception in the same header — `p_flow_pack_topup_gb` is an **amount**, because a prepaid pack rolls over and cannot be reduced, so there is nothing a lower target could mean.

But an administrator adding three seats is thinking *"three more teachers"*, not *"eleven"*. So the surface speaks in the cart idiom and the wire speaks in totals:

- The stepper's value **is** the target the server will receive. Pressing plus three times on a row showing 8 makes it 11.
- The pending line renders the **difference**, with the target in brackets so nothing is hidden: `+3 Photographer seats (8 to 11)`.
- The server receives `p_photographer_seats = 11`.

One way to count seats, one familiar metaphor, and no translation layer that could drift. The bracketed "(8 to 11)" is what makes the two readings visibly the same fact rather than two facts the user has to trust are consistent.

The consequence worth naming: because the value is a target rather than a basket line, an order placed against a stale page could overwrite a change made elsewhere in the meantime. See [§12](#12-open-questions).

## 7. The floor is explained on contact

Seat counts cannot go below what is already out. The code enforces this per product and raises if violated — correctly, because choosing whose seat to take away is not a stepper's decision. Reducing seats is an act with a victim, and it belongs on the Members page where you can see who.

The interaction question is what the minus button does when you are already at the floor. The console today disables it. This design **keeps it live** and has it say why:

> *6 are handed out. Take one back on the Members page to go lower.*

The message appears on press and fades after about four seconds.

The reasoning is that **a disabled control that explains nothing is the dead end this replaces.** A greyed-out minus tells the user that something is wrong and refuses to say what — so they press it again, then look for a setting, then write to us. A live control that answers on contact turns the same constraint into an instruction, and it names the place to go and fix it. The message is transient because it is an answer to an action, not a standing condition, and a permanently displayed caveat is exactly the "masses of text" §8 exists to prevent.

The standing fact — *6 assigned* — is always visible under the number. That is the information; the floor message is the explanation, and only the explanation is on demand.

## 8. Explanations live in hints, not paragraphs

Carl's instruction: *avoid having masses of text to explain things on the pages directly.*

Every explanation on this page sits behind a small circular **"i"** next to the thing it explains. There are six of them in the mock — on the "What you own" heading, on each of the two product names, on the discount line, on the Flow heading, and on the runway date.

Two requirements on the affordance, both load-bearing:

- **It answers to tap as well as hover.** Hover-only would lock every phone and tablet out of every explanation on the page, and a school administrator on an iPad is not an edge case here.
- **Only one is open at a time**, and tapping anywhere else closes it.

**This establishes a pattern the console does not currently have.** There is no tooltip, popover, disclosure widget or explanation-on-demand affordance anywhere in `web/console/` today — the grep for `tooltip`, `popover`, `aria-describedby`, `role="tooltip"`, `<details>` and `<summary>` returns nothing across every file. What exists is a CSS class named `.hint` that is something else entirely: an always-visible muted paragraph, defined in `web/console/console.css` as `.hint { font-size: 13px; color: var(--muted); margin-top: 14px; }` and used about eight times in `index.html` as standing prose. The only native `title` attribute in the console is on a member row and carries a raw account UUID for inspection, not an explanation.

So this is a new component, and it should be built as one — a shared thing, not six copies. **The Members table redesign will reuse it**, and it is the reason to get the accessibility right once rather than three times. Naming will need care given `.hint` is already taken for the opposite thing.

## 9. Flow packs keep the merged runway

Carl asked for per-pack FIFO: each top-up as its own line with its own start and end date, drawn down oldest first. The data model deliberately does the opposite, and once that was shown, **the merged runway was accepted.** Recording both halves, because the rejected option is the intuitive one and will be proposed again.

### What the code actually does

`public.organisation_flow_pack` is **one row per Organisation**, defined in `supabase/migrations/0107_organisation_flow_pool.sql`:

```sql
create table if not exists public.organisation_flow_pack (
    organisation_id uuid primary key references public.organisation (id) on delete cascade,
    balance_gb      numeric(12,2) not null default 0,
    expires_at      timestamptz,
    charged_from    date not null,
    credited_at     timestamptz not null default now(),
    updated_at      timestamptz not null default now(),
    constraint organisation_flow_pack_non_negative check (balance_gb >= 0)
);
```

`organisation_id` is the primary key, so there is exactly one row. One `balance_gb`. One `expires_at`. There is no per-purchase row anywhere and nothing ever adds one.

`credit_organisation_flow_pack` in `supabase/schema/functions/credit_organisation_flow_pack.sql` treats the two columns asymmetrically, on purpose:

```sql
    on conflict (organisation_id)
    do update set balance_gb   = v_remainder + excluded.balance_gb,
                  charged_from = excluded.charged_from,
                  expires_at   = excluded.expires_at,
                  credited_at  = now(),
                  updated_at   = now();
```

The **balance accumulates** — `v_remainder` is what is still live on the existing pack, plus what was just bought. The **expiry is replaced** — a straight overwrite, no `greatest()`, no per-purchase expiry retained. Its own header says why:

> `--   expires_at   is REPLACED rather than accumulated, because a balance has one`
> `--                runway and the newest purchase sets it — ADR-0042's roughly`
> `--                twelve-month runway is on the pack, not on each gigabyte in it.`

That is the whole idea in one line. **The runway is a property of the pack, not of each gigabyte in it.** Buying more Flow re-anchors the runway for everything you are still holding.

### Why FIFO was rejected

Per-pack FIFO needs two things the model does not have and does not want. It needs **per-pack rows** — a purchase table with its own balance and expiry per row. And it needs a **draw-down order** — state saying which row is being spent, maintained correctly across every debit, every expiry and every top-up.

That is a second, finer ledger, and ADR-0042 §4 refuses one under the entry *"One accumulator, and a second, finer ledger is refused"*. That entry is written about the consumption side — it refuses a per-delivery row in favour of one `flow_usage_period.bytes_used` per account per month — but both of its named hazards transfer to the credit side unchanged. A stored per-row balance is **a second copy of a truth**, so it goes stale the moment anything writes the rows it summarises without writing the summary, and nobody sees the divergence until the money is already wrong. And the draw-down pointer is itself state that every path must maintain, which is the same class of invariant that has to be right in five places and will eventually be right in four.

The rule the ADR states for exactly this case is that anything the design needs to know about portions is **derived** from rows that already exist, or recorded as a **label beside** the accumulator, rather than as another number.

### What the page shows instead

One balance, one runway date, and a **top-up history** listing each purchase with its size, its price, and the runway as it then stood. That is the label-beside-the-accumulator answer: it tells the administrator everything FIFO would have told them about what they bought and when, without a second ledger claiming to be authoritative about what is left.

It also makes the merged runway legible rather than surprising. Reading that a 500 GB purchase in March ran to March 2027, and that a 100 GB purchase in August moved the whole balance out to August 2027, is the clearest possible statement of what topping up does.

**This history has no home today.** `organisation_flow_pack` is a single row that each credit overwrites, so the previous top-up's size and expiry are gone the moment the next one lands. `credit_organisation_flow_pack` does write an audit entry, but it calls `public._audit_append` — the general audit log — not `_organisation_audit_append`, so it does not appear in the Organisation-visible audit log that A24 added and `list_organisation_audit_log` reads. Something has to record it. Note that this is not a second ledger in the refused sense: it is immutable history of purchases, like `commission_accrual`, and nothing computes an entitlement from it.

## 10. What existed, and what shipped

**Everything in this section has been built** (2026-08-15, PR against `staging`; the trust-model
change it required is [ADR-0062](adr/0062-an-organisation-seat-order-provisions-on-credit.md)). The
original text is kept below, verbatim and unedited, because it is the record of the gap this page had
to close and every line of it explains why one of the pieces is shaped the way it is.

What shipped, against each of the things this section said did not exist:

| Then | Now |
|---|---|
| "`request_organisation_seat_change` records a request and charges nobody." | Still true, and it is no longer the button. `place_organisation_seat_order` **provisions the seats** and records a priced order; the request RPC is kept for the rows already written and for a school that has one still open. Its header, which mandated the "Request these changes" copy, is rewritten in the same commit — the copy could not ship over the old function without becoming the lie that header names. |
| "`settle_organisation_seat_change_request` is the operator's out-of-band close-out, granted to nobody." | Unchanged, and joined by `settle_organisation_seat_order` on the same terms. For the beta the invoice is raised by a human; an admin-gated version would let a school mark its own invoice paid. |
| "There is no price, product or invoice table anywhere in the schema." | Prices are a canonical function (`list_product_prices`, `_list_price`); the **order** is a table, `public.organisation_seat_order`, created by migration `0129`. There is still no invoice table, deliberately — decision 5. |
| "Prices have a home now, and it is empty." | Filled. `list_product_prices` is the rate card; `_list_price` is the server-side accessor an order records a price from. |
| "No tax exists anywhere in the schema." | `_vat_rate_percent()` is the single statutory number, and an order **stores the rate it was quoted at**, because that function is a bare constant with no date argument and a stored rate is the only way the row still reads correctly after a change. |
| "The discount is not readable by the console." | `get_organisation_billing` returns it, with `discount_applies` so the page can render **no line at all** when there is none. `set_organisation_discount` is untouched and still granted to nobody. |

Two things named here as work were done differently from the way this section anticipated, and both
are recorded rather than quietly changed:

- **The discount read is a new function, not a widened `get_organisation_dashboard`.** This section
  and [ADR-0055 §4](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) both
  prescribed the widening and both correctly described it as a drop-and-recreate with the 0018 scar
  attached. That reasoning is exactly why it was not done: `scripts/sql_functions.py`'s lint refuses a
  `DROP` inside a canonical file, quoting the 0018 failure in its own error string. A new function has
  no ACL to lose. ADR-0055 §4 is amended.
- **The order records the money on its own table rather than on the request.**
  `organisation_seat_change_request`'s test fails the build if a price column appears on it. That
  guard is not obsolete now that money exists — it is what stopped a request quietly becoming a
  purchase — so the order is a new table beside it.

### 10.1 The gap, as it stood on 2026-08-14


Stated plainly, because it is the largest gap between this design and shipping it. **There is no payment rail at all.**

- **`request_organisation_seat_change` records a request and charges nobody.** Its own header, in capitals: `-- THE DASHBOARD'S COMMIT BUTTON. IT RECORDS A REQUEST. IT CHARGES NOBODY.` It writes one row to `organisation_seat_change_request` plus audit entries. It mints no seat, retires no seat, and touches nothing financial. The header goes on: *"There is no payment rail for an Organisation, no invoice behind this, and no RPC in this wave mints or retires a seat because of it — `sync_organisation_subscription` is still granted to nobody."*

- **`settle_organisation_seat_change_request` is the operator's out-of-band close-out, granted to nobody.** There is exactly one ACL line in `supabase/schema/functions/settle_organisation_seat_change_request.sql`, and `authenticated` appears in the revoke rather than in a grant: `revoke all on function public.settle_organisation_seat_change_request(uuid, text) from public, anon, authenticated;`. Its header: *"Until there is a payment rail that is a human with the service role, and the ACL is what says so"*, and *"IT MARKS THE REQUEST FULFILLED AND DOES NOT MINT A SEAT."* It is reachable only with the service role. Nothing in the console can call it.

- **There is no price, product or invoice table anywhere in the schema.** Every `create table` in `supabase/` was enumerated and none of them holds a price, a product catalogue, an invoice, a tariff, a plan or an order. The near misses do not close the gap: `subscription` is the only billing-adjacent table and carries no amount and no currency, only `paid_seat_count`, a free-text `tier`, and provider references; `licence.product` is a two-value enum column (`photographer` / `streaming`), which is an axis on a seat, not a catalogue; and `invoice` appears only as a member of the `subscription_provider` enum and as a nullable `invoice_number` column on `organisation_audit_log`, whose own comment says *"Null until billing. A basket seat-change request is an Order and will carry an invoice number when invoices exist."*

  That last comment is worth noticing for two reasons. The schema already calls a seat-change request an **Order**, which is the framing this design adopts. And it states in the schema itself that invoices do not exist.

- **Prices have a home now, and it is empty.** Every rand figure on this page — R99, R49, R0.50 a GB, and the tax rate that decision 10 adds — still lives only in ADR-0042 and in whatever renders it, and nothing in the database knows what a Photographer seat costs. What changed on 2026-08-14 is that the *shape* of the answer is settled: a canonical function file under `supabase/schema/functions/` ([ADR-0042 §2.8](adr/0042-flow-pricing-photographer-metered.md), decision 11), not a table. It is a new function, so it needs no migration ordinal ([ADR-0050](adr/0050-canonical-function-files-one-file-per-function.md)); it is a granted read, so its grant is restated on every recreate and asserted in a test. The mock still hard-codes the numbers in a script tag, which is honest for a mock and is not the shippable answer.

- **No tax exists anywhere in the schema.** The word VAT appears in no table, no function and no column comment, which is what made decision 10 necessary in the first place. Whatever renders the money block reads the rate from the price function alongside the prices, and an order records the tax it was quoted at in the same way it records the price — a rate change must no more restate a placed order than a discount change does (§5).

- **The discount is not readable by the console.** `set_organisation_discount` is operator-only — `revoke all ... from public, anon, authenticated`, headed `-- OPERATOR ONLY — granted to NOBODY` — which is ADR-0055 §3 working as designed. But the read is missing too: `discount_percent` does not appear in `get_organisation_dashboard`, and the string `discount` does not appear anywhere in `web/console/`. To render the discount line in §4.2 the dashboard read has to start returning it. The decision this implied is now taken and written down where it belongs: the administrator **sees** the discount and **cannot set** it ([ADR-0055 §2.1](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md), 2026-08-14), because §3 constrained setting and had always been silent on seeing. **Adding the column is a drop-and-recreate of a granted function**, so its revoke and grant are restated in the same change and asserted in a test — the repo's scar is migration 0018, where `create_account` sat `anon`-executable for fourteen migrations after exactly this kind of edit.

To ship this page as designed, then, the work is: the price function written and read (decision 11), an order entity that records what was quoted — including the tax rate it was quoted at — a provisioning path that actually mints and retires seats on commit, a place for the top-up history, and the discount added to the dashboard read. The invoice itself is deliberately not on that list — see decision 5.

## 11. Where the code contradicts this design

Three places, each verified against the source. The code lives on `feat/org-console-a23-a24` (and identically on `feat/org-console-portal-rebuild` and `feat/org-console-quiet-ui`); it is not on `main`.

**1. The floor is wider than "assigned".** Decision 6 was stated as flooring at the number of seats *currently handed out*. The code floors at seats **out of the pool**, which is assigned **or held for somebody who has been invited**, and says so emphatically in `request_organisation_seat_change.sql`:

> `-- THE FLOOR IS SEATS OUT OF THE POOL, NOT SEATS ASSIGNED (0117). A seat HELD for`
> `-- somebody who has been invited is out of the pool exactly as an assigned one`
> `-- is, so it has to raise the floor too. Counting only assignees would let an`
> `-- admin request fewer seats than there are reservations, and the request would`
> `-- then be unfulfillable without quietly cancelling somebody's invitation`

The code is right and the design should follow it. Two consequences for this page, both real. The **"Available" column** in §4.1 cannot be owned minus assigned — it must be owned minus out-of-pool, or it will show spare seats that cannot be handed to anyone. And the **floor message** in §7 and the caption under the stepper cannot say only "6 are handed out" when some of those six are reservations; a message naming the wrong reason sends the administrator to the Members page looking for an assignee who does not exist. The runtime error text already models the right wording: *"% photographer seats are handed out or held for somebody who has been invited"*, with the remedy *"Take a seat back from somebody first, or cancel a reservation."*

Note there is documentation drift here independent of this design: the function's own header, the function comment, and the column comments in `0115_organisation_seat_change_requests.sql` all still carry the older, narrower "handed out" wording, which migration 0117 superseded in the code. The error text is correct; the comments around it are stale.

**2. The code mandates the copy this design rejects.** The same header states:

> `-- The console button therefore reads "Request these changes" and must never read`
> `-- Buy, Pay, Purchase or Checkout. A button that says Buy over a function that`
> `-- records an intention is a lie told to somebody spending money, which is the`
> `-- worst place in the product to tell one.`

That instruction is correct **for the function as it stands**, and it is the thing this design changes. The resolution is not to argue with the comment but to make it false in the right direction: the button may only say "Update licences" and the page may only promise "Seats go live at once" once the RPC actually provisions. Shipping the new copy over the current function would be precisely the lie the comment names. **The copy change and the provisioning change are one piece of work and must land together.**

**3. The existing Licences room is a different shape entirely.** `renderDashboard` in `web/console/views.js` renders two stat tiles, a muted hint line, three cards each with a stepper, an outstanding-request block, and a basket ending in "Request these changes" and the line *"Nothing is charged and nothing changes yet. There is no payment rail for an Organisation, so this records what you want and we come back to you."* There is no table in the room at all. This design replaces that layout rather than adjusting it. Worth noting the region is `#licenses-region` and the room key is `"licenses"` — American spelling in the code against British everywhere else, a small inconsistency already flagged in [slice 1 §11](organisation-portal-slice-1-design.md) and worth settling while the file is open.

## 12. Open questions

**Five of these seven are now answered** (2026-08-15, in the build and in
[ADR-0062](adr/0062-an-organisation-seat-order-provisions-on-credit.md)). Each is struck through with
its answer beneath it rather than deleted, because the reasoning that was open is what makes the
answer readable — and because two of them were answered by the build **forcing** the question rather
than by anybody choosing to open it.

Things the decisions above do not settle.

1. ~~**Where do prices live?**~~ **Settled 2026-08-14: a canonical SQL function, not a table** ([ADR-0042 §2.8](adr/0042-flow-pricing-photographer-metered.md), decision 11). The question as posed offered a table, a shared constants file, or the ADR remaining the only source with both ends hard-coding it; the answer is the one that puts a price change through a pull request and the CI gate rather than through a migration or a hand-edited production row. The tail of the question is **not** settled and is worth keeping: whether a price is ever genuinely per-Organisation, which the operator-set discount arguably already makes true by another route. The discount is the right shape for that — a field on the organisation, not a second catalogue — and a school needing a different *list* price is the thing that would send this decision back for review.

2. ~~**Is an order editable after placing?**~~ **Settled 2026-08-15: NO, and it is enforced on the table** ([ADR-0062 §2.3](adr/0062-an-organisation-seat-order-provisions-on-credit.md)). Only the invoice's progress may move, and a DELETE is refused outright — an order deleted takes with it the record of seats that are still live and still being paid for. A correction is a second, corrective ORDER under the same floor rules, which is the option this question listed last and which is right for exactly the reason the question gives: the seats have already provisioned, so a correction is a real retirement of a real seat. A withdraw-before-invoice window is still arguable and is not built. The original text:  The placed state in §4.5 shows the order and its state but offers no action. If an administrator adds three seats and immediately realises it should have been two, the answer today is a support request. Options are a withdraw window, an edit-before-invoice window, or placing a second corrective order — with the caveat that seats have already provisioned, so a correction is a real retirement of a real seat and hits the floor rules in §7.

3. **Partly settled 2026-08-15, and the settled half is a REFUSAL.** Non-payment does **not** use `organisation.state = 'suspended'`, which decision 4 named as the mitigation: `is_organisation_admin` requires an active Organisation, so suspending a school blanks its whole console **including the invoice being chased**, and an unpaid customer would lose the ability to see what they owe. The page shows an overdue order and nothing more. The ladder itself — how long, what warnings, whether the eventual refusal pauses publishing or removes seats, and whether a lapsed Organisation's parents lose sponsored receive — remains OPEN and is owed ([ADR-0062 §4 and §6](adr/0062-an-organisation-seat-order-provisions-on-credit.md)). A publish-refusal token is the shape most likely to be right, since it stops new spend without hiding the debt from the debtor. The original text:  Decision 4 accepts the risk and names suspension as the commercial mitigation, but not the ladder: how long, what warnings, whether suspension pauses publishing (as Flow exhaustion does under ADR-0042 §2.5) or removes seats, and whether a suspended Organisation's parents lose sponsored receive entitlements. This is a policy question with real consequences for children's parents, not only for the bursar, and it should not be answered by whatever the code happens to do.

4. ~~**Concurrency on absolute targets.**~~ **Settled 2026-08-15: a version stamp on submit, and it is REQUIRED.** The question's own third option — accepting it for a beta with one administrator per school — stopped being available the moment the button provisioned: the same absolute target now takes effect immediately and the order is immutable, so a stale page silently retires seats a colleague bought ten minutes ago and there is nothing to withdraw afterwards. `place_organisation_seat_order` takes the seat counts the page was showing and refuses with `40001` if they moved; the arguments have **no default**, because a caller that could omit them is a caller that can overwrite blind. The original text:  Because the stepper submits a total rather than a delta (§6), two administrators on the page at once — or one administrator on a page left open while a seat was assigned elsewhere — can silently overwrite each other. A read-modify-write over a stale total is exactly the hazard absolute targets otherwise avoid. Whether the answer is a version stamp on submit, a refresh-on-focus, or accepting it for a beta with one administrator per school is unresolved.

5. ~~**What the invoice state machine actually is.**~~ **Settled 2026-08-15: THREE states, and overdue is not one of them.** `placed` -> `invoiced` -> `paid`, forward only, moved by `settle_organisation_seat_order` — an operator with the service role, since the invoice itself is produced out of band for the beta. **Overdue is DERIVED** at read time from the invoice date plus the terms, never stored, because a fourth state would need something to flip it and nothing in this schema runs on a clock: a stored flag would read “not overdue” forever, which is a wrong answer with the authority of a column. The original text:  Decision 5 keeps invoice generation out of the beta, but the console still has to display a state. "Invoiced, awaiting payment" implies at least a placed / invoiced / paid / overdue progression, and something has to write those transitions while the invoice itself is being produced by a human out of band.

6. ~~**The hint component's name and home.**~~ **Settled and shipped before this page was built.** It is `tip(lines, label)` in `web/console/views.js`, rendering `.tip` / `.tip-mark` / `.tip-body`, styled in `console.css`. It is deliberately NOT called `.hint`, which is already the muted paragraph under the sign-in form — reusing the name would have silently restyled a screen this change is not about. It answers to tap as well as hover, only one is open at a time, and pressing anywhere else in the admin region closes it. The Members table established it and this page reuses it unchanged, which was the point of getting the accessibility right once. One further collision worth recording for the next screen: `.role` is the badge beside the Organisation name, so a table cell uses `td.role-cell`. The original text:  §8 establishes a pattern the console does not have, and `.hint` already means the opposite thing in `console.css`. The name, the file it lives in, and its keyboard and screen-reader behaviour need settling once, before the Members redesign reuses it.

7. ~~**Does a negotiated discount reach a Flow top-up, or only the seats?**~~ **Settled 2026-08-15: SEATS ONLY** ([ADR-0062 §2.6](adr/0062-an-organisation-seat-order-provisions-on-credit.md)). Pack pricing is flat and strictly proportional with no volume curve, so a pack line is size times rate and nothing else; there is deliberately no `pack_discount` column anywhere, because a column that is always zero is a question whose answer is no. It is also what keeps §4.3's “Paid” column derivable — with a flat, undiscounted rate the figure is exactly `gb x 0.50`, computed from the rate card at read time with no stored amount and no schema change, where a discount reaching packs would have forced the credit path to grow a money column and an ordinal. The ADR-0055 §2.5 evidence the question rightly called thin is not what decided it. The original text:  Raised by putting a tax line beneath the discount line (§4.2) and finding that the once-off pack sits outside both. ADR-0055 §2.5 says commission is computed on **all** organisation spend including Flow top-ups and **after** the discount, which reads as though the discount does apply — but that sentence is about what a salesperson earns, not about what a school is charged, and it is thin evidence to price a pack on. ADR-0042 §2.6 meanwhile is emphatic that pack pricing is flat and proportional with no volume discount, which is a different question again (that one is about size, this one is about the customer). §4.4 shows the pack at list until this is answered.
