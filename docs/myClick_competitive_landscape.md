# myClick — Competitive Landscape and Premise Validation

Research date: 2026-05-28. Author: Carl (with research assistance). Status: first-pass, for inclusion in the founding brief and for Cat's review.

This document answers two questions the founding brief had not yet stress-tested: **do competitors exist?** and **is the problem real?** The short version is that the problem is well-documented and the market is real and funded, but the white space is narrower than the brief assumes — there is already a shipping near-twin on each of myClick's two surfaces. This is a winnable position, but it changes the pitch from "nobody does this" to "everybody does it wrong."

---

## Table of Contents

1. [Verdict at a glance](#1-verdict-at-a-glance)
2. [Feature-to-product mapping matrix](#2-feature-to-product-mapping-matrix)
3. [The parent surface — Mode A competitors](#3-the-parent-surface--mode-a-competitors)
4. [The school surface — Mode B competitors](#4-the-school-surface--mode-b-competitors)
5. [The blur-all field — adjacent, not competing](#5-the-blur-all-field--adjacent-not-competing)
6. [Is the problem real? Demand evidence](#6-is-the-problem-real-demand-evidence)
7. [The regulatory burden by jurisdiction](#7-the-regulatory-burden-by-jurisdiction)
8. [The market — funded, growing, mostly enterprise](#8-the-market--funded-growing-mostly-enterprise)
9. [Where myClick's genuine white space is](#9-where-myclicks-genuine-white-space-is)
10. [What this changes in the founding brief](#10-what-this-changes-in-the-founding-brief)
11. [Caveats and honest gaps](#11-caveats-and-honest-gaps)
12. [Sources](#12-sources)

---

## 1. Verdict at a glance

| Question | Answer |
|---|---|
| Is the problem real? | **Yes** — strongly evidenced on regulation and schools, mainstream on the sharing-consent side, softer (inferred, not polled) on the "stranger photographing my kid in public" angle. |
| Is there a market? | **Yes** — real, funded, fast-growing adjacent market (face anonymisation cited at roughly 30% CAGR). But proven willingness-to-pay is mostly enterprise compliance, not consumers or schools buying a capture app. |
| Do competitors exist? | **Yes, including near-twins.** Unblur on the parent surface; pixevety, GeoSnapShot and SafeBlur on the school surface. |
| Is myClick still differentiated? | **Partially** — on architecture and trust (the unified Click, E2EE, group keys, open-source, both modes in one product), not on being first to the idea. |

The single most important correction this research forces: the founding brief's claim (in the Risks section) that "the institutional Click + Mode B workflow is the differentiated thing nobody else is shipping" is **no longer accurate**. Consent-roster-driven obscuring of non-consented children in school galleries is a shipping product category with at least one 13-year incumbent.

---

## 2. Feature-to-product mapping matrix

How myClick's planned capabilities map against the closest existing products. Legend: **Yes** = shipping/claimed; **No** = not offered; **Partial** = partial or manual; **?** = could not confirm from public materials.

| Capability | myClick (planned) | Unblur | pixevety | GeoSnapShot | SafeBlur | Anonymous Camera | Enterprise redactors (brighter AI / Pimloc / Celantur) |
|---|---|---|---|---|---|---|---|
| Parent in-app capture camera (Mode A) | Yes | **Yes** | No | No | No | Yes | No |
| Batch import processing (Mode B) | Yes | Partial (legacy import) | Yes | Yes | Yes | No | Yes |
| Consent-roster obscuring (keep known, blur the rest) | Yes | **Yes** | **Yes** | **Yes** | **Yes** | No | No |
| Blur-all-faces baseline | Yes (planned Normal Mode; not shipped) | n/a | n/a | n/a | n/a | Yes | Yes |
| On-device only, no cloud | Yes | **Yes** | No (cloud) | No (AWS) | ? | Yes | Mostly cloud/on-prem |
| E2EE biometric escrow / Secure Enclave | Yes | Partial (iOS-encrypted, local) | No | No | ? | No | No |
| Multi-member shared circle (the Click) | Yes | No (single user) | Partial (school-scoped) | Partial (SIS-linked) | Partial | No | No |
| Premises / geofence scoping | Yes | No | No | No | No | No | No |
| Group-key rotation + revocation | Yes | No | No | No | No | No | No |
| Schools vertical | Yes | No | **Yes** | **Yes** | **Yes** | No | No (CCTV/auto/police) |
| Parents / consumer vertical | Yes | **Yes** | No | No | No | Yes | No |
| Open-source / auditable | Yes | No | No | No | No | Partial (app was open-sourced) | No |
| Video support | Yes | **Yes** | Partial | Partial | Yes (claimed) | Yes | Yes |
| Pricing model | Subscription + licences | One-time purchase | Enterprise/custom | Enterprise/custom | Unknown | Free + small IAP | Enterprise SaaS |

Reading the matrix: **no single competitor has myClick's full stack**, and the bottom block (premises scoping, group-key rotation, E2EE escrow, open-source, both verticals in one product) is empty for everyone else. But the top block — the headline capabilities a parent or a school actually shops for — is substantially covered by Unblur (parents) and pixevety/GeoSnapShot/SafeBlur (schools). The differentiation is real but it lives in the architecture, not the elevator pitch.

---

## 3. The parent surface — Mode A competitors

**Unblur ("Film your family. Keep them private.")** is an architectural twin of myClick's Mode A. It is an iOS camera app that runs entirely on-device using Apple's Vision framework, with no server, no account, no cloud sync and no analytics. You enrol yourself with a single selfie; every other face in frame is blurred automatically, including your own children unless you enrol them too. You can enrol a partner or a consenting older child to stay sharp. It handles both live capture and legacy-photo import, and sells as a one-time purchase rather than a subscription.

This is myClick's recognition-set primitive, on-device privacy story and two-mode structure — already live, built by someone else. What Unblur lacks is everything that makes myClick a platform rather than a feature: no multi-member shared circle, no premises or geofencing, no per-Click group keys, no E2EE embedding escrow, and no schools side. It is single-user. But the flagship parent pitch is taken.

Other parent-adjacent apps (Blur Your Bub, Auto Blur Faces, BlurQ, Watermarkly) are manual per-face blur editors, not automatic recognition-roster cameras.

---

## 4. The school surface — Mode B competitors

This is the bigger surprise, because the brief treats schools as defensible v1.0 white space.

- **pixevety** has operated since 2012 as a consent-driven media-management platform for schools. Its Automated Face Recognition Technology identifies each child in an uploaded gallery and automatically applies that child's stored consent setting across every photo, flagging or excluding images of children whose parents declined publication. That is precisely myClick's Mode B thesis — "enforce per-child consent across the gallery automatically" — shipping for over a decade, with a real customer base and a listing in the Biometrics Institute supplier directory. Face libraries are per-school, encrypted, and not shared across galleries.
- **GeoSnapShot**, integrated with the Schoolbox LMS, uses (patented) facial recognition to redact every image of a non-consented student, pulling consent status directly from the school's Student Information System. It is already sold into schools in Australia and Canada (via Edge Imaging). It is built on AWS Rekognition — the stack myClick's architecture principles explicitly rule out.
- **SafeBlur** markets "GDPR-Compliant School Photo Consent Management," automatically blurring student faces based on parental consent. It is EU/GDPR-framed and newer; its on-device-versus-cloud posture could not be confirmed from public materials.

So the founding brief's framing — schools manually cross-referencing spreadsheets and Photoshopping children out — describes the *un-automated baseline*. Automated consent-roster redaction for schools already exists as a product category, with an established incumbent (pixevety) and an LMS-integrated challenger (GeoSnapShot).

Adjacent-but-different school tools: Vidigami (record-linked privacy preferences, not face-recognition blur) and Fotoware (consent tracking/governance, not obscuring).

---

## 5. The blur-all field — adjacent, not competing

A large field of tools detects and blurs *all* faces, sometimes with manual unselect, but none does roster-driven "keep my people, blur the rest":

- **Consumer:** Anonymous Camera (on-device, real-time, blurs everyone), ObscuraCam (open-source, Android), Signal's blur tool, Auto Blur Faces.
- **Enterprise:** brighter AI (acquired by Canon's Milestone Systems in 2025), Pimloc / Secure Redact (around USD 20M raised), Celantur, Gallio, Veritone, BlurMe. These serve CCTV, automotive/AV dataset compliance, and police body-worn camera redaction — regulation-driven enterprise buyers, not parents or schools.

These validate that face redaction is a real, paid-for capability, but they are not competing for myClick's users.

---

## 6. Is the problem real? Demand evidence

**Sharenting and the consent norm — strongly evidenced.** Around 75% of parents share photos of their children online; only about 20-23% ask permission before posting *someone else's* child (McAfee "Age of Consent" survey). "Conscious sharenting" — parents deliberately blurring or cropping children's faces before posting — is a named, documented practice, which is direct demand for exactly the behaviour myClick automates. The University of Michigan Mott poll and others confirm parents both overshare and recognise the problem.

**The "stranger photographing my kid in public" concern — real but less precisely quantified.** This rests on recurring viral confrontation incidents, school bans on filming nativity plays and sports days, and the UK ICO repeatedly having to debunk the myth that data-protection law forbids parents photographing their own kids at school events. It is clearly a live public anxiety, but I did not find a rigorous poll quantifying "what percentage of parents are bothered by their child appearing in a stranger's photo." If the brief leans on that specific magnitude, it should be framed as inferred from adjacent evidence, not as a measured figure.

---

## 7. The regulatory burden by jurisdiction

The compliance burden is real, consistent and rising across all six launch markets, though its legal shape varies.

- **South Africa (POPIA)** — the strictest. Section 34 is a statutory *prohibition* on processing a child's personal information, lifted only by a competent person's (guardian's) consent under section 35, backed by fines up to R10 million. This is the primary launch market and the law is on the strong end.
- **EU / UK (GDPR)** — a child's image is personal data. The UK ICO publicly reprimanded two schools in 2023 for sharing class photos of adopted children against consent. Spain fined a school 10,000 euro for a poster featuring a child with a disability without a valid basis; Italy fined a kindergarten 10,000 euro for posting children's photos beyond the consent given.
- **Australia (Privacy Act / APPs + state schemes)** — consent as a general rule; NSW and Victoria publish consent-form templates and require advance notice plus an opt-out for recorded events.
- **New Zealand (Privacy Act 2020)** — softer; no explicit statutory consent requirement, but the Office of the Privacy Commissioner says consent is best practice and gives a concrete rule: do not post a group photo unless every parent has consented.
- **Canada (PIPEDA + provincial law)** — PIPEDA largely does not cover publicly funded schools (they fall under provincial public-sector law); some private schools doing commercial activity are in scope. Ontario's IPC requires notice and, for media/researchers, consent.

The crux for myClick's pitch: the moment one usable photo contains one non-consented child, the school's lawful options collapse to (a) don't publish, (b) re-shoot, or (c) obscure that child's face — and obscuring is explicitly endorsed as the compliance route. The operational pain is documented in its constituent parts (opt-out lists shared with photographers; identifying non-consented children with badges, lanyards or stickers; blurring faces for public versions; multiple sources calling group-photo permission management a "significant practical challenge").

**Honest caveat on the "spreadsheet plus Photoshop" framing:** every component is documented, but no single authoritative source describes the exact composite practice "manually cross-referencing consent spreadsheets and obscuring children in Photoshop." That phrasing is our own synthesis of a genuinely-documented burden, and should be presented as such rather than as a quoted external finding.

---

## 8. The market — funded, growing, mostly enterprise

- Face-anonymisation software is the fastest-growing slice in the syndicated market reports, cited at roughly 30% CAGR (treat third-tier market-research figures as directional, not audited).
- Enterprise buyers genuinely pay: multi-year police body-cam redaction contracts (driven by laws like California AB-748), automotive/AV GDPR pipelines, and a strategic acquisition of brighter AI by Canon's Milestone Systems in 2025.
- The school-photography market is large and consolidated (US K-12 roughly USD 1.2B; Shutterfly acquired Lifetouch for USD 825M in 2018), but no incumbent privacy-redaction product targets it — pixevety and GeoSnapShot sit alongside, not inside, the photo-day vendors.
- On-device feasibility is settled: Apple Photos runs face recognition entirely on-device (face embeddings in under 4ms on the Neural Engine), and MobileFaceNet is purpose-built for mobile. myClick's technical risk is in crypto/key-management and obscure-or-keep decision *quality*, not in whether on-device recognition works.

---

## 9. Where myClick's genuine white space is

Not "roster-based child obscuring" as a concept — that exists. The unclaimed combination is:

- The **unified Click primitive** spanning family, class and school in one model.
- **Premises-scoped recognition** derived from photographer identity rather than chosen at shutter time.
- **Signal-style per-Click group keys** with forward-immediate revocation.
- **E2EE Secure-Enclave embedding escrow** — embeddings only, never raw images, no persistent biometric for unconsented faces.
- **Both capture modes** (in-app camera and import) in **one open-source, auditable** product, spanning **both verticals** (parents and schools).

No single competitor has that stack. But it is an architecture-and-trust differentiator, not a first-to-the-idea one — and that is a harder sell, because the buyer has to care about the architecture, not just the outcome.

---

## 10. What this changes in the founding brief

1. **Add pixevety and Unblur (and GeoSnapShot, SafeBlur) by name.** A cofounder reading the brief should see the two closest competitors on each surface, and our honest answer to "why us over pixevety / over Unblur."
2. **Correct the Risks section.** The mitigation claim that "the institutional Click + Mode B workflow is the differentiated thing nobody else is shipping" is falsified and should be rewritten to "the differentiated thing is the on-device, E2EE, open-source architecture and the unified Click — the workflow itself has incumbents."
3. **Reframe the closed-beta school pitch.** We are displacing pixevety / GeoSnapShot (or their absence), not just a spreadsheet. The school question becomes "why switch from / why not buy pixevety," which is a sharper conversation about cost, on-device privacy, and not shipping children's faces to a cloud.
4. **Soften the unquantified consumer claim.** Frame "strangers photographing my kid" as inferred from adjacent evidence, not measured.

---

## 11. Caveats and honest gaps

- Market-size figures come from third-tier syndicated reports; treat as directional.
- SafeBlur's on-device-versus-cloud posture and exact matching mechanism are unconfirmed (its site is bot-gated).
- Unblur appeared to be at or near launch with a waitlist signal at the time of the original sweep; its production status should be re-checked before the brief is finalised.
- No rigorous poll was found for the specific "parent bothered by child in a stranger's public photo" magnitude.
- The "spreadsheet plus Photoshop" composite workflow is our synthesis, not a citable quote.

---

## 12. Sources

Parent surface:
- Unblur — https://www.tryunblur.com/
- Blur Your Bub — https://apps.apple.com/us/app/blur-your-bub-face-blur-app/id6751577813
- Anonymous Camera — https://apps.apple.com/us/app/anonymous-camera/id1504102584

School surface:
- pixevety (for schools) — https://pixevety.com/for-schools/
- pixevety AFRT FAQ — https://pixevety.com/dipi_faq/what-is-face-recognition-technology-and-how-is-it-used-by-pixevety/
- GeoSnapShot + Schoolbox — https://schoolbox.education/blog/managing-your-schools-photos-securely-with-geosnapshot-schoolbox/
- GeoSnapShot redaction guide — http://help.geosnapshot.com/en/articles/9357904-understanding-photo-redaction-with-geosnapshot-a-guide-for-parents
- SafeBlur — https://safeblur.app/

Enterprise / adjacent:
- brighter AI acquisition (Milestone) — https://www.milestonesys.com/company/news/press-releases/milestone-acquires-brighter-AI/
- Pimloc funding — https://www.biometricupdate.com/202507/pimloc-raises-5m-to-fuel-global-expansion-of-video-privacy-redaction-tool
- Celantur — https://www.celantur.com/

Demand and norms:
- McAfee "Age of Consent" survey — https://www.mcafee.com/blogs/family-safety/age-of-consent-survey-insights/
- Sharenting review (PMC) — https://pmc.ncbi.nlm.nih.gov/articles/PMC11290302/

Regulation:
- POPIA s.34 — https://popia.co.za/section-34-prohibition-on-processing-personal-information-of-children/
- POPIA s.35 — https://popia.co.za/section-35-general-authorisation-concerning-personal-information-of-children/
- ICO advice for schools — https://ico.org.uk/for-organisations/advice-for-small-organisations/news-blogs-and-events/blogs/taking-photographs-data-protection-advice-for-schools/
- ICO school reprimands (2023) — https://www.hilldickinson.com/insights/articles/schools-issued-formal-reprimand-ico
- EU children's photos under GDPR (Spain/Italy fines) — https://ceelegalmatters.com/by-practice/31393-publication-of-children-s-photographs-under-the-gdpr-balancing-parental-consent-and-the-fundamental-rights-of-the-child
- NZ OPC photography guidance — https://www.privacy.org.nz/resources-and-learning/a-z-topics/children-and-young-people-photography-and-filming-guidance/
- Ontario IPC schools guide — https://www.ipc.on.ca/sites/default/files/legacy/2019/01/guide-to-privacy-access-in-ont-schools.pdf

Market and feasibility:
- Face anonymisation market — https://growthmarketreports.com/report/face-anonymization-software-market
- Lifetouch / Shutterfly acquisition — https://shutterflyinc.com/shutterfly-inc-announces-definitive-agreement-to-acquire-privately-held-lifetouch/
- Apple on-device face recognition — https://machinelearning.apple.com/research/recognizing-people-photos
- MobileFaceNet — https://arxiv.org/pdf/1804.07573
