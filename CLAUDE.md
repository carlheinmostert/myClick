# myClick — Project Instructions

## Table of Contents

1. [What is this?](#what-is-this)
2. [Current phase](#current-phase)
3. [Key documents](#key-documents)
4. [Brand](#brand)
5. [Architecture principles](#architecture-principles)
6. [Tech stack (planned)](#tech-stack-planned)
7. [Key domain model](#key-domain-model)
8. [Conventions and ground rules](#conventions-and-ground-rules)
9. [Immediate next steps](#immediate-next-steps)
10. [Origin](#origin)

---

## What is this?

**myClick** is a native iOS camera app for parents who want to take photos in public without filming other people's children. On-device face recognition keeps the family's faces visible; every other face is obscured with a configurable blur or icon. Parents can form private circles called **Clicks** to consent-share their children's recognition with trusted other parents at registered premises (school grounds, sports fields). End-to-end encrypted biometrics, no cloud photo storage, photos go to Apple Photos.

**Two surfaces, at launch:**
1. **Native iOS app** (Swift + SwiftUI) — the camera + family + Click management
2. **Marketing site** at `myclick.app` (or similar, pending domain clearance) — splash + privacy posture + open-source links

Web portal, B2B school layer, and Android come post-v1.0.

## Current phase

**Pre-genesis.** Concept is locked, founding brief drafted for Kat (proposed cofounder, pending), repo just created. **No engineering work yet.** The next concrete actions are upstream of code:

1. Kat reads the founding brief and decides
2. Cofounder agreement signed (Clerky template) + mutual NDA
3. Trademark + domain clearance kicks off (myClick is conditional until cleared; **Crew** is the backup)
4. Brand identity sprint (Carl + Kat, ~2-3 weeks): wordmark, signature colour (NOT coral — that's homefit's), icon mark
5. Engineering kickoff: Xcode project bootstrap, AVFoundation pipeline, Vision face detection

When a session opens in this repo for the first time, the right question to Carl is usually: *"Has Kat said yes? Are we at brand-sprint, repo-bootstrap, or something else upstream?"* See [docs/HANDOVER.md §6](docs/HANDOVER.md) for the full sequence.

## Key documents

- **[docs/HANDOVER.md](docs/HANDOVER.md)** — operational entry point for the next session. Read first. Contains the 18 locked decisions table, who's involved, immediate next steps, open questions.
- **[docs/FOUNDING_BRIEF.md](docs/FOUNDING_BRIEF.md)** — the comprehensive brief addressed to Kat. Full product context, all 18 locked decisions, equity offer, timeline, risks. Source material for everything in this CLAUDE.md.

When the brief and CLAUDE.md disagree, the brief wins until CLAUDE.md is updated.

## Brand

- **App name:** **myClick** (lowercase "my" + capital "C"; "MyClick" in formal/legal text)
- **Pool noun:** **a Click** (capital C) — e.g. "the Greenfield 3B Click", "join the Click"
- **Working name disclaimer:** myClick is conditional on trademark + domain clearance in launch jurisdictions. **Crew** is the held-back fallback.
- **Signature colour:** not yet selected. **Must not be coral** (`#FF6B35` is homefit's accent).
- **Tone:** plain English, slightly warm, occasionally direct. Honest about limits ("revocation is forward-only — we can't reach into anyone else's photos"). No marketing-speak.
- **Taglines under consideration:** *"Every click, only your people."* / *"For ours, not strangers."* / *"Take the photo. Skip the strangers."*

## Architecture principles

- **Privacy is the product.** Wrong execution here = brand suicide. Every architecture decision optimises for "the company holding the servers cannot decrypt anything sensitive."
- **On-device first.** Face matching runs on the iPhone Neural Engine. Raw images of children's faces NEVER exist on the server. Captured photos NEVER leave the device unobscured.
- **Embeddings only, never raw.** 2048-byte face vectors are E2EE with Secure Enclave keys; iCloud Keychain handles escrow. Enrolment frames are zeroed from memory after embedding extraction.
- **Build our own camera.** Intercept-Apple-Camera is not feasible (iCloud sync timing kills the privacy story). myClick is the contextual camera parents reach for in public; not a replacement for Apple Camera in everyday solo use.
- **Fail-closed.** If the on-device pipeline can't decide whether a face is family or stranger, it obscures. Post-shutter review screen for photos; background scrub-review for video. Face-only obscuring (whole-body looks aggressive).
- **Open-source by default.** iOS app, server E2EE module, and the cryptographic protocol spec are publicly auditable. Develop in public from day one — no embarrassing hacks, no half-finished modules, no secrets in git history.
- **Protocol spec first, code second.** Any cryptographic or data-flow change updates the protocol spec doc *before* implementation lands.
- **No silent fallbacks.** Load-bearing features fail loud, not degrade silently. (Inherited from homefit.)
- **No direct DB access.** All reads/writes go through enumerated SECURITY DEFINER RPCs at the data-access layer (mirror homefit's `api_client.dart` / `api.ts` pattern).
- **No third-party SDKs.** No analytics, no crash reporters, no tracking. Apple-native crash reports via App Store Connect only. The "What we store" public page is a marketing asset *because* the list is so short.

## Tech stack (planned)

Nothing is implemented yet. This is what v1.0 will be built on:

- **iOS app:** native Swift + SwiftUI (no Flutter — performance, privacy depth, and integration with Lock Screen / Action Button / Camera Control all favour native)
- **Min target:** iOS 17+, iPhone 12+ (Neural Engine A14+)
- **Camera:** AVFoundation (`AVCaptureSession`, `AVCapturePhotoOutput`, `AVAssetWriter` for video)
- **Face detection:** Vision (`VNDetectFaceRectanglesRequest`, `VNDetectFaceLandmarksRequest`)
- **Face embedding:** MobileFaceNet via CoreML (same model as homefit's pipeline, converted from TFLite)
- **Person segmentation:** Vision `VNGeneratePersonSegmentationRequest`
- **Crypto:** CryptoKit + Secure Enclave (P-256 keys, EncryptedKeychain)
- **Key escrow:** iCloud Keychain
- **Group keys (per-Click):** Signal-style group ratchet (reference design needed; possibly libsignal-swift)
- **Backend:** Supabase (Postgres + RLS + storage + edge functions + auth) — reusing homefit muscle memory. Encrypted blob storage is bytea or storage buckets with no server-side decrypt key.
- **Marketing site / status page:** Vercel
- **Subscriptions:** StoreKit 2 with Apple Family Sharing
- **Notifications:** APNs via Supabase edge functions
- **Crash reporting:** Apple-native via App Store Connect (no Sentry, no Firebase, no third-party SDKs)
- **Open-source licence:** Apache 2.0 or MPL 2.0 (decide at repo creation)

**Explicitly NOT in the stack:** Flutter, any third-party analytics or tracking SDK, any cloud face recognition service (AWS Rekognition / Azure Face / Google Cloud Vision), iCloud Photos as a sync surface (we write to the Photos library; we never sync from it).

## Key domain model

These are the principal nouns. Full semantics in [docs/FOUNDING_BRIEF.md §3-§4](docs/FOUNDING_BRIEF.md).

- **Family** — the paying principal. One family = one account. Roles: **Owner** / **Co-parent** / **Caregiver**. Multi-caregiver supported from v1.
- **Person** — a member of a Family with a face embedding. Adults *must* self-enrol (consent moment). Children are enrolled by a Family adult. Birth date drives the age-16 handover trigger.
- **Embedding** — 2048-byte face vector, E2EE with the Family's Secure Enclave key. The only biometric artefact ever persisted.
- **Premises** — a polygon a parent draws on a map (e.g. school grounds). Used as the sharing-graph scope for a Click. School-broadcast policy at the premises level is a B2B v2 feature.
- **Click** — a private circle of trusted parents bound to 1+ premises. Members consent to recognise each other's children *only inside* the attached premises. Multiple Clicks per premises are allowed (Class 3A + Class 3B + whole-school + sports-day can coexist). Unrestricted-scope Clicks are allowed with a stark warning.
- **Click membership** — gated by Pro subscription. Per-child per-Click sharing toggles. Open invite link is the default formation mechanic (mirrors WhatsApp group culture); admin-approval is an optional per-Click toggle.
- **Group key** — Signal-style ratcheted per-Click key. Rotates on every membership change. Revocation is **forward-immediate + forward-only**: future photos respect the new key within seconds; photos already in other members' Photos cannot be retroactively obscured. This is stated plainly in copy.
- **Capture** — a photo or video taken with myClick. Original frame is held in memory only, processed in-memory, and the obscured output is written to Apple Photos. The original is zeroed from memory immediately.
- **Normal Mode override** — per-capture toggle for solo shots that don't need obscuring (e.g. a still life of a birthday cake). Default is always-on.

## Conventions and ground rules

Inherited from homefit.studio unless explicitly overridden:

- **No emojis** in code, docs, or commits (unless Carl explicitly requests them in a specific output).
- **Markdown docs always start with a TOC** of anchor-linked headings.
- **Direct-to-main for spec docs**, branches for code (no spec doc lives unmerged in a worktree — they get lost).
- **Branch naming:** `feat/`, `fix/`, `chore/`, `docs/` prefixes. Ask Carl for the branch name at the start of substantive work.
- **No direct DB access** — all reads/writes go through enumerated SECURITY DEFINER RPCs.
- **No silent fallbacks** — load-bearing features fail loud.
- **No popups for entity creation** — mint defaults + navigate to detail + inline rename.
- **No exception-driven control flow** — idempotent APIs, state stamps, or RPCs.
- **Pull main after direct-to-main commits** so the files appear in Carl's working tree.
- **Numbered test lists after device installs**, scoped to what changed.
- **Ask before any device install or installable-artifact build.** Carl wants simulator/bench verification first. Never push to Carl's iPhone without explicit per-session permission.

myClick-specific:

- **Open-source by default.** Anything touching biometrics, crypto, or the capture pipeline is publicly auditable. No embarrassing hacks, no secrets in git history.
- **Protocol spec first, code second.** Update the spec doc *before* implementing any cryptographic or data-flow change.
- **Founder voice in user-facing copy.** Plain English, slightly warm, occasionally direct. Honest about limits.
- **Plain-English explanations to Carl.** He's a non-technical builder despite being capable of writing code — pitch architecture in plain-English story form, not file paths + symbol references. Sub-agent briefs and code comments stay technical.

## Immediate next steps

In rough sequence. Full detail in [docs/HANDOVER.md §6](docs/HANDOVER.md).

**Pre-engineering**
1. Carl shares the founding brief with Kat
2. Kat reads, marks up, returns with questions (~1 week)
3. Meeting 2: formal cofounder discussion + agreement draft
4. Sign cofounder agreement (Clerky template, ~$500)
5. Sign mutual NDA

**Project setup**
6. Trademark search + filings in launch jurisdictions (SA + EU + UK + AU + NZ + CA)
7. Domain registration: `myclick.app`, `myclick.camera`, `getmyclick.com`, variants
8. Apple Developer Program (Carl already has one from homefit; check if a new entity is needed)

**Brand identity sprint** (Carl + Kat, ~2-3 weeks)
9. Wordmark, icon mark, signature colour (NOT coral)
10. Voice guide, tagline final selection
11. Marketing site v0 (one-page splash)
12. App Store screenshot concepts

**Engineering kickoff**
13. Native Swift / SwiftUI Xcode project bootstrap
14. AVFoundation realtime camera pipeline prototype
15. Vision face detection + MobileFaceNet matching binding
16. Secure Enclave key generation + iCloud Keychain escrow
17. Public GitHub repo (private at first; planned public flip ~month 6)

**Legal kickoff** (parallel)
18. SA Information Regulator Responsible Party registration
19. DPIA consultancy engagement (~R50-90k)
20. Privacy lawyer engagement for PP / ToS / DPA (~R15-30k)
21. Outsourced DPO contract (~R60-90k/year)

## Origin

myClick was conceptualised in a single intensive design session on 2026-05-27, run as a structured "grill me" decision-tree workshop. It is a spin-out from **homefit.studio** (in repo `/Users/chm/dev/TrainMe/`), where the Safe Mode feature — geofenced bystander-blur for biokineticists in shared gym spaces — was the inspiration. Reuse muscle memory from that codebase where helpful (Supabase patterns, MobileFaceNet pipeline, brand discipline, ADR habit) — but myClick is a separate product with separate engineering, separate brand, separate cap table, separate cofounder.

The codename "Safe Mode Camera" used during workshop discussions in the homefit repo is retired. All new work uses **myClick**.
