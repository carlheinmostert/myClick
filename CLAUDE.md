# myClick — Project Instructions

## Table of Contents

1. [What is this?](#what-is-this)
2. [Current phase](#current-phase)
3. [Key documents](#key-documents)
4. [Brand](#brand)
5. [Architecture principles](#architecture-principles)
6. [Tech stack](#tech-stack)
7. [Key domain model](#key-domain-model)
8. [Conventions and ground rules](#conventions-and-ground-rules)
9. [Immediate next steps](#immediate-next-steps)
10. [Origin](#origin)
11. [Findings and issues](#findings-and-issues)

---

## What is this?

**myClick** is a native iOS camera and photo-processing app for two user groups: parents who want photos of their own kids in public without capturing other people's children, and schools that run photography on their premises and today spend hours cross-referencing consent spreadsheets by hand. On-device face recognition keeps the recognised set visible and obscures every other face. Biometrics are end-to-end encrypted, there is no cloud photo storage, and photos go to Apple Photos (or to a chosen folder for institutional accounts).

Everything is built on one primitive — **a Click**, a private circle of people who consent to recognise each other's children at specified places. A family is a Click, a class is a Click, a school's marketing-photo group is a Click: same primitive, four members or four hundred. The surfaces are the iOS app and a marketing site; web portal and Android come post-v1.0. Schools are a v1.0 user type, not v2. Full product context is in the founding brief.

## Current phase

**Active build.** The iOS app is in continuous development in `myClick/ios/` — `myClick` is the private working repo, `myclick-ios` the public code mirror (see [ADR-0003](docs/adr/0003-open-source-posture-private-working-public-mirror.md)). The non-engineering tracks under [Immediate next steps](#immediate-next-steps) run upstream of the code at various stages; don't assume where any of them stands — ask Carl, or read [docs/myClick_founding_brief.md §17](docs/myClick_founding_brief.md).

## Key documents

- **[docs/myClick_founding_brief.md](docs/myClick_founding_brief.md)** — the comprehensive brief addressed to Cat (v2, 2026-05-27). Full product context, the Click-as-universal-primitive model, schools-as-v1.0 thesis, both capture modes, equity offer, timeline, risks. **Single source of truth.** When the brief and CLAUDE.md disagree, the brief wins until CLAUDE.md is updated.

(An earlier `docs/HANDOVER.md` existed during v1 of the brief; it is deprecated and no longer maintained. Don't update it.)

## Brand

- **App name:** **myClick** (lowercase "my" + capital "C"; "MyClick" in formal/legal text)
- **Pool noun:** **a Click** (capital C) — e.g. "the Greenfield 3B Click", "join the Click"
- **Working name disclaimer:** myClick is conditional on attorney clearance of trademark + common-law marks in the six launch jurisdictions (SA, EU, UK, AU, NZ, CA).
- **Backup name: TBD.** The v1 brief proposed *Crew* as the fallback; the v2 trademark research found Crew unworkable — **US Reg. 4924848 (CREWAPP)** is registered in the exact classes we'd file under (9 + 42), Speramus's *Crew Messaging* is a 1M+ active-user incumbent, and two existing iOS camera apps already use "Crew" in their names. If myClick is blocked in clearance, we pick a new name; we don't fall back to Crew.
- **Domain:** **`myclick.camera`** — registered and live. That is the real one; use it everywhere. The rest of the 2026-05-27 shortlist (`myclickapp.com`, `getmyclick.com`, `joinmyclick.com`) was availability research, never the pick. `myclickapp.com` was written up as the recommended primary in earlier drafts — it is not, and that recommendation should not be reinstated. Taken / not recommended: `myclick.com` / `.io` / `.co` (domain investors), `myclick.app` / `.ai` (live unrelated businesses). **SA-specific risk:** `myclick.co.za` is held by SA business "360 Tech" since 2008 — common-law mark exposure that the attorney must evaluate.
- **Signature colour:** **`#2F6BFF`** — a vivid royal blue, locked by Carl 2026-07-24. Deliberately distinct from iOS system blue (`#007AFF`), and it satisfies the standing constraints: **not coral** (`#FF6B35` is homefit's accent) and not teal. Wired as the app `AccentColor` and carried into the icon face features.
- **Tone:** plain English, slightly warm, occasionally direct. Honest about limits ("revocation is forward-only — we can't reach into anyone else's photos"). No marketing-speak.
- **Taglines under consideration:** *"Every click, only your people."* / *"For ours, not strangers."* / *"Take the photo. Skip the strangers."* / *"Your school, your families, your photos."*

## Architecture principles

- **Privacy is the product.** Wrong execution here = brand suicide. Every architecture decision optimises for "the company holding the servers cannot decrypt anything sensitive."
- **On-device first.** Face matching runs on the iPhone Neural Engine. Raw images of children's faces NEVER exist on the server. Mode A captured photos never leave the device unobscured.
- **Two postures, both honest.** *Mode A — in-app capture:* the guarantee is **no recoverable cleartext original ever persists**. Flow A (frame-accessible capture — a still, a clip, a Mode B import) obscures in memory first, so nothing unobscured ever reaches a system service. Flow B (OS-owned pipelines — Cinematic, ProRes, some slow-mo, a Live Photo's paired movie) hands us a finished file, so iOS's own scratch copy is moved into the encrypted pocket on ingest, journalled, and deleted — an exposure window of seconds. Both flows then behave identically: the unobscured source is held as ciphertext in the encrypted pocket for the whole Light-Table dwell, so a missed face can be re-rendered against the true source, and crypto-shredded on publish or discard — mechanism in [ADR-0005](docs/adr/0005-capture-on-disk-posture.md), retention governed by [ADR-0034](docs/adr/0034-video-and-live-photo-async-pocket-render.md), normative in `PROTOCOL.md` §8. *Mode B — import processing:* an imported photo is obscured in memory, and its original is sealed into the same encrypted pocket a captured photo uses — held for the Light-Table dwell, crypto-shredded on publish or discard. The original never leaves the device and never reaches Photos. Mode B is an *upgrade* to the school's existing manual touch-up workflow (where originals already sit on disk and leak via manual error), not a *concession* on the Mode A guarantee. Both modes additionally carry the identity-free provenance stamp — see the domain model.
- **Recognition set is computed from photographer identity, never manually picked.** In both Mode A and Mode B, the signed-in photographer's accepted `can_capture` Click memberships filtered by active premises — plus unrestricted Clicks — define the recognition universe automatically. Mode A recomposes as premises change; Mode B resolves and freezes the union when the import batch starts. A viewfinder chip shows which Clicks are currently contributing in Mode A; post-shutter review allows per-capture Click exclusion.
- **Embeddings for matching; one encrypted crop sidecar per owned capture.** Embeddings remain the only biometric used for matching — 2048-byte face vectors, E2EE with Secure Enclave keys; iCloud Keychain handles escrow. Each owned enrolment capture additionally stores an encrypted aligned matcher-crop sidecar, crypto-shredded with its capture; local re-embedding on a model upgrade is a named use. Crop ciphertext is mirrored to the server E2EE (owner-recoverable; the server never holds a decrypt key) and the local store is a cache — [ADR-0007](docs/adr/0007-encrypted-face-crop-sidecar.md), amended 2026-06-26. Raw frames of unconsented faces still never persist anywhere; enrolment frames are zeroed from memory after embedding extraction and sidecar sealing.
- **No persistent biometric for unconsented faces.** When the pipeline encounters a face it doesn't recognise, the embedding is computed in-memory only, used for the obscure-or-keep decision, and immediately zeroed. We don't build a database of children we don't have consent to remember. This is the POPIA s.11 / GDPR legitimate-interest hook that makes Mode B defensible.
- **Build our own camera.** Intercept-Apple-Camera is not feasible (iCloud sync timing kills the privacy story). myClick is the contextual camera parents reach for in public; not a replacement for Apple Camera in everyday solo use.
- **Fail-closed.** If the on-device pipeline can't decide whether a face is recognised or stranger, it obscures. Post-shutter review for photos; an async whole-clip render out of the pocket for video, with the clip shown in an explicit rendering state until it is safe to review; review-by-grid for Mode B batches. **Obscure extent is context-aware** (founder-approved 2026-07-08): WHOLE-BODY where the render is already softened — depth-of-field, a fully-melted stranger, a consent-excluded subject in a softened render — because in a soft scene a whole-person melt reads natural; FACE-FOCUSED in a normal SHARP photo, because a whole-body blur there reads aggressive. Body traced from the face via person-instance segmentation; coverage never shrinks below the face obscure (`ObscureRegionPolicy` / `WholePersonObscurer`; ADR-0039, ADR-0044).
- **Open-source by default.** iOS app, server E2EE module, and the cryptographic protocol spec are publicly auditable. Publish auditable code and the protocol spec; develop privately (see [ADR-0003](docs/adr/0003-open-source-posture-private-working-public-mirror.md)) — no embarrassing hacks, no half-finished modules, no secrets in git history.
- **Protocol spec first, code second.** Any cryptographic or data-flow change updates the protocol spec doc *before* implementation lands.
- **No silent fallbacks.** Load-bearing features fail loud, not degrade silently. (Inherited from homefit.)
- **No direct DB access.** All reads/writes go through enumerated SECURITY DEFINER RPCs at the data-access layer (mirror homefit's `api_client.dart` / `api.ts` pattern).
- **No third-party SDKs.** No analytics, no crash reporters, no tracking. Apple-native crash reports via App Store Connect only. The "What we store" public page is a marketing asset *because* the list is so short.

## Tech stack

- **iOS app:** native Swift + SwiftUI. Min target iOS 17+, iPhone 12+ (Neural Engine A14+).
- **Camera:** AVFoundation (`AVCaptureSession`, `AVCapturePhotoOutput`, `AVAssetWriter` for video)
- **Vision:** face detection (`VNDetectFaceRectanglesRequest`, `VNDetectFaceLandmarksRequest`) and person segmentation (`VNGeneratePersonSegmentationRequest`)
- **Face embedding:** MobileFaceNet via CoreML (same model as homefit's pipeline, converted from TFLite)
- **Crypto:** CryptoKit + Secure Enclave (P-256 keys, EncryptedKeychain); iCloud Keychain for key escrow
- **Backend:** Supabase (Postgres + RLS + storage + edge functions + auth). Encrypted blob storage is bytea or storage buckets with no server-side decrypt key.
- **Notifications:** APNs via Supabase edge functions
- **Subscriptions:** StoreKit 2 with Apple Family Sharing
- **Marketing site / status page:** Vercel
- **Crash reporting:** Apple-native via App Store Connect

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
  All three independent. E.g. a school marketing officer is `can_capture=true` + `is_admin=true` + `is_biometrically_enrolled=false` — she takes photos under the school Click but isn't herself in the recognition roster. Membership without enrolment is normal and expected (brief §4).
- **Embedding** — 2048-byte face vector, E2EE with the account's Secure Enclave key. The only biometric used for matching, and the only one that leaves the device for matching (see also the encrypted crop sidecar, [ADR-0007](docs/adr/0007-encrypted-face-crop-sidecar.md)). Embeddings for unrecognised faces (in either Mode A or Mode B) are computed in memory only and zeroed immediately after the obscure-or-keep decision.
- **Premises** — a polygon drawn on a map (e.g. school grounds). Used as the sharing-graph scope for a Click. Zero, one, or many per Click. Unrestricted-scope (always-on, anywhere) Clicks are allowed with a stark warning.
- **Capturer ACL** — the set of members with `can_capture=true` for a given Click. Controls **symmetric** (peer-cohort: all adult members can capture — family, class parent group) vs **asymmetric** (institutional: admin + admin-selected staff only — school photo group, marketing). Asymmetric ACL + opted-in-children roster is what makes the 800-parent school Click safe.
- **Group key** — Signal-style ratcheted per-Click key. Rotates on every membership change. Revocation is **forward-immediate + forward-only**: future photos respect the new key within seconds; photos already in other members' Photos cannot be retroactively obscured. Stated plainly in copy.
- **Mode A capture** — a photo or video taken with the myClick camera. Recognition set is the photographer's `can_capture` Clicks filtered by active premises (see Architecture principles). The frame is obscured in memory, and both the obscured render and the encrypted original are sealed into the pocket. Only the render ever reaches Apple Photos. The original stays sealed for the Light-Table dwell and is crypto-shredded on publish or discard — the same for Flow A and Flow B; see [ADR-0005](docs/adr/0005-capture-on-disk-posture.md) and [ADR-0034](docs/adr/0034-video-and-live-photo-async-pocket-render.md). Carries the provenance stamp (below).
- **Mode B import** — a batch of externally-taken photos (DSLR shoot, old camera roll, AirDrop / WeTransfer delivery) imported into myClick. At batch start the app automatically resolves and **freezes** the same identity-derived union as Mode A; **there is no manual Click picker**. Processed in memory; the obscured output is exported; the original is sealed into the same encrypted pocket a capture uses and crypto-shredded on publish or discard; no persistent biometric created for unconsented faces. Replaces the manual spreadsheet-and-Photoshop workflow schools do today. Carries the **same** provenance stamp as Mode A.
- **Provenance stamp** — every photo myClick develops (Mode A capture *and* Mode B import) carries a small, **identity-free** stamp written into the file's own metadata: obscuring mode, the opaque Click UUIDs that contributed the recognition context (no names), kept/obscured face counts, develop timestamp, app version. Written to both EXIF and a custom XMP namespace without re-encoding, on-device only — no server data-flow, no ledger. It is a **marker, not court-proof**: gracefully absent (never "tampered") wherever a downstream pipeline strips metadata. Exact containers, schema, and the on-device read-back report: [ADR-0014](docs/adr/0014-unified-photo-provenance.md).
- **Normal Mode override (planned, not shipped)** — intended per-capture toggle for solo shots that do not need obscuring (e.g. a still life of a birthday cake). Current builds do not expose this control; until it ships, Help must not instruct users to find it.

## Conventions and ground rules

Inherited from homefit.studio unless explicitly overridden:

- **No emojis** in code, docs, or commits (unless Carl explicitly requests them in a specific output).
- **Markdown docs always start with a TOC** of anchor-linked headings.
- **Direct-to-main for spec docs**, branches for code (no spec doc lives unmerged in a worktree — they get lost).
- **Branch naming:** `feat/`, `fix/`, `chore/`, `docs/` prefixes. Ask Carl for the branch name at the start of substantive work.
- **Never assume the base branch — ask.** Don't default to branching off whatever happens to be checked out (often `main`). At the start of substantive work, confirm what to branch *from*: work the iOS app consumes off the **active integration wave**, console-only work off `staging`, documents off `main` (see "Whatever ships together travels together" below). `main` and `staging` have diverged substantially, so basing code work on `main` produces a huge, conflict-ridden diff that can't merge cleanly to `staging`. When in doubt about the base, ask Carl rather than guess.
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
- **The test bench is canonical on `main`.** `ios/testbench/` (runner, web harness, scripts) lives and is maintained on `main` like the docs — every bench change on a working branch syncs to `main` in the same session (decided 2026-07-05, after bench UI work was twice stranded on unmerged branches). App code is unchanged by this rule: it still follows feature-branch → wave → staging.
- **One wave, one session.** The **wave board** runs Carl's work one Claude session at a time: a **wave** is one row on that board and is the whole context for that session, several sessions can be open at once each working a different wave, and every wave targets the branch it will merge into — an integration branch (`integ/<name>`) for app code, or the standing `staging` / `main` lane for docs and bench — which is shipping mechanics, a separate thing from the wave itself. Everything raised inside a wave is dealt with in that wave — finished, explicitly declared out of scope with a reason, or dropped — never quietly carried forward, so that closing a wave feels like finishing.
- **Whatever ships together travels together.** The **web console** is its own deployable — `scripts/deploy-console.sh` to Vercel, nothing to do with TestFlight — so the console and the RPCs only it calls target `staging` directly. **Anything the iOS app consumes, including the server changes it depends on, goes through the active integration wave.** The split is by deliverable, never by file extension: land a server function on `staging` that raises a new refusal while the Swift that renders it sits on the wave, and the build against `staging` hits the new error and shows the old message. That nearly shipped (settled 2026-08-05) — a photographer whose trial had ended would have been told "you're no longer a photographer for this Click", which is false, on the screen where they would have paid.
- **Protocol spec first, code second.** Update the spec doc *before* implementing any cryptographic or data-flow change.
- **The triggering feature ships its own brand and protocol updates.** When a feature changes user-facing claims or positioning (brand spirit — the copy guide, public promises, the "what we store" page, the founding brief's claims) or the cryptographic / data-flow contract (`PROTOCOL.md`, the data model), those updates are part of *that feature's* scope and land *with* it, implemented by the same feature that triggered them. Never defer a brand-spirit or protocol change to a later sprint, and never split it into a separate track or issue — the feature that triggers the change owns and implements the change. (Extends "Protocol spec first, code second" to brand-spirit changes too.)
- **Founder voice in user-facing copy.** Plain English, slightly warm, occasionally direct. Honest about limits.
- **Plain-English explanations to Carl.** He's a non-technical builder despite being capable of writing code — pitch architecture in plain-English story form, not file paths + symbol references. Sub-agent briefs and code comments stay technical.
- **Documents live on `main`.** `main` is the canonical place we read documents — the founding brief, specs, ADRs, explainers, diagrams, and the Library all land on `main`. Commit docs direct to `main` (via a worktree off `main`, never the shared checkout). App/engineering code follows the feature-branch → staging flow — through the active wave wherever the iOS app is involved; only documents go straight to `main`.
- **Every document has a home in the Library.** [docs/library/index.html](docs/library/index.html) is the central, self-contained reader (sidebar of grouped documents). When you create any new doc, add one line for it to [docs/library/library.json](docs/library/library.json) under the right group, then regenerate with `python3 scripts/build-library.py`. Never leave a document orphaned somewhere in the repo. The generator is the only step; the manifest is the source of truth for grouping.

## Immediate next steps

The non-engineering tracks running alongside the build. Sequence and detail in [docs/myClick_founding_brief.md §17](docs/myClick_founding_brief.md); check with Carl before assuming any of them has moved.

- **Cofounder** — Cat reads the founding brief and decides; cofounder agreement and mutual NDA follow.
- **Name and domains** — trademark search and filings across the six launch jurisdictions (SA, EU, UK, AU, NZ, CA), plus domain registration. Attorney-led, given the SA common-law risk on `myclick.co.za` and the live unrelated `myclick.ai` / `myclick.app` businesses to clear coexistence with.
- **Brand identity sprint** (Carl + Cat) — wordmark, icon mark, signature colour (NOT coral), voice guide, tagline, marketing site v0, App Store screenshots.
- **Closed-beta school recruitment** (Cat-led) — SA private schools, pitched as a workflow tool that replaces photo touch-up pain, not as a privacy tool.
- **Legal** — SA Information Regulator Responsible Party registration, DPIA consultancy (school workflow in scope), privacy lawyer for PP / ToS / DPA + school-DPA template, outsourced DPO.

## Origin

myClick was conceptualised across two design sessions on 2026-05-27 and is a spin-out from **homefit.studio** (repo `/Users/chm/dev/TrainMe/`), where the Safe Mode feature — geofenced bystander-blur for biokineticists in shared gym spaces — was the inspiration. Reuse muscle memory from that codebase where helpful (Supabase patterns, MobileFaceNet pipeline, brand discipline, ADR habit) — but myClick is a separate product with separate engineering, brand, cap table, and cofounder.

Founder: **Carl-Hein Mostert**. Proposed cofounder: **Cat Hermida**. The workshop codename "Safe Mode Camera" is retired; all new work uses **myClick**.

## Findings and issues

When something surfaces mid-session — a bug, a tangent, an idea, a scope-expanding unit of work — it comes back to Carl **in the conversation**. Do not file it as a GitHub issue. Carl's ruling:

> Findings come back into the conversation as stack items. If I want them to be deferred as issues, I will make a recommendation as such.

- A finding becomes a **stack item** on the current wave (the `wb-session-stack` skill), reflected back to Carl in the conversation.
- Issues are filed **only** when Carl says so. His "park it" / "log it" / "file an issue" is the trigger; nothing else is — not a session's own judgement that something is out of scope.
- This binds sub-agents too. A sub-agent returns findings in its report to its parent and never files an issue on its own initiative.
