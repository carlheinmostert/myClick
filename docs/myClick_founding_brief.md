# myClick — Founding Brief

*Prepared for Cat · By Carl-Hein Mostert · v2.14, 2026-08-14*

> A working document, refined through several design sessions on 2026-05-27 — the initial product workshop in the morning, an architecture grilling in the evening that clarified the core model (Click as the universal primitive, capture-in-context-by-union, schools as a first-class v1.0 user), a billing reframe later that evening that replaced the original Pro-subscription model with a photographer-licence model, a follow-on grilling that clarified why the parent opt-in flow is robust *without* identity verification (the three-layer self-protection model, now captured in §5), and a further revision that added **event premises** so a school's photography can travel with its kids to off-site events (away sports days, camps, eisteddfods) without breaking the consent model. See [Revision history](#revision-history) below for what changed between versions. Most decisions captured here are convictions; some are explicitly proposals open to your shaping. Sections flagged "(proposed)" or "(open)" invite your input rather than presenting fait accompli. Treat this as the start of a conversation, not a contract.

## Revision history

Each revision below documents what changed, where, and why. Future revisions append new rows; nothing is deleted.

### v2.14 — 2026-08-14 (the school volume curve is retired; prices are ex-VAT)

§5's school pricing carried a **pending-rebase banner and a live volume curve underneath it** — a tier table charging R45, R39 and R29 a licence, prose saying schools buy "on the same volume curve as everyone else", and a closing line calling the curve "the only differentiator". That curve belongs to the retired single-licence model, and it is not merely stale: **both** [ADR-0042](adr/0042-flow-pricing-photographer-metered.md) and [ADR-0055 §3](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) reject it. ADR-0055 says plainly that no curve ships and that a discount is a negotiated field only an operator can set. A banner saying "treat the figures below as the old model" is not enough when the figures below are prices, in the section a school's bursar reads: the brief is the single source of truth for this product, and a price it publishes is a price somebody will quote.

So the banner and the curve are both gone, and §5 now states the shipped model: **flat R99 Photographer seats, flat R49 Streaming seats a school may sponsor for a parent, Flow packs at R0.50/GB, and no published curve at all.** The worked table keeps the school-size profiles, which were the useful part, and computes them at the real price. Two things the old section got wrong beyond the curve are corrected in the same pass. Flow is **not** "pooled across the account" for a school — each seat carries 200 GB private to its holder and an Organisation pools only the prepaid pack ([ADR-0055 §2.3](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md), as amended 2026-08-09) — and a school's differentiator is the **Organisation**, not a price band.

**Every price in the brief is now stated as exclusive of VAT** (§4 and §5), following the founder decision of the same day recorded in [ADR-0042 §2.8](adr/0042-flow-pricing-photographer-metered.md). Nothing in the ADRs or the schema had said the word VAT at all, which is survivable for an app-store price and is not survivable on a South African invoice to a school. The rate is deliberately not printed here or anywhere else in the documents — it is statutory and it moves — and whether myClick is a registered VAT vendor on the day the first school is invoiced is an accountant's question that ADR-0042 declines to answer.

**Not changed:** §14's revenue projection. Its prices are the same R99 / R49 / R0.50 it already used, and it already stated that no volume curve is published — only the ex-VAT clarification is added to its assumptions. The adoption, sponsorship and commission numbers remain founder calls.

### v2.13 — 2026-08-04 (the free tier becomes a 30-day Photographer trial)

§4's payment subsection was two models out of date. It still described a **permanent free personal licence, good only for your own family Click**, and separately a **free trial on each licence** that started when you bought one. Neither is true, and the schema no longer has either.

What replaced them is a single on-ramp. Signing up mints one free **Photographer** licence that runs for 30 days, and because a Photographer licence carries Streaming, that one licence is the entire product for its window: shoot in any Click, publish, and receive. When the window closes it grants nothing and the account pays. There is **no permanent free capture right** any more — the family-only right was not narrowed, it was removed. There is one clock, measured from when the licence row was created at signup, and deliberately no stored expiry date, on the reasoning that two copies of one date is how they come to disagree. ([ADR-0042](adr/0042-flow-pricing-photographer-metered.md) carries the full decision and the engineering detail.)

§9's v1.0 scope bullets were rebased the same way: the "free baseline" bullet now describes the signup trial, the retired volume-curve bullet now names the two real prices, and the "30-day no-card free trial at first paid licence purchase" bullet is gone, because the trial no longer attaches to a purchase.

§16's third open question was re-framed. It used to ask about the upsell screen a free-baseline user hits when capturing outside their family Click; that moment no longer exists. The real moment is when the 30 days run out and someone goes to send a photo, and the question of what that screen says is, if anything, more load-bearing than before.

Three ideas are kept deliberately separate throughout, because collapsing them is the easiest mistake to make here. Being a **photographer in a Click** is a permissions fact — free, always free, never billed. **Taking** a photograph always works, licence or no licence, including recognising your own people and blurring strangers. **Sending** is the only act a licence gates. The short form, which is now stated in §4: money stops sending, never seeing.

**Not changed, and deliberately so:** §5's school pricing still carries its pending-rebase banner. No bulk-seat curve is published, because a school discount is a negotiated figure only an operator can set ([ADR-0055](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) §3), and inventing one here would be worse than leaving the banner up. §14's revenue projection also stands as rebased at v2.10 — the prices it is built on (R99, R49, R0.50/GB) are unchanged by this revision, and the adoption and conversion assumptions behind it are founder calls, not documentation ones.

### v2.12 — 2026-07-28 (the PDF is retired; the markdown is the brief)

The companion PDF is deleted, not regenerated. `docs/myClick_founding_brief_v2.4.pdf` was frozen at v2.4 on 2026-05-28 and had fallen seven revisions behind the markdown — it still described the retired single-licence pricing, the pre-Flow revenue model, and the "originals never touch disk" claim that v2.11 corrected. Anyone reading it was reading a document that had been wrong for two months. Regenerating it was the obvious alternative and was rejected: it would either stamp new content with the old v2.4 label or restyle a document that has already been shared, and the toolchain that produced the original is no longer available to reproduce its typesetting. Carl's decision, 2026-07-28: delete it rather than carry a stale artifact or fake a faithful rebuild.

The rows at v2.9, v2.10, and v2.11 each close by noting that the customer-facing PDF lags the markdown. Those rows stand as written — this history appends, it does not rewrite. Read them now as a record of a debt that was settled by retiring the artifact rather than by paying it down.

The same decision applies to the two companion PDFs: `docs/myClick_competitive_landscape.pdf` and `docs/copy-guide_v1.0.pdf` are also deleted. No markdown/PDF pairs remain anywhere in the repository, and the convention that a PDF is regenerated alongside its markdown is retired with them. The markdown is the document. The Library ([docs/library/index.html](library/index.html)) remains the way to read it, and all three documents still render there — only the "Open original PDF" buttons are gone. If a shareable PDF is ever needed again, it gets exported deliberately for that purpose, from the markdown, as a point-in-time artifact — not maintained as a second copy that drifts.

### v2.11 — 2026-07-21 (the on-disk claim corrected: sealed, not absent)

"Originals never touch disk" is retired from §3 and §6. It was not true of any shipped media type. A photo, a video, a Live Photo's movie, and a Mode B import all seal a full-resolution encrypted original into the pocket at the moment they are taken or brought in — AES-GCM under a device-only key, kept while the item sits on the Light Table so a missed face can still be fixed, and crypto-shredded when the item is published or discarded ([ADR-0005](adr/0005-capture-on-disk-posture.md), [ADR-0034](adr/0034-video-and-live-photo-async-pocket-render.md) §2.4). The claim that survives — and the one to lead with — is **no recoverable cleartext original ever persists**: encrypted under a key that never leaves the phone is not cleartext. Two things the correction does not touch, because both remain true: no embedding of an unconsented face is ever persisted, in either mode, and nothing unobscured ever crosses into Apple Photos. Carl's decision, 2026-07-21: keep the encrypted original for every media type — it is what makes correcting a missed face possible — and bring the documents in line. The customer-facing PDF still lags the markdown (the pre-existing, owed gap noted in v2.9 and v2.10).

### v2.10 — 2026-07-13 (§14 revenue rebased onto the Flow model)

§14's year-3 revenue projection is rebased off the retired single-licence volume curve onto the two-licence + Flow model: photographer seats at R99, prepaid Flow packs at R0.50/GB, and — the biggest change — a new demand-side line, the parent **Streaming licence (R49/mo)** that receiving households hold, which becomes the larger engine. Headline ~R4.8M MRR at a conservative 20% receive-adoption (vs the old ~R1.475M supply-only). §5's school **bulk-seat** pricing remains an owed rebase. §5's "parents pay nothing" line is clarified: enrolling and appearing are free (a child's protection is never charged); receiving photos is the separate paid Streaming service. The customer-facing PDF still lags the markdown (a pre-existing, owed gap).

### v2.9 — 2026-07-13 (Flow pricing — two licences + metered Flow + prepaid packs)

The payment model (§4) was rewritten after two decisions: photos move to Cloudflare R2 ([ADR-0041](adr/0041-encrypted-blobs-on-cloudflare-r2.md)), whose free egress makes delivery nearly costless; and the pricing rework that followed ([ADR-0042](adr/0042-flow-pricing-photographer-metered.md)). Quality is never gated. Two licences replace the single volume-curve licence: a flat **Streaming licence (R49/mo)** to receive, and a **Photographer licence (R99/mo)** to shoot and publish that includes Streaming plus 200 GB of monthly **Flow**. Flow is a fair-use meter — real deliveries, charged to the publisher, "metered only for what you control" — and overflow is bought as prepaid, rolling-over **Flow Expansion Packs at a flat R0.50/GB**. The free own-family licence is retired: no free tier, a free trial on both licences, and a household shares one licence with pooled Flow. §5 (school bulk pricing) and §14 (revenue) are flagged as owed rebases onto this model — the parent Streaming licence in particular is a new revenue line the old projection lacked. **Note:** the customer-facing PDF is regenerated separately and currently lags the markdown (an owed, pre-existing gap).

### v2.8 — 2026-07-10 (Mode B automatic union; Normal Mode remains planned)

| Section | Original | Changed to | Why |
|---|---|---|---|
| §3 Mode B + event-premises workflow + audit description + §16 v1.0 scope | Mode B asked the operator to select one Click context for an import batch. | Mode B now resolves the signed-in photographer's accepted `can_capture` Click union automatically, filtered by active premises and including unrestricted Clicks, then freezes that context when the batch starts. There is no manual Click picker. | Carl confirmed the current automatic-union implementation as authoritative. The normative mechanism landed first in `myclick-protocol` §7.9 via [PR #11](https://github.com/carlheinmostert/myclick-protocol/pull/11). |
| §3 Mode A + §16 v1.0 scope | Normal Mode was described as a current per-capture viewfinder control. | The product intent is retained, but clearly marked **planned and not shipped**. | Current builds expose no Normal Mode control; current Help must not instruct users to find one. |

### v2.7 — 2026-06-27 (guardian opt-in is immediate; admin curates by removal)

