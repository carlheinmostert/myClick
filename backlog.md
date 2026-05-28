# myClick — Backlog

*Last update: 2026-05-27 evening · Living doc; append rather than rewrite.*

Non-blocking items: things we know need doing but aren't yet in motion. Blocking next-steps live in §17 of [docs/myClick_founding_brief.md](docs/myClick_founding_brief.md), not here.

Ownership tags: **C** = Carl-Hein · **K** = Cat (pending cofounder confirmation) · **E** = external party · **?** = TBD.

## Recently resolved (2026-05-27 late session)

- **Open-source licence -> MPL 2.0.** `LICENSE`, `README.md`, `SECURITY.md`, `CONTRIBUTING.md` all written and committed at the repo root. (See §1.)
- **The "0 active Clicks" camera fail-state -> fail-closed (obscure every face).** Confirmed by Carl. Rationale: the home Click has no premises and is always active for its owner, so the 0-state only arises for a non-owner photographer standing outside every premises they have capture rights in — and there, fail-closed obscures everyone, consistent with the brief's fail-closed principle. *To fold into the UX spec at its next v1.1 revision — currently flagged "open" in UX spec §2 and §10.*

## Table of Contents

1. [Open-source housekeeping](#1-open-source-housekeeping)
2. [Trademark and brand clearance](#2-trademark-and-brand-clearance)
3. [Brand identity sprint](#3-brand-identity-sprint-cat-led)
4. [v1.0 high-stakes copy moments](#4-v10-high-stakes-copy-moments)
5. [Legal kickoff](#5-legal-kickoff)
6. [Engineering kickoff (post-cofounder)](#6-engineering-kickoff-post-cofounder)
7. [Cat-led go-to-market](#7-cat-led-go-to-market)
8. [App Store preparation](#8-app-store-preparation)
9. [Operational](#9-operational)

---

## 1. Open-source housekeeping

The open-source scaffolding now lives in the public `myclick-protocol` repo (https://github.com/carlheinmostert/myclick-protocol), and will live in the future iOS-app and server-E2EE repos — NOT here. This repo is private founding/business material (it carries the founding brief with Cat's equity terms) and never goes public. The brief commits to public-by-default for the *product*; the repo split is how that's now achieved — the public protocol repo develops in the open from day one, while the private business material stays private forever.

| Item | Owner | Status | Notes |
|---|---|---|---|
| **Decide open-source licence**: Apache 2.0 vs MPL 2.0 | C | DONE | MPL 2.0 chosen — copyleft-lite preserves modifications to the privacy-critical files, keeping forks honest about what they changed. Canonical MPL 2.0 text now lives at `LICENSE` in the public `myclick-protocol` repo. |
| **Write `README.md`** | C | MOVED to myclick-protocol | Protocol-specific public README written in the `myclick-protocol` repo with the privacy posture and open-source framing. This private repo's README is now a private-founding-repo note. Neither links the founding brief (it contains Cat's equity terms — internal only). |
| **Write `SECURITY.md`** | C | MOVED to myclick-protocol | `security@myclick.camera`, responsible-disclosure policy, scope (iOS app + server E2EE module + protocol spec + data-access layer), 3-business-day ack commitment. Now lives in `myclick-protocol`. |
| **Write `CONTRIBUTING.md`** | C | MOVED to myclick-protocol | "Audit, don't contribute" posture for v1.0 — engineering is closed, auditability is the value. Now lives in `myclick-protocol`. |
| **Set up `security@myclick.camera` mailbox** | C | TODO | Needs the Hostinger email setup for myclick.camera. Companion to `support@myclick.camera`. The SECURITY.md + README + CONTRIBUTING in the `myclick-protocol` repo (and future product repos) all reference this address — it must exist while those public repos are live. |
| **GitHub Security Advisories workflow** | C | TODO | Whether to use GitHub's built-in `Security` tab or email-only, for the `myclick-protocol` repo (and future product repos). Simpler at MVP: email-only with a PGP key on security@. |
| **Pre-public-flip doc audit** | C + K | RESOLVED by the repo split | No longer needed. This private repo never goes public, so there's no doc-audit-before-flip gate. The sensitive material (the founding brief with Cat's equity offer) never touches a public repo — it stays here. The public `myclick-protocol` repo (and future product repos) only ever contain audit-safe content. |

---

## 2. Trademark and brand clearance

Most of these are deferred-by-Carl items from the 2026-05-27 evening session. Currently the brand "myClick" is conditional until clearance returns.

| Item | Owner | Notes |
|---|---|---|
| **Engage SA trademark attorney** | C / E | Paid engagement (~R30-60k). Brief should follow the structure in the trademark-research report — six jurisdictions, classes 9 + 42, phonetic-similar marks, SA common-law sweep, coexistence check vs Nodle's "Click Camera". |
| **SA common-law check: myclick.co.za / 360 Tech** | C / E | Outstanding risk. Attorney to evaluate whether 360 Tech has ever used "MyClick" as a trade name in commerce. The domain redirects away to their own brand — favourable signal — but verify. |
| **Coexistence opinion: myclick.ai, myclick.app, pt.first.click (Portuguese myClick health portal)** | C / E | Three live unrelated businesses. Attorney confirms no opposition risk in our six launch jurisdictions. |
| **Pick a new backup brand name** | C + K | Crew is dropped (CREWAPP US Reg. 4924848 + heavy iOS App Store crowding). If myClick is blocked, we need a fallback. Currently TBD. Worth bringing Cat into this once she's in. |
| **Defensive domain registrations** | C | Carl deliberately deferred these on 2026-05-27. Verified-available options: `myclickapp.com`, `getmyclick.com`, `joinmyclick.com`. Cheap insurance against squatters; ~R200/domain. Not urgent unless someone notices `myclick.camera` and starts registering variants. |

---

## 3. Brand identity sprint (Cat-led)

Two-to-three weeks of co-creation with Cat once she accepts the cofounder offer. Inputs already locked in this repo: the founding brief, the copy guide, the v1 UX spec.

| Item | Owner | Notes |
|---|---|---|
| **Wordmark** | K + C | "myClick" lockup (lowercase "my" + capital "C"). Final typography choice ties to the premium display face decision below. |
| **Icon mark for App Store** | K + C | Single iconic glyph that works at 1024×1024 down to 60×60. Direction sketch in brief: "the C of Click stylised as a camera shutter aperture." |
| **Signature accent colour pick** | K + C | NOT coral (homefit's), NOT teal (Carl rejected). Distinctive enough to avoid iOS-default-blue and AI-slop traps. Multiple candidate palettes worth exploring side by side. |
| **Premium display face pick** | K + C | Candidates from Branch 0: Fraunces, Söhne, Tiempos Headline, Reckless Neue. SF Pro stays for body. |
| **Specify the obscuring motion** | K + C + ?engineer | The acknowledgement-ritual motion (ring → pulse → fade, ~850-1000ms total) needs final design hand-off — exact timing curves, ring stroke weight, blur radius ramp shape. Could be done in After Effects or directly in Swift. |
| **Marketing site v0** | K | One-page splash at `myclick.camera`. Brand-voice copy per copy guide. Both parent and school stories visible. |
| **App Store screenshot concepts** | K | 6-10 screenshots. Two stories (parent + school). Hero shot of the camera viewfinder with active-Clicks chip is a strong candidate. |
| **Tagline final selection** | K + C | Three candidates in brief: *"Every click, only your people."* / *"For ours, not strangers."* / *"Your school, your families, your photos."* / *"Take the photo. Skip the strangers."* |

---

## 4. v1.0 high-stakes copy moments

Pulled directly from `docs/copy-guide.md` §5. These are the screens/copy where the voice has to land specifically. Cat-led drafting; Carl reviews.

| Moment | Where it lives |
|---|---|
| First-launch welcome (3-screen explainer) | iOS app onboarding |
| OG card description for invite links | Universal Link landing |
| Join screen full consent flow | App, after tap |
| The 5-second read-back sentence | Join screen consent block |
| Capturer grant acceptance screen | In-app modal |
| Account deletion warning + 30-day soft-delete copy | Settings → Account close |
| Co-parent claim flow email template | Triggered email |
| Mode B "photo couldn't be processed" error | Mode B review-by-grid |
| "Free for parents" framing — consistent across 3+ surfaces | App + marketing |
| Push notification copy (admin approval, event premises, capturer grant, batch processing) | iOS notifications |
| Event premises notification to parents | Push + in-app banner |
| Capturer grant offer ("Anna at Greenfield wants you to...") | In-app modal |
| "Why we don't need KYC" page | Settings → About |
| Camera Normal-Mode override copy | Camera viewfinder toggle |
| Empty-state copy across all screens | Multiple surfaces |
| App Store listing copy | App Store Connect |
| Marketing site v0 copy | myclick.camera |
| Founder blog post #1 — "Why I'm building myClick" | Blog |
| Founder blog post #2 — "How the privacy claim actually works" | Blog |

---

## 5. Legal kickoff

The brief commits to multiple paid engagements. Runs in parallel with engineering, starting Month 1 once Cat accepts.

| Item | Owner | Notes |
|---|---|---|
| **SA Information Regulator registration as Responsible Party** | C / E | Before launch. Statutory requirement under POPIA. |
| **DPIA (Data Protection Impact Assessment)** | C / E | ~R50-90k via privacy consultancy. Scope includes the school workflow explicitly — the consent flow is the load-bearing element. |
| **Privacy lawyer engagement: PP + ToS + DPA + school-DPA template** | C / E | ~R20-40k one-off. Lawyer should red-pen the consent screens before launch. |
| **Outsourced DPO contract** | C / E | ~R60-90k/year. Standard SA pattern via privacy firm. |
| **Privacy policy + ToS scaffolds** | C | Plain-English drafts before lawyer engagement saves cost. Use homefit's PR #123 pattern (`web-portal/src/app/privacy/page.tsx` + `terms/page.tsx`) as a starting template. |
| **Hostinger 301 redirects**: `myclick.camera/privacy|terms` → `manage.myclick.camera/privacy|terms` (or wherever they land) | C | Same pattern as homefit. Apex must serve actual content, not the parked-domain placeholder, before Apple Review will accept the app. |
| **Confirm Apple Family Sharing opt-in non-inheritance is POPIA-correct** | C / E | The model holds that Apple Family Sharing extends the photographer-licence benefit across an iCloud Family, but does NOT inherit opt-in consent — each parent opts in their own children separately. Believed correct; needs a privacy-lawyer tick during the DPIA / legal engagement. |
| **Decide retention period for peer-cohort Clicks** | C / E | Activity-feed retention is 7 years (Organisation Clicks) / 2 years (Personal). Peer-cohort Clicks (e.g., a class WhatsApp parent group) are school-adjacent — should they get the 7-year retention or the 2-year? Flag for the DPIA. |

---

## 6. Engineering kickoff (post-cofounder)

Blocked on Cat accepting + cofounder agreement signing. Not before. But shape is locked in the brief + v1 UX spec.

| Item | Owner |
|---|---|
| Xcode project bootstrap (bundle ID `camera.myclick.app` or similar — to be decided) | C |
| AVFoundation realtime camera pipeline prototype (Mode A viewfinder with detection rings) | C |
| Vision framework: `VNDetectFaceRectanglesRequest` + `VNDetectFaceLandmarksRequest` integration | C |
| MobileFaceNet via CoreML — convert from TFLite (reuse homefit pipeline) | C |
| Vision `VNGeneratePersonSegmentationRequest` for the segmentation overlay | C |
| Secure Enclave key generation + iCloud Keychain escrow | C |
| Per-Click group ratchet protocol (libsignal-swift? reference design needed) | C |
| Supabase backend: account schema, Click schema, group key storage (E2EE ciphertext), audit log | C |
| Photo pipeline: in-memory capture + obscure + commit to Photos (no disk for originals) | C |
| Photo pipeline: Mode B import + EXIF audit stamp | C |
| StoreKit 2 + Apple Family Sharing integration for photographer licences | C |
| **Protocol spec doc** (Signal-style, ~30-50 pages, public) — write BEFORE crypto code per "protocol spec first, code second" convention | C |

---

## 7. Cat-led go-to-market

| Item | Owner | Notes |
|---|---|---|
| Closed-beta school recruitment | K + C | Month 1 — newly elevated per v2 brief. Kat's network + Carl's network. Aim: one SA private school admin commits to using myClick as official photography policy. |
| Founder blog kickoff | K (editorial) + C (voice) | Cadence open — monthly or bi-weekly. Voice per copy guide. |
| Mommy-blogger + parenting-press relationship building | K | SA media ecosystem. Pre-launch warm-up. |
| B2B school-administrator network mapping | K | Now v1.0, not v2.0. Who do we know at private schools who'd be open to a pilot? |
| Beta-cohort testimonials by name | K + parents | For the marketing-site homepage. Real SA parents on record. |

---

## 8. App Store preparation

Most of this lifts directly from homefit's `docs/app-store-metadata.md` pattern + Apple's privacy nutrition label requirements.

| Item | Owner | Notes |
|---|---|---|
| Apple Developer Program enrolment check | C | Carl already has one from homefit. Confirm whether a new entity is required for myClick. Bundle ID likely `camera.myclick.app` or `studio.myclick.app` (to be picked). |
| App Store metadata draft (title, subtitle, description, age rating, category) | K + C | Subtitle locked-in style: under 30 chars. Primary category: Photo & Video. Secondary: ?Family or ?Productivity. |
| Privacy manifest (`PrivacyInfo.xcprivacy`) | C | `NSPrivacyTracking=false`. Declared collected data types: name, email, photos-or-videos (the metadata only — never raw), user-id, biometric (encrypted embeddings), purchase-history, product-interaction. None tracking. |
| App Store Connect privacy nutrition label | C | Click-through form on ASC. Must mirror the manifest. |
| App Store screenshots (10 per device size) | K | 6.7", 6.5", 5.5". Two-story split: parent and school. |
| App preview video (optional but high-leverage) | K | 15-30sec hero video showing the obscuring motion. The signature motion IS the marketing asset. |
| Reader-App compliance | C | No in-app credit-purchase paths; licences purchased via StoreKit, no UI bypass to web. |

---

## 9. Operational

| Item | Owner | Notes |
|---|---|---|
| `support@myclick.camera` mailbox setup | C | Companion to `security@`. Founder-handled for first 6 months per brief; outsource to VA at ~50 tickets/week. |
| `noreply@myclick.camera` + Resend SMTP relay setup | C | Same pattern as homefit (`docs/RESEND_SETUP.md`). For Supabase auth emails. Rate limit raised to 30/hour. |
| Customer support runbook | C + K | What we handle, what we escalate, what the SLA promise is. 24h SLA per brief. |
| Crash reporting wiring (Apple-native via ASC only — NO third-party SDKs) | C | Per brief's "no third-party SDKs" constraint. |
| Backup brand-name working list | C + K | Once Crew is dropped, we need 2-3 candidate fallbacks if myClick clears blocked. Pre-clear them so we're not scrambling. |

---

## Convention

- Append to the bottom of relevant sections; don't reorder
- When an item ships, move it to the "Shipped" list at the bottom of its section (or strikethrough inline)
- One-line items are fine; if context is needed, link to the doc that explains
- This file lives at the repo root for discoverability; commit direct to `main` per the project's docs convention
