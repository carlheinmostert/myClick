# Autonomous build log — 2026-06-09 (enrolment slices)

> Carl approved an unattended autonomous run: build out the enrolment spec, make the calls myself, and **record every decision here for review on waking**. Rule I set for the run: **everything lands as a PR for review — nothing is merged autonomously.** This is the running record.

## Table of contents

1. [Standing decisions for the run](#standing-decisions-for-the-run)
2. [Slice (a) — coverage grid + constellation UI](#slice-a--coverage-grid--constellation-ui)
3. [Slice (b) — subject-only capture](#slice-b--subject-only-capture)
4. [Slice (c) — variant axis](#slice-c--variant-axis)
5. [Slice (d) — progressive enrolment (gated)](#slice-d--progressive-enrolment-gated)
6. [Status board](#status-board)
7. [What needs your eyes](#what-needs-your-eyes)

---

## Standing decisions for the run

- **PRs, never merges.** Every slice is built on its own branch off `staging`, verified, and opened as a PR. I do not merge — you review and merge. Privacy-core review happens at your gate, as agreed.
- **Verify before PR.** Each slice must (1) `xcodegen generate`, (2) compile clean on the iOS Simulator, (3) pass the relevant tests, before I open the PR. No device installs (you hold that switch).
- **Own worktrees only.** All work in `.claude/worktrees/*`; the shared checkout is never touched.
- **Spec is law.** I follow `docs/superpowers/specs/2026-06-08-enrolment-coverage-variants-and-progressive-recognition-design.md`. Where the spec left a dial open, I pick a sensible starting value, mark it `TODO tune-on-device`, and record the choice here.
- **No colour-coding, no emojis in code**, house rules preserved (create-first naming, fail-loud, in-memory posture).

---

## Slice (a) — coverage grid + constellation UI

**PR [#191](https://github.com/carlheinmostert/myClick/pull/191) → `staging`.** Branch `feat/enrolment-coverage-grid`. Status: open for review.

### What I built
- Generalised `EnrolmentPose` from the six cardinal looks to a **diagonal-inclusive 3x3 grid**: added `upLeft / upRight / downLeft / downRight` (kept straight/left/right/up/down + smile).
- Reworked the linear slot strip into a **spatial constellation** — each look pinned at its true angle around the live face (`unitOffset`), empty cells as dashed placeholders, filled cells tappable to re-take, lock-in/recapture pulse via motion (no colour).

### Decisions I made (your dials to confirm)
- **Diagonal targets:** yaw ±0.34, pitch ±0.26 (a real turn-and-nod, a touch shy of the cardinal profiles). `TODO tune-on-device`.
- **Diagonal acceptance gates:** yaw 0.20 / pitch 0.12, **AND-ed across both axes** — so a level profile (no pitch) or a pure nod (no yaw) can't satisfy a diagonal; it banks as the cardinal instead. Set below the cardinal thresholds (turn 0.32 / nod 0.16) so a comfortable diagonal qualifies. `TODO tune-on-device`.
- **Harvest prefers a diagonal** over its overlapping cardinal when both are still needed and both accept the frame. *Rationale:* the diagonal is the more specific, representative cell — preferring it is precisely what fills the diagonal holes the bench saw stuck at ~0.33.
- **Constellation geometry:** cells sit on a ring at 0.74 of the half-extent so the centre (the face) stays clear; `smile` nudged just below centre so the two frontal cells (`straight`, `smile`) don't overlap. Pure layout knob.
- **Reverted two generated build files** (`BuildInfo.swift`, `BuildNumber.xcconfig`) the sub-agent's local build had rewritten — they auto-derive from git commit count and are marked "do not commit." Kept the PR to the three feature files only.

### Verification
- Clean simulator build (generic iOS Simulator, CI signing flags).
- **76 EnrolmentModelTests pass**, 0 failures.
- Not on a device — the constellation render + diagonal pose-matching need on-device validation (test list is in the PR body).

---

## Slice (b) — subject-only capture

**Deferred — needs a decision AND a device.** Two reasons it can't land autonomously:

1. **Protocol conflict ([#193](https://github.com/carlheinmostert/myClick/issues/193)).** Subject-only capture enrols the *dominant* face even when others are in frame, which means relaxing **`PROTOCOL.md` §4.1**'s "skip any frame with more than one face — we must never harvest the wrong child" gate. Whether dominant-face + blur is a safe-enough mitigation to relax that gate is your call (proposed mitigation: require a clear dominance margin; blur + never embed non-subjects; show the chosen subject). The §4.1 wording + the "we capture no one but your person" promise must change together.
2. **Camera-bound.** The headline is a real-time preview blur (sharp subject, blurred bystanders) — an AVFoundation/Metal compositing change the Simulator can't validate. Device session required.

No (b) code written.

## Slice (c) — variant axis

**Mostly already built on staging (the #92 work).** `QualityCapture.variant`, the additive glasses-pass plumbing (`activeVariant`, `beginVariant`, base-set guard, glare guidance) all exist. Because the matcher takes max-cosine over *every* embedding, eyewear variants already add recall with no threshold change.

**One piece remains, and it has a design gap (needs your call).** The spec's **sunglasses trust tier** (hold a sunglasses match to a stricter bar) needs the matcher to know a capture is "sunglasses-class" (eyes occluded). But `variant` is a **free-text user name** ("sunglasses", "shades", ...) with no trust class, so the matcher can't tell. Implementing the tier needs a small decision from you:
- a **typed variant kind** (none / readingGlasses / sunglasses) instead of/alongside the free-text name, or
- an **`occludesEyes` flag** set when the variant pass starts.

Then the matcher change is contained (per-capture variant threshold; sunglasses-class held to a stricter, bench-calibrated bar — a *safe* direction, it can only make recognition more conservative) and ships with a `PROTOCOL.md` §7 update. No (c) code written tonight — it waits on the classification decision.

## Slice (d) — progressive enrolment (gated, + a real privacy conflict)

**Blocked on a policy decision ([#192](https://github.com/carlheinmostert/myClick/issues/192)), above the protocol-draft gate.** While drafting the protocol entry I found a direct conflict with **`PROTOCOL.md` §4.5 "no silent learning"** — *"we only process a child's face when you ask us to."* Progressive enrolment learns from field corrections, which §4.5 was written to forbid.

It is **not** the silent learning §4.5 bans (it's explicit user taps, learns from *failures* not silent successes, foreground + per-correction) — but it does add a second occasion of biometric processing beyond the periodic re-enrolment sweep §4.5 calls "the whole mechanism," and it grows the template set, which interacts with **§4.4**'s hard false-accept ceiling (≤0.1%). So it needs your policy call (reword §4.5 to carve explicit-correction-learning in?) and a budget answer (how corrected captures stay within §4.4) before any protocol draft or code. I deliberately did **not** draft the protocol entry — drafting it would presume the answer.

---

## Status board

| Slice | Build | Tests | Artifact | State |
|---|---|---|---|---|
| (a) coverage grid + UI | clean | 76/76 | [PR #191](https://github.com/carlheinmostert/myClick/pull/191) | **open for review (merge when happy)** |
| (b) subject-only capture | — | — | [#193](https://github.com/carlheinmostert/myClick/issues/193) | decision + device needed (PROTOCOL §4.1) |
| (c) variant axis | — | — | tracker note | mostly built; sunglasses tier needs a design call |
| (d) progressive enrolment | — | — | [#192](https://github.com/carlheinmostert/myClick/issues/192) | **privacy conflict — your decision (PROTOCOL §4.5)** |

Tracker epic: [#164](https://github.com/carlheinmostert/myClick/issues/164).

---

## What needs your eyes (in priority order)

1. **PR [#191](https://github.com/carlheinmostert/myClick/pull/191)** — slice (a), built + 76 tests green, ready to merge to `staging`. Nothing auto-merged.
2. **[#192](https://github.com/carlheinmostert/myClick/issues/192) — the (d) privacy conflict (PROTOCOL §4.5).** The most important one: progressive enrolment vs "no silent learning". Your policy call gates all of slice (d).
3. **[#193](https://github.com/carlheinmostert/myClick/issues/193) — the (b) conflict (PROTOCOL §4.1).** Relaxing exactly-one-face for subject-only capture; also needs a device for the preview blur.
4. **Slice (c) sunglasses classification** — typed variant kind vs an `occludesEyes` flag. Small call that unblocks the one remaining (c) piece.
5. **The slice-(a) diagonal dials** (targets ±0.34/±0.26, gates 0.20/0.12, harvest-prefers-diagonal) are first guesses — they want an on-device pass to confirm a comfortable diagonal banks and a level profile isn't mislabelled.

## Honest summary

I drove slice (a) all the way (clean build, 76 tests, PR). The other three each hit a point that genuinely needs **you** — two of them are real **privacy-contract conflicts** the protocol-spec-first rule was designed to catch, one is a design call, one needs a device. Rather than bulldoze privacy/design judgment autonomously, I shipped the clean slice and turned the rest into four sharp, board-tracked decisions. Clear those (a few minutes each) and the remaining builds are fast and unambiguous.