| Section | Original | Changed to | Why |
|---|---|---|---|
| §5 "How we know who's really opting in" — Layer 3 | "Admin approval as soft spot-check": a guardian's opt-in landed pending in the school admin's queue and the admin glanced at it for plausibility before it went live. | "Admin curation by removal": a guardian opting their **own** child in is now **immediate and authoritative** — no pre-approval gate — because the guardian's consent for their own child is the lawful basis. The admin's role moves from gatekeeping (pre-approval) to **curation by removal** (remove a child who doesn't belong, post-hoc). An optional, off-by-default per-Click "require approval for new children" gate is noted as **deferred** for institutions that need to vet before a child appears. | The pre-approval gate protected nothing the three existing gates (member + `is_guardian` + the opt-in-is-consent action) did not, while inverting who holds consent authority and adding friction. Because `opt_out_person` was guardian-only, removing the gate naively would have stranded the admin with no roster control — so the change pairs immediate opt-in with a new admin removal power. Decision recorded in [ADR-0018](adr/0018-guardian-optin-immediate-admin-curates-by-removal.md); RPC shape in [data-model §7.5](data-model.md#75-family-4--opt-in-and-roster). |

### v2.6 — 2026-06-26 (enrolment crops survive reinstall — server-stored, E2EE)

| Section | Original | Changed to | Why |
|---|---|---|---|
| § Security and E2EE — "E2EE cloud sync" + "Embedding only, never raw" | The owner's enrolment **face crops** ([ADR-0007](adr/0007-encrypted-face-crop-sidecar.md)) were device-only and Enclave-key-bound; "we never store the user's actual enrolment photos." A full uninstall-reinstall or a new device lost the crops, leaving a re-installed roster blind. | The crop's per-file key is re-keyed onto the **person's vault-recoverable content key** (the same key that locks the embeddings and the name), and the crop ciphertext + wrapped key are mirrored to **our servers as opaque blobs we cannot decrypt**, so a parent's roster of faces survives reinstalling the app or getting a new phone. The local crop store and roster become caches rebuilt from the server; names are server-sourced. 1:1 crypto-shred preserved across both copies; the consent boundary (owned family only; no biometric for unconsented faces) is unchanged; no plaintext image reaches the server. Renamed "Embedding only, never raw" to reflect that the only stored image is the owner's own people, encrypted. | Reinstall durability ([#473](https://github.com/carlheinmostert/myClick/issues/473)). Same server-blind E2EE posture the Streaming relay already established for obscured photos; iCloud/CloudKit considered and dropped (our-server E2EE covers reinstall and new device equally). Decision in the [ADR-0007 amendment](adr/0007-encrypted-face-crop-sidecar.md#5-amendment-2026-06-26-473--server-stored-recoverable-crops); storage in [data-model §4.5 / §7.7](data-model.md#45-enrolment-crop-sidecars--server-stored-e2ee-473); normative mechanism PROTOCOL.md §4.8. |

### v2.5 — 2026-06-23 (unified, identity-free photo provenance)

| Section | Original | Changed to | Why |
|---|---|---|---|
| §3 Mode B + §4 Schools + §16 v1.0 scope — the audit stamp | Provenance was framed as a Mode-B / school feature, with output photos carrying a human-readable `Processed via myClick · Click: <click-id> · v1.0` EXIF string (a Click id written inline on the file). | Reframed as a unified, **identity-free** provenance stamp on *every* developed photo — captured (Mode A) and imported (Mode B) alike. Dropped the inline human-readable Click-id string; the shipped stamp is an opaque token (mode, opaque Click ids, kept/obscured counts, date, app version) written into EXIF `UserComment` + a custom XMP block, read back and resolved to names on-device only. Added a new "What's actually written on the photo" subsection and the honest survival limits (survives a CMS/DAM upload; absent — never "tampered" — through metadata-stripping resizers and social platforms) to the trust posture. | Mode B Plan 2 (unified photo provenance). A photo travels out of our hands once it reaches Apple Photos and the school's CMS, so the file must carry no name; and a captured photo is obscured under the same consent context as an imported one, so the rigor should not split by mode. Decision recorded in [ADR-0014](adr/0014-unified-photo-provenance.md); design at [docs/superpowers/specs/2026-06-23-unified-photo-provenance-design.md](superpowers/specs/2026-06-23-unified-photo-provenance-design.md). |

### v2.4 — 2026-05-28 (competitive landscape)

| Section | Original | Changed to | Why |
|---|---|---|---|
| §15 Risks — "Competitor with full-time team beats us to market" | Mitigation claimed "the institutional Click + Mode B workflow is the differentiated thing nobody else is shipping." | Renamed to "Competitors already exist on both surfaces"; named Unblur (parent/Mode A twin), pixevety + GeoSnapShot + SafeBlur (school/Mode B incumbents); rewrote the mitigation around the architecture-and-trust stack rather than novelty; reframed the closed-beta school pitch as displacement, not introduction. | Market research on 2026-05-28 found shipping near-twins on both surfaces, falsifying the "nobody else ships this" claim. Full analysis and a feature-to-product mapping matrix added at [docs/myClick_competitive_landscape.md](myClick_competitive_landscape.md). |

### v2.3 — 2026-05-27 evening (event premises for off-site events)

| Section | Original | Changed to | Why |
|---|---|---|---|
| §4 Anatomy of a Click — new subsection "Permanent vs event premises" | Brief described premises as a single concept (zero/one/more polygons that bound recognition). | Split premises into permanent (always active) and event premises (time-bounded, auto-deactivates). A Click is active if the photographer is inside any of its active premises. | The single-premises model failed for off-site school events (away sports days, camps, eisteddfods). Schools need their Click's recognition to travel with their kids when the kids travel — but only for specific time-bounded events, not permanently. |
| §5 Schools — new subsection "Off-site events — how the school's photography travels" | Brief didn't describe the off-site-event workflow concretely. | Added a subsection walking through admin flow (add event premises), parent flow (notification + per-event opt-out), and Mode B import scope. Implicit-consent-extension model with easy per-event opt-out. | Without this, the brief implies the school's photography is grounded only at its own premises — which would be operationally crippling for actual schools that travel for sports / arts / outdoor education. |
| §4 Anatomy of a Click — existing premises bullet | "Premises — zero, one, or more geofenced polygons that bound where the Click's recognition is active." | "Premises come in two flavours: permanent (always active for the Click) and event premises (time-bounded by start/end datetime, auto-deactivates). A Click is active right now if the photographer is inside any of its active polygons. See subsection below." | Refers forward to the new subsection. |

### v2.2 — 2026-05-27 evening (no-KYC clarification)

| Section | Original | Changed to | Why |
|---|---|---|---|
| §5 Schools — new subsection "How we know who's really opting in" | Brief didn't address the identity-verification question; readers (especially Cat as a marketer) would reasonably ask "how do we know fraudulent opt-ins won't happen?" | Added a subsection explaining the three-layer self-protection model: biometric self-protection (you can only opt in faces you have), capture-side ACL (opting in doesn't grant recognition rights to others), and admin approval as soft spot-check. Cross-references Decision #12's co-parent claim flow as the one place real verification matters. | Question raised explicitly by Carl during the design grilling. Without this clarification, the brief invites the question "should we KYC?" — which we don't want to. Capturing the answer up-front prevents a long-discussion side-quest later. |
| §7 Legal posture (School-specific subsection) | Did not address identity-verification framing | Added one sentence noting the legal robustness of the consent flow rests on biometric+ACL self-protection, not identity verification. | Aligns the legal posture description with the v2.2 model. |

### v2.1 — 2026-05-27 evening (billing model reframe)

| Section | Original | Changed to | Why |
|---|---|---|---|
| §4 The paywall trigger | "First Click free; Pro subscription required to create or join any additional Click; every member of a Pro-gated Click must themselves be on Pro." Tiered into "Family plan" and "Institutional plan." | Photographer-licence model: every account starts with one free personal licence (own family Click only); additional licences are paid on a single volume curve (R49 → R15 per licence/month); licence is the unit, assigned to a specific person; subjects pay nothing, photographers pay. Section renamed "How payment works — photographer licences." | The earlier model conflated subjects (parents opting their kids in) with photographers (people capturing). Charging every Click member created parent-side friction at the exact moment we want zero friction. The licence-as-unit model lets the same mechanic scale from one chatty mom to a 500-pupil school without separate plan tiers. Carl's principle: *"if you're taking a photo, you should be paying; if you're a subject, you shouldn't be."* |
| §5 Pricing for schools | "Free school account + paid parents" tentatively proposed; revisit after closed-beta. Listed three candidate models. | Schools buy photographer licences in bulk on the same volume curve as everyone else. Concrete pricing table by typical SA private-school size. One bill, one management UI. No separate "Institutional plan" name. | "Free school + paid parents" didn't survive the photographer-licence reframe. Schools have budget for tools; parents don't. Aligning payment with budget-holders is the right matching. |
| §9 Subscription | "Pro paywall at Create / Join an additional Click"; "every member of a Pro-gated Click must be on Pro." | Restated around licence inventory ("account holds N licences, assigns to N people"), the two-sided grant on `can_capture` as the billing moment, free-baseline scope, and licence transfer / revocation. Subsection renamed "Subscription and licences." | Aligns v1.0 spec with the v2.1 billing model. |
| §14 Money, timeline, runway | Cost side only; no forward revenue projection. | Added "Revenue at scale (year-3 projection)" subsection: conservative adoption mix of single-licence individuals + small/medium/large/enterprise schools → ~R1.47M MRR. Well above the R500k MRR audit-trigger threshold. | Carl asked that the stats and estimates from the design conversation land in the brief so Cat sees the unit economics, not just the model. |
| §16 Open questions | Listed "school pricing model" (#3) as TBD. | Removed (resolved); added "free-baseline scope UX" question — what does the upsell screen look like when a user tries to capture in a non-family Click without holding a paid licence? | Question resolved by the photographer-licence model. New question is the most-visible downstream UX surface. |

### v2 — 2026-05-27 evening (architecture grilling)

| Section | Original | Changed to | Why |
|---|---|---|---|
| §3 Principal unit | Family-as-principal; Family and Click as two distinct primitives. | Account-as-principal. One human = one account. "Family" is no longer an architectural concept — it's just the first Click an account creates. | The Family/Click duality was redundant. Schools didn't fit the Family shape. Collapsing to one primitive (Click) made the data model consistent and let schools land as first-class users. |
| §4 The Click | "The Click — the social feature" — described as the viral mechanic + paywall trigger only. | "Clicks — the universal primitive" — describes Click as the universal grouping concept (family, class, school, sports team are all Clicks), with three orthogonal member attributes (`is_biometrically_enrolled`, `can_capture`, `is_admin`). | The same primitive now scales from four members to four hundred without changing shape. |
| §5 New section | (Did not exist) | Added "Schools as a first-class user" describing the institutional use case, the workflow it replaces, and the implications for v1.0 scope + GTM. | Kat-the-then-name conversation with schools surfaced that schools' manual photo-touch-up workflow is the keystone GTM hook. Architecturally, schools fit cleanly as Click admins. Promoting to v1.0. |
| §3 How the product works | Camera-only model. | Mode A (in-app capture, originals-never-touch-disk) and Mode B (import processing, replaces manual touch-up) as separate primitives. | Schools commission professional photographers; pros use DSLRs, not iPhones. Mode B absorbs that workflow. Privacy claim is restated as two postures (both honest, both positive). |
| §8 Brand | Crew listed as backup name; domain shortlist speculative. | Crew dropped as backup (trademark research showed it's blocked); verified-available domain shortlist; SA common-law mark risk flagged. | Trademark + domain research returned blocking evidence for Crew. New backup name candidate is TBD. |

### v1 — 2026-05-27 morning (initial workshop)

| Section | Original | Changed to | Why |
|---|---|---|---|
| All | Did not exist | Initial concept document with 18 locked design decisions; Family-as-principal data model; schools deferred to v2.0; Pro-subscription business model. | Foundational starting point. Worked through trigger semantics, premises, principal unit, biometric storage, failure modes, pool mechanics, revocation, photo pipeline, platform, video pipeline, business model, legal jurisdictions, trust posture, enrolment UX, brand, MVP scope, launch strategy, cofounder structure. |

## Table of Contents

1. [What myClick is](#1-what-myclick-is)
2. [The problems we're solving](#2-the-problems-were-solving)
3. [How the product works](#3-how-the-product-works)
4. [Clicks — the universal primitive](#4-clicks--the-universal-primitive)
5. [Schools as a first-class user](#5-schools-as-a-first-class-user)
6. [Privacy and trust posture](#6-privacy-and-trust-posture)
7. [Legal and jurisdictional approach](#7-legal-and-jurisdictional-approach)
8. [Brand and name](#8-brand-and-name)
9. [What ships in v1.0](#9-what-ships-in-v10)
10. [Roadmap beyond v1.0](#10-roadmap-beyond-v10)
11. [Launch strategy](#11-launch-strategy)
12. [Team and roles](#12-team-and-roles)
13. [Equity and structure (proposed)](#13-equity-and-structure-proposed)
14. [Money, timeline, and runway](#14-money-timeline-and-runway)
15. [Risks and what could kill this](#15-risks-and-what-could-kill-this)
16. [Open questions where your input matters](#16-open-questions-where-your-input-matters)
17. [Proposed next steps](#17-proposed-next-steps)

---

## 1. What myClick is

myClick is a native iOS camera and photo-processing app that uses on-device face recognition to keep the people you care about visible in your photos while gently obscuring everyone else. It is built for two related groups of users:

- **Parents** who want to take photos of their kids in public spaces — school events, playgrounds, birthday parties, sports fields — without filming other people's children.
- **Schools and institutions** that run photography on their premises — class events, sports days, graduations, marketing shoots — and currently spend significant manual effort cross-referencing consent spreadsheets and obscuring children whose parents didn't opt in.

The product is built around a single primitive — **a Click**, a private circle of people who consent to recognise each other's children at specified places. A parent's family is one kind of Click. A class is another. A school's marketing-photo group is a third. The same primitive scales from a household of four to a school of eight hundred without changing shape.

Photos never leave the device or workflow unobscured. The underlying biometric data is end-to-end encrypted so the company holding the servers cannot read it. Photos go to the user's Apple Photos library; nothing is retained on our servers. The product is positioned as the *contextual* camera parents reach for when their children are out in the world, and as the *photo-processing tool* schools use to replace their manual touch-up workflow.

**Brand name**: **myClick** (the app), with **a Click** (capital C) for each sharing circle. The double meaning is deliberate: a "click" is both the camera shutter and a tight social group. *"Every click, only your people."*

---

## 2. The problems we're solving

There are two distinct workflows that today work badly. v1 of this brief framed only the parent half; the v2 revision (after Cat's conversation with schools) recognises both as v1.0 targets.

### The parent's problem

- Parents want to take photos of their kids at school events, sports days, birthday parties, playgrounds
- Other parents' children appear in every public-place photo, identifiable and often named in WhatsApp / Instagram captions
- POPIA, GDPR-K (children's GDPR) and similar regimes treat minors' images and biometrics as protected data, with steep fines
- Schools are tightening "no photography" rules at events because of bystander-privacy concerns
- Apple Camera + iCloud Photos sync makes it impossible to retroactively remove a stranger's child from a photo you've already taken (iCloud sync happens within seconds of capture)
- Most "blur faces" apps are forensic / post-hoc — they require manual blur after the fact, which never gets done

### The school's problem

- Schools run photography on premises constantly: class events, sports days, music recitals, graduations, marketing shoots, prospectus shoots
- For every published photo (school socials, newsletter, prospectus, website), staff must cross-reference each child against a consent spreadsheet
- Children whose parents didn't opt in have to be manually blurred or cropped
- This is error-prone and slow — and a single mistake (one unconsented child on Instagram) is a real legal exposure under POPIA / GDPR-K and a real reputational hit with parents
- For events that use a professional photographer (sports days, graduations, recitals), the school receives hundreds of photos at a time. Manual touch-up at scale is genuinely painful — typically 2-4 hours per event of a marketing person's time
- The common workaround is to give up: restrict photography at events entirely, which parents dislike

Nobody is shipping a solution that addresses both halves of this pair. Existing apps (ObscuraCam from the Guardian Project, AnonyShield) are post-capture forensic utilities aimed at journalists and activists; none target the parent-school pair, none form social graphs, none monetise.

**The strategic insight that emerged after Cat's conversation with schools**: the school's pain is the more concentrated workflow. The parent's pain is real but diffuse. The school is the one with a person on staff whose Tuesday afternoon is photo touch-up. If myClick replaces that workflow, the school adopts the app *and* enforces it on premises. The class WhatsApp group doesn't randomly form Clicks; the school does. This dramatically compresses the cold-start problem we used to think was the central go-to-market risk.

The competitive landscape is empty in the camera-first / institutional-workflow slice. Existing camera apps don't form social graphs. Existing forensic blur tools are post-hoc and aimed at journalists. None operate as both a parent's camera and a school's workflow tool.

---

## 3. How the product works

The product has two capture modes that share the same underlying recognition pipeline. Both write obscured output to Apple Photos (or to a chosen folder for institutional accounts); neither retains the original on our servers.

### Mode A — In-app capture (the camera)

The classic workflow. You open the camera; the viewfinder shows live obscuring at 15-20fps; you press the shutter; the post-shutter review confirms the result before commit; the obscured photo lands in Apple Photos.

**The original is never readable on disk.** It is sealed the instant it's taken — encrypted with a key that lives only on your phone — and kept sealed while the photo is on your Light Table, so you can fix a face we missed. When you publish it or throw it away, the key is discarded and the bytes go with it. This is the strongest privacy guarantee in the product.

The recognition set — *who stays visible vs who gets obscured* — is computed automatically from your account's Click memberships:

- Every Click you have **capture rights** in (`can_capture = true`)
- Filtered by **active premises** (you're currently inside the polygon, or the Click has no premises constraint)

The result: the union of opted-in members across all those active Clicks gets recognised. Everyone else is obscured.

This means you never have to manually select "which Click am I shooting under" before taking a photo. Your identity as a capturer, plus where you are, already defines the recognition universe. The viewfinder shows a small chip listing which Clicks are currently active, so you can see what's contributing. For the rare case where you want to exclude one (e.g., a school staffer taking a personal photo on school grounds), the post-shutter review screen lets you drop a Click's contribution from this specific capture before commit.

A **"Normal mode" override is planned, not shipped**. The intended control would disable obscuring for a single capture, for solo photos that do not need it (e.g. a still life of a birthday cake). Current builds have no such viewfinder control and remain fail-closed.

### Mode B — Import processing

The school workflow. You import a batch of photos — from a professional photographer's shoot delivered on SD card or via AirDrop, from your own camera roll, from WeTransfer or Dropbox — into myClick. At batch start, myClick automatically resolves the signed-in photographer's accepted `can_capture` Click union, filtered by active premises and including unrestricted Clicks, and freezes that context for the batch. There is no manual Click picker. myClick processes each photo against the frozen union (detecting faces, comparing against its opted-in rosters, obscuring non-matches) and writes the obscured versions out.

This replaces what schools today do manually with a spreadsheet and Photoshop. Mode B is faster, more accurate, and carries the same identity-free, in-file provenance stamp that every photo myClick develops carries (see "What's actually written on the photo" below) — an audit trail that survives into the school's CMS without writing any name onto the file.

**Critically**: your imported originals are sealed on your phone the same way a photo you take is — encrypted, never uploaded, never handed to Photos, and destroyed when you publish or discard the photo. No persistent biometric is created for unconsented faces — embeddings of non-matching faces are computed in-memory only and zeroed immediately after the obscuring decision. We don't build a recognition database of children we don't have consent to remember.

This positioning matters. Mode B is not a *concession* on the privacy claim — it's a dramatic improvement on the manual workflow that schools already perform on already-on-disk originals. The professional photographer's CF card already exists, the laptop already has the un-touched-up files, the social-media post is the moment of public disclosure. myClick replaces the most error-prone step in that chain (the manual cross-reference and blur) with an automated, audit-logged, defensible-under-POPIA process.

### What's actually written on the photo (provenance, both modes)

Every photo myClick develops — captured in the app (Mode A) *or* imported and processed (Mode B) — carries a small, **identity-free provenance stamp** written into the file's own metadata. It records the obscuring mode, the opaque ids of the Click context it was processed under (no names), how many faces were kept and how many obscured, the date, and the app version. That is the whole audit trail, and it is the same rigor either way — there is no honest reason a captured photo and an imported photo should be stamped differently.

The stamp is written into the photo's EXIF (a `UserComment` field, the part that survives an upload into a school's CMS) and into a custom XMP block (the part that survives modern photo pipelines like Lightroom and most resizers), so it rides along into the places schools actually send photos. A small on-device report reads the stamps back and resolves the Click ids to names *locally*, for the marketing officer's eyes only — the file itself never carries a name.

We are honest about its limits. It is a **marker, not a court-proof certificate**: it says "this photo passed through myClick's obscuring under a named consent context." Some downstream pipelines (server-side resizers, social platforms) strip all metadata — when that happens the stamp is simply **absent**, and the report says "no stamp found", never "tampered". An optional cryptographic signature can be added later with no migration, if the audit ever needs proof rather than a marker.

### First-launch onboarding

1. Create your account (one human, one account — never two)
2. Set up Face ID app-lock
3. Enrol yourself: a 15-second camera-guided rotational sweep produces an encrypted face embedding. The raw video is never written to disk; only the embedding survives. Skip this step if you don't want to be recognised in any photos (institutional users, school admins).
4. Create your first Click — typically your family. Add members (children, co-parent, caregivers). Children get enrolled with the same sweep; adults self-enrol mandatorily *if they want to be recognised in this Click's photos* (otherwise they're authenticated-only).
5. Add additional Clicks as needed — a friend invites you to their class Click, your school sends you an invite to their Admin Photos Click, you create a new Click for a sports team.

For schools: the school registers an account (typically a shared `marketing@<school>` Apple ID). The first Click is the school's internal admin shell — members are staff, mostly authenticated-only. Subsequent Clicks (Class 3A, Admin Photos, Sports Day, Graduation 2026) are created from there, each with its own roster, premises, and capturer permissions.

### Obscuring style

- Configurable per Click: blur or icon (the "icon" mode places a fun configurable mark over the face — emoji-style or simple shapes)
- Per-person styles (Sam = star, Lily = heart) deferred to v1.1
- Face-only obscuring, not whole-body — strongest privacy claim would be whole-body but it looks censored / aggressive; face-only matches Snapchat-anonymity-filter aesthetics

### For video

- 60-second maximum clip, 1080p30
- Live Photos supported
- Stream-processed frame-by-frame (no full-clip-in-memory pressure)
- Lands in Photos immediately with a "myClick applied" badge
- Frame-by-frame scrub view in the app for review and re-process if needed
- Audio captured normally with a clear disclosure banner ("Audio: ON · mind surroundings") — voice anonymization is an unsolved AI problem and we don't pretend to solve it in v1
- Video import (Mode B for video) is deferred to v1.2 — initial Mode B is photos only

---

## 4. Clicks — the universal primitive

Everything in myClick is a Click. Your family is a Click. A class is a Click. A school's photo-publishing group is a Click. Whether you're managing four members or four hundred, the same primitive applies, with attributes that vary by use case.

This is a substantial change from the v1 brief, which had "Family" and "Click" as two distinct concepts. The v2 architecture collapses them into one: there's just **Account** (the principal — one human, one account) and **Click** (the universal grouping primitive). What v1 called "Family" is just the first Click an account creates.

### Anatomy of a Click

A Click has:

- **Members** — people who belong. Each member has three orthogonal attributes:
  - `is_biometrically_enrolled` — is their face in the recognition roster?
  - `can_capture` — do they have rights to take photos under this Click?
  - `is_admin` — do they have governance rights (invite, remove, configure premises)?
- **Premises** — geofenced polygons that bound where the Click's recognition is active. Premises come in two flavours: **permanent** (always active for the Click) and **event premises** (time-bounded by start/end datetime, auto-deactivates after the end time). A Click is active right now if the photographer is inside *any* of its active polygons — permanent or currently-running event. A family Click typically has none (always active anywhere). A class Click typically has one permanent polygon (the school grounds) and adds event premises as needed (an away sports day, a camp). Unrestricted-scope (always-on, anywhere) is allowed for the permanent layer with a stark warning at creation. See the subsection below for the full mechanics.
- **Admin(s)** — one or more accounts with governance rights.
- **Capturer ACL** — the set of members with `can_capture = true`, controlled by admin.

In UI copy we'll often surface a Click as "your family" (for an account's first Click containing their household) or "your school's photo group" (for institutional Clicks), because those are the natural English words parents and school staff use. Under the hood it's all Click.

### Permanent vs event premises

A Click's recognition is bounded by its premises — the geofenced polygons inside which the capture pipeline searches faces against that Click's roster. The v2.2 model had a single concept of "premises"; the v2.3 model splits it into two flavours that can coexist on the same Click.

**Permanent premises** are always active for the Click. They're the day-in-day-out scope. Examples:

- Greenfield Primary's school grounds, for the "Greenfield Admin Photos" Click
- Greenfield's regular sports field, if it's a separate polygon from the main grounds
- A parent's home, if a family Click has any geo-fence at all (most family Clicks have none and are active anywhere)

This is what v2.2 simply called "premises."

**Event premises** are time-bounded. Each carries an explicit start datetime + end datetime, after which it auto-deactivates and reverts the Click to its permanent scope only. Examples:

- "Sports Day at Crestwood — 2026-05-30, 08:00-18:00"
- "Year 7 Camp at Drakensberg — 2026-09-12 to 2026-09-16"
- "Music Eisteddfod at Pretoria Boys — 2026-08-15"

A Click is active right now if the photographer is inside **any** of its currently-active polygons — permanent or event. Union semantics; no special-casing for overlap. If the school's permanent premises happens to overlap a temporary event premises, the Click is still just "active" — there's no compound state.

**Admin flow — adding an event premises.** The school admin opens the Click in the Manage tab, taps *"Add event premises"*, and provides:

1. Event name (*"Sports Day at Crestwood"*)
2. Start + end datetime
3. Polygon, drawn on map
4. Templated parent notification copy — editable before sending
5. Confirm

The system then activates the event premises for the time window, pushes a notification to every Click member — *"Greenfield Admin Photos extended for Sports Day at Crestwood on 30 May. Your child's opt-in covers this event. Tap to manage."* — and, after the end datetime, auto-deactivates the event premises with no admin action required.

**Parent flow — per-event opt-out.** The parent taps the notification and lands on the event premises card: event name, date, location, expected duration, and a per-child toggle (*"Include Sam at this event"* — defaults to ON). An *"Opt out of this event"* button flips the toggles off; the child is excluded for this event premises only, with no impact on their inclusion in the Click's permanent premises.

The parent does **not** need to re-consent. Consent extends implicitly from the original Click opt-in, because the same controller is processing the same child for the same purpose. The parent retains an easy per-event opt-out at any point, which honours POPIA's principle that consent must be withdrawable and balances against the principle that consent for the same party + same purpose is not unreasonable to assume continues. The notification is the contemporaneous record that the parent was made aware.

**Mode B import scope.** Mode B uses the same identity-derived, premises-scoped union as Mode A: the signed-in photographer's accepted `can_capture` Clicks that are active at the device's current location, plus unrestricted Clicks. It resolves and freezes that union when the batch starts; photo EXIF location and timestamp do not select or expand the roster. For an away match, the school must define and activate the event premises **before** the photographer starts the import batch while at that premises. If a safe premises context or required roster cannot be established, the batch does not start.

**Edge cases worth being explicit about.**

- *Multi-school regional events* (e.g., an inter-schools athletics meeting at a third venue): each school photographs under their own Click, with their own event premises drawn around the venue. Recognition stays scoped per-school; there is no cross-school roster contamination.
- *Same-day multiple events*: independent event premises can be active simultaneously on the same Click. No conflict.
- *Trip extended for weather*: the admin extends the end datetime of the existing event premises (no new event); opt-outs are preserved; parents are notified of the extension.
- *Premises overlap*: union semantics throughout. No special-casing needed if a permanent polygon and an event polygon happen to overlap.
- *Off-Click captures by the same photographer at her home*: the school Click is inactive there (its premises don't apply at her home), so a personal photo she takes in her kitchen will not trigger the school's recognition pipeline. Her family Click handles personal photos under its own scope.

### Membership without enrolment

A subtle but important point: you can be a member of a Click without being biometrically enrolled in it. Two common cases:

- **School staff**: the marketing officer is a member of "Greenfield Admin Photos" with `can_capture = true` and `is_admin = true`, but `is_biometrically_enrolled = false`. She's not in the recognition roster — when she takes school photos, her own face gets obscured (she's a bystander to the children, who are the subjects), but she has rights to take and process the photos.
- **A parent opting their child in** (the product-facing name for this flow is **myClick Pass**): when you join a class Click to opt your child in, you don't need to enrol your *own* face in that Click. You're authenticated-only — you have the right to manage your child's membership, but you're not yourself part of the Click's recognition roster.

This is what avoids the "second account" problem. The same human account can be biometrically enrolled in some Clicks and authenticated-only in others. One account, multiple roles in multiple Clicks.

### Click directionality — via the capturer ACL

The capturer ACL is the directional mechanic. It controls whether a Click is **symmetric** (peer-cohort) or **asymmetric** (institutional).

| Click type | `can_capture` default | Example |
|---|---|---|
| **Symmetric** — peer-cohort | All adult members | Family, class parent group, sports team parent group, friend circle |
| **Asymmetric** — institutional | Admin + admin-selected staff only | School photo group, school marketing, professional event coverage |

Crucially, `can_capture` is a **two-sided grant**. An admin proposes (assigns the role); the proposed capturer must explicitly accept ("By accepting, your photos at this Click's premises will recognise opted-in members. You become responsible for capture decisions under this Click."). Without acceptance, the role defaults to off.

This solves a privacy correctness problem: an admin can't drop you into a capturer role without your knowledge. The legally-meaningful act (biometric processing on someone else's child) is consciously consented to by the person doing it, and that consent is audit-logged.

The combination of asymmetric capture ACL + opted-in-children roster is what unlocks the institutional Click safely. A parent who opts their child into "Greenfield Admin Photos" is consenting to recognition **by the specific people the school admin authorised**, not by every other parent who happens to be in that Click. The 800-parent Click doesn't degrade into "any parent can recognise any kid"; it cleanly means "the marketing officer can recognise the consented kids."

### Click formation mechanics

- Open invite link (mirrors WhatsApp-group culture for peer-cohort Clicks; school-distributed invite for institutional)
- Admin-approval toggle per Click (off by default for peer-cohort, on for institutional)
- Per-child per-Click sharing toggles (Sam might be opted into the Greenfield 3B Click but not the yoga-group Click)
- Multiple Clicks per premises allowed (Class 3A + Class 3B + whole-school + sports-day all coexist at Greenfield)

### The capture-context-by-union model

When you take a photo with Mode A, you don't pick a Click first. The recognition pipeline figures out the context for you, from your identity:

1. Detect every face in the frame
2. Look up your account's `can_capture` Clicks
3. Filter to those whose premises are currently active (you're inside the polygon, or no premises)
4. Search each detected face's embedding across the union of those active Clicks' rosters
5. Match → face stays visible. No match → face obscured.

A small chip in the viewfinder shows which Clicks are active right now ("Active: Family · 3B · Admin Photos") so you always know what's contributing. The post-shutter review lets you exclude a Click from this specific capture if you want a more constrained context.

### Revocation

- **Forward-immediate**: any consent withdrawal rotates the Click's group key and propagates within seconds. Future photos by all capturers will obscure the removed member.
- **Forward-only**: photos already taken by other capturers and saved to their devices cannot be retroactively obscured. We can't reach into someone else's camera roll. This is stated plainly in product copy — *"Revocation applies to future photos."*
- 30-day soft-delete on account close, hard delete after.
- Right-of-access JSON export available on request.

### How payment works — photographer licences

This model was reworked after the storage decision to host photos on Cloudflare R2 ([ADR-0041](adr/0041-encrypted-blobs-on-cloudflare-r2.md)) and the pricing work that followed ([ADR-0042](adr/0042-flow-pricing-photographer-metered.md), the full detail). The essentials:

**Quality is never gated.** Full resolution and unlimited video, for everyone, automatically. We never cripple a camera to force an upgrade.

**The governing principle, kept and sharpened: photographers pay, subjects don't — and you're only ever metered for what you control.** Taking and sending photos is the paid act; appearing in a photo, or opting a child into a Click, is free forever.

**Two licences:**

| Licence | Price/month | What it grants |
|---|---|---|
| **Streaming** | R49 | Receive photos of your child into your private Stream. Flat — never metered, because you can't control how much a school sends you. |
| **Photographer** | R99 | Take and publish photos, Streaming included, plus **200 GB of Flow a month**. |

**Every price in this brief is exclusive of VAT** ([ADR-0042](adr/0042-flow-pricing-photographer-metered.md) §2.8). R49 and R99 are net figures; anything we invoice shows the net, any negotiated discount, the tax and the gross as separate lines, and the gross is what gets paid. We deliberately don't print the rate anywhere in these documents — it is statutory and it changes — and whether we are a registered VAT vendor on the day we first invoice a school is a question for the accountant, not for a design document.

**Your first 30 days are free, and they are the whole product.** Signing up gives you a free **Photographer** licence for 30 days — not a cut-down version, the real thing. You shoot in any Click you belong to, you publish, and because a Photographer licence carries Streaming, you receive too. One licence, one clock, both halves of the product. There is nothing to choose and no card to enter. When the 30 days are up, that free licence stops granting anything and you pick a licence and pay.

**After that, there is no free tier.** Enrolling a child and being a protected subject stay free forever — a subject never pays, and that is not going to change. But *shooting* and *receiving* are the paid acts. (This retires the old "one free personal licence, good for your own family, forever". That permanent right is gone; the 30 days replace it. A household then buys one licence and shares it.)

Two things are worth being plain about, because they are easy to misread. Being a **photographer in a Click** is a permissions question, not a billing one — it is free, it is always free, and we never charge for it. And **taking** a photograph always works: even on a lapsed account the camera opens, recognises your own people, and blurs the strangers. The only thing a licence gates is **sending**. Money stops sending, never seeing.

**Flow is the meter — a fair-use measure, not a cost.** Because photos live on R2, delivering them costs us almost nothing, so Flow exists to fairly charge heavy senders, not to recover a cost. Flow counts what a photographer actually *sends*: a delivery is counted when a recipient genuinely opens a photo — once per person per photo — and charged to the photographer who published it, never the receiver. A family photographing its own children uses a few gigabytes a month; a teacher shooting five classes a day to their parents runs into the hundreds — and by the time they cross 200 GB they're deeply embedded in myClick and happy to top up.

**Flow Expansion Packs — prepaid, and they roll over.** When you outgrow your monthly 200 GB you buy a pack: a once-off prepaid top-up (not another subscription), it *rolls over* for ~12 months, and it draws down only after your monthly allowance is spent. Flat, proportional pricing — **R0.50 a gigabyte**:

| Pack | Price |
|---|---|
| 100 GB | R50 |
| 250 GB | R125 |
| 500 GB | R250 |
| 1 TB | R500 |

**You're never cut off mid-shoot.** As you near your Flow we warn you (around 80% and 90%); if you go over there's a grace window; only after that does *new publishing* pause — and even then capture keeps working, photos already sent stay live, and nothing on your phone is lost. A prepaid pack resumes publishing instantly.

**The family shares one licence.** A household — up to six, via Apple Family Sharing — buys a single licence and shares it; the 200 GB and any packs are pooled and metered across the whole family, not per person.

**The assignment moment is still the billing moment.** When a Click admin proposes the photographer role to a member, the same screen carries the licence: *"Anna at Greenfield wants you to be a photographer at Greenfield Admin Photos — that needs a Photographer licence (R99/mo), either your own or one Anna assigns from the school's."* The consent moment and the billing moment stay one moment, at the point of peak demonstrated value.

> **Settled 2026-08-14 (see [ADR-0042](adr/0042-flow-pricing-photographer-metered.md) and [ADR-0055 §3](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md)):** how the R99 Photographer licence scales for a *school* buying many seats used to be an owed rebase, and the answer turned out to be that **it doesn't scale — it stays R99**. No volume curve ships. What a school negotiates is a discount, which only we can set, and which we deliberately don't publish. §5 below is written to that model; the year-3 revenue picture (§14) already was.

---

## 5. Schools as a first-class user

This section is new in v2 of the brief. It captures the strategic shift that emerged from Cat's conversation with schools and the architecture grilling that followed.

### Why schools matter from day one

The v1 brief treated schools as a "B2B v2" target — a future market segment to address after the consumer launch was established. The architecture work showed this is wrong. Schools fit cleanly into v1.0 with no special data model — they just use the Click primitive in a slightly different shape (asymmetric capturer ACL, multiple Clicks per premises, mostly Mode B captures).

Today, every school in our launch jurisdictions runs the same broken workflow:

1. School photographer (staff or contracted pro) shoots an event
2. Photos sit on a USB stick, network drive, or Lightroom catalog
3. Marketing person opens each photo, cross-references kids against the consent spreadsheet
4. Manually blurs (or crops out, or skips) unconsented children
5. Publishes the surviving subset to school socials, newsletter, prospectus, website
6. One mistake = potential POPIA / GDPR-K complaint + reputational hit with parents

This workflow is well-known in private-school circles. Schools that do it diligently spend two to four hours per event of marketing-officer time. Schools that don't do it diligently make mistakes regularly. Either way the workflow is painful, well-defined, and ripe for replacement.

myClick replaces this workflow entirely with Mode B import processing. The school gets:

- Automatic obscuring (no spreadsheet cross-reference)
- Audit trail per photo via the identity-free in-file provenance stamp (mode, opaque Click ids, kept/obscured counts, date, app version — read back and resolved to names on-device)
- Faster turnaround (minutes per batch, not hours per event)
- Lower error rate than manual touch-up
- Defensible legal posture under POPIA / GDPR-K (processing in data subject's interest, no persistent biometric for unconsented children)
- A reason to standardise on myClick across the school's photography (and therefore to require parents to use it for their own event photos too)

### The school's account in the data model

*Revised 2026-07-28. This section previously claimed a school needed "no special infrastructure, special pricing, or special engineering" and that its whole install was one Apple ID on a marketing iPad. That is no longer true, and it was the claim that building the organisation layer disproved — see [ADR-0055](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md).*

A school's **people** are still just accounts, and the one-human-one-account rule is unchanged. What a school additionally needs is an **Organisation**: a commercial entity that owns the licensing, so it survives the marketing officer who bought it leaving.

- The school registers an account (e.g., `marketing@greenfield.school` as an Apple ID with a shared password held by the marketing team)
- The first Click is the school's internal admin shell. Members are school staff. Most are authenticated-only (Susan from marketing, the headmaster, the IT admin) since they don't need their faces recognised in school events. The optional few who want recognition (the head sports coach who appears in many photos) can enrol biometrically in this Click.
- Additional Clicks are created for each photography context: "Greenfield Admin Photos" (whole-school marketing), "Class 3B" (class-specific), "Sports Day 2026" (event-specific), "Year 7 Graduation". Each has its own membership, premises polygon, and capturer ACL.
- Parents opt their children into specific Clicks via invite links the school distributes (typically through the existing parent communication channel — class WhatsApp group, school app, email).

**What the Organisation adds, and why it had to exist.** A subscription was owned by one human account, so a school's entire licensing position hung off whichever Apple ID happened to buy it. Flow pools across a household of up to six through Apple Family Sharing, which a school with a dozen staff structurally cannot use. And a parent needs a Streaming licence to receive photos at all, with no way for a school to fund one — so the school's own photographs were invisible to the families they were of. Each of those is fatal to the schools thesis on its own.

So a school now has:

- **An Organisation** — a plain commercial record the server can read: name, billing email, state, an operator-set discount, and an assigned salesperson. It holds no key and no ciphertext and has no relationship to any Click, so the server still never learns who is in which class.
- **Seats it owns.** Photographer seats (the R99 licence) for staff, and Streaming seats (the R49 licence) it may **sponsor on a parent's behalf**. Seats belong to the organisation, not to whoever bought them, and come back to its pool when someone leaves.
- **One shared Flow pool** across all its photographers, replacing the six-person household pool.
- **A web portal** to run all of it without phoning us.

A seat is the **licence to perform a role, never the grant of the role**: an organisation seat makes someone licensed to be a photographer, but which Clicks they may actually shoot under is still requested by them and approved by that Click's admin, inside the app. No portal action, by an administrator or a salesperson or us, can cause a camera to recognise a child.

The school's *day-to-day* install is still what it was — the app on the marketing iPad — and none of the above changes the capture pipeline, the crypto, or the Click model. What changed is that the commercial layer around it is now real engineering rather than an assumption.

### Why this changes the launch story

The v1 launch thesis required seeding closed-beta cohorts via the "chatty mom" in a class WhatsApp group. This works but is slow — each Click forms one at a time, parent by parent, dependent on a specific volunteer's social leverage.

If myClick is the school's official photography policy, **the school does the GTM work**. They distribute the invites. They onboard the parents. They enforce adoption: *"at Greenfield, our photography is processed through myClick — please install the app so you can join the relevant Click."*

This is a multi-order-of-magnitude faster cold-start path. The closed-beta cohort recruitment changes from "one chatty mom + 30 parents in one class" to "one school admin + 200 parents across multiple classes." The north-star metric (active Clicks with 5+ shared children) is achievable in weeks instead of months.

### What schools need that parents alone don't

There are real product implications to schools being a v1.0 user:

- **Mode B (import processing)** is essential. Professional photographers use DSLRs and mirrorless cameras, not iPhones. Mode B is the only way to integrate their work into the privacy workflow.
- **Batch processing UX** — a single school event yields 500-2000 photos. The Mode B flow needs to handle batches, not one-photo-at-a-time. Process entire batch in background, present a review-by-grid screen for any flagged photos (low confidence, multiple ambiguous matches), bulk export.
- **Capturer ACL with admin-only or staff-only defaults** — schools don't want parents capturing under the school's institutional Click; the admin sets `can_capture` for selected staff only.
- **Per-child per-purpose consent (deferred to v1.1, but data-model ready)** — a parent might consent to school internal photos but NOT to public socials. v1.0 ships with a single per-Click consent toggle; v1.1 can split this into purposes (internal-only, internal-and-newsletter, internal-and-public-socials) once we have school feedback.
- **Identity-free provenance stamp** — output photos carry an in-file stamp (EXIF `UserComment` + a custom XMP block) recording mode, the opaque Click ids, kept/obscured counts, date, and app version — no names on the file. This is the audit trail that survives the photo into the school's CMS and into any compliance review; it is the *same* stamp every developed photo carries, not a Mode-B-only feature. See "What's actually written on the photo" above and [ADR-0014](adr/0014-unified-photo-provenance.md).
- **Format support** — initial Mode B supports HEIC and JPEG (the formats schools actually deliver from photographers and from staff iPhones). RAW formats (DNG / NEF / CR3 / ARW) deferred to v1.2.

### How we know who's really opting in (and why we don't need KYC)

A reasonable question once you see the school flow: when a school distributes an invite link and a parent opts their child into the Greenfield 3B Click, how do we know the person clicking is really Sam's parent? Shouldn't we KYC them?

We don't. The model is *self-protecting* through three independent layers, and KYC would add cost and friction without closing a real gap. Each layer below stands on its own; together they make the fraud surface essentially zero.

**Layer 1 — Biometric self-protection (the big one).** To opt a child into any Click, that child must *already be biometrically enrolled on the opting-in account* (via a 15-second guided face sweep done on the parent's phone, with the child present). You cannot opt in a face you don't have on your phone. This means the only people who can opt Sam in are people who have *physical access to Sam* — which, in real life, is the people who raise Sam. The enrolment step is a *de facto* trust check without being a verification process. A fraudster who wants to opt a stranger's child into a school Click would first need to physically corral that child in front of their phone for fifteen seconds, which is itself the harder problem.

**Layer 2 — Capture-side ACL.** Opting your child into a school's Click does *not* grant you any recognition rights to other children. It only adds your own child to the school's recognition roster. The school's staff are the only members with `can_capture = true` in the school's Click. So the worst case of a fraudulent opt-in is that someone opts a child in who shouldn't be there — which means the school's own photographer will recognise that child in the school's own photos. That is the *legitimate* use case anyway. The harm vector requires constructing a specific scenario we haven't thought of; under normal operation the worst-case fraud and the intended behaviour produce the same outcome.

**Layer 3 — Admin curation by removal (NOT authoritative verification).** A guardian opting their own child into a Click is **immediate and authoritative** — there is no pre-approval gate the parent waits behind (a parent's consent for their own child is the lawful basis; see [ADR-0018](adr/0018-guardian-optin-immediate-admin-curates-by-removal.md)). The admin's role is **curation after the fact**: the roster is visible to the admin, and the admin can **remove** a recognised child who doesn't belong — a departed student, an obvious mistake — applying the normal duty of care a school applies to any pupil-related matter. The admin is *not* legally certifying the relationship; they are keeping their own roster accurate. (A school that genuinely needs to vet *before* a child appears can turn on an optional, off-by-default "require approval for new children" gate per Click — deferred until a real institution asks; the default is permissive, curate-by-removal.) Concretely, when an admin removes or declines a child:

| The admin is really saying | Not saying |
|---|---|
| "This name plausibly matches a current parent at our school" | "I've verified their government ID" |
| "I don't see suspicious patterns" | "I've confirmed they have custody rights to this child" |
| "The school stands behind this join under our normal duty of care" | "I'm legally certifying the relationship" |

**The one genuine threat — handled separately.** The scenario where this model could go wrong is *custody disputes*: an estranged biological parent who has legitimate physical access to a child's face opts that child into a school's Click against the other parent's wishes. KYC would not catch this — both parents are legitimately the child's parent. This case is handled separately by Decision #12's [Co-parent claim flow](#co-parent-claim-flow-the-messy-custody-case): either parent can file a "biometric pause" by demonstrating legal guardianship (sworn statement + ID + child's name). v1.0 handles this via manual email-to-support; v2 makes it self-service. That's the right place for verification effort — the rare hard case, not every opt-in.

The net effect: the opt-in flow stays as frictionless as inviting a parent to join a class WhatsApp group, and the legal posture remains robust because the *biology* of the enrolment step is doing the work that an ID-check would otherwise have to do.

### Off-site events — how the school's photography travels

A school's photography is not grounded only at its own gates. Real schools travel — for away matches, music eisteddfods at host venues, Year 7 camps in the mountains, inter-schools athletics meetings at a neutral stadium, geography field trips, drama festivals. The v2.2 model, with a Click bound to a single permanent premises (the school grounds), would silently break the moment kids stepped off-site: the photographer would arrive at Crestwood for an away match, frame a shot of the Greenfield 1st XI, and find that no one was recognised because the Click's polygon was 12km away.

v2.3 fixes this with **event premises** (see §4). The same Click — say "Greenfield Admin Photos" — can have a permanent premises around Greenfield itself plus any number of time-bounded event premises around off-site venues. Recognition activates at any of them while their window is live, and reverts to the permanent scope when each event ends.

**How it plays out in practice.** A week before the away match at Crestwood, the marketing officer at Greenfield opens the Click, taps *"Add event premises"*, draws a polygon around Crestwood's sports fields, sets the window to 2026-05-30 08:00 - 18:00, names it "Sports Day at Crestwood", reviews the parent notification copy, and confirms.

Every parent in the Greenfield Admin Photos Click receives a notification within seconds: *"Greenfield Admin Photos extended for Sports Day at Crestwood on 30 May. Your child's opt-in covers this event. Tap to manage."* The notification is the moment of contemporaneous awareness — the parent has been told, in plain English, that the school's recognition scope is travelling for this specific day, and they can drill in to see the polygon and event card.

Most parents will tap, see the event details, see Sam's name toggled on, and close the notification — that's the green light. The handful of parents who object to the off-site shoot can tap *"Opt out of this event"* and Sam is excluded from this event premises only, with no effect on his standing at the regular Greenfield-grounds premises. Crucially, they don't have to *re-consent*; they have to *actively decline* if they want out. This is the implicit-consent-extension model, and it's the right balance: low friction for the school's operations, easy escape valve for any parent who pushes back, contemporaneous notification as the audit record.

On match day, the school's photographer (Mode A on an iPhone, or Mode B on a DSLR feed imported afterwards) is inside the Crestwood polygon during the live window. Recognition activates against the Greenfield roster as it would on Greenfield's own grounds. Sam is recognised and stays visible; the Crestwood children are not in Greenfield's roster and are obscured exactly as they should be (Crestwood photographs them under their own Click). At 18:01, the event premises auto-deactivates; the Click reverts to Greenfield's permanent scope only; no admin cleanup required.

The same mechanic covers extended-window cases without ceremony: the Year 7 camp at Drakensberg gets one event premises spanning 2026-09-12 to 2026-09-16; the music eisteddfod at Pretoria Boys gets a single-day window; a weather-extended outing is handled by the admin sliding the end datetime forward and the system re-notifying parents. Multi-school events (inter-schools athletics) stay clean because each school operates its own Click with its own event premises — recognition rosters never cross school boundaries.

The consent model travels properly. The parent's opt-in to "Greenfield Admin Photos" remains a single conscious act, not a recurring per-event burden, and POPIA's right to withdraw is honoured by the always-available per-event opt-out.

### Pricing for schools

*Rebased 2026-08-14. This section used to publish a volume curve — R45 / R39 / R29 a licence by tier, off the retired single-licence model. **There is no curve.** [ADR-0042](adr/0042-flow-pricing-photographer-metered.md) replaced the single licence with two flat ones, and [ADR-0055 §3](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) considered a published bulk-seat curve for schools specifically and rejected it: no curve ships, and what a school negotiates is a **discount**, a field only we can set. The old figures are gone rather than banner-warned, because a price in this brief is a price somebody will quote.*

**A school buys exactly what everybody else buys, at exactly the same price.** There is no institutional price list and no tier to qualify for:

| What the school buys | Price a month | For what |
|---|---|---|
| **Photographer seat** | R99 | A staff member who shoots and publishes. Streaming included, and 200 GB of Flow a month that belongs to whoever holds the seat. |
| **Streaming seat** | R49 | Optional, and the interesting one — the school may **sponsor** a parent's licence so its photographs are actually visible to the families they are of. |
| **Flow Expansion Pack** | R0.50/GB, prepaid | Bought when a photographer outgrows their own 200 GB. Rolls over, and it is the one thing the whole Organisation shares. |

**All figures net of VAT** ([ADR-0042 §2.8](adr/0042-flow-pricing-photographer-metered.md)). A school's invoice shows the net, any discount, the tax, and the gross — and the gross is the figure the bursar budgets.

The Organisation owns the seats and assigns each one to a staff member's personal account (marketing officer, sports coach, headmaster's PA, contracted event photographer). A seat is the **licence** to be a photographer and never the grant of it: which of the school's Clicks a staffer may actually shoot under is still requested by them and approved by that Click's admin, inside the app.

What that costs, at the school sizes we expect — the same profiles as before, priced at the real R99:

| School profile | Pupils | Photographer seats | Seats a month (ex VAT) |
|---|---|---|---|
| Small private school | Under 100 | 2 (head + one teacher) | R198 |
| Medium private school | 100-500 | 5 (marketing + head + 2 teachers + sports coach) | R495 |
| Large private school | 500-1,500 | 15 (marketing team + various coaches + senior staff) | R1,485 |
| Enterprise school or district | 1,500+ | 30 | R2,970 |

On top of that sits whatever the school chooses to spend on the other two lines: sponsored Streaming seats at R49 a parent, and Flow packs when a busy photographer runs past their 200 GB. A big school sponsoring its parent body is a far larger number than its staff seats, and that is the intended shape of the business.

Adding a seat for a one-off — a contracted photographer at graduation — is simply one more R99. There is no tier to bump into and none to fall out of.

**On Flow, one thing schools get wrong and we should not.** Each Photographer seat's 200 GB is **private to the person holding it**; it is not a pot the staff share. The only thing an Organisation pools is the prepaid pack, which whoever overflows first draws on first ([ADR-0055 §2.3](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md), as amended 2026-08-09). The reason is the same principle that runs through the whole pricing model — you are metered for what you control — and the practical effect is that one teacher shooting a gala never pauses her colleagues, and quiet staff never quietly subsidise the loudest.

**Discounts exist and we don't publish them.** A negotiated percentage sits on the Organisation, only we can set it, and the school's own administrators see it on their console the way anyone sees a discount on an invoice — list prices, one discount line beneath, the total below that ([ADR-0055 §2.1](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md)). Publishing a curve would concede the discount to every school before the conversation starts; publishing nothing keeps it a conversation.

The school pays one bill and gets one portal to allocate, transfer and revoke seats. Parents pay nothing for their children to appear in or be enrolled for school photos — that protection is always free. Receiving those photos into a private Stream is a separate choice: a household holds a **Streaming licence (R49/mo)** to receive, or the school sponsors it for them, and a parent who wants to *shoot and publish* in their own non-school Clicks (a class WhatsApp Click, a friend group) holds a **Photographer licence (R99/mo)** on their own account.

There is no separate "Institutional plan" name and no institutional price list. **The Organisation is the differentiator, not a price band** — it owns the licensing so it survives the marketing officer who bought it leaving, it pools the pack, it can sponsor parents, and it gets one invoice. The procurement person sees a familiar flat per-seat structure that maps cleanly to budgeting conventions, with a negotiated discount on top if they earn one.

---

## 6. Privacy and trust posture

The product's entire reason to exist is privacy. Wrong execution here = brand suicide.

### On-device first

- All face matching happens on the iPhone or iPad, using the Neural Engine
- Raw images of children's faces NEVER exist on the server
- Mode A captured photos never leave the device unobscured; the unobscured original is sealed on the device under a key that never leaves it
- Mode B imported photos are processed locally; we don't upload them to any server

### The privacy claim — two postures, both true

| Mode | What we claim |
|---|---|
| **A — in-app capture** | *"Originals are never readable on disk. Sealed at capture, kept sealed while you review, destroyed when you publish."* |
| **B — import processing** | *"Replace your manual touch-up workflow. Drop in a professional photographer's shoot, get back obscured output in seconds — faster than the spreadsheet workflow, more accurate than manual blurring, audit-logged per photo. Your originals never leave the phone, and they're gone the moment you're done with them."* |

Both are honest. Both are strong. Inside myClick the on-disk posture is the same either way — sealed at the start, shredded when you're done. What Mode B cannot do is reach the copies that already exist outside our pipeline, and we say so plainly rather than imply we've cleaned up the photographer's card. The framing is positive: Mode B is an *upgrade* on the existing school workflow (where originals already touch disk and the unobscured photo regularly leaks to social media through manual error), not a *concession* on our privacy posture.

### E2EE cloud sync (for biometric embeddings)

- Face embeddings (2048-byte vectors per person) are encrypted client-side with Secure Enclave-generated keys
- Servers hold opaque ciphertext only — the company has no way to decrypt
- iCloud Keychain handles key escrow for lost-phone recovery
- Per-Click group keys (Signal-style ratchet) rotate on every membership change
- The same posture now also backs the owner's enrolment **face crops**: they are end-to-end encrypted and mirrored to our servers as ciphertext we cannot read, so a parent's roster of faces survives reinstalling the app or getting a new phone — never a face image the company can decrypt (#473; same server-blind posture as the time-limited Streaming photos)

### Crops of your own people only — encrypted, and only yours

- After the enrolment sweep, the captured frames are processed in-memory to produce the embedding, then zeroed
- We keep **one tight, aligned face crop per enrolment capture** — the exact image the embedding was computed from — so the owner can see what the app actually learned, re-embed it after a model upgrade, and not have to re-enrol. It is encrypted under the owner's own key; the server stores only ciphertext it cannot read. As of #473 that crop is end-to-end encrypted and stored on our servers (server-blind) so it survives a reinstall or a new phone, rather than being lost with the app
- Crops exist **only for your own consented family** — yourself and the children you enrolled. We still create no persistent biometric, and keep no image, for unconsented faces. This matters legally and morally — face embeddings are biometric data, but they're not reversible to a photo, and the only stored image is the owner's own people, encrypted

### No persistent biometric for unconsented faces

Particularly relevant to Mode B but applies in both modes: when the recognition pipeline encounters a face it doesn't recognise, the embedding for that face is computed in memory, compared against the active Click rosters, and **immediately zeroed**. No persistent biometric data is ever created for non-consenting individuals. We don't build a database of children we don't have consent to remember.

This is the legal hook that makes Mode B defensible. Under POPIA s.11 and GDPR's legitimate-interest balancing, processing personal data is allowed without explicit consent where it's "necessary for the legitimate interests of the responsible party... and not overridden by the data subject's right to privacy." Processing a child's face *specifically to obscure them from publication* is processing **in the data subject's interest**, by definition. The fact that we don't retain any biometric data for that child makes the balancing test trivial.

### Zero-budget trust stack (because we cannot afford a paid third-party audit at launch)

1. **Open-source the iOS app** entirely on GitHub (Apache 2.0 or MPL 2.0)
2. **Open-source the server's E2EE module** — the part that handles ciphertext routing
3. **Publish the cryptographic protocol spec publicly** (Signal-style document, ~30-50 pages)
4. **Public security email + responsible-disclosure policy** (`security@myclick.app` + `SECURITY.md`)
5. **Radically minimalist data collection, publicly enumerated** — the "what we store" page is the marketing asset because the list is so short
6. **Personal founder transparency** — Carl writes monthly dev-log posts in his own name; does AMAs on Privacy Guides / r/privacy
7. **Plain-English privacy policy + DPA** — readable in 10 minutes
8. **Public commitment to a paid third-party audit when revenue reaches R500k MRR**
9. **SA privacy advocate engagement** — outreach to Right2Know, the Information Regulator (for positive engagement), WITS Centre for Applied Legal Studies
10. **Beta-cohort testimonials by name** — real SA parents and a real SA school on the homepage

Signal built its reputation through open-source + protocol publication + founder authority long before any paid audit. The same playbook applies here.

---

## 7. Legal and jurisdictional approach

Children's biometrics are the most-protected personal data category in every major privacy regime. The wrong moves here = the product is illegal in specific countries, or worse, exposed to class-action liability.

### Launch jurisdictions: SA + EU + UK + AU + NZ + CA. The US is explicitly skipped at launch.

Reasoning:
- BIPA (Illinois) class-action exposure is existential for a minor-biometric product. Clearview AI settled $9M, Meta $650M for less-egregious handling than what myClick does. One Illinois user × hostile lawyer × class action = company death.
- COPPA (US under-13) requires specific FTC-approved verifiable parental consent methods and ongoing reporting overhead.
- We expand to the US after 12-18 months of operating experience + US-specific legal counsel (~$30-50k retainer).

### Consent tiers

- Solo-family enrolment (parent enrolling self + children): email confirmation + checkbox + 5-second read-back screen (audit-loggable consent moment)
- Pro / Click joiner: credit card on file via subscription + email + checkbox — the CC adds identity verification, hitting the COPPA-gold-standard if/when we expand to the US
- Capturer role acceptance (any member granted `can_capture` by an admin): explicit two-sided consent. The admin proposes; the proposed capturer accepts via a screen that explains the responsibility. Audit-logged.
- Mode B import: each import is logged with the automatically resolved, frozen Click-union context and the operator's account ID. The school is the data controller; myClick is the data processor; both roles are explicit in the school's onboarding.

### Age of self-determination handover

16 universally (GDPR-K default in most EU member states). When an enrolled child turns 16, the system offers them a handover flow — they create their own account, biometric transfers, parent loses admin rights but retains "family Click member" status. v1.0 ships with the data model supporting this; the flow itself ships when the first enrolled child approaches 16.

### Co-parent claim flow (the messy custody case)

- Mom enrols Sam. Mom and Dad have shared custody. Dad finds out and objects.
- Any adult who can demonstrate legal guardianship of a child (via sworn statement + ID + child's name) can trigger a "biometric pause" on that child.
- Pause = globally obscured + new captures rejected, until both parents resolve or 30 days elapse (then deletion).
- v1.0 handles this via manual email-to-support route. Self-service portal in v2.

### School-specific legal posture

For institutional users, the legal model is explicit:

- The **school is the data controller** for any biometric processing initiated on their account
- **myClick is the data processor** under a DPA the school signs at onboarding
- The legal basis for processing children's faces under a school Click is **the parents' explicit consent** (via Click membership opt-in)
- For unconsented children whose faces appear incidentally in imported school photos, the legal basis is **legitimate interest under POPIA s.11 / GDPR Art. 6(1)(f)** — the processing exists *specifically to obscure the child from publication*, in the child's interest, with no persistent biometric retention. The balancing test is trivial because the processing's entire purpose is to protect, not to identify or track.
- The legal robustness of the parent opt-in flow rests on the biometric-plus-ACL self-protection model described in [§5 "How we know who's really opting in"](#how-we-know-whos-really-opting-in-and-why-we-dont-need-kyc), not on identity verification of the opting-in parent — and the rare adversarial case (custody disputes between biological parents) is handled by the co-parent claim flow above, not by KYC.

### Operational legal hygiene (table stakes, not decisions)

- SA Information Regulator registration as Responsible Party
- DPIA (Data Protection Impact Assessment) before launch (~R50-90k via privacy consultancy). The school use case strengthens, not weakens, the DPIA outcome — replacing a manual error-prone process with an audit-logged automated one is a privacy upgrade.
- Outsourced DPO (~R60-90k/year via privacy firm)
- Privacy lawyer review of policy/terms/DPA (~R15-30k one-off)
- Trademark registration in launch jurisdictions (~R30-60k one-off; see §8)

---

## 8. Brand and name

**App name**: **myClick** (stylised lowercase "my" + capital "C", or "MyClick" in formal/legal text).

**Pool noun**: **a Click** (capital C).

### Why "Click"

- Double meaning: a "click" is both the camera shutter sound AND a tight social group ("our click")
- Encodes the entire product thesis in one word
- Pool naming works elegantly: *"my Greenfield 3B Click"* / *"add Sam to your Click"* / *"join the Click"*
- Verb form works: *"click someone into your circle"*

### Why the "my" prefix

- "Click" alone is unownably common — trademark crowded, domain unavailable
- "myClick" is dramatically more registrable + opens domain options
- Grammatical possessive maps to the family-as-first-Click data model
- Lowercase "my" + capital "C" lets Click carry the visual weight

### Trademark and domain status (first-pass research, 2026-05-27)

A first-pass research scan across the six launch jurisdictions (SA, EU, UK, AU, NZ, CA) returned:

- **No live registered trademark for "myClick" in classes 9 (downloadable software) or 42 (SaaS) surfaced on the public registers**. This is *suggestive, not dispositive* — the six official registers (CIPC, EUIPO, UKIPO, IP Australia, IPONZ, CIPO) all gate results behind JS/CAPTCHA UIs, so a paid attorney clearance is required before any filing.
- Two UK shell companies named MYCLICK existed historically; both are dissolved.
- Three live unrelated businesses use a "myClick"-style mark in other jurisdictions/sectors: myClick.AI (an AI chatbot SaaS), myclick.app (a Telegram-based service platform), and a Portuguese health portal called "myClick". None are in our jurisdictions in our category, but the attorney brief should confirm coexistence.
- **The closest neighbour app on the iOS App Store is Nodle's "Click Camera"**, available in the SA App Store. Different mark, adjacent category. Attorney to assess likelihood-of-confusion risk.
- **One specific SA risk**: `myclick.co.za` is held by a small SA tech business ("360 Tech") since 2008. The domain currently redirects away to their own brand, but common-law unregistered-mark exposure exists. Attorney to investigate.

### Backup name — Crew is dead

The v1 brief proposed *Crew* as the backup if myClick couldn't clear. The trademark research found Crew is decisively unworkable:

- **US Reg. 4924848 (CREWAPP)** by CrewApp ehf., Iceland — registered in classes 9 + 42, the exact classes myClick would file in
- Speramus's *Crew Messaging and Scheduling* is a 1M+ active-user incumbent in the workforce-messaging space
- Two existing camera apps already use "Crew" in their name on the App Store: *Camera Crew* and *CrewCam: Job Photo App*

Crew is dropped as a backup. If myClick is blocked in clearance, we pick a new name; we don't fall back to Crew.

### Domain shortlist (verified available 2026-05-27)

Primary candidates (all currently registrable):

- **myclickapp.com** — recommended primary by the research agent. Strongest .com you can actually register; pairs naturally with App Store branding.
- **getmyclick.com** — clean "get" pattern
- **joinmyclick.com** — community framing
- **myclick.camera** — literal category match; less mainstream TLD but cheap and on-thesis

Not recommended (taken by domain investors or unrelated businesses):

- myclick.com / .io / .co — all parked on Dan.com / Afternic / Dynadot landers (buyable at four-to-low-five-figure prices, not worth it for v1)
- myclick.app, myclick.ai — live unrelated businesses
- myclick.co.za — held by SA business "360 Tech" since 2008 (the main SA-specific brand risk; attorney to evaluate)

### Visual identity direction (open — collaborative work between Carl and Cat)

- Wordmark + icon mark (single iconic glyph that works as the home-screen icon)
- Direction sketch: the "C" of Click stylised as a camera shutter aperture
- Signature accent colour: **`#2F6BFF`**, a vivid royal blue, locked 2026-07-24. It steers clear of iOS system blue (`#007AFF`) so myClick reads as its own thing, and it keeps the promises we made ourselves — not coral (that's homefit's) and not teal. It's already wired as the app's `AccentColor` and shows up on the icon's face features.
- Word + icon mark needed for App Store

### Taglines (open — to refine together)

- *"Every click, only your people."*
- *"For ours, not strangers."*
- *"Take the photo. Skip the strangers."*
- *"Your school, your families, your photos."* (proposed addition to bridge to the school use case)

### Trademark + domain clearance to be done in parallel with engineering, starting Day 1

Engagement scope for the trademark attorney:
- Live + pending word-mark hits for MYCLICK, MY CLICK, MYCLIC*, MY-CLICK across classes 9 + 42 + 35 + 38 in the six launch jurisdictions
- Phonetic-similar marks (MYKLIK, MICLICK)
- Common-law use sweep in SA particularly given the `myclick.co.za` holder
- Coexistence opinion vs Nodle's "Click Camera"
- Possible descriptive/generic refusal risk for "Click" as a verb for taking a photo

---

## 9. What ships in v1.0

The minimum-viable product, fully scoped. v2 of the brief expands the v1.0 scope to include Mode B and schools as first-class users.

### Camera and pipeline (Mode A)

- Live preview overlay at 15-20fps showing obscuring in real time
- Photo shutter: sealed encrypted original + in-memory process + write obscured-only to Apple Photos
- Video capture ≤60s, 1080p30, stream-processed frame-by-frame
- Live Photos with same pipeline + audio policy
- Post-shutter review screen for photos (tap-to-unblur)
- Video lands in Photos immediately with "myClick applied" badge → scrub-review in app
- Audio captured + viewfinder disclosure banner
- Identity-free in-file provenance stamp on every developed photo (EXIF `UserComment` + XMP; mode, opaque Click ids, kept/obscured counts, date, app version — no names)
- "Normal mode" override toggle per-capture — **planned, not shipped in the current build**
- **Active-Clicks chip in viewfinder** — small pill showing which Clicks are currently contributing to the recognition set
- **Per-capture Click exclusion** via post-shutter review (drop a Click from this specific photo)
- Lens switching (ultra-wide, wide, tele where available)
- Tap-to-focus, basic exposure

### Photo import (Mode B)

- HEIC and JPEG support at v1.0 (RAW deferred to v1.2)
- Single-photo and batch import via Files app integration + iOS share sheet
- Automatic accepted-`can_capture` union, filtered by active premises and including unrestricted Clicks; frozen at batch start, with no manual picker
- Foreground, attended processing with the Light Table filling grid as progress
- Review-by-grid screen for the batch, flagging low-confidence matches
- Bulk export to user-selected folder or Apple Photos
- Identity-free in-file provenance stamp per photo (the same stamp Mode A writes) + an on-device, on-demand batch report read back from the stamps
- No persistent storage of imported originals or unconsented faces

### Account and identity

- Create account on first launch (one human, one account, always)
- Self-enrol biometric (camera-only, 15-second guided sweep) — skip option for users who don't need recognition
- Set up Face ID app-lock
- Soft-delete account (30-day window) + hard-delete after

### Clicks (the universal primitive)

- Create a Click
- Add members: by phone contacts, by invite link, by manual entry (for enrolling your own children)
- Three member attributes: `is_biometrically_enrolled`, `can_capture`, `is_admin`
- Two-sided capturer grant (admin proposes, member accepts)
- Attach 1+ premises (or unrestricted-scope with stark warning)
- Generate open invite link, share via iOS share sheet
- Admin-approval toggle per Click
- Accept invite via deep link
- Per-member per-Click sharing toggles (a parent toggling their child's membership in a specific Click)
- View Click membership + roster
- Leave / boot / rename / delete a Click

### Premises

- Draw polygon on map
- Name + label premises
- Edit / delete polygon
- Multiple premises per Click (e.g., main grounds + sports field as separate polygons under one school Click)
- Multiple Clicks per premises

### School-specific affordances (v1.0)

- School account creation (no different from a parent account; uses the same flow)
- Asymmetric Click templates (default `can_capture` to admin-only)
- Batch Mode B processing
- Per-Click audit log accessible to admin
- Export per-Click parent consent record (CSV) for the school's records
- School onboarding flow (separate from parent onboarding): set up admin shell, create first event Click, configure premises, distribute parent invites

### Security and E2EE

- Secure Enclave account key on first launch
- iCloud Keychain escrow for recovery
- Per-Click group keys with Signal-style ratchet rotation
- Embedding encryption + opaque ciphertext upload
- Audit log of consent events + Click membership changes + revocations + capturer grant acceptances
- App-lock with Face ID / Touch ID / Passcode

### Subscription and licences

- StoreKit 2 integration for licence purchase + per-account inventory
- Signup trial: 1 free Photographer licence per account, minted automatically at signup, good for 30 days in any Click — and because a Photographer licence carries Streaming, receiving works for the same 30 days off the same clock. When it lapses it grants nothing. There is no permanent free capture right
- Paid licences: Streaming R49/month to receive; Photographer R99/month to shoot and publish, with Streaming and 200 GB of Flow included (see §4)
- Account-held licence inventory: any account can hold N licences, assign each to a specific person
- Two-sided grant: admin proposes `can_capture` + offers a licence; assignee accepts; assignment activates
- Licence revocation: licence-holder can revoke at any time; revoked photographer loses `can_capture` immediately on all the Click contexts the licence covered
- Licence transfer: re-assign an existing licence from one person to another (e.g., a staffer leaves; school reassigns their licence to a new hire)
- The licence gate sits on publishing and uploading, never on the shutter: a lapsed account still captures, still recognises its own people, and still blurs strangers
- Apple Family Sharing applies at the personal level (your one paid licence extends to up to 6 iCloud-Family members via Apple's standard mechanism)
- Restore purchases via in-app UI

### Notifications

- Click invite received
- Click membership changes
- Capturer role proposed (with accept / decline action)
- Re-enrolment reminders (age-banded cadence)
- Co-parent claim filed
- Trial expiring
- Batch import complete (Mode B)

### Legal and operational

- Consent screens with read-back + 5s minimum
- Separate self-enrol consent flow
- Plain-English Privacy Policy + DPA
- Plain-English Terms of Service
- Right-to-access JSON export
- 30-day soft-delete on account close
- Co-parent claim flow (email-to-support route)
- SA Information Regulator registration
- DPIA completed and filed
- Outsourced DPO contract
- App Tracking Transparency declared "We do not track"
- Privacy nutrition label populated

### Trust posture

- iOS app source on public GitHub
- Server E2EE module open-source
- Protocol spec published
- `security@myclick.app` + SECURITY.md
- "What we store" public page — including the identity-free, on-device-only provenance stamp every developed photo carries, stated with its honest survival limits (survives a CMS/DAM upload; absent — never "tampered" — through metadata-stripping resizers and social platforms); and the honest line that we now hold the owner's enrolment **face crops** as ciphertext we cannot read (encrypted under the owner's own key), so a parent's roster of faces survives reinstalling the app or getting a new phone — the same server-blind posture as the time-limited Streaming photos, and never a face image the company can decrypt (#473)
- Founder blog with ≥3 launch-day posts (one explicitly on the school workflow)
- Public commitment to paid audit at R500k MRR

### Onboarding (first 5 minutes)

For parents:
- Welcome screen with one-sentence pitch
- 3-screen "how myClick works" explainer (covering both Mode A and Mode B at a high level)
- Camera + Photos write + Location permissions
- Create account flow
- First adult self-enrolment (optional — skip if you don't want to be recognised in family photos)
- First child enrolment OR "skip — add later"
- "Take your first photo" CTA

For schools (separate flow):
- Welcome screen with school-specific pitch
- 3-screen explainer covering school admin shell + first event Click + parent invite distribution
- Same permissions
- Create school account + first internal admin Click
- Configure first premises polygon
- Create first event Click + generate parent invite link
- "Distribute the invite" CTA

### Settings screen

- Account management
- Premises management
- Clicks (the user's list, with per-Click drill-in)
- Subscription status
- Notifications preferences
- App-lock toggle
- Privacy / Data export / Account close
- About / Help / Contact
- Build version + open-source attribution

### Other locked v1.0 details

- **Platform**: native Swift / SwiftUI iOS only. Android Kotlin in v2.0.
- **Minimum device**: iPhone 12 / iOS 17+ (performance budget for realtime obscuring is tight; older devices get "app not compatible"). iPad support for institutional Mode B workflow.
- **Languages**: English only at launch (Afrikaans, French, German, Dutch, Spanish in v1.2+)
- **Crash reporting**: Apple-native via App Store Connect only (no third-party SDKs)
- **Customer support**: founder-handled for first 6 months, 24-hour SLA promise; outsource to VA at ~50 tickets/week

---

## 10. Roadmap beyond v1.0

### v1.1 – v1.5 (3 months post-launch polish wave)

- Lock Screen widget (iOS 18+) — one-tap launch from sleep
- Control Center camera button replacement
- Action Button intent + setup guide
- Camera Control hardware button binding (iPhone 16+)
- Per-person obscuring styles (Sam = star, Lily = heart)
- Per-Click per-purpose consent (internal-only, internal-and-newsletter, internal-and-public-socials)
- Click admin moderation tools (mute, demote, message-all)
- Notification granularity (per-Click mute, quiet hours)
- Click search / find by code
- Advanced premises shapes (multi-polygon, donut shapes)
- Re-enrolment auto-reminder cadence

### v1.2 – v1.5

- RAW format support in Mode B (DNG / NEF / CR3 / ARW)
- Video import (Mode B for video)
- Multi-language support (Afrikaans, French, German, Dutch, Spanish)
- School billing tier formalised (after closed-beta data)

### v2.0+ (6-12 months post-launch)

- Native Android (Kotlin) — full reimplementation, ~4-6 months solo
- School-broadcast policy layer (B2B sales motion — automatic premises-wide consent inheritance, currently each Click is independent)
- 4K video capture
- 60fps video
- Self-service co-parent claim portal
- Reproducible iOS builds
- Voice anonymization (when AI matures)
- Web companion (view-only)
- US launch (after 12-18 months operating experience)

---

## 11. Launch strategy

myClick has had two cold-start problems historically. v2 of the brief changes which one is central.

**The v1 thesis**: clicks require clustered cohorts to form. Random downloads from 1000 different schools never form Clicks. The launch sequencing has to seed cohorts intentionally.

**The v2 thesis**: schools enforce adoption on their premises. The closed-beta seeds a single school, that school distributes invites, and parent adoption follows institutional pressure. The cold-start problem inverts — we don't recruit parents one by one; we recruit a school and let the school recruit its own parents.

### Three-phase rollout (~3 months from "code ready" to "App Store live")

**Phase 1: Closed beta with one school (6 weeks)**

- Recruit ONE SA private school (likely Cat-network or Carl-network, decided jointly)
- The school commits to using myClick as their official photography policy during the beta
- School admin onboards: sets up institutional account, creates first event Click(s) with premises polygons
- School distributes parent invites for one or two specific Clicks (e.g., "Class 3B Photos" + "Sports Day 2026")
- Aim for 50-100 parents onboarded across the beta school's classes
- Debug enrolment, capture (Mode A), import (Mode B), sharing, batch processing
- Watch the first institutional Click form organically
- Test moment: the school sports day or class event during the 6 weeks (with the school's actual photographer)
- Gather quotes + testimonials for launch from both parents and the school

**Phase 2: TestFlight open beta (6 weeks)**

- Up to 10,000 users via public TestFlight
- Targeted promotion to: SA private school administrators (LinkedIn) + parent community (founder blog + parenting press)
- Fix bugs at scale, especially in Mode B (the path with the most variation across input formats)
- Build the founder-transparency content library
- Begin reaching out to mommy bloggers + SA tech press + private-school networks for launch coverage

**Phase 3: App Store launch**

- Coordinate with TechCentral / Daily Maverick / 702 / Cape Talk for launch-day coverage
- Founder Q&A on Twitter / X / LinkedIn
- Submit for App Store editorial via Apple's "Tell Us About Your App"
- Two founder posts: "Why I built myClick" (the parent story) + "How myClick fits the school workflow" (the school story)

### North-star metric

**Active Clicks with 5+ shared children.** Not downloads, not subscribers — Clicks. This metric captures the whole product working at once: a real sharing graph with multiple consenting families.

**Targets**: 10 active Clicks by month 3 post-launch; 100 by month 9. With the school GTM motion, a single school can plausibly contribute 10-30 of those Clicks (one institutional + multiple class + event Clicks), so the targets may be conservative if school adoption goes well.

**Secondary diagnostics** (track, don't optimise):
- Download → enrolment conversion
- Solo-family-only weekly capture frequency (Mode A)
- Click invitation acceptance rate
- School Mode B batch volume per week
- Pro trial → paid conversion
- 30/60/90-day churn

---

## 12. Team and roles

### Carl-Hein Mostert — Founder / Engineering / Product
- 50/50 time split with homefit.studio
- Native Swift + SwiftUI iOS engineering
- Server architecture (Supabase backend, reusing some homefit muscle)
- Product strategy
- Co-creator of brand identity (collaborative with Cat)

### Cat Hermida (proposed cofounder) — Brand / Marketing / Community / Schools
- Profile fit:
  - Parent in a private-school environment (lived experience of the use case)
  - Technical / IT background (won't need translation when Carl talks engineering)
  - Professional marketer
  - Part-time job + full-time mother → 15-20 hours/week realistic bandwidth, equity-only motivated (no salary needed)
- Proposed scope of ownership:
  - Brand identity (collaborative with Carl)
  - App Store optimization + copy
  - Marketing site
  - Founder-blog co-authoring (in Carl's voice, your editorial)
  - Mommy-blogger / influencer outreach
  - **Closed-beta school recruitment + relationship management** (newly elevated given the school-first GTM thesis)
  - Press relationships (SA tech + parenting outlets)
  - Community management as Clicks form
  - **School-segment GTM lead** (was v2.0 in v1 of brief; now v1.0)

### What Carl is NOT asking Cat to do
- Engineering (Carl owns)
- Customer support tickets in launch period (Carl handles first 6 months; outsource to VA later)
- Fundraising (Carl will lead if/when it becomes relevant)
- Legal coordination (Carl manages the lawyers)

### Friendship-and-business safeguards (proposed)
- Signed cofounder agreement before any equity grant or substantive work
- Documented roles + decision rights (joint decision on big choices: pricing, pivots, hires, fundraising)
- Monthly "founder retro" — 30 minutes, calendar invite, no agenda except "what's not being said"
- Pre-committed exit ramp clauses

---

## 13. Equity and structure (proposed)

The following is a starting offer, not a take-it-or-leave-it. Negotiation is healthy at this stage.

### Proposed terms

| Term | Value |
|---|---|
| Equity allocation to Cat | **30%** |
| Carl's equity | 70% (subject to reverse-vesting protections) |
| Vesting | 4-year linear vest |
| Cliff | 1-year cliff (Cat exits with 0% equity if she leaves or is terminated before month 12) |
| Acceleration | Double-trigger (acquisition + termination-without-cause within 12 months) |
| Reverse-vesting on Carl | Carl's equity reverse-vests on the same 4-year schedule, protecting Cat from "Carl walks away in year 2 with 70%" scenarios |
| Cofounder agreement template | Clerky (~$500 one-off) or SA startup lawyer (~R5-10k) |

### Why 30%

- Earlier-stage joiners get more; later-stage get less
- Joining month 3-4 of engineering (post-thesis, pre-launch) is the "shapes brand and launch but doesn't write the engineering" zone — 30% recognises this
- The school-first GTM thesis elevates the marketing/community role: school relationships are now load-bearing, not nice-to-have
- Anything below 25% will demotivate over a 4-year vest; above 35% over-pays for the role
- Standard YC / Stripe Atlas template suggests 20-40% for non-technical cofounders at similar stages

### What this means in practice

- If myClick is acquired for R10m in year 4 (vest fully complete), Cat clears R3m before tax
- If Cat leaves at month 18 (50% vested), she retains 15% of the company
- If Carl exits at month 18 (50% reverse-vested), he retains 35% and the remaining 35% returns to the company option pool
- These numbers are illustrative — the agreement governs

### Cash compensation

- Equity-only through launch + 3 months post-launch
- If revenue trajectory supports it, transition to a small monthly stipend at month 12-15 post-launch (e.g. R10-20k/month)
- All conditional on subscription revenue growth

---

## 14. Money, timeline, and runway

### One-off cash needs (pre-launch)

| Item | Estimated cost |
|---|---|
| DPIA (privacy consultancy) | R50-90k |
| Privacy lawyer review (PP + ToS + DPA + school-DPA template) | R20-40k |
| Trademark registration (6 jurisdictions) | R30-60k |
| Domain registration + variants | R5-10k |
| Brand identity designer contractor (if needed beyond what Cat + Carl can produce) | R30-50k |
| Cofounder agreement template | R5-10k |
| Buffer | R30-50k |
| **Total one-off** | **R170-310k** |

### Ongoing monthly (pre-revenue)

| Item | Cost |
|---|---|
| Outsourced DPO | R5-7.5k/month |
| Server hosting (Supabase, encrypted blob storage) | R1-3k/month |
| Domain SSL, email infra | R1k/month |
| Apple Developer Program | already paid (homefit) |
| **Total ongoing** | **R7-12k/month** |

### Revenue at scale (year-3 projection)

The Flow model ([ADR-0042](adr/0042-flow-pricing-photographer-metered.md)) gives myClick **two revenue engines**, where the old model had one:

- **Supply side — photographers pay to shoot and publish.** The Photographer licence (R99/mo, Streaming + 200 GB Flow included), bought by individuals and by schools in bulk, plus prepaid Flow Expansion Packs (R0.50/GB) for the heaviest publishers.
- **Demand side — receivers pay to receive.** The Streaming licence (R49/mo) that a household holds to receive photos of its children into a private Stream. This is **new** — the old single-licence projection did not have it — and because receiving households vastly outnumber photographers, it is the larger engine.

Nothing here charges a family to *protect* a child: enrolling a child's biometrics and having them recognised-and-kept (or obscured) is free, always. The Streaming licence is a charge for the *delivery service*, not for the child's safety — the two are deliberately separate.

**Rebased 2026-07-28 for the organisation layer.** Two things changed with [ADR-0055](adr/0055-organisation-commercial-entity-outside-the-encryption-boundary.md) and neither is cosmetic. A school can now **sponsor its parents' Streaming licences**, which moves that revenue from thousands of individual households onto one school invoice — the same rand, a different payer, and a far easier sale. And a **salesperson earns a recurring share** of everything an organisation spends, for as long as it keeps paying, which is a real deduction from net rather than a one-off cost of sale.

**Assumptions** (conservative; the honest uncertainties are called out below):

- Photographer licence R99/mo; Streaming licence R49/mo; Flow packs R0.50/GB. **All net of VAT** ([ADR-0042 §2.8](adr/0042-flow-pricing-photographer-metered.md)) — so is every rand in the tables below, which is the right basis for a revenue projection but is not what a customer pays.
- School photographer seats priced at the flat R99. There is **no published volume curve** — a discount is a negotiated field only an operator can set (ADR-0055 §3), so any curve lowers the supply side by whatever is conceded.
- One Streaming licence per receiving household (families share one, Flow pooled, up to six).
- A ~514,000-pupil base across the modelled adopting schools ≈ **~350,000 receiving households**.
- **Sponsorship split and commission rate are ILLUSTRATIVE placeholders, not a founder forecast** — see the note below the sensitivity table. They are set here so the arithmetic is checkable, and they are the first two numbers to replace.

| Line | Volume | Price | Monthly contribution |
|---|---|---|---|
| **Supply — photographers** | | | |
| Individual photographers (chatty moms, hobbyists, friend-group organisers) | 5,000 | R99/mo | R495,000 |
| School photographer seats (≈ 200×3 + 500×5 + 250×15 + 50×30) | ~8,350 seats | R99/mo | R826,650 |
| Flow Expansion Packs (overage beyond pooled bundles) | — | R0.50/GB | ~R50,000 |
| **Supply subtotal** | | | **~R1,371,650** |
| **Demand — receivers (new)** | | | |
| Streaming licences, receiving households | ~350,000 households | R49/mo | see sensitivity ↓ |

**Streaming-licence sensitivity** (the single biggest swing in the whole model — only closed-beta data settles it):

| Receive-adoption | Paying households | Streaming MRR | **Total year-3 MRR** |
|---|---|---|---|
| 10% | ~35,000 | R1,715,000 | **~R3.1M** |
| 20% (headline) | ~70,000 | R3,430,000 | **~R4.8M** |
| 30% | ~105,000 | R5,145,000 | **~R6.5M** |

At the conservative **20% headline** the model reaches **~R4.8M MRR** — roughly **3×** the retired supply-only projection (~R1.475M), with the new Streaming line contributing the majority. Individual-Click receivers (parents in a class or friend-group Click who receive but do not shoot) are additional upside not counted here.

#### Who pays the Streaming line, and what the channel costs

The gross above is unchanged by the organisation layer. What changes is **who is invoiced** and **what we keep**.

Assume, illustratively, that **half** of paying receiving households in the school channel are sponsored by their school rather than paying directly, and that the **default commission rate is 15%** of net organisation revenue. At the 20% headline:

| Line | Monthly |
|---|---|
| Supply — photographers (individual + school seats + Flow packs) | ~R1,371,650 |
| Demand — Streaming, households paying directly | ~R1,715,000 |
| Demand — Streaming, sponsored by schools (invoiced to the organisation) | ~R1,715,000 |
| **Gross MRR** | **~R4,801,650** |
| Organisation-invoiced revenue subject to commission (school seats + sponsored Streaming) | ~R2,541,650 |
| Less salesperson commission at 15% | **~-R381,000** |
| **Net after commission** | **~R4,420,000** |

Three things worth saying plainly about that table. The commission applies **only to organisation spend** — an individual photographer or a household paying its own R49 carries none. It is **perpetual** while the school pays, justified by the salesperson's ongoing training and support, and it is **reassignable**: removing a salesperson stops future accruals without rewriting what has already been earned. And it is computed **after** any negotiated discount, so a discount costs the salesperson too.

Sponsorship is also not merely a payer swap. A school-funded Streaming licence is **account-scoped** — it covers that parent's whole myClick, including their own family and peer Clicks, not just the school's photographs (ADR-0055 §2.4). That is a deliberate generosity: it makes the school's offer to parents genuinely valuable, and at R49 a head the subsidised personal use is a rounding error against what the school is already paying.

> **The two placeholder numbers.** The 50% sponsorship split and the 15% commission rate are illustrative, chosen so the arithmetic can be checked, and are **not** a founder forecast. Both swing the model hard: if schools sponsor every parent rather than half, the organisation-invoiced line roughly doubles and so does the commission; if they sponsor none, the school channel collapses back to staff seats alone. Replace them, and the year-one inputs (schools adopting, photographer seats per school, sponsored parents per school), before this section is shown to anyone outside the founding team.

**Two reference targets to compare against:**

- **Breakeven**: ~R30-50k MRR (covers DPO + hosting + a part-time VA at ~50 tickets/week).
- **Audit trigger**: R500k MRR (the trust-stack commitment to a paid third-party audit).

Both are cleared many times over — in fact the **supply side alone (~R1.37M)** clears them, so the business is viable even if the Streaming-receive line adopts far slower than modelled.

**Where the honesty lives:**

- **Receive-adoption is the dominant, least-certain input.** Will an SA private-school parent pay R49/mo to receive their child's photos into a private, no-strangers Stream? Plausibly yes for engaged private-school families, but the headline deliberately uses a low 20%. This number is the first thing the closed beta must measure.
- **School bulk-seat pricing (§5) is still owed.** A volume discount below R99/seat lowers the supply side; it does not touch the demand engine.
- **School Flow pooling** (how a school account's seats share Flow, and where overage packs kick in) is an owed detail that moves the small Flow-packs line, not the headline.

Comparison with the retired "every member pays Pro" model: that model would have driven higher revenue per individual school but with heavy parent-side friction at the moment of joining. The Flow model separates the two audiences cleanly — schools and photographers pay to *produce*, households choose to pay to *receive* — trading per-school extraction for adoption velocity and a much larger, demand-driven ceiling.

### Source of capital (proposed)

- Carl bootstraps from homefit cashflow + personal capital
- No external fundraising for v1.0 — keeps ownership clean and reporting overhead zero
- Re-evaluate at month 6 post-launch based on traction

### Timeline

- **Cofounder agreement signed**: month 0 (target Q3 2026)
- **Engineering begins**: month 0
- **Brand identity sprint** (Carl + Cat, ~2-3 weeks): month 1
- **Legal kickoff** (DPIA, trademark, privacy policy drafting): month 1, runs in parallel
- **Closed beta with school**: month 12-13 (assuming Carl 50/50 split)
- **TestFlight open**: month 13-14
- **App Store launch**: month 14-15
- **v2.0 (Android)**: month 18-24

If Carl's homefit load lightens during the build, the timeline compresses toward 6-9 months elapsed instead of 12-14.

---

## 15. Risks and what could kill this

Honest list, ranked by likelihood × impact.

### School refuses or delays adoption (newly elevated)

The v2 thesis hinges on the closed-beta school enforcing adoption on premises. If no school will commit, we fall back to the v1 thesis (chatty-mom-led parent recruitment) — which still works but is slower and harder.
- **Mitigation**: Cat's network + Carl's network + private-school administrator outreach starting Month 1, not month 9. Pitch as a workflow tool (replaces their photo touch-up pain), not as a privacy tool (which they're already drowning in). Offer the closed-beta school free Pro for all their parents + free school account.
- **Kill criterion** (proposed): if no school will commit by month 11 (one month before planned closed beta), we delay the closed beta and fall back to chatty-mom recruitment.

### Cold-start failure within the school

The school commits, but the parents don't onboard. Click forms with 3 parents instead of 50.
- **Mitigation**: school distributes the invite as policy, not as suggestion ("our photography is processed through myClick — please install"). Founder + Cat available for parent onboarding sessions.
- **Kill criterion**: if fewer than 30% of invited parents onboard within the 6-week closed beta, reassess product or onboarding friction.

### Face recognition accuracy on children

Kids' faces change quickly under age 5; lighting + occlusion are real failure modes; the algorithm has to feel reliable or parents abandon. Mode B accuracy on professional-photographer output (high resolution, varied lighting, sometimes deliberate motion blur) is a new variable.
- **Mitigation**: fail-closed + review screen + suggested re-enrolment intervals + camera-only enrolment for embedding quality + per-batch review-by-grid UI for Mode B

### Apple App Review rejection

Privacy claims and biometric processing of minors will get scrutinised. Possible rejection for "deceptive privacy claims" or "inappropriate processing of children's data."
- **Mitigation**: open-source the entire app pre-submission; provide auditable claims; involve Apple's editorial team early via "Tell Us About Your App"; have the school workflow ready as a "this is how it's actually used by a real institution" narrative

### Friendship-business risk

The single biggest interpersonal risk. Wrong cofounder = product death + friendship loss.
- **Mitigation**: signed cofounder agreement before equity grant + monthly retros + pre-committed exit ramp

### Competitors already exist on both surfaces (revised 2026-05-28)

Earlier drafts of this brief assumed the institutional Click + Mode B workflow was "the differentiated thing nobody else is shipping." Research on 2026-05-28 corrected that: consent-roster obscuring already ships on both of our surfaces. See [docs/myClick_competitive_landscape.md](myClick_competitive_landscape.md) for the full analysis and a feature-to-product mapping matrix.

- **Parent surface (Mode A):** **Unblur** (tryunblur.com) is an architectural twin — an on-device iOS camera using Apple Vision, no cloud, enrol-your-people-and-blur-everyone-else, live capture plus legacy import, one-time purchase. It lacks the multi-member Click, premises scoping, group keys, E2EE escrow and the schools side, but the headline parent pitch is taken.
- **School surface (Mode B):** **pixevety** (since 2012) automatically applies each child's stored consent setting across a school's uploaded gallery via face recognition; **GeoSnapShot** (Schoolbox-integrated, AWS-Rekognition-based) redacts every image of a non-consented student straight from the school's SIS; **SafeBlur** markets GDPR-compliant consent-driven blurring for schools. Automated consent-roster redaction for schools is an existing product category with a 13-year incumbent.
- **Adjacent but not competing:** the blur-all field (Anonymous Camera, brighter AI [acquired by Canon's Milestone in 2025], Pimloc/Secure Redact, Celantur) blurs *every* face for CCTV / automotive / police buyers — no roster matching, not our user.

- **Mitigation**: the differentiation is no longer "first to the idea" — it is the *architecture and trust* stack nobody else combines: on-device-only with E2EE Secure-Enclave embedding escrow, the unified Click primitive spanning family + class + school, premises-scoped recognition from photographer identity, Signal-style per-Click group keys, both capture modes, and open-source auditability in one product. We win on credibility, privacy depth and the unified primitive — not on speed or novelty. The closed-beta school pitch must be reframed accordingly: we are displacing pixevety / GeoSnapShot (or their absence), so the conversation is "why switch — on-device privacy, no children's faces in a cloud, lower cost," not "look, automation exists."

### Legal exposure

A POPIA / GDPR-K detail missed could trigger investigation + fine. We're processing minor biometrics, the highest-risk data category. The school as data controller is a new role we have to get the DPA right on.
- **Mitigation**: DPIA done properly + outsourced DPO + privacy lawyer review of all consent screens before launch + dedicated school-DPA template

### iOS platform shifts

Apple changing AVFoundation, Vision, or biometric APIs (or restricting third-party camera apps further) could break the product.
- **Mitigation**: avoid private APIs; build defensively; engage with Apple via developer relations channels

### Carl burnout (50/50 split is hard)

12-14 months solo engineering at half-time, on a product where the privacy stakes mean shipping bugs has real consequences, while also running homefit, is a real risk. The v2 scope (Mode B + schools as v1 user) is bigger than v1's scope.
- **Mitigation**: realistic scope ceiling (the v1.0 list above is the hard line); honest monthly retros; willingness to delay launch over shipping broken trust; explicit acknowledgement that schools-as-v1 is more work than parents-only

---

## 16. Open questions where your input matters

These are not yet decided. Your input shapes the answer.

1. **Brand identity direction.** Visual feel of the wordmark, signature colour, icon-mark concept, tone of voice. Co-creation, two-week sprint.
2. **Closed-beta school selection.** Do you know a specific SA private school where you or someone you know could be the on-the-ground ambassador AND administrator? This is now load-bearing (v2 thesis).
3. **The upsell moment — UX when the free 30 days run out.** A user whose signup trial has just closed goes to send a photo. We have to ask for money at exactly that moment, and the screen they see is the most load-bearing pre-conversion surface in the product — copy, framing, single-CTA-vs-two, "buy your own R99 Photographer licence" vs "accept the seat your school is offering you" vs "R49 is enough if you only want to receive." The constraint that makes it winnable: their camera has not stopped. It still opens, still recognises their own children, still blurs the strangers — only sending is blocked. So the screen is asking someone to keep something they can still see working, not to unlock something they have lost. Worth getting right before launch.
4. **Per-Click per-purpose consent**. Should v1.0 ship with multiple consent purposes (internal-only, internal-and-newsletter, internal-and-public-socials) or just one toggle? Schools probably want the granularity; deferring to v1.1 saves scope; depends on the closed-beta school's appetite.
5. **Founder-blog cadence and voice.** Carl's voice or shared voice? Monthly? Bi-weekly? Long-form or short? Should we publish a separate "school workflow" blog stream?
6. **Trademark name confirmation.** myClick is the working brand. Crew is dropped as a backup. Need a new backup name candidate if the SA common-law check on `myclick.co.za` flags issues.
7. **App Store screenshots and copy strategy.** Visual storytelling for the App Store listing is one of the highest-leverage marketing moves available. Two stories to tell now (parent + school) — likely two App Store-listing variants.
8. **Mommy-blogger / influencer / press list.** Do you have existing relationships in the SA parenting media ecosystem we should leverage?
9. **B2B school administrator relationships.** Now v1.0, not v2.0. Do you have any school administrators in your network we should start talking to now?
10. **Tagline final selection.** *"Every click, only your people."* / *"For ours, not strangers."* / *"Your school, your families, your photos."* / something better?
11. **The "no Click yet" empty state copy.** What does the home screen say to a solo-family user with no Clicks formed?
12. **Communication style on the founder blog when something goes wrong.** A real bug, a real legal challenge, a real piece of negative press — what's our voice? Tested ahead of time, not improvised.

---

## 17. Proposed next steps

If you say yes (or "yes-but-let's-talk"), here's the sequence:

### Week 1

- Cofounder structure conversation (sleep-on-it after reading this; meet to discuss specifics, including any pushback on equity / vesting / terms)
- Sign Mutual NDA (template-based)

### Week 2

- Sign cofounder agreement (Clerky template, both review)
- Trademark + domain clearance kicks off (Carl handles, Cat informed) — paid attorney engagement, given the SA common-law risk on `myclick.co.za` and the live unrelated `myclick.ai` / `myclick.app` businesses to clear coexistence with
- Open the private GitHub repo (already created at https://github.com/carlheinmostert/myClick; flipped to private 2026-05-27 because this brief is the first document inside it and contains Cat's offer terms; planned flip back to public ~month 6 once content is in place)

### Weeks 3-4 — Brand identity sprint

- Wordmark, icon mark, signature colour, voice guide
- Marketing site v0 (one-page splash with both parent and school stories)
- App Store screenshot concepts

### Month 2 onwards

- Carl: engineering begins in earnest (account model + Click primitive + camera pipeline + Secure Enclave + Mode A)
- Cat: founder blog post #1 ("Why we're building myClick"), mommy-blogger relationship-building, **closed-beta school administrator outreach** (newly elevated; not waiting for month 9)
- Both: weekly 30-min cofounder sync; monthly retro

### Month 4-6

- Privacy policy / DPA / ToS drafting (lawyer-engaged), including a separate school-DPA template
- DPIA commissioned (with the school workflow explicitly in scope)
- Open-source protocol spec drafted (Carl-led)
- Mode B implementation + batch UI

### Month 9-11

- Engineering complete on v1.0
- **Closed-beta school confirmed and pre-onboarded**
- Launch press relationships warmed
- Parent + school onboarding flows tested against the closed-beta cohort's specifics

### Month 12-15

- Beta phases run
- App Store launch

---

## Closing

This is a product Carl thinks the world needs, and he wants to build it with Cat specifically because of the rare combination she brings: parent, marketer, technically literate, in the right cultural community, with the right kind of personal trust — and now, with v2 of this brief, the right network for school relationships that are load-bearing for our go-to-market.

The plan is honest about the constraints — zero budget, 50/50 attention from Carl, real legal complexity, a 12-14 month build that now includes a Mode B / institutional-workflow chapter. It is also clear-eyed about what is strong: a genuine product opportunity nobody else is shipping, an open-source-first trust posture that scales without paid audits, a clean privacy story in two postures (both honest, both positive), a school workflow replacement that schools genuinely want, and a viral mechanic with real social pressure baked in.

The v2 revision strengthened the thesis significantly. The school use case isn't a future segment to bolt on — it's the keystone GTM hook, and it fits into the same product primitive (Click) that powers the parent use case. That insight came from Cat. The brief is better for it.

Cat — take a week. Read this. Mark it up. Push back on what's wrong. Tell us what's missing. Then meet to discuss whether to do this together.

— Carl
