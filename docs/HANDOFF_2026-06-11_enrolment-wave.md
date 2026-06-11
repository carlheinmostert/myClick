# Handoff — Enrolment wave (spec → built → feedback batch 1 shipped) — 2026-06-11

> For the next fresh session picking up **Enrolment**. The entire enrolment redesign is **specced, built, CI-green, and merged to `staging`** (tip at close: `86bbb1c`), and Carl's first device-feedback batch is shipped on top of it. **Nothing here is device-validated yet** — Carl deploys staging builds from a *separate parallel session* (the Light Table session owns the phone pipeline) and sends feedback back. Your job is the loop in section 5: stack his feedback, present it as a simple list, build the batch on "go", merge CI-green to staging. Read the consolidated spec before touching anything — it is the single source of truth and Carl explicitly does not want enrolment knowledge scattered across documents.

## Table of contents

1. [Where things stand](#1-where-things-stand)
2. [The documents that matter](#2-the-documents-that-matter)
3. [What is on staging (the built wave)](#3-what-is-on-staging-the-built-wave)
4. [The dials — every tunable awaiting device/bench validation](#4-the-dials--every-tunable-awaiting-devicebench-validation)
5. [The working agreement with Carl (the feedback-stack loop)](#5-the-working-agreement-with-carl-the-feedback-stack-loop)
6. [What is NOT built](#6-what-is-not-built)
7. [Build/verify recipe + gotchas](#7-buildverify-recipe--gotchas)
8. [Issue + protocol state](#8-issue--protocol-state)

## 1. Where things stand

One long session (2026-06-08 → 06-09) took enrolment from a bench investigation ("why isn't Lauren's profile recognised?") through a consolidated design spec, three protocol amendments, five built slices, and Carl's first device-feedback batch — all merged to `staging`:

- **The spec** consolidates ALL enrolment design into one document (Carl's explicit instruction: one doc, no reference-chasing). The old Guided-enrolment and Capture-quality specs are deprecation stubs pointing into it.
- **Built slices (all CI-green, merged):** (a) diagonal-inclusive coverage grid + spatial-constellation capture UI (#191); (c) sunglasses trust tier via `occludesEyes` (#194); (d1) progressive-correction write-path core (#196); (d2) review-screen "who is this?" correction UI (#197); (b1) subject-only dominant-face gating (#198).
- **Feedback batch 1 (all shipped):** the biometric-responsibility note + versioned acknowledgment gate (#199), and the variant-aware constellation review — true capture counts, targeted recapture, tap-to-expand + per-pose Retake (#205).
- **Protocol** (public repo `/Users/chm/dev/myclick-protocol`, on its `main`): §4.1 subject isolation, §4.5 silent-vs-deliberate learning, §4.7 deliberate-correction enrolment (with the three-way budget), §7.1 variant-aware recognition tier.
- **Carl's three policy rulings are settled** — do not re-litigate: (1) deliberate lightroom/review correction is NOT silent learning (it's the explicit "ask"); (2) blurred-and-never-processed bystanders satisfy the wrong-child guarantee (subject isolation may relax exactly-one-face); (3) corrected captures are budgeted **all three ways** (prune-best-per-cell + hard cap 30 + stricter contribution).

## 2. The documents that matter

| Doc | Where | What |
|---|---|---|
| **Consolidated enrolment spec** | `docs/superpowers/specs/2026-06-08-enrolment-coverage-variants-and-progressive-recognition-design.md` (main; Library → Specs & plans, badge "consolidated") | THE single source of truth: coverage grid (angle × variant), roll/orbit choreography, capture-quality score, best-of-window harvest, constellation UI, subject-only capture, variant tiers, progressive enrolment, data model, privacy posture, device-test plan. 26 sections + 3 SVG mockups. |
| **Device feedback stack** | `docs/device-feedback-stack.md` (main; Library → Product & UX, badge "live") | The running stack of Carl's device feedback + the batch-1 shipped record. THE mechanism — see section 5. |
| **Autonomous build log** | `docs/autonomous-build-log-2026-06-09.md` (main; Library → Process & archive) | Every decision made during the unattended build run: the dials picked, the two protocol conflicts caught, per-slice verification. |
| **PROTOCOL.md** | `/Users/chm/dev/myclick-protocol/PROTOCOL.md` (separate public repo, its `main`) | §4.1/§4.5/§4.7/§7.1 as amended. **Gotcha:** sub-agents keep reading a stale local clone and reporting the amendments "missing" — `git fetch origin main` there first; they ARE on main. |

## 3. What is on staging (the built wave)

In merge order, each what-it-does in one line:

1. **#191 (a) Coverage grid + constellation.** `EnrolmentPose` grew 4 diagonals (`upLeft/upRight/downLeft/downRight`, 10 cells total) — combined yaw+pitch targets, AND-ed gates, harvest prefers a diagonal over its overlapping cardinal (this is what fills the bench's stuck-at-0.33 diagonal holes). Capture UI = thumbnails pinned at their true angle around the live face (`unitOffset`), dashed placeholders for gaps, pulse = motion not colour.
2. **#194 (c) Sunglasses trust tier.** `QualityCapture.occludesEyes` (one bit, user-declared at variant-pass start — Sunglasses quick-pick pre-sets it ON, Reading OFF, toggle shown on quick-picks too per Carl). Matcher holds eyes-occluded templates to **0.55** vs 0.40 base; only ever tightens.
3. **#196 (d1) Correction write-path core.** `QualityCapture.isCorrection` provenance bit; matcher strictest-bar composition (`max(base, occluded?, corrected?)` → corrected = **0.50**, corrected+occluded = 0.55); `RosterStore.appendCorrection` — existing-person-only (throws `UnknownPersonError`, can never mint), quality gate ≥0.5 (throws `CorrectionQualityError`), prune-best-per-cell + cap 30.
4. **#197 (d2) Review correction UI.** Tap an obscured face on post-shutter review → "Who is this?" → existing-members-only picker → un-blurs in that photo (always) + teaches the profile via d1 (only if the crop clears the gate; refusal surfaces honestly: "too blurry to add to <name>'s profile"). Crop is a local zeroed right after embed — never to disk.
5. **#198 (b1) Subject-only gating.** Replaces exactly-one-face: `subjectFace(among:)` picks the dominant face (prominence = size × (1 + 0.25·centrality)) only if it leads the runner-up by **1.6×** (strict per Carl); ambiguous → frame skipped fail-closed. Geometry only — bystanders are never embedded.
6. **#199 (feedback 1) Responsibility note.** `ResponsibilityNote` (wording C, version 1) + `AppSettings.acknowledgedResponsibilityVersion`; gate fires at the first enrol attempt (+ again on version bump); persistent tappable footer on the people list.
7. **#205 (feedback 2+3+4) Variant-aware constellation review.** `EnrolledPerson.captureSets` (per-set breakdown "bare 10 · reading glasses 10" on the list + card); `scopeRecapture(existing:variant:)` re-records ONE set preserving the rest; review keeps the constellation with a variant selector + tap-to-expand + per-pose Retake; per-variant review snapshots zeroed on every teardown path.

## 4. The dials — every tunable awaiting device/bench validation

All first-guesses, all constants, none validated on a phone or the bench. When Carl reports recognition/capture feel, these are the levers:

| Dial | Value | Where | Validate on |
|---|---|---|---|
| Diagonal targets (yaw, pitch) | ±0.34, ±0.26 | `EnrolmentModel.diagonalYawTarget/PitchTarget` | device |
| Diagonal acceptance gates | 0.20 / 0.12 (AND-ed) | `EnrolmentModel.diagonalYawGate/PitchGate` | device |
| Occluded (sunglasses) match bar | 0.55 | `Matcher.defaultOccludedThreshold` | **bench** |
| Corrected match bar | 0.50 | `Matcher.defaultCorrectedThreshold` | **bench** |
| Correction quality gate | 0.5 | `RosterStore` (enrolment accept threshold) | bench |
| Per-person capture cap | 30 | `EnrolledPerson` budget constant | bench |
| Dominance margin (subject-only) | 1.6× (strict per Carl; tune DOWN if a close-up subject won't bank) | `EnrolmentModel.defaultDominanceMargin` | device |
| Prominence centrality weight | 0.25 | `EnrolmentModel.prominenceCentralityWeight` | device |
| Base match threshold | 0.40 — **do not lower** (strangers/reflections score 0.25–0.35) | `Matcher.defaultThreshold` | settled (#104) |

Bench workflow: the `myclick-workbench` skill (roster export from device → `ios/testbench/fixtures/roster.json`, photos → `ios/testbench/input/`, `spin-workbench.sh --pull --run`). Recognition quality = enrolment quality; re-capture beats threshold-tuning.

## 5. The working agreement with Carl (the feedback-stack loop)

**This is the standing mechanism — Carl said "we will use this for the foreseeable future":**

1. Carl tests on his iPhone via a **separate session** (the Light Table session deploys staging builds; this session does NOT push to the phone).
2. Each piece of feedback → log it in `docs/device-feedback-stack.md` (item number, the feedback verbatim-ish, why it matters, a proposed UI/approach, status), commit direct to main, rebuild the Library.
3. **Present the stack back as a simple list** (a small table: #, item, status, decision) after every addition — Carl asked for this explicitly.
4. Items needing a decision get options; Carl picks; status → approved.
5. On **"go" / "roll out"**: build the WHOLE batch (group related items into coherent PRs — batch 1 was two PRs: item 1 alone, items 2+3+4 as one feature), CI-green, **merge to staging without asking** (Carl: "do you need permission to merge?" — no; CI-green merges freely, privacy review happens at the staging→main promotion gate), flip the stack statuses to SHIPPED with PR links.

Other standing rules in force here: own worktree always (multi-session repo — never touch the shared checkout); plain-English explanations to Carl; no colour-coding; no emojis; docs direct to main + Library registration; the spec is law — and per CLAUDE.md, a feature that changes the protocol or brand claims ships those updates itself.

## 6. What is NOT built

- **(b2) Subject-only preview blur** — the real-time "blur everyone but the subject" in the enrolment viewfinder (spec §10). The gating logic (b1) is in; the blur is an AVFoundation/Metal preview-compositing job that the **simulator cannot validate** — needs a device session. Decision #193 already approves it; protocol §4.1 already covers it.
- **Mode B lightroom correction surface** — d2 covers Mode A post-shutter review; the Mode B batch-grid equivalent (protocol §4.7 names both) has no UI yet.
- **Device + bench validation of everything in section 3/4** — the standing caveat. The constellation render, diagonal banking, subject-only behaviour with a real bystander, the correction flow end-to-end, and all four recognition thresholds.
- **Smile cell's fate** (bench experiment, spec §21/§25), **grid density** (open dial), **cross-account correction learning** (deferred — E2EE boundary).

## 7. Build/verify recipe + gotchas

- **Always:** own worktree off `origin/staging`; `cd ios && xcodegen generate` BEFORE any build (the `.xcodeproj` is generated + git-ignored; stale = "cannot find type in scope").
- **Simulators:** this Mac has iPhone 17-series only (NO iPhone 15 Pro) — `-destination 'platform=iOS Simulator,name=iPhone 17'`. CI signing flags: `CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="-" CODE_SIGN_ENTITLEMENTS="$PWD/CI/Tests.entitlements"`.
- **CI** (the merge gate): GitHub Actions, Xcode 16.2, iPhone 15 Pro/17.5 sim, 11 Vision/CoreML tests quarantined. Suite was ~371+ green at close. Merge pattern that works: poll `gh pr checks N`, merge on pass.
- **`BuildInfo.swift` / `BuildNumber.xcconfig` regenerate on every build — NEVER commit them** (stage only intended files; the xcconfig literally says "do not commit").
- **Sub-agents get OOM-killed on long build-heavy runs** (it happened twice on the #205 feature). Their worktree WIP survives — assess the diff, finish directly rather than relaunching big agents. Prefer tightly-scoped agents; run `swift test` in `ios/RecognitionKit` for fast low-memory validation instead of full `xcodebuild test` where possible.
- **SourceKit diagnostics in this harness are noise** ("No such module 'UIKit'", phantom missing members) — trust `xcodebuild`/CI, verify symbols by grep.
- **Stale protocol clone:** before citing PROTOCOL.md, `git -C /Users/chm/dev/myclick-protocol fetch origin main`; read from `origin/main`.

## 8. Issue + protocol state

- **#164** — the implementation tracker epic (board: Managed Issues — myClick). Carries the full status comment trail.
- **#192** (d vs §4.5) and **#193** (b vs §4.1) — both RESOLVED by Carl, rulings recorded in comments; protocol PR myclick-protocol#3 merged.
- **#92 / #86 / #42 / #125** — closed as folded into the consolidated spec.
- **#87** (act on set-level representativeness), **#88** (Smile cell), **#98** (still-path crop mismatch) — open, linked to the spec's open dials.
- Protocol repo: `docs/enrolment-correction-and-subject-only` branch merged via PR #3; §4.1/§4.5/§4.7/§7.1 live on its main.

**First moves for a fresh session:** read the consolidated spec (section 2), read the feedback stack, check `gh pr list`/`#164` for anything in flight, then wait for (or process) Carl's next device feedback per the section-5 loop.
