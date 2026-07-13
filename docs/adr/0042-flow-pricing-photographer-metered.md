# ADR 0042 — Flow pricing: the photographer is metered on what they send; the receiver pays a flat licence

*Status: Accepted (2026-07-13). Resolves the pricing/metering question parked by [ADR-0041](0041-encrypted-blobs-on-cloudflare-r2.md) and [ADR-0012](0012-capture-eligibility-vs-billing-licence.md) §6. myClick never gates quality — full resolution and unlimited video for everyone, automatic. Monetisation is **two-sided**. A receiver holds a flat **Streaming licence (R49/month)** — this is [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)'s parent receive-subscription, now priced — and is **never** Flow-metered. A photographer holds a **Photographer licence (R99/month)** that includes Streaming, the right to shoot and publish, and a bundled **200 GB of Flow per month**. **Flow is a value meter, not a cost meter**: because blobs live on Cloudflare R2 ([ADR-0041](0041-encrypted-blobs-on-cloudflare-r2.md)) delivery costs us almost nothing, so Flow exists to fairly charge heavy users, not to recover cost. Flow counts real storage held plus real deliveries, where a **delivery is metered at link-handoff** — the moment the gating RPC (`fetch_stream_blob_ciphertext`) issues a fetch URL to a recipient, counted once per recipient per photo — and is debited from the **publisher's** Flow, never the receiver's. The governing rule is **you are metered only for what you control**: the photographer controls what they send, so they meter; the parent cannot control what a school sends them, so they pay flat and are never metered. Overflow is graceful and never mid-shoot — warnings at ~80% and ~90%, then a grace window, then only **new publishing** pauses (capture always works, already-published photos stay live, nothing on the device is lost); top up with a prepaid **Flow Expansion Pack**, a consumable that **rolls over** (~12-month runway), draws down after the bundle, is pooled across the family, and is priced **flat at R0.50/GB** (100 GB R50 / 250 GB R125 / 500 GB R250 / 1 TB R500). There is **no free tier** — enrolling and being a protected subject stay free, but shooting or receiving needs a licence, each with a **free trial**. The **family shares one licence** across the household (up to six, Apple Family Sharing), pooling its Flow and packs. Licences are StoreKit auto-renewable subscriptions; packs are consumable IAPs; metering lives in the Supabase gating RPC. This **adds the photographer-side meter alongside [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)'s Streaming subscription — it does not supersede ADR-0016 §2.4.** Owed follow-ups, recorded not resolved: the school/bulk seat pricing (the founding-brief volume curve re-based off R99), the brief §14 revenue re-projection, the brief §4 rewrite to this model, and (inherited from ADR-0041) the Cloudflare sub-processor line in the DPIA and "what we store" page. Evidence base: the [Flow cost model](../business/flow-cost-model.html).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 Quality is never gated](#21-quality-is-never-gated)
   - [2.2 Two licences, each with a free trial](#22-two-licences-each-with-a-free-trial)
   - [2.3 Flow is a value meter, charged to the publisher at link-handoff](#23-flow-is-a-value-meter-charged-to-the-publisher-at-link-handoff)
   - [2.4 The principle — you are metered only for what you control](#24-the-principle--you-are-metered-only-for-what-you-control)
   - [2.5 Graceful overflow — new publishing pauses, never capture](#25-graceful-overflow--new-publishing-pauses-never-capture)
   - [2.6 Flow Expansion Packs — prepaid, rolling over, flat-rate](#26-flow-expansion-packs--prepaid-rolling-over-flat-rate)
   - [2.7 No free tier; the family shares one licence](#27-no-free-tier-the-family-shares-one-licence)
3. [Alternatives considered and rejected](#3-alternatives-considered-and-rejected)
4. [Consequences](#4-consequences)
5. [Relates to](#5-relates-to)

## 1. Context

The pricing model arrived by elimination. The starting instinct was to gate **quality** — a free tier capped to low resolution and short video, a paid tier unlocking full quality. The [Flow cost model](../business/flow-cost-model.html) then showed the real cloud-cost driver was never resolution; it was **egress** (photo size × recipients), and moving published blobs to Cloudflare R2 ([ADR-0041](0041-encrypted-blobs-on-cloudflare-r2.md)) made egress cost us almost nothing. That single fact removed two rationales at once: the cost reason to cap quality (and crippling a camera to force upgrades is off-brand), and the cost-recovery reason for metering usage at all. What was left was a pure strategy question — who pays, for what value — with cost no longer a constraint. Metering survives, but repurposed: it is now a **value** lever that fairly charges the heavy users who are getting the most out of the product, not a survival mechanism.

The model quantifies the shape the pricing has to fit. A family photographing its own children delivers on the order of **6 GB/month**; an active teacher shooting five classes a day, five days a week, to classes of ~25 parents at a realistic open-rate delivers on the order of **300 GB/month**; egress runs roughly **42×** storage at a class-sized fan-out, and Supabase-vs-R2 is a **~62×** swing on the same workload. Those numbers set the tiers below: a bundle generous enough that families and light users never notice it, but that a working teacher grows through — by which point they are deeply enough invested in myClick to happily top up.

This ADR also evolves the founding brief's earlier model (a free own-family licence, with paid licences for capturing under other Clicks on a single R49 → R15 volume curve). The "photographers pay, subjects don't" conviction is kept; the free own-family tier is replaced (see §2.7), and the licence gains a metered Flow allowance and a receive-side counterpart.

## 2. Decision

### 2.1 Quality is never gated

Every photographer gets **full resolution and unlimited video**, automatically, on every tier. There is no low-resolution or short-video tier, and resolution is never used as an upsell lever. On R2 there is no cost reason to cap quality, and degrading a camera's output to extract money is exactly the manipulation this brand refuses.

### 2.2 Two licences, each with a free trial

Monetisation is two-sided, and the two sides buy different things:

- **Streaming licence — R49/month.** The right to *receive* photos into your Stream. This is [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) §2.4's parent receive-subscription, now given a price. It is **not** Flow-metered (see §2.4).
- **Photographer licence — R99/month.** The right to *shoot* (Mode A capture) and *publish*, **Streaming included**, plus a bundled **200 GB of Flow per month**.

Both licences carry a **free trial** so the funnel has an on-ramp despite there being no permanent free tier (§2.7). Licences are StoreKit auto-renewable subscriptions.

### 2.3 Flow is a value meter, charged to the publisher at link-handoff

**Flow** is the metered unit: the real storage a photographer's published blobs hold plus the real deliveries they generate, in gigabytes. Deliveries dominate; storage is roughly 1% and is folded in.

- **A delivery is metered at link-handoff.** The meter ticks when the gating RPC (`fetch_stream_blob_ciphertext`, ADR-0016 §2.4 / [ADR-0041](0041-encrypted-blobs-on-cloudflare-r2.md)) issues a fetch URL to a recipient — the moment a recipient's app actually asks to view the photo. It is counted **once per recipient per photo** (a re-open reads the local copy and does not re-tick). We do **not** confirm the download completed; link-issued is treated as delivered — simpler, and honest enough because the link is only minted on a genuine open.
- **It is charged to the publisher.** Every delivery of a photographer's photo debits **that photographer's** Flow, never the recipient's. A school publishing to 300 parents bears the Flow for the parents who actually open it.

### 2.4 The principle — you are metered only for what you control

Metering is applied only where the payer controls the volume:

- The **photographer** decides what to publish and to how many people, so the photographer is metered (Flow).
- The **receiver** cannot control how much a school fires at them, so metering them would be unfair. A receiver pays the **flat** Streaming licence and is **never** Flow-metered.

This makes the model honestly two-sided — the sender pays for the volume they generate, the receiver pays a flat fee for access — not the same delivery charged twice. The two interlock at the gate: a delivery happens (and only then ticks the publisher's Flow) when a recipient who holds the Streaming entitlement actually opens the photo.

### 2.5 Graceful overflow — new publishing pauses, never capture

A photographer who exhausts their bundled Flow is never cut off on the day:

1. **Warnings** at ~80% and ~90% of the running meter.
2. On going over, a **grace window** to top up.
3. Only after that does **new publishing** pause — and nothing else. **Capture always keeps working**, already-published photos **stay live**, and nothing on the device is lost. It never interrupts a shoot in progress.

Recipients who hold Streaming are **never** denied an already-published photo because a photographer has run over; trailing deliveries of already-published photos still count (to nudge a top-up) but are not blocked. A top-up (§2.6) resumes new publishing instantly.

### 2.6 Flow Expansion Packs — prepaid, rolling over, flat-rate

Extra Flow is bought as a **Flow Expansion Pack**, a prepaid StoreKit **consumable** — deliberately **not** a monthly add-on:

- It **rolls over** (~12-month runway), draws down only after the monthly bundle is spent, and can be bought anytime to resume instantly.
- It is **pooled across the family/account** (§2.7).
- Pricing is **flat and proportional — R0.50/GB** — sold as round packs: **100 GB R50 / 250 GB R125 / 500 GB R250 / 1 TB R500**. No volume discount (a regressive per-GB rate is non-proportional and reads as a telco trick).

The rate is **value-based, not cost-based**: on R2 the marginal cost of a delivered gigabyte is ~zero, so R0.50/GB is set by willingness-to-pay and calibrated to prior school-revenue assumptions, not to a cost. An active teacher ~100 GB over their bundle tops up ~R50/month on top of R99; a heavy few-teacher school lands in the low thousands per month all-in — in the range the brief already assumed for large schools.

### 2.7 No free tier; the family shares one licence

There is **no permanent free tier**. Enrolling a child and being a protected subject remain free — a subject never pays — but to shoot or to receive you hold a licence, with a free trial as the on-ramp (§2.2). The casual parent who only photographs their own children therefore moves from free (the brief's old own-family licence) to the R99 Photographer licence after trial; this is deliberate, premium positioning with the trial as the funnel.

A **family shares one licence** across the household — up to six via Apple Family Sharing. The household buys a single licence (Streaming or Photographer, whichever it needs), and the 200 GB Flow and any Expansion Packs are **pooled and metered across the whole family**, not per person.

## 3. Alternatives considered and rejected

- **A quality gate (the original idea — free = low-res/short video, paid = full).** Rejected: R2 removed the cost basis for capping quality, and crippling a camera to force upgrades is off-brand.
- **Charging Flow at publish, by reach.** Rejected as dishonest: billing for 300 deliveries when only 60 people open the photo charges for bandwidth that never moved. Meter **actual** deliveries instead (§2.3).
- **Confirming successful delivery before metering.** Rejected as needless complexity: once the gate hands the link over, treat it as delivered (§2.3). The link is only minted on a real open, so link-handoff is honest enough.
- **Metering the receiver ("streamer").** Rejected: a parent cannot control how much a school sends them, so a receive-side meter would be unfair. Receivers pay a flat licence (§2.4).
- **A volume discount on packs (cheaper per GB for bigger packs).** Rejected: non-proportional and telco-tricky. Flat R0.50/GB (§2.6). Prepaid roll-over already incentivises buying big, so no discount is needed to encourage it.
- **Cost-plus pricing.** Moot: on R2 the marginal cost of a delivered gigabyte is ~zero. Flow is value pricing.
- **A monthly-recurring Flow add-on instead of a prepaid pack.** Rejected: usage is bursty (event seasons, big weekends), and a recurring add-on punishes the quiet months. A prepaid pack that rolls over fits lumpy usage and is the low-commitment model the launch market already trusts (§2.6).
- **Keeping a permanent free own-family tier.** Rejected in favour of family-shares-one-licence plus free trials (§2.7).

## 4. Consequences

- **"Photographers pay, subjects don't" still holds, sharpened by a new rule** — *you are metered only for what you control* (§2.4).
- **The founding brief's payment section (§4) is rewritten to this model**; the brief's school-pricing (§5) and revenue projection (§14) are **owed a rebase** off the R99 Photographer licence and the Flow/packs structure — recorded here, not resolved, because school/bulk seat pricing is a separate decision.
- **The casual-parent case moves from free to R99** (after trial) — a deliberate positioning change from the earlier brief, with the trial as the funnel.
- **ADR-0016's Streaming subscription stands, now priced at R49, and its latent-trial mechanic is unchanged.** This ADR **adds** the photographer-side Flow meter alongside it; it does **not** supersede ADR-0016 §2.4.
- **Metering rides the existing gate.** No new server surface for metering — the delivery tick is taken in `fetch_stream_blob_ciphertext`, the same RPC that already authorises each fetch (ADR-0016/0041), and blobs are on R2.
- **StoreKit shape:** two auto-renewable subscriptions (the licences) plus consumable IAPs (the packs), household resolution via Apple Family Sharing (up to six).
- **Inherited owed items** (from [ADR-0041](0041-encrypted-blobs-on-cloudflare-r2.md)) still stand: Cloudflare as a named sub-processor in the DPIA and "what we store" page, and the R2 fetch specifics in `PROTOCOL.md`.

## 5. Relates to

- **[ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)** — the streaming relay and its parent receive-subscription. This ADR prices that subscription (R49) and **adds** the photographer-side Flow meter alongside it (a two-sided model); it does **not** supersede §2.4. The delivery meter ticks in the same `fetch_stream_blob_ciphertext` gate.
- **[ADR-0041](0041-encrypted-blobs-on-cloudflare-r2.md)** — encrypted blobs on Cloudflare R2. R2's free egress is *why* delivery costs ~nothing, which is *why* Flow is a value meter rather than a cost meter, and why quality is never gated. This ADR resolves the pricing that ADR-0041 parked.
- **[ADR-0012](0012-capture-eligibility-vs-billing-licence.md) §6** — the open monetization question, deferred to the founders. This ADR resolves it: capture eligibility stays an ACL question; the billing licence is the R99 Photographer licence with its Flow meter.
- **[docs/business/flow-cost-model.html](../business/flow-cost-model.html)** — the interactive model that sized the tiers (family ~6 GB/month, teacher ~300 GB/month, egress dominates, R2 is a ~62× swing). The evidence base for the numbers here.
- **`docs/myClick_founding_brief.md`** §4 / §5 / §14 — §4 (payment) is rewritten to this model; §5 (school pricing) and §14 (revenue) are owed a rebase off R99 + Flow.
