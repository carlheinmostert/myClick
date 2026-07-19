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

**myClick** is a native iOS camera and photo-processing app for two related user groups: parents who want to take photos of their kids in public without filming other people's children, and schools that run photography on their premises and currently spend hours manually cross-referencing consent spreadsheets and obscuring unconsented children. On-device face recognition keeps the recognised set visible; every other face is obscured with a configurable blur or icon. End-to-end encrypted biometrics, no cloud photo storage, photos go to Apple Photos (or to a chosen folder for institutional accounts).

The product is built around one primitive — **a Click**, a private circle of people who consent to recognise each other's children at specified places. A parent's family is one kind of Click. A class is another. A school's marketing-photo group is a third. Same primitive, four members or four hundred.

**Two surfaces, at launch:**
1. **Native iOS app** (Swift + SwiftUI) — the camera + Click management + Mode B import processing
2. **Marketing site** at `myclickapp.com` (recommended primary, pending trademark + domain clearance) — splash + privacy posture + open-source links

Web portal and Android come post-v1.0. Schools are a v1.0 user type, not v2.

## Current phase

**Early build.** Concept is locked and the iOS app is in active development, now consolidated into `myClick/ios/` (see [ADR-0003](docs/adr/0003-open-source-posture-private-working-public-mirror.md)) — `myClick` is the private working repo and `myclick-ios` is the public code mirror. In parallel, several non-engineering tracks remain upstream and partly pending; the founding brief v2 is drafted for Cat (proposed cofounder, pending). Key upstream actions:

