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

_(updated as it lands)_

## Slice (c) — variant axis

_(updated as it lands)_

## Slice (d) — progressive enrolment (gated)

Blocked on the protocol-spec-first rule: the correction → quality-gate → append-to-owned write path must land in the public `myclick-protocol/PROTOCOL.md` before any code. The protocol repo is checked out locally; I will draft that entry as a PR in that repo (for your review) so (d) is unblocked when you wake. No (d) code until it's reviewed.

---

## Status board

| Slice | Branch | Build | Tests | PR | State |
|---|---|---|---|---|---|
| (a) coverage grid + UI | `feat/enrolment-coverage-grid` | clean | 76/76 | [#191](https://github.com/carlheinmostert/myClick/pull/191) | open for review |
| (b) subject-only capture | — | — | — | — | pending |
| (c) variant axis | — | — | — | — | pending |
| (d) progressive enrolment | — | — | — | — | gated on PROTOCOL.md draft |

Tracker epic: [#164](https://github.com/carlheinmostert/myClick/issues/164).

---

## What needs your eyes

1. **The diagonal dials** (targets ±0.34/±0.26, gates 0.20/0.12, harvest-prefers-diagonal) are first guesses — they want a real on-device pass to confirm a comfortable diagonal banks and a level profile doesn't get mislabelled.
2. Everything is on `staging` PRs awaiting your merge — nothing auto-merged.
3. The slice-(d) protocol entry is a crypto/data-flow contract draft — review it before any progressive-enrolment code.
