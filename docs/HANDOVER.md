# myClick — Handover to Next Claude Session

> **DEPRECATED 2026-05-27 (evening).** This document is a historical snapshot from the morning of 2026-05-27 (brief v1). The authoritative source of truth is now [docs/myClick_founding_brief.md](myClick_founding_brief.md) (brief v2, revised the same evening), which supersedes the 18-decision table below in several substantial ways: Family is no longer a primitive (Click is the universal one); accounts replace families as the principal unit; schools are a v1.0 user (not v2.0); Mode B import processing is in v1.0; Crew is dropped as the backup brand name. Contents below are preserved for reference but should not be relied upon as current. Name spellings in this file are also outdated — see the brief for the correct forms.

*Original: 2026-05-27 morning · By Carl Heinrich Mosterts*

This document was the entry point for the next Claude Code session working in the new **myClick** project folder. Superseded by the v2 brief — read [docs/myClick_founding_brief.md](myClick_founding_brief.md) instead.

## Table of Contents

1. [What this project is](#1-what-this-project-is)
2. [Who's involved](#2-whos-involved)
3. [Origin of this project](#3-origin-of-this-project)
4. [Locked decisions (the design state)](#4-locked-decisions-the-design-state)
5. [What's been done](#5-whats-been-done)
6. [Immediate next steps](#6-immediate-next-steps)
7. [Conventions and ground rules](#7-conventions-and-ground-rules)
8. [Tech stack at a glance](#8-tech-stack-at-a-glance)
9. [Files in this handover bundle](#9-files-in-this-handover-bundle)
10. [Open questions still on the table](#10-open-questions-still-on-the-table)

---

## 1. What this project is

**myClick** is a native iOS camera app for parents who want to take photos in public without filming other people's children. On-device face recognition keeps the user's family visible; every other face is obscured with a blur or a configurable icon. Parents form private circles called **Clicks** to consent-share their children's recognition with trusted other parents at registered premises (school grounds, sports fields). End-to-end encrypted biometrics; no cloud photo storage. Photos go to Apple Photos.

**Brand**: app is `myClick` (lowercase my + capital C). Pool noun is `a Click` (capital C).

**Codename retired**: this project was workshopped in the homefit.studio repo conversation under the codename "Safe Mode Camera." That codename is no longer in use. All new work uses **myClick**.

---

## 2. Who's involved

- **Carl Heinrich Mosterts** — founder, engineering, product, 50/50 time split with homefit.studio
- **Kat** (cofounder candidate, pending) — brand, marketing, community. Part-time job + full-time mom, ~15-20 hrs/week. Profile: parent in private-school environment, IT background, professional marketer. Founding brief has been shared with her for review and decision.

Carl is solo on engineering. Kat (if she accepts) leads the non-engineering work.

---

## 3. Origin of this project

myClick was conceptualised in a single intensive design session on 2026-05-27, conducted as a structured "grill me" decision-tree workshop. The workshop took the homefit.studio Safe Mode feature (a geofenced bystander-blur capability built for biokineticists working in shared gym spaces) and spun it out as a standalone consumer product for parents.

The workshop produced 17+ locked design decisions covering trigger semantics, premises model, principal data model, biometric storage, failure modes, pool mechanics, revocation semantics, photo pipeline, platform choice, video pipeline, business model, legal jurisdictions, trust posture, enrolment UX, brand, MVP scope, launch strategy, and cofounder structuring.

Full session context is captured in `myclick-founding-brief.md`. This handover is the operational summary.

---

## 4. Locked decisions (the design state)

| # | Decision | Lock |
|---|---|---|
| 1 | **Trigger** | Always-on by default; per-capture "Normal mode" override |
| 2 | **Premises role** | Sharing-graph scope (v1); school-broadcast policy reserved for B2B v2 |
| 3 | **Principal unit** | Family-as-principal; multi-caregiver (owner / co-parent / caregiver) from v1; adults self-enrol mandatory |
| 4 | **Biometric storage** | E2EE cloud sync; embeddings only (2048-byte vectors), never raw images |
| 5 | **Failure mode** | Fail-closed + post-shutter review (photos); background process + scrub-review (video); face-only obscure; blur or icon configurable |
| 6 | **Pool (Click) formation** | Open invite link with optional admin-approval toggle; per-child per-Click consent; multiple Clicks per premises; unrestricted-scope Clicks allowed with stark warning |
| 7 | **Revocation** | Forward-immediate (key rotation + best-effort device wipe) + forward-only (cannot retroact into others' Photos) — stated plainly in copy; 30-day soft-delete on account close; JSON export on right-of-access |
| 8 | **Photo pipeline** | Hybrid: live preview overlay + in-memory shutter capture; original NEVER touches disk; no retention; EXIF disclosure tag; direct to Apple Photos |
| 8.5 | **Camera ownership** | Build our own (intercept-Apple-Camera isn't feasible — iCloud sync timing kills the privacy story); positioned as contextual camera + Lock Screen widget + Action Button + Camera Control button bindings |
| 9 | **Platform** | Native Swift / SwiftUI iOS v1; native Kotlin Android v2 within 6 months of GA; no cross-platform framework |
| 10 | **Video pipeline** | 60s max clip; 1080p30; iPhone 12+ / iOS 17+; audio captured as-is with disclosure banner; Live Photos supported |
| 11 | **Business model** | Freemium: solo-family Safe Mode free, Click create/join paywalled; R69/mo SA or R699/yr; $4.99/mo or $44.99/yr international; 30-day no-card trial; Apple Family Sharing enabled; every Click member needs Pro |
| 12 | **Legal posture** | Launch SA + EU + UK + AU + NZ + CA only (skip US for BIPA + COPPA risk); email consent for free-tier, CC+email for Pro; age-16 handover trigger (data-model ready, flow ships later); co-parent claim flow via email-to-support in v1; SA Information Regulator registration + DPIA + outsourced DPO |
| 13 | **Trust posture** | Zero-budget: open-source iOS app + server E2EE module + protocol spec publicly; founder transparency (monthly blog, AMAs); plain-English privacy policy; commit publicly to paid audit at R500k MRR |
| 14 | **Enrolment UX** | Camera-only (no photo-library pick — quality control); 5-7 frame guided sweep; hybrid condition enforcement (hard-block multi-face, soft-warn lighting); suggested re-enrolment intervals; checkbox + 5s read-back consent; separate self-enrol consent for adults |
| 15 | **Brand** | App: **myClick** (lowercase "my" + capital "C"); pool noun: **a Click**; word + icon mark; trademark + domain clearance in launch jurisdictions; **Crew** held as backup |
| 16 | **MVP scope** | Full v1.0 as enumerated in founding brief §8; English-only at launch; Apple-native crash reports only; founder-handled support for first 6 months; v1.1-1.5 polish wave for Lock Screen widget / Camera Control / per-person icons; v2.0 for Android + B2B school layer |
| 17 | **Launch phasing** | Closed beta (1 school, 1 class, ~30 parents, 6 weeks) → TestFlight open beta (~6 weeks) → App Store; single-school single-class seed strategy; **north-star metric = active Clicks with 5+ shared children**; targets 10-by-month-3, 100-by-month-9 |
| 18 | **Cofounder** | Kat-pending; proposed 30% equity + 4-year vest + 1-year cliff + reverse-vest on Carl + double-trigger acceleration; signed cofounder agreement (Clerky template); equity-only (Kat doesn't need stipend); two-meeting structured ask |

---

## 5. What's been done

**Workshop output**:
- 18 design decisions locked
- Brand name chosen (myClick)
- Founding brief prepared for Kat

**Not yet done**:
- Cofounder conversation with Kat (brief about to be shared)
- Trademark clearance
- Domain registration
- Project repo creation
- Engineering work
- Legal kickoff
- All operational setup

The project is at **pre-genesis** — concept locked, brief drafted, awaiting cofounder commit + repo creation.

---

## 6. Immediate next steps

In rough sequence:

### Pre-engineering
1. Carl shares `myclick-founding-brief.md` with Kat
2. Kat reads, marks up, returns with questions (~1 week)
3. Meeting 2: formal cofounder discussion + agreement draft
4. Sign cofounder agreement (Clerky template, ~$500)
5. Sign mutual NDA

### Project setup
6. Create the new project repo (separate from homefit.studio's `TrainMe` repo). Suggested location: `/Users/chm/dev/myclick/` or wherever Carl prefers. Suggested git repo on GitHub under Carl's account, private initially.
7. Trademark search + filings in launch jurisdictions (SA + EU + UK + AU + NZ + CA)
8. Domain registration: myclick.app, myclick.camera, getmyclick.com, variants
9. Apple Developer Program (Carl already has from homefit; check if a new entity is needed)

### Brand identity sprint (Carl + Kat, ~2-3 weeks)
10. Wordmark, icon mark, signature colour (NOT coral — that's homefit's)
11. Voice guide, tagline final selection
12. Marketing site v0 (one-page splash)
13. App Store screenshot concepts

### Engineering kickoff
14. Native Swift / SwiftUI iOS Xcode project bootstrap
15. AVFoundation realtime camera pipeline prototype
16. Vision framework face detection + MobileFaceNet matching binding
17. Secure Enclave key generation + iCloud Keychain escrow
18. Public GitHub repo (private at first; planned public flip around month 6)

### Legal kickoff (parallel)
19. SA Information Regulator Responsible Party registration
20. DPIA consultancy engagement (~R50-90k)
21. Privacy lawyer engagement for PP / ToS / DPA (~R15-30k)
22. Outsourced DPO contract (~R60-90k/year)

### Content
23. Founder blog kickoff (Carl's voice, Kat editorial)
24. Post #1: "Why I'm building myClick"
25. Post #2: "How the privacy claim actually works" (technical, links to the open-source repo)

---

## 7. Conventions and ground rules

Carl runs this project under the same operational conventions as homefit.studio. Inherit unless explicitly overridden:

- **No emojis in code, docs, or commits** (unless Carl explicitly requests them in a specific output)
- **Markdown docs always start with a TOC** of anchor-linked headings
- **Direct-to-main for spec docs**, branches for code (no spec doc lives unmerged in a worktree — they get lost)
- **Branch naming**: `feat/`, `fix/`, `chore/`, `docs/` prefixes. Ask Carl for the branch name at the start of substantive work.
- **No direct DB access** — all reads/writes go through enumerated SECURITY DEFINER RPCs at the data-access layer (mirror homefit's `api_client.dart` / `api.ts` pattern)
- **No silent fallbacks** — load-bearing features must fail loud, not degrade silently
- **No popups for entity creation** — mint defaults + navigate to detail + inline rename
- **No exception-driven control flow** — use idempotent APIs, state stamps, or RPCs
- **Pull main after direct-to-main commits** so files appear in Carl's working tree
- **Always include numbered test lists after device installs**, scoped to what changed
- **Ask before mobile deployment** — never auto-initiate `flutter build ios`, `xcrun devicectl install`, or installable-artifact builds. Carl wants simulator/bench verification first. *(Note: myClick will be Xcode native, but the principle still applies — never push to Carl's iPhone without explicit per-session permission.)*

### myClick-specific conventions
- **Open-source by default.** Any code written that touches biometrics, crypto, or pipeline is publicly auditable. No embarrassing hacks, no half-finished modules, no secrets in git history. Develop in public from day one.
- **Protocol spec written first, code written second.** For any cryptographic or data-flow change, update the protocol spec doc *before* implementing.
- **Founder voice in user-facing copy.** No marketing-speak, no "leverage" or "empower." Plain English, slightly warm, occasionally direct. Honest about limits ("we can't reach into anyone else's photos — revocation is forward-only").

---

## 8. Tech stack at a glance

- **iOS app**: native Swift + SwiftUI, no Flutter
- **Min target**: iOS 17+, iPhone 12+ (Neural Engine A14+)
- **Camera**: AVFoundation (AVCaptureSession + AVCapturePhotoOutput + AVAssetWriter for video)
- **Face detection**: Vision framework (`VNDetectFaceRectanglesRequest`, `VNDetectFaceLandmarksRequest`)
- **Face embedding**: MobileFaceNet via CoreML (same model as homefit's pipeline, converted from TFLite)
- **Person segmentation**: Vision `VNGeneratePersonSegmentationRequest`
- **Crypto**: CryptoKit + Secure Enclave (P-256 keys, EncryptedKeychain)
- **Key escrow**: iCloud Keychain
- **Group keys for Clicks**: Signal-style group ratchet protocol (reference design needed; possibly libsignal-swift)
- **Backend**: Supabase (postgres + RLS + storage + edge functions + auth) — reusing homefit muscle memory; encrypted blob storage is just bytea or storage buckets with no server-side decrypt
- **Hosting**: Vercel for the marketing site + status page; Supabase for backend
- **Subscriptions**: StoreKit 2 with Apple Family Sharing
- **Notifications**: APNs via Supabase edge functions
- **Crash reporting**: Apple-native via App Store Connect (NO Sentry, NO Firebase, NO third-party SDKs)
- **Open-source license**: Apache 2.0 or MPL 2.0 (decide at repo creation)

### Explicitly NOT in the stack
- Flutter (despite homefit using it — performance + privacy + integration depth all favour native Swift for this product)
- Any third-party analytics or tracking SDK
- Any cloud face recognition service (AWS Rekognition, Azure Face, Google Cloud Vision)
- iCloud Photos as a sync surface (we touch the Photos library for writing only)

---

## 9. Files in this handover bundle

Currently in `/Users/chm/dev/myclick-handover/`:

- `myclick-founding-brief.md` — Comprehensive brief addressed to Kat. Read this for full product context, all 18 locked decisions, equity offer, timeline, risks, and open questions.
- `HANDOVER.md` — This file. The operational entry point for the next Claude Code session.

Carl will move these files into the new project repo when he creates it. Suggested final location:
- `docs/HANDOVER.md` (this file)
- `docs/FOUNDING_BRIEF.md` (the Kat brief, possibly renamed)

A `CLAUDE.md` at the repo root should be authored in the new project that mirrors homefit's pattern: project overview, current phase, key documents, development guidelines, infrastructure rules. The founding brief is the source material; CLAUDE.md is the working operational doc.

---

## 10. Open questions still on the table

These were deferred during the workshop, in rough priority:

- **Kill criteria thresholds**: Carl deferred hard kill triggers ("we abandon if X by month Y") until after the closed-beta school feedback. Worth revisiting post-beta with explicit numbers.
- **Brand identity execution**: wordmark, signature colour, icon mark — collaborative Carl + Kat sprint pending.
- **Trademark clearance result**: myClick is the working name; Crew is the backup. Until clearance returns, treat myClick as conditional.
- **Closed-beta school target**: depends on Kat's network + Carl's network. To be selected jointly.
- **Stipend transition**: equity-only at the start, possible small monthly stipend at month 12-15 post-launch if revenue supports.
- **External fundraising**: not on the table for v1.0. Revisit at month 6 post-launch based on traction.
- **US launch timing**: 12-18 months post-GA, conditional on US legal review + BIPA risk assessment.
- **The exact protocol spec format**: Signal-style PDF? GitHub-rendered markdown? RFC-shaped? Decide before any crypto code is written.
- **Camera UX viewfinder details**: most of the surface is determined by the pipeline + review-step decisions, but specific button layout, settings affordances, gesture handling are still open.
- **Onboarding screen-by-screen copy**: scope is locked (welcome → explainer → permissions → family → enrolment → first photo), copy itself is open.

---

## Final note to the next Claude session

This project is a spin-out from `homefit.studio` (in repo `/Users/chm/dev/TrainMe/`). The Safe Mode feature there is what inspired myClick. Reuse muscle memory from that codebase where helpful (Supabase patterns, MobileFaceNet pipeline, brand discipline, ADR habit) — but myClick is a separate product with separate engineering, separate brand, separate cap table, separate cofounder.

Carl works in plain-English explanations (he's a non-technical builder despite being capable of writing code — pitch architecture decisions in plain-English story form, not in file paths + symbol references). Sub-agent briefs and code comments stay technical.

The first useful action when this handover is consumed is probably to read the founding brief in full, then ask Carl: *"What's the immediate next step — has Kat said yes, are we creating the repo, or is something else upstream?"*