1. Cat reads the founding brief and decides
2. Cofounder agreement signed (Clerky template) + mutual NDA
3. Trademark + domain clearance kicks off (myClick is conditional until cleared; the v1 backup name **Crew** is dropped — see [Brand](#brand); a new backup is TBD)
4. Brand identity sprint (Carl + Cat, ~2-3 weeks): wordmark, signature colour (NOT coral — that's homefit's), icon mark
5. **Closed-beta school recruitment** (newly elevated to Month 1 in v2 of the brief — Cat-led)
6. Engineering kickoff: Xcode project bootstrap, AVFoundation pipeline, Vision face detection

When a session opens in this repo for the first time, the right question to Carl is usually: *"Has Cat said yes? Are we at brand-sprint, school-recruitment, repo-bootstrap, or something else upstream?"* See [docs/myClick_founding_brief.md §17](docs/myClick_founding_brief.md) for the full sequence.

## Key documents

- **[docs/myClick_founding_brief.md](docs/myClick_founding_brief.md)** — the comprehensive brief addressed to Cat (v2, 2026-05-27). Full product context, the Click-as-universal-primitive model, schools-as-v1.0 thesis, both capture modes, equity offer, timeline, risks. **Single source of truth.** When the brief and CLAUDE.md disagree, the brief wins until CLAUDE.md is updated.

(An earlier `docs/HANDOVER.md` existed during v1 of the brief; it is deprecated and no longer maintained. Don't update it.)

## Brand

- **App name:** **myClick** (lowercase "my" + capital "C"; "MyClick" in formal/legal text)
- **Pool noun:** **a Click** (capital C) — e.g. "the Greenfield 3B Click", "join the Click"
- **Working name disclaimer:** myClick is conditional on attorney clearance of trademark + common-law marks in the six launch jurisdictions (SA, EU, UK, AU, NZ, CA).
- **Backup name: TBD.** The v1 brief proposed *Crew* as the fallback; the v2 trademark research found Crew unworkable — **US Reg. 4924848 (CREWAPP)** is registered in the exact classes we'd file under (9 + 42), Speramus's *Crew Messaging* is a 1M+ active-user incumbent, and two existing iOS camera apps already use "Crew" in their names. If myClick is blocked in clearance, we pick a new name; we don't fall back to Crew.
- **Domain shortlist** (verified available 2026-05-27): **`myclickapp.com`** (recommended primary), `getmyclick.com`, `joinmyclick.com`, `myclick.camera`. Taken / not recommended: `myclick.com` / `.io` / `.co` (domain investors), `myclick.app` / `.ai` (live unrelated businesses). **SA-specific risk:** `myclick.co.za` is held by SA business "360 Tech" since 2008 — common-law mark exposure that the attorney must evaluate.
- **Signature colour:** not yet selected. **Must not be coral** (`#FF6B35` is homefit's accent).
- **Tone:** plain English, slightly warm, occasionally direct. Honest about limits ("revocation is forward-only — we can't reach into anyone else's photos"). No marketing-speak.
- **Taglines under consideration:** *"Every click, only your people."* / *"For ours, not strangers."* / *"Take the photo. Skip the strangers."* / *"Your school, your families, your photos."*

## Architecture principles

- **Privacy is the product.** Wrong execution here = brand suicide. Every architecture decision optimises for "the company holding the servers cannot decrypt anything sensitive."
- **On-device first.** Face matching runs on the iPhone Neural Engine. Raw images of children's faces NEVER exist on the server. Mode A captured photos never leave the device unobscured.
- **Two postures, both honest.** *Mode A — in-app capture:* the guarantee is **no recoverable cleartext original ever persists** (see [ADR-0005](docs/adr/0005-capture-on-disk-posture.md); normative spec in the myclick-protocol repo, `PROTOCOL.md` §8). For frame-accessible capture (Flow A) the unobscured frame exists in memory only and is never written — the strongest form. For OS-owned capture pipelines (Flow B — Cinematic, ProRes, some slow-mo, a Live Photo's paired movie) where iOS hands us a finished file, the original is held as encrypted scratch (`NSFileProtectionComplete` + per-file key, excluded from backup), tracked in a durable review-set journal reconciled to empty on every launch, and crypto-shredded after obscuring. *Mode B — import processing:* myClick never keeps a copy of the imported original; we process in-memory and write the obscured version. Mode B is positioned as an *upgrade* to the school's existing manual touch-up workflow (where originals already exist on disk and unobscured photos regularly leak via manual error), not a *concession* on the Mode A guarantee. *Provenance, both modes:* every developed photo — captured or imported — additionally carries an identity-free in-file provenance stamp (EXIF + XMP, on-device only), the unified audit trail; see [ADR-0014](docs/adr/0014-unified-photo-provenance.md) and "Provenance stamp" in the domain model.
- **Recognition set is computed from photographer identity, never manually picked.** In both Mode A and Mode B, the signed-in photographer's accepted `can_capture` Click memberships filtered by active premises — plus unrestricted Clicks — define the recognition universe automatically. Mode A recomposes as premises change; Mode B resolves and freezes the union when the import batch starts. A viewfinder chip shows which Clicks are currently contributing in Mode A; post-shutter review allows per-capture Click exclusion.
- **Embeddings for matching; one encrypted crop sidecar per owned capture.** Embeddings remain the only biometric used for matching — 2048-byte face vectors, E2EE with Secure Enclave keys; iCloud Keychain handles escrow. Each owned enrolment capture additionally stores an encrypted aligned matcher-crop sidecar: on-device only, Enclave-wrapped per-file key, excluded from backup, crypto-shredded with its capture; local re-embedding on a model upgrade is a named use — see [ADR-0007](docs/adr/0007-encrypted-face-crop-sidecar.md). Raw frames of unconsented faces still never persist anywhere; enrolment frames are zeroed from memory after embedding extraction and sidecar sealing.
- **No persistent biometric for unconsented faces.** When the pipeline encounters a face it doesn't recognise, the embedding is computed in-memory only, used for the obscure-or-keep decision, and immediately zeroed. We don't build a database of children we don't have consent to remember. This is the POPIA s.11 / GDPR legitimate-interest hook that makes Mode B defensible.
- **Build our own camera.** Intercept-Apple-Camera is not feasible (iCloud sync timing kills the privacy story). myClick is the contextual camera parents reach for in public; not a replacement for Apple Camera in everyday solo use.
- **Fail-closed.** If the on-device pipeline can't decide whether a face is recognised or stranger, it obscures. Post-shutter review screen for photos; background scrub-review for video; review-by-grid for Mode B batches. **Context-aware obscure region (founder-approved 2026-07-08, amends the earlier "face-only obscuring"):** obscuring is WHOLE-BODY when the render is already softened — a person under depth-of-field, a fully-melted stranger, or a consent-excluded subject inside a softened destination render — because in a soft scene a whole-person melt reads natural, not aggressive; in a normal SHARP photo obscuring stays FACE-FOCUSED (the aggressive look we keep avoiding). The body is traced from the face via person-instance segmentation; fail-closed, coverage never shrinks below the face obscure (see `ObscureRegionPolicy` / `WholePersonObscurer`).
- **Open-source by default.** iOS app, server E2EE module, and the cryptographic protocol spec are publicly auditable. Publish auditable code and the protocol spec; develop privately (see [ADR-0003](docs/adr/0003-open-source-posture-private-working-public-mirror.md)) — no embarrassing hacks, no half-finished modules, no secrets in git history.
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

These are the principal nouns. Full semantics in [docs/myClick_founding_brief.md §3-§5](docs/myClick_founding_brief.md).

**Account-as-principal model.** One human = one account, always. There is no "Family" entity in the data model — what v1 of the brief called the family is just an account's first Click. The same account can be biometrically enrolled in some Clicks and authenticated-only in others; one account, many roles across many Clicks.

- **Account** — the principal. One human, one account. An account owns the human's biometric (if they chose to enrol) and any biometrics of dependents (children) they enrolled. Schools register accounts the same way (typically a shared `marketing@<school>` Apple ID).
- **Click** — the universal grouping primitive. A private circle of people who consent to recognise each other's children at specified premises. Your family is a Click. A class is a Click. A school's marketing-photo group is a Click. The first Click an account creates is often surfaced in UI as "your family" (for parents) or "your school's admin shell" (for schools); under the hood it's just a Click. Multiple Clicks per premises allowed.
- **Member** — an account's relationship to a Click. Has **three orthogonal attributes**:
  - `is_biometrically_enrolled` — is this person's face in the Click's recognition roster?
  - `can_capture` — does this person have rights to take photos under this Click? **Two-sided grant** — admin proposes, member must explicitly accept (legal correctness: admins can't drop people into biometric-processing roles without consent).
  - `is_admin` — does this person have governance rights (invite, remove, configure premises, set capturer ACL)?
  All three independent. E.g. a school marketing officer is `can_capture=true` + `is_admin=true` + `is_biometrically_enrolled=false` — she takes photos under the school Click but isn't herself in the recognition roster. A parent joining a class Click to opt their child in is `is_biometrically_enrolled=false` for themselves — they're authenticated-only, managing the child's membership without enrolling their own face.
- **Embedding** — 2048-byte face vector, E2EE with the account's Secure Enclave key. The only biometric artefact ever persisted. Embeddings for unrecognised faces (in either Mode A or Mode B) are computed in memory only and zeroed immediately after the obscure-or-keep decision.
- **Premises** — a polygon drawn on a map (e.g. school grounds). Used as the sharing-graph scope for a Click. Zero, one, or many per Click. Unrestricted-scope (always-on, anywhere) Clicks are allowed with a stark warning.
- **Capturer ACL** — the set of members with `can_capture=true` for a given Click. Controls **symmetric** (peer-cohort: all adult members can capture — family, class parent group) vs **asymmetric** (institutional: admin + admin-selected staff only — school photo group, marketing). Asymmetric ACL + opted-in-children roster is what makes the 800-parent school Click safe.
- **Group key** — Signal-style ratcheted per-Click key. Rotates on every membership change. Revocation is **forward-immediate + forward-only**: future photos respect the new key within seconds; photos already in other members' Photos cannot be retroactively obscured. Stated plainly in copy.
- **Mode A capture** — a photo or video taken with the myClick camera. Recognition set is the union of the photographer's `can_capture` Clicks filtered by active premises. Original frame is held in memory only, processed in-memory, obscured output written to Apple Photos. The original is zeroed immediately. This is Flow A; some OS-owned capture modes (Flow B) cannot avoid a brief encrypted on-disk original — see [ADR-0005](docs/adr/0005-capture-on-disk-posture.md). Viewfinder chip shows active Clicks; post-shutter review allows per-capture Click exclusion. The developed photo carries the identity-free provenance stamp (see Provenance below).
- **Mode B import** — a batch of externally-taken photos (DSLR shoot, old camera roll, AirDrop / WeTransfer delivery) imported into myClick. At batch start, the app automatically resolves and freezes the signed-in photographer's accepted `can_capture` union, filtered by active premises and including unrestricted Clicks; there is no manual Click picker. Processed in-memory; obscured output exported; original never retained; no persistent biometric created for unconsented faces. Replaces the manual spreadsheet-and-Photoshop workflow schools do today. The developed photo carries the **same** identity-free provenance stamp as Mode A — provenance is not a Mode-B-only feature (see Provenance below).
- **Provenance stamp** — every photo myClick develops (Mode A capture *and* Mode B import) carries a small, **identity-free** stamp written into the file's own metadata: obscuring mode, the full set of opaque Click UUIDs that contributed the recognition context (no names), kept/obscured face counts (recomputed at develop), develop timestamp, and app version. Written to BOTH EXIF `UserComment` (tag 0x9286) and a custom XMP namespace (`https://myclickapp.com/ns/provenance/1.0/`), baked into the JPEG bytes before Apple Photos via a metadata-only rewrite (no re-encode). On-device only — no server data-flow, no ledger. It is a **marker, not court-proof**: gracefully absent (never "tampered") wherever a downstream pipeline strips metadata; an optional per-photo signature is a no-migration XMP extension. An on-device, on-demand report reads the stamps back and resolves Click ids to names locally. See [ADR-0014](docs/adr/0014-unified-photo-provenance.md).
- **Normal Mode override (planned, not shipped)** — intended per-capture toggle for solo shots that do not need obscuring (e.g. a still life of a birthday cake). Current builds do not expose this control; until it ships, Help must not instruct users to find it.

## Conventions and ground rules

Inherited from homefit.studio unless explicitly overridden:

- **No emojis** in code, docs, or commits (unless Carl explicitly requests them in a specific output).
- **Markdown docs always start with a TOC** of anchor-linked headings.
- **Direct-to-main for spec docs**, branches for code (no spec doc lives unmerged in a worktree — they get lost).
- **Branch naming:** `feat/`, `fix/`, `chore/`, `docs/` prefixes. Ask Carl for the branch name at the start of substantive work.
- **Never assume the base branch — ask.** Don't default to branching off whatever happens to be checked out (often `main`). At the start of substantive work, confirm what to branch *from*: engineering/app code branches off `staging` (the feature-branch → staging flow), documents off `main`. `main` and `staging` have diverged substantially, so basing code work on `main` produces a huge, conflict-ridden diff that can't merge cleanly to `staging`. When in doubt about the base, ask Carl rather than guess.
- **No direct DB access** — all reads/writes go through enumerated SECURITY DEFINER RPCs.
- **No silent fallbacks** — load-bearing features fail loud.
- **Never make users fill in blank forms to create things.** Don't show an empty edit box + Save button. Instead: mint the entity immediately with a sensible default (e.g. "Member 7QF2", "New Click"), show it right away, and let the user edit the value **inline** — the value is displayed with an editable affordance (a dashed underline) and tapping it edits in place. Persist automatically; no explicit Save step where it can be avoided. Applies everywhere we capture data (enrolment, Click creation, premises, etc.). No popups for entity creation. *Enrolment example:* app bar reads "Enroll a Person"; the body shows a default name under a dashed underline; tapping it renames inline; there is no Save button.
- **No exception-driven control flow** — idempotent APIs, state stamps, or RPCs.
- **Pull main after direct-to-main commits** so the files appear in Carl's working tree.
- **Numbered test lists after device installs**, scoped to what changed.
- **Ask before any device install or installable-artifact build.** Carl wants simulator/bench verification first. Never push to Carl's iPhone without explicit per-session permission.
- **Waiting on a long build or test run — never poll with a foreground `sleep` loop.** The Bash tool blocks foreground `sleep`, so an `until ... sleep ... done` written inline gets shredded into meaningless one-off permission prompts (`Bash(break)`, `Bash([ -f "$L" ])`) that interrupt Carl and pollute `.claude/settings.local.json`. For a *single* "tell me when it's finished" wait, use Bash with `run_in_background` and an `until` loop — one completion notification, no prompt. Reserve the Monitor tool for *repeating* events (one notification per ERROR line, per CI step). Never accept "always allow" on a command containing a per-session scratchpad path: the rule embeds a session UUID and can never match again.

myClick-specific:

- **Open-source by default.** Anything touching biometrics, crypto, or the capture pipeline is publicly auditable. No embarrassing hacks, no secrets in git history.
- **The test bench is canonical on `main`.** `ios/testbench/` (runner, web harness, scripts) lives and is maintained on `main` like the docs — every bench change on a working branch syncs to `main` in the same session (decided 2026-07-05, after bench UI work was twice stranded on unmerged branches). App code is unchanged by this rule: it still follows feature-branch → staging.
- **Protocol spec first, code second.** Update the spec doc *before* implementing any cryptographic or data-flow change.
- **The triggering feature ships its own brand and protocol updates.** When a feature changes user-facing claims or positioning (brand spirit — the copy guide, public promises, the "what we store" page, the founding brief's claims) or the cryptographic / data-flow contract (`PROTOCOL.md`, the data model), those updates are part of *that feature's* scope and land *with* it, implemented by the same feature that triggered them. Never defer a brand-spirit or protocol change to a later sprint, and never split it into a separate track or issue — the feature that triggers the change owns and implements the change. (Extends "Protocol spec first, code second" to brand-spirit changes too.)
- **Founder voice in user-facing copy.** Plain English, slightly warm, occasionally direct. Honest about limits.
- **Plain-English explanations to Carl.** He's a non-technical builder despite being capable of writing code — pitch architecture in plain-English story form, not file paths + symbol references. Sub-agent briefs and code comments stay technical.
- **Documents live on `main`.** `main` is the canonical place we read documents — the founding brief, specs, ADRs, explainers, diagrams, and the Library all land on `main`. Commit docs direct to `main` (via a worktree off `main`, never the shared checkout). App/engineering code follows the feature-branch → staging flow; only documents go straight to `main`.
- **Every document has a home in the Library.** [docs/library/index.html](docs/library/index.html) is the central, self-contained reader (sidebar of grouped documents). When you create any new doc, add one line for it to [docs/library/library.json](docs/library/library.json) under the right group, then regenerate with `python3 scripts/build-library.py`. Never leave a document orphaned somewhere in the repo. The generator is the only step; the manifest is the source of truth for grouping.

## Immediate next steps

In rough sequence. Full detail in [docs/myClick_founding_brief.md §17](docs/myClick_founding_brief.md).

**Pre-engineering**
1. Carl shares the founding brief with Cat
2. Cat reads, marks up, returns with questions (~1 week)
3. Meeting 2: formal cofounder discussion + agreement draft
4. Sign cofounder agreement (Clerky template, ~$500)
5. Sign mutual NDA

**Project setup**
6. Trademark search + filings in launch jurisdictions (SA + EU + UK + AU + NZ + CA). Paid attorney engagement, given the SA common-law risk on `myclick.co.za` and live unrelated `myclick.ai` / `myclick.app` businesses to clear coexistence with.
7. Domain registration: `myclickapp.com` (primary), plus `getmyclick.com`, `joinmyclick.com`, `myclick.camera`
8. Apple Developer Program (Carl already has one from homefit; check if a new entity is needed)

**Brand identity sprint** (Carl + Cat, ~2-3 weeks)
9. Wordmark, icon mark, signature colour (NOT coral)
10. Voice guide, tagline final selection
11. Marketing site v0 (one-page splash with both parent and school stories)
12. App Store screenshot concepts (likely two variants: parent + school)

**Closed-beta school recruitment** (Cat-led, starts Month 1 in v2 — previously framed as v2.0 / month 9)
13. Cat-network + Carl-network outreach to SA private schools
14. Pitch as workflow tool (replaces photo touch-up pain), not as privacy tool
15. Offer: free Pro for the closed-beta school's parents + free school account
16. Target: one school committed by month 11 (kill criterion if not — fall back to chatty-mom recruitment)

**Engineering kickoff**
17. Native Swift / SwiftUI Xcode project bootstrap
18. AVFoundation realtime camera pipeline prototype (Mode A)
19. Vision face detection + MobileFaceNet matching binding
20. Secure Enclave key generation + iCloud Keychain escrow
21. Mode B import processing + batch UI (review-by-grid)
22. Public GitHub repo (private at first while founding brief contains Cat's offer terms; planned public flip ~month 6)

**Legal kickoff** (parallel)
23. SA Information Regulator Responsible Party registration
24. DPIA consultancy engagement (~R50-90k) — with the school workflow explicitly in scope
25. Privacy lawyer engagement for PP / ToS / DPA + school-DPA template (~R20-40k)
26. Outsourced DPO contract (~R60-90k/year)

## Origin

myClick was conceptualised across two intensive design sessions on 2026-05-27 — a structured "grill me" decision-tree workshop in the morning, and an architecture grilling in the evening that materially clarified the core model (Click as the universal primitive, capture-context-by-union from photographer identity, schools as a first-class v1.0 user). It is a spin-out from **homefit.studio** (in repo `/Users/chm/dev/TrainMe/`), where the Safe Mode feature — geofenced bystander-blur for biokineticists in shared gym spaces — was the inspiration. Reuse muscle memory from that codebase where helpful (Supabase patterns, MobileFaceNet pipeline, brand discipline, ADR habit) — but myClick is a separate product with separate engineering, separate brand, separate cap table, separate cofounder.

Founder: **Carl-Hein Mostert**. Proposed cofounder: **Cat Hermida** (parent, marketer, technically literate, in the right cultural community for the SA launch market).

The codename "Safe Mode Camera" used during workshop discussions in the homefit repo is retired. All new work uses **myClick**.

<!-- managed-issues:intake start -->
## Issue intake discipline (managed-issues)

During any working session in this repo, do not let new features/bugs/ideas
derail the task at hand. When something raised is a **distinct, scope-expanding
unit of work** (not a clarification, sub-step, or correction of the current task):

- Dispatch the **`manage-issues-intake` skill in a background sub-agent** to file
  it as a GitHub issue (rich, front-loaded body; **bare in TRIAGE** — no labels,
  no assignee), then carry on. Announce in one line ("Filed #N — parking it, back
  to X"). A one-word veto from Carl pulls it back (close the issue).
- Explicit triggers: **park / log / capture / "file an issue"**. Default **one
  issue per distinct item**; on a burst, **"park these as one"** bundles them
  into a single checklist issue.
- Never block the conversation to ask permission first: file + notice + continue.

The sweep (`manage-issues`) classifies and routes from there.
<!-- managed-issues:intake end -->
