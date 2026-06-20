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

**RESOLVED (2026-06-09):** Carl approved — "yes if blurred we are protected." §4.1 reworded in protocol [PR #3](https://github.com/carlheinmostert/myclick-protocol/pull/3) to allow subject isolation. (b) code still waits on: that PR merging, a dominance-margin value, and a device for the real-time preview blur. No (b) code written yet.

## Slice (c) — variant axis

**DONE — [PR #194](https://github.com/carlheinmostert/myClick/pull/194) → `staging` (CI green).** The variant axis was already built (#92); the missing **sunglasses trust tier** is now in, on Carl's classification call: an **`occludesEyes`** bit (not a typed enum — keeps free-text variant names). `QualityCapture` gains the bit (back-compat decode; only encoded when true). The matcher reads per-capture variant and holds an eyes-occluded template to a stricter **0.55** bar (vs the 0.40 base) — verified it can only ever *tighten* an occluded bar, never loosen anything (the safe direction). The variant pass gets an "eyes-covered" signal: the Sunglasses quick-pick self-declares it, with a toggle for custom names. MatcherTests 13/13 (incl. the worked example where a sunglasses near-hit at 0.50 loses to a bare hit at 0.45), full RecognitionKit suite 71 run / 0 failures. Protocol §7.1 tier added to [PR #3](https://github.com/carlheinmostert/myclick-protocol/pull/3). **One UX call left for you:** whether the "covers the eyes" toggle should also show on the Sunglasses/Reading quick-picks (currently they self-declare).

## Slice (d) — progressive enrolment (gated, + a real privacy conflict)

**Blocked on a policy decision ([#192](https://github.com/carlheinmostert/myClick/issues/192)), above the protocol-draft gate.** While drafting the protocol entry I found a direct conflict with **`PROTOCOL.md` §4.5 "no silent learning"** — *"we only process a child's face when you ask us to."* Progressive enrolment learns from field corrections, which §4.5 was written to forbid.

It is **not** the silent learning §4.5 bans (it's explicit user taps, learns from *failures* not silent successes, foreground + per-correction) — but it does add a second occasion of biometric processing beyond the periodic re-enrolment sweep §4.5 calls "the whole mechanism," and it grows the template set, which interacts with **§4.4**'s hard false-accept ceiling (≤0.1%).

**RESOLVED (2026-06-09):** Carl approved — "the lightroom operator can passively correct faces and update enrollment. This is not silent, it is deliberate." Encoded in protocol [PR #3](https://github.com/carlheinmostert/myclick-protocol/pull/3): §4.5 reworded to distinguish silent success-folding (still forbidden) from deliberate human correction (allowed), plus a new **§4.7** specifying the Mode A / Mode B surfaces and the encrypted write path. (d) code still waits on: that PR merging, and the **§4.4 budget detail** (the exact correction cap / prune-best-per-cell rule, bench-calibrated). No (d) code written yet.

---

## Status board

| Slice | Build | Tests | Artifact | State |
|---|---|---|---|---|
| (a) coverage grid + UI | clean | 76/76 | [PR #191](https://github.com/carlheinmostert/myClick/pull/191) | **CI green — merge-ready** |
| (c) variant trust tier | clean | 71 / 0 fail | [PR #194](https://github.com/carlheinmostert/myClick/pull/194) | **CI green — merge-ready** |
| protocol wave | — | — | [PR #3](https://github.com/carlheinmostert/myclick-protocol/pull/3) | §4.1 + §4.5/§4.7 + §7.1 — review/merge |
| (b) subject-only capture | — | — | [#193](https://github.com/carlheinmostert/myClick/issues/193) | **approved**; gated on protocol-merge + margin + device |
| (d) progressive enrolment | — | — | [#192](https://github.com/carlheinmostert/myClick/issues/192) | **approved**; gated on protocol-merge + §4.4 budget |

Tracker epic: [#164](https://github.com/carlheinmostert/myClick/issues/164).

---

## What needs your eyes (in priority order)

1. **Merge the two code PRs — both CI green:** [#191](https://github.com/carlheinmostert/myClick/pull/191) (a, coverage grid) and [#194](https://github.com/carlheinmostert/myClick/pull/194) (c, sunglasses tier).
2. **Review + merge protocol [PR #3](https://github.com/carlheinmostert/myclick-protocol/pull/3)** — encodes your three rulings (§4.1 subject isolation, §4.5/§4.7 deliberate correction, §7.1 variant tier). Merging it unblocks (b) and (d) at the contract level.
3. **(b) code** then needs a **dominance-margin value** and a **device** for the real-time preview blur.
4. **(d) code** then needs the **§4.4 false-accept budget detail** (the correction cap / prune-best-per-cell rule, bench-calibrated).
5. **(c) UX call:** should the "covers the eyes" toggle also show on the Sunglasses/Reading quick-picks (they self-declare today)?
6. **The (a) diagonal dials** (targets ±0.34/±0.26, gates 0.20/0.12) want an on-device tuning pass.

## Honest summary

Two slices shipped as **CI-green, merge-ready PRs** (a and c). Your three rulings turned the two privacy-contract conflicts into a drafted, reviewable protocol wave (PR #3); (b) and (d) are now cleanly gated on that merge plus small bench/device steps — no judgment calls left buried. The protocol-spec-first rule earned its keep this session: it caught **two real privacy conflicts** before any code shipped past them. Nothing was merged autonomously; nothing went near a device.
