# myClick — Founding Brief

*Prepared for Kat · By Carl Heinrich Mosterts · v1, 2026-05-27*

> A working document. Most decisions captured here were arrived at over a single intensive design session. Many are convictions; some are explicitly proposals open to your shaping. Sections flagged "(proposed)" or "(open)" invite your input rather than presenting fait accompli. Treat this as the start of a conversation, not a contract.

## Table of Contents

1. [What myClick is](#1-what-myclick-is)
2. [The problem we're solving](#2-the-problem-were-solving)
3. [How the product works](#3-how-the-product-works)
4. [The Click — the social feature](#4-the-click--the-social-feature)
5. [Privacy and trust posture](#5-privacy-and-trust-posture)
6. [Legal and jurisdictional approach](#6-legal-and-jurisdictional-approach)
7. [Brand and name](#7-brand-and-name)
8. [What ships in v1.0](#8-what-ships-in-v10)
9. [Roadmap beyond v1.0](#9-roadmap-beyond-v10)
10. [Launch strategy](#10-launch-strategy)
11. [Team and roles](#11-team-and-roles)
12. [Equity and structure (proposed)](#12-equity-and-structure-proposed)
13. [Money, timeline, and runway](#13-money-timeline-and-runway)
14. [Risks and what could kill this](#14-risks-and-what-could-kill-this)
15. [Open questions where your input matters](#15-open-questions-where-your-input-matters)
16. [Proposed next steps](#16-proposed-next-steps)

---

## 1. What myClick is

myClick is a native iOS camera app for parents who want to take photos in public without filming other people's children.

It uses on-device face recognition to keep your family's faces visible in your photos while gently obscuring every other face — with a blur or a configurable icon. Parents can also form private circles called **Clicks** (e.g. *"Greenfield Primary Class 3B"*) where a small group of trusted parents have consented to recognise each other's children at specific places like the school or sports field.

The captured photos never leave the device unobscured. The underlying biometric data is end-to-end encrypted so the company holding the servers cannot read it. The product is positioned as the *contextual* camera parents reach for when their children are out in the world — not as a replacement for Apple Camera in everyday solo photography.

**Brand name**: **myClick** (the app), with **a Click** (lowercase pool noun) for each sharing circle. The double meaning is deliberate: a "click" is both the camera shutter and a tight social group. *"Every click, only your people."*

---

## 2. The problem we're solving

Every parent today faces the same friction:

- They want to take photos of their kids at school events, sports days, birthday parties, playgrounds
- Other parents' children appear in every public-place photo, identifiable and often named in WhatsApp / Instagram captions
- POPIA, GDPR-K (children's GDPR) and similar regimes treat minors' images and biometrics as protected data, with steep fines
- Schools are tightening "no photography" rules at events because of bystander-privacy concerns
- Apple Camera + iCloud Photos sync makes it impossible to retroactively remove a stranger's child from a photo you've already taken (iCloud sync happens within seconds of capture)
- Most "blur faces" apps are forensic / post-hoc — they require manual blur after the fact, which never gets done

Nobody is shipping a **camera-first** solution where the bystander obscuring happens at the moment of capture and the unobscured frame literally never exists in storage.

The opportunity is parents who take a lot of photos of their kids and feel guilty about catching strangers' kids in frame — a substantial slice of iPhone-using parents, especially in private-school environments where parental awareness of children's-data rights runs high.

The competitive landscape is empty in the camera-first slice. Existing apps like ObscuraCam (Guardian Project) and AnonyShield are post-capture utilities aimed at journalists and activists. None target parents. None form social-graphs. None monetise.

---

## 3. How the product works

The end-to-end user flow:

**First-launch onboarding**
1. Create a family (one family = one paying account)
2. Set up Face ID app-lock
3. Enrol yourself: a 15-second camera-guided rotational sweep produces a face embedding. The raw video is never written to disk; only the encrypted embedding survives. Adults self-enrol mandatorily, so they're visible in family photos taken by other family members.
4. Enrol each child the same way. Children appear in the family list with names and birth dates. Co-parents and caregivers (grandma, nanny) can be invited by link in v1.

**Taking a photo or video**
1. Open the camera. The viewfinder shows a live preview at 15-20fps where unrecognised faces are already obscured in real time.
2. Before pressing the shutter, the parent sees exactly what the photo will look like.
3. Shutter capture: high-quality frame is taken into memory (never to disk), processed in-memory, and the *obscured* output is written to Apple Photos. The original frame is zeroed from memory immediately after.
4. **Post-shutter review**: a brief screen appears showing the result with detection overlays. If a family member was accidentally blurred (poor light, profile shot, hat occluding face), the parent taps to unblur. Then it commits to Photos.

**For video**
- 60-second maximum clip, 1080p30
- Live Photos supported
- Stream-processed frame-by-frame (no full-clip-in-memory pressure)
- Lands in Photos immediately with a "myClick applied" badge
- Frame-by-frame scrub view in the app for review and re-process if needed
- Audio captured normally with a clear disclosure banner ("Audio: ON · mind surroundings") — voice anonymization is an unsolved AI problem and we don't pretend to solve it in v1

**Obscuring style**
- Configurable per-family: blur or icon (the "icon" mode places a fun configurable mark over the face — emoji-style or simple shapes)
- Per-person styles (Sam = star, Lily = heart) deferred to v1.1
- Face-only obscuring, not whole-body — strongest privacy claim would be whole-body but it looks censored / aggressive; face-only matches Snapchat-anonymity-filter aesthetics

**The "Normal Mode" override**
- Per-capture toggle in the viewfinder
- Lets the parent disable Safe Mode for solo photos that don't need it (e.g. a still life of a birthday cake)
- The default is always-on; the override is the exception

---

## 4. The Click — the social feature

This is the viral mechanic and the paywall trigger.

**What a Click is**
A Click is a private circle of trusted parents bound to one or more registered **premises** (a polygon the parent draws on a map — e.g. the school grounds, a sports field, a community pool). Members of a Click consent to recognise each other's children **only inside the attached premises**.

Example: Mom enrols Sam. She creates a Click named *"Greenfield 3B"* and attaches the Greenfield school grounds polygon. She shares the invite link in the school WhatsApp group. Other parents tap, install the app, join the Click, and explicitly opt-in each of their own children. From then on, members can take photos at Greenfield where each other's pool-consented children appear clearly — and outside Greenfield, those same children blur again.

**Mechanics**

- Open invite link (mirrors WhatsApp-group culture)
- Admin-approval toggle per Click (off by default; on for cautious creators)
- Per-child per-Click sharing toggles (Sam might be shared into the Greenfield Click but not the yoga-group Click)
- Multiple Clicks per premises allowed (Class 3A + Class 3B + whole-school + sports-day all coexist at Greenfield)
- Unrestricted-scope Clicks (anywhere, ever) allowed for close-knit groups, with a stark warning at creation

**Revocation**
- **Forward-immediate**: any consent withdrawal rotates the group key and propagates within seconds. Future photos by all members will blur the removed child.
- **Forward-only**: photos already taken by other members and saved to *their* Apple Photos cannot be retroactively obscured. We can't reach into someone else's camera roll. This is stated plainly in product copy — *"Revocation applies to future photos."*
- 30-day soft-delete on account close, hard delete after.
- Right-of-access JSON export available on request.

**The paywall trigger**
- Solo family Safe Mode is **free forever** (full feature, no restrictions on family photos)
- Pro subscription is required to **create or join** a Click
- 30-day no-card free trial activates at first paywall touch
- Pricing: R69/mo or R699/yr (SA); $4.99/mo or $44.99/yr (international)
- Apple Family Sharing supported (dad gets Pro free if mom subscribes)
- Every member of a Click must be on Pro (no free-riders subsidized by a paying creator)

The paywall sits at the moment of *peak demonstrated value* — after weeks of free solo use, with 22 school parents inviting you to join the class Click. That conversion moment is the strongest possible.

---

## 5. Privacy and trust posture

The product's entire reason to exist is privacy. Wrong execution here = brand suicide.

**On-device first**
- All face matching happens on the iPhone, using the Neural Engine
- Raw images of children's faces NEVER exist on the server
- Captured photos never leave the device unobscured

**E2EE cloud sync (for biometric embeddings)**
- Family face embeddings (2048-byte vectors per person) are encrypted client-side with Secure Enclave-generated keys
- Servers hold opaque ciphertext only — the company has no way to decrypt
- iCloud Keychain handles key escrow for lost-phone recovery
- Per-Click group keys (Signal-style ratchet) rotate on every membership change

**Embedding only, never raw**
- After the 15-second enrolment sweep, the captured frames are processed in-memory to produce the embedding, then zeroed
- We never store the user's actual enrolment photos
- This matters legally and morally — face embeddings are biometric data, but they're not reversible to a photo

**Zero-budget trust stack** *(because we cannot afford a paid third-party audit at launch)*
1. **Open-source the iOS app** entirely on GitHub (Apache 2.0 or MPL 2.0)
2. **Open-source the server's E2EE module** — the part that handles ciphertext routing
3. **Publish the cryptographic protocol spec publicly** (Signal-style document, ~30-50 pages)
4. **Public security email + responsible-disclosure policy** (`security@myclick.app` + `SECURITY.md`)
5. **Radically minimalist data collection, publicly enumerated** — the "what we store" page is the marketing asset because the list is so short
6. **Personal founder transparency** — Carl writes monthly dev-log posts in his own name; does AMAs on Privacy Guides / r/privacy
7. **Plain-English privacy policy + DPA** — readable in 10 minutes
8. **Public commitment to a paid third-party audit when revenue reaches R500k MRR**
9. **SA privacy advocate engagement** — outreach to Right2Know, the Information Regulator (for positive engagement), WITS Centre for Applied Legal Studies
10. **Beta-cohort testimonials by name** — real SA parents on the homepage

Signal built its reputation through open-source + protocol publication + founder authority long before any paid audit. The same playbook applies here.

---

## 6. Legal and jurisdictional approach

Children's biometrics are the most-protected personal data category in every major privacy regime. The wrong moves here = the product is illegal in specific countries, or worse, exposed to class-action liability.

**Launch jurisdictions: SA + EU + UK + AU + NZ + CA. The US is explicitly skipped at launch.**

Reasoning:
- BIPA (Illinois) class-action exposure is existential for a minor-biometric product. Clearview AI settled $9M, Meta $650M for less-egregious handling than what myClick does. One Illinois user × hostile lawyer × class action = company death.
- COPPA (US under-13) requires specific FTC-approved verifiable parental consent methods and ongoing reporting overhead.
- We expand to the US after 12-18 months of operating experience + US-specific legal counsel (~$30-50k retainer).

**Consent tiers**
- Solo-family enrolment: email confirmation + checkbox + 5-second read-back screen (audit-loggable consent moment)
- Pro / Click joiner: credit card on file via subscription + email + checkbox — the CC adds identity verification, hitting the COPPA-gold-standard if/when we expand to the US

**Age of self-determination handover**: 16 universally (GDPR-K default in most EU member states). When an enrolled child turns 16, the system offers them a handover flow — they create their own account, biometric transfers, parent loses admin rights but retains "family member" status. v1.0 ships with the data model supporting this; the flow itself ships when the first enrolled child approaches 16.

**Co-parent claim flow (the messy custody case)**
- Mom enrols Sam. Mom and Dad have shared custody. Dad finds out and objects.
- Any adult who can demonstrate legal guardianship of a child (via sworn statement + ID + child's name) can trigger a "biometric pause" on that child.
- Pause = globally obscured + new captures rejected, until both parents resolve or 30 days elapse (then deletion).
- v1.0 handles this via manual email-to-support route. Self-service portal in v2.

**Operational legal hygiene** (table stakes, not decisions):
- SA Information Regulator registration as Responsible Party
- DPIA (Data Protection Impact Assessment) before launch (~R50-90k via privacy consultancy)
- Outsourced DPO (~R60-90k/year via privacy firm)
- Privacy lawyer review of policy/terms/DPA (~R15-30k one-off)
- Trademark registration in launch jurisdictions (~R30-60k one-off)

---

## 7. Brand and name

**App name**: **myClick** (stylised lowercase "my" + capital "C", or "MyClick" in formal/legal text).

**Pool noun**: **a Click** (capital C).

**Why "Click"**
- Double meaning: a "click" is both the camera shutter sound AND a tight social group ("our click")
- Encodes the entire product thesis in one word
- Pool naming works elegantly: *"my Greenfield 3B Click"* / *"add Sam to your Click"* / *"join the Click"*
- Verb form works: *"click someone into your circle"*

**Why the "my" prefix**
- "Click" alone is unownably common — trademark crowded, domain unavailable
- "myClick" is dramatically more registrable + opens domain options (myclick.app, myclick.camera)
- Grammatical possessive maps to the family-as-principal data model
- Lowercase "my" + capital "C" lets Click carry the visual weight

**Backup name**: **Crew** — if myClick can't clear trademark in launch jurisdictions

**Visual identity direction** (open — collaborative work between Carl and Kat)
- Wordmark + icon mark (single iconic glyph that works as the home-screen icon)
- Direction sketch: the "C" of Click stylised as a camera shutter aperture
- Single signature accent colour (not coral — that's homefit's). To be decided together.
- Word + icon mark needed for App Store

**Taglines (open — to refine together)**
- *"Every click, only your people."*
- *"For ours, not strangers."*
- *"Take the photo. Skip the strangers."*

**Trademark + domain clearance** to be done in parallel with engineering, starting Day 1.

---

## 8. What ships in v1.0

The minimum-viable product, fully scoped:

### Camera and pipeline
- Live preview overlay at 15-20fps showing obscuring in real time
- Photo shutter: in-memory capture + in-memory process + write obscured-only to Apple Photos
- Video capture ≤60s, 1080p30, stream-processed frame-by-frame
- Live Photos with same pipeline + audio policy
- Post-shutter review screen for photos (tap-to-unblur)
- Video lands in Photos immediately with "myClick applied" badge → scrub-review in app
- Audio captured + viewfinder disclosure banner
- EXIF tag on output ("myClick · pool: greenfield-3b · v1.0")
- "Normal mode" override toggle per-capture
- Lens switching (ultra-wide, wide, tele where available)
- Tap-to-focus, basic exposure

### Family management
- Create family on first launch
- Owner / Co-parent / Caregiver roles
- Invite second/third/Nth adult via link
- Add Person to family (child or adult)
- Person data: name, birth date (drives age-16 trigger), photo, role
- Enrol biometric (camera-only, 5-7 frame guided sweep)
- Re-enrol any time
- Adult self-enrolment mandatory before first capture
- Edit Person details
- Soft-delete Person

### Premises
- Draw polygon on map
- Name + label premises
- Edit / delete polygon
- Multiple premises per family

### Clicks (the social feature)
- Create a Click
- Attach 1+ premises (or unrestricted-scope with stark warning)
- Generate open invite link, share via iOS share sheet
- Admin-approval toggle per Click
- Accept invite via deep link
- Per-child per-Click sharing toggles
- View Click membership
- Leave / boot / rename / delete

### Security and E2EE
- Secure Enclave family key on first launch
- iCloud Keychain escrow for recovery
- Per-Click group keys with Signal-style ratchet rotation
- Embedding encryption + opaque ciphertext upload
- Audit log of consent events + Click membership changes + revocations
- App-lock with Face ID / Touch ID / Passcode

### Subscription
- StoreKit 2 integration
- Solo-family free forever
- Pro paywall at "Create / Join Click"
- 30-day no-card free trial
- Pricing as documented above
- Apple Family Sharing
- Restore purchases

### Notifications
- Click invite received
- Click membership changes
- Re-enrolment reminders (age-banded cadence)
- Co-parent claim filed
- Trial expiring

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
- "What we store" public page
- Founder blog with ≥3 launch-day posts
- Public commitment to paid audit at R500k MRR

### Onboarding (first 5 minutes)
- Welcome screen with one-sentence pitch
- 3-screen "how myClick works" explainer
- Camera + Photos write + Location permissions
- Create family flow
- First adult self-enrolment (mandatory)
- First child enrolment OR "skip — add later"
- "Take your first photo" CTA

### Settings screen
- Family management
- Premises management
- Clicks (the user's list)
- Subscription status
- Notifications preferences
- App-lock toggle
- Privacy / Data export / Account close
- About / Help / Contact
- Build version + open-source attribution

### Other locked v1.0 details
- **Platform**: native Swift / SwiftUI iOS only. Android Kotlin in v2.0.
- **Minimum device**: iPhone 12 / iOS 17+ (performance budget for realtime obscuring is tight; older devices get "app not compatible")
- **Languages**: English only at launch (Afrikaans, French, German, Dutch, Spanish in v1.2+)
- **Crash reporting**: Apple-native via App Store Connect only (no third-party SDKs)
- **Customer support**: founder-handled for first 6 months, 24-hour SLA promise; outsource to VA at ~50 tickets/week

---

## 9. Roadmap beyond v1.0

### v1.1 – v1.5 (3 months post-launch polish wave)
- Lock Screen widget (iOS 18+) — one-tap launch from sleep
- Control Center camera button replacement
- Action Button intent + setup guide
- Camera Control hardware button binding (iPhone 16+)
- Per-person obscuring styles (Sam = star, Lily = heart)
- Click admin moderation tools (mute, demote, message-all)
- Notification granularity (per-Click mute, quiet hours)
- Click search / find by code
- Advanced premises shapes (multi-polygon, donut shapes)
- Re-enrolment auto-reminder cadence

### v2.0+ (6-12 months post-launch)
- Native Android (Kotlin) — full reimplementation, ~4-6 months solo
- School-broadcast policy layer (B2B sales motion)
- 4K video capture
- 60fps video
- Self-service co-parent claim portal
- Reproducible iOS builds
- Voice anonymization (when AI matures)
- Web companion (view-only)
- US launch (after 12-18 months operating experience)

---

## 10. Launch strategy

myClick has a **cold-start problem**: Clicks require clustered cohorts to form. Random downloads from 1000 different schools never form Clicks. The launch sequencing has to seed cohorts intentionally.

### Three-phase rollout (~3 months from "code ready" to "App Store live")

**Phase 1: Closed beta (6 weeks)**
- Hand-pick 25-30 parents from ONE SA private school, ONE class (e.g. Grade 3 at School X)
- Recruit a school-side ambassador FIRST — the chatty mom in the WhatsApp group, a PTA member, or a teacher
- Onboard each parent personally
- Debug enrolment, capture, sharing
- Watch the first Click form organically
- Test moment: the school sports day or class event during the 6 weeks
- Gather quotes + testimonials for launch

**Phase 2: TestFlight open beta (6 weeks)**
- Up to 10,000 users via public TestFlight
- Selective promotion via founder blog + LinkedIn
- Fix bugs at scale
- Build the founder-transparency content library
- Begin reaching out to mommy bloggers + SA tech press for launch coverage

**Phase 3: App Store launch**
- Coordinate with TechCentral / Daily Maverick / 702 / Cape Talk for launch-day coverage
- Founder Q&A on Twitter / X / LinkedIn
- Submit for App Store editorial via Apple's "Tell Us About Your App"
- Founder post: "Why I built myClick"

### North-star metric
**Active Clicks with 5+ shared children.** Not downloads, not even subscribers — Clicks. This metric captures the whole product working at once: ≥5 paying Pro subscribers + active sharing graph + at least one active premise + ongoing capture.

**Targets**: 10 active Clicks by month 3 post-launch; 100 by month 9.

**Secondary diagnostics** (track, don't optimise):
- Download → enrolment conversion
- Solo-family-only weekly capture frequency
- Click invitation acceptance rate
- Pro trial → paid conversion
- 30/60/90-day churn

---

## 11. Team and roles

### Carl Heinrich Mosterts — Founder / Engineering / Product
- 50/50 time split with homefit.studio
- Native Swift + SwiftUI iOS engineering
- Server architecture (Supabase backend, reusing some homefit muscle)
- Product strategy
- Co-creator of brand identity (collaborative with Kat)

### Kat (proposed cofounder) — Brand / Marketing / Community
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
  - Closed-beta school cohort recruitment
  - Press relationships (SA tech + parenting outlets)
  - Community management as Clicks form
  - B2B school sales (v2.0 onwards)

### What Carl is NOT asking Kat to do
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

## 12. Equity and structure (proposed)

The following is a starting offer, not a take-it-or-leave-it. Negotiation is healthy at this stage.

### Proposed terms
| Term | Value |
|---|---|
| Equity allocation to Kat | **30%** |
| Carl's equity | 70% (subject to reverse-vesting protections) |
| Vesting | 4-year linear vest |
| Cliff | 1-year cliff (Kat exits with 0% equity if she leaves or is terminated before month 12) |
| Acceleration | Double-trigger (acquisition + termination-without-cause within 12 months) |
| Reverse-vesting on Carl | Carl's equity reverse-vests on the same 4-year schedule, protecting Kat from "Carl walks away in year 2 with 70%" scenarios |
| Cofounder agreement template | Clerky (~$500 one-off) or SA startup lawyer (~R5-10k) |

### Why 30%
- Earlier-stage joiners get more; later-stage get less
- Joining month 3-4 of engineering (post-thesis, pre-launch) is the "shapes brand and launch but doesn't write the engineering" zone — 30% recognises this
- Anything below 25% will demotivate over a 4-year vest; above 35% over-pays for the role
- Standard YC / Stripe Atlas template suggests 20-40% for non-technical cofounders at similar stages

### What this means in practice
- If myClick is acquired for R10m in year 4 (vest fully complete), Kat clears R3m before tax
- If Kat leaves at month 18 (50% vested), she retains 15% of the company
- If Carl exits at month 18 (50% reverse-vested), he retains 35% and the remaining 35% returns to the company option pool
- These numbers are illustrative — the agreement governs

### Cash compensation
- Equity-only through launch + 3 months post-launch
- If revenue trajectory supports it, transition to a small monthly stipend at month 12-15 post-launch (e.g. R10-20k/month)
- All conditional on subscription revenue growth

---

## 13. Money, timeline, and runway

### One-off cash needs (pre-launch)
| Item | Estimated cost |
|---|---|
| DPIA (privacy consultancy) | R50-90k |
| Privacy lawyer review (PP + ToS + DPA) | R15-30k |
| Trademark registration (6 jurisdictions) | R30-60k |
| Domain registration + variants | R5-10k |
| Brand identity designer contractor (if needed beyond what Kat + Carl can produce) | R30-50k |
| Cofounder agreement template | R5-10k |
| Buffer | R30-50k |
| **Total one-off** | **R165-300k** |

### Ongoing monthly (pre-revenue)
| Item | Cost |
|---|---|
| Outsourced DPO | R5-7.5k/month |
| Server hosting (Supabase, encrypted blob storage) | R1-3k/month |
| Domain SSL, email infra | R1k/month |
| Apple Developer Program | already paid (homefit) |
| **Total ongoing** | **R7-12k/month** |

### Source of capital (proposed)
- Carl bootstraps from homefit cashflow + personal capital
- No external fundraising for v1.0 — keeps ownership clean and reporting overhead zero
- Re-evaluate at month 6 post-launch based on traction

### Timeline
- **Cofounder agreement signed**: month 0 (target Q3 2026)
- **Engineering begins**: month 0
- **Brand identity sprint** (Carl + Kat, ~2-3 weeks): month 1
- **Legal kickoff** (DPIA, trademark, privacy policy drafting): month 1, runs in parallel
- **Closed beta**: month 12-13 (assuming Carl 50/50 split)
- **TestFlight open**: month 13-14
- **App Store launch**: month 14-15
- **v2.0 (Android)**: month 18-24

If Carl's homefit load lightens during the build, the timeline compresses toward 6-9 months elapsed instead of 12-14.

---

## 14. Risks and what could kill this

Honest list, ranked by likelihood × impact:

### Cold-start failure
The Click viral mechanic depends on critical mass at a single school. If the first closed-beta cohort doesn't form a Click successfully, we don't have a product.
- **Mitigation**: hand-pick the seed cohort + recruit a school ambassador FIRST + saturate one class
- **Kill criterion** (proposed): if fewer than 3 active Clicks form by month 3 post-launch, pause + reassess

### Face recognition accuracy on children
Kids' faces change quickly under age 5; lighting + occlusion are real failure modes; the algorithm has to feel reliable or parents abandon.
- **Mitigation**: fail-closed + review screen + suggested re-enrolment intervals + camera-only enrolment for embedding quality

### Apple App Review rejection
Privacy claims and biometric processing of minors will get scrutinised. Possible rejection for "deceptive privacy claims" or "inappropriate processing of children's data."
- **Mitigation**: open-source the entire app pre-submission; provide auditable claims; involve Apple's editorial team early via "Tell Us About Your App"

### Friendship-business risk
The single biggest interpersonal risk. Wrong cofounder = product death + friendship loss.
- **Mitigation**: signed cofounder agreement before equity grant + monthly retros + pre-committed exit ramp

### Competitor with full-time team beats us to market
With a 12-14 month timeline at 50/50 commitment, a well-funded team could ship a similar product faster.
- **Mitigation**: the open-source posture + community-driven trust is hard for VC-backed competitors to replicate without slowing themselves down; we win on credibility even if we lose on speed

### Legal exposure
A POPIA / GDPR-K detail missed could trigger investigation + fine. We're processing minor biometrics, the highest-risk data category.
- **Mitigation**: DPIA done properly + outsourced DPO + privacy lawyer review of all consent screens before launch

### iOS platform shifts
Apple changing AVFoundation, Vision, or biometric APIs (or restricting third-party camera apps further) could break the product.
- **Mitigation**: avoid private APIs; build defensively; engage with Apple via developer relations channels

### Carl burnout (50/50 split is hard)
12-14 months solo engineering at half-time, on a product where the privacy stakes mean shipping bugs has real consequences, while also running homefit, is a real risk.
- **Mitigation**: realistic scope ceiling (the v1.0 list above is the hard line); honest monthly retros; willingness to delay launch over shipping broken trust

---

## 15. Open questions where your input matters

These are not yet decided. Your input shapes the answer:

1. **Brand identity direction.** Visual feel of the wordmark, signature colour, icon-mark concept, tone of voice. Co-creation, two-week sprint.
2. **Closed-beta school selection.** Do you know a specific SA private school + class where you could be the on-the-ground ambassador? Or do we recruit through Carl's network?
3. **Founder-blog cadence and voice.** Carl's voice or shared voice? Monthly? Bi-weekly? Long-form or short?
4. **Trademark name confirmation.** myClick is the working brand. Do you see issues with it? Crew is the backup.
5. **App Store screenshots and copy strategy.** Visual storytelling for the App Store listing is one of the highest-leverage marketing moves available.
6. **Mommy-blogger / influencer / press list.** Do you have existing relationships in the SA parenting media ecosystem we should leverage?
7. **B2B school relationships** (v2.0). Do you have any school administrators in your network who'd be interested in being early B2B pilots?
8. **Tagline final selection.** *"Every click, only your people."* / *"For ours, not strangers."* / something better?
9. **The "no Click yet" empty state copy.** What does the home screen say to a solo-family user with no Clicks formed? This is the most-viewed surface in the app pre-conversion.
10. **Communication style on the founder blog when something goes wrong.** A real bug, a real legal challenge, a real piece of negative press — what's our voice? Tested ahead of time, not improvised.

---

## 16. Proposed next steps

If you say yes (or "yes-but-let's-talk"), here's the sequence:

### Week 1
- Cofounder structure conversation (sleep-on-it after reading this; meet to discuss specifics, including any pushback on equity / vesting / terms)
- Sign Mutual NDA (template-based)

### Week 2
- Sign cofounder agreement (Clerky template, both review)
- Trademark + domain clearance kicks off (Carl handles, Kat informed)
- Open the public GitHub repo (private at first; flipped public around month 6)

### Weeks 3-4 — Brand identity sprint
- Wordmark, icon mark, signature colour, voice guide
- Marketing site v0 (one-page splash)
- App Store screenshot concepts

### Month 2 onwards
- Carl: engineering begins in earnest (camera pipeline + Secure Enclave + family management)
- Kat: founder blog post #1 ("Why we're building myClick"), mommy-blogger relationship-building, closed-beta school ambassador recruitment
- Both: weekly 30-min cofounder sync; monthly retro

### Month 4-6
- Privacy policy / DPA / ToS drafting (lawyer-engaged)
- DPIA commissioned
- Open-source protocol spec drafted (Carl-led)

### Month 9-11
- Engineering complete on v1.0
- Closed-beta cohort recruited
- Launch press relationships warmed

### Month 12-15
- Beta phases run
- App Store launch

---

## Closing

This is a product Carl thinks the world needs, and he wants to build it with Kat specifically because of the rare combination she brings: parent, marketer, technically literate, in the right cultural community, with the right kind of personal trust.

The plan is honest about the constraints — zero budget, 50/50 attention from Carl, real legal complexity, a cold-start growth problem, a 12-14 month build. It's also clear-eyed about what's strong: a genuine product opportunity nobody else is shipping, an open-source-first trust posture that scales without paid audits, a clean privacy story, and a viral mechanic with real social pressure baked in.

Kat — take a week. Read this. Mark it up. Push back on what's wrong. Tell us what's missing. Then meet to discuss whether to do this together.

— Carl
