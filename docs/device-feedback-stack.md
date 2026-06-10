# myClick — device feedback stack

> A running stack of Carl's on-device testing feedback, captured as he debugs the enrolment wave (and beyond) in his device session. We **stack** items here and **roll them out in one batch** when Carl calls it — not one-at-a-time. Each item carries the feedback, why it matters, a proposed UI + wording, and a status.

## Table of contents

1. [How this works](#how-this-works)
2. [Open items (to roll out)](#open-items-to-roll-out)
3. [Shipped](#shipped)

---

## How this works

- Carl sends feedback from device testing; it lands here as a numbered item.
- Each item gets a proposed approach (UI placement + wording where relevant) so it's review-ready.
- Nothing is built until Carl says **roll out** — then the whole stack ships as one batch (one branch / coordinated PRs).
- Status per item: **stacked** (logged, design proposed) → **approved** (Carl picked the approach) → **building** → **shipped**.

---

## Open items (to roll out)

### 1. Enrolled-people list — a standing "enrol only close family" responsibility note

**Status:** **SHIPPED — PR #199, on staging 2026-06-09 (awaiting device validation).** Locked: wording **C** (the firmer steward framing); the acknowledgment gate fires at the **first enrol attempt** and again on any material wording change (versioned); the note **persists as the standing footer** afterward. (Build detail: the footer may show a one-line distillation of C, with the full C on the acknowledgment sheet + the "Why only family?" expansion.)

**Feedback (2026-06-09).** On the enrolled-people list / card view, show a note to the effect of *"you should only enrol close family and your own children."*

**Why it matters.** Enrolling someone's face is not a neutral setting — it hands the enroller real power over how that person's biometric is used: when they become visible (or stay obscured) in other people's photos, and, in time, how they flow through Click streams. The note makes that stewardship explicit at the moment it's most relevant — the list of people you've taken on. It's the brand's honesty principle applied to the one screen where the responsibility is concentrated.

**Proposed UI.** A **calm, standing note** on the people list — not an alarm, not a blocking modal, no colour-coding (house rule). Two parts:
- A persistent one-line **footer caption** under the list, always visible so it reads as a standing norm rather than a one-time dialog that's dismissed and forgotten.
- The caption is **tappable** ("Why only family?") to expand the fuller rationale once, for anyone who wants the reasoning — keeps the list uncluttered while making the "why" available.
- **Versioned acknowledgment gate (Carl, 2026-06-09).** The user must **explicitly acknowledge** the note — an "I understand" sheet showing the full text — **at least once before enrolling**, and **again whenever the wording materially changes**. Implemented as a stored `acknowledgedResponsibilityVersion` compared against a `responsibilityNoteVersion` constant: when acknowledged `<` current, the sheet is shown and enrolment is gated until accepted. This makes it a real, re-consented attestation (POPIA-friendly), not a passive banner. (Open detail: gate at the *first enrol attempt* — recommended, only blocks the relevant action — vs on opening the people list.)
- **Then it stays — acknowledge AND persist.** After acknowledgment the note does **not** disappear; it remains as the persistent, UI-friendly **footer** above, a standing reminder. So the full behaviour is: forced acknowledgment once + on every change, *plus* an always-present calm footer.

Tone is a decision for Carl: a true **warning** (firmer) or a warm **guidance** note. The brand voice (plain, slightly warm, honest about limits) leans guidance; the wording options below cover both.

**Wording options** (pick one, or mix):

- **A — short standing footer (guidance):**
  > Enrol only your own children and close family. Holding someone's face is a responsibility — it shapes when they're recognised in photos taken around your Clicks.

- **B — fuller (guidance, names the future Click-stream stake):**
  > Enrol only close family and your own children. Adding a face means looking after their biometric: it decides when they stay visible in photos near your Clicks, and in time how they appear across Click streams. A trust, not just a setting.

- **C — warmer / more direct (warning lean):**
  > These are people's faces. Enrol only your own kids and close family — you become the steward of their biometric, governing where they're recognised now and how they flow through your Clicks later.

**Recommendation.** Standing footer using **A** (kept short on the list) + the tappable "Why only family?" expanding to **B**. Decide the tone (guidance vs warning) and which line.

---

### 2. People view — show the true capture count across variants (not just "10 looks")

**Status:** **SHIPPED — PR #205, on staging 2026-06-09 (awaiting device validation).**

**Feedback (2026-06-09, device).** After enrolling the base set (10 looks) plus a glasses-variant pass (another 10), the enrolled-people list still shows "10 looks on file" — it reports the grid size, not the actual number of captures, so a person with a glasses set is indistinguishable from one without.

**Why it matters.** Misleading; it under-reports what's enrolled. You can't see from the list that a glasses set exists, or how well-covered a person is.

**Proposed UI.** Make the people card **variant-aware**: show the real total plus the per-variant breakdown, not a fixed "10". e.g. *"20 captures — bare 10, reading glasses 10"*, or a cleaner one-liner / small chips ("Bare · Reading glasses"). The model already carries this (`EnrolledPerson.captures.count` for the total; `eyewearVariants` + per-variant counts for the breakdown). Open: exact phrasing/format, and whether to show per-set completeness (e.g. "glasses 7/10").

---

### 3. Targeted recapture — redo one set or one look, not the whole sequence

**Status:** **SHIPPED — PR #205, on staging 2026-06-09 (awaiting device validation).**

**Feedback (2026-06-09, device).** Recapture is all-or-nothing: re-enrolling redoes the entire sequence (every look, every set). You should be able to recapture just one thing — e.g. only the glasses set, or a single look within it.

**Why it matters.** Redoing 10+ looks to fix one is tedious and throws away good captures you wanted to keep.

**Proposed UI.** From the people card, **Recapture** opens a picker of *what* to redo: a specific **set** (base / a named variant like "reading glasses"), and within it optionally a single **look**. The per-look redo already exists inside an enrolment session (tap a thumbnail to redo just that cell); this exposes that choice at the re-entry point, so an existing person can be topped up surgically. Minimum: recapture-one-set (redo just the glasses pass, keep the base). Ideally also recapture-one-look-within-a-set. Open: how granular for v1.

**Related:** shares the variant-aware people view with item 2 — likely built together.

---

### 4. Enrolment review — keep the constellation layout + tap-to-expand-with-retake (not grid + scroll)

**Status:** **SHIPPED — PR #205, on staging 2026-06-09 (awaiting device validation).**

**Feedback (2026-06-09, device).** After capturing all the poses, the review shows a flat **grid** of the pictures, and you have to **scroll down** to find the glasses / sunglasses sets. It's clunky — the grid loses the spatial meaning the capture screen has, and stacking a grid per variant means scrolling to find anything.

**Proposed UI.** Keep the **geometrically-spaced constellation** (the same spatial layout as capture) for the review, not a flat grid. Variants become a **selector at the top** (Bare · Reading · Sunglasses) that switches which set's constellation is shown — not a scroll-down. **Tap a pose's thumbnail → it expands inline (below the picture) with a larger view + a "Retake" button** for that one pose (that pose, in the currently-selected variant). The Retake is item 3's targeted recapture, surfaced exactly where you review.

**Related — these three are one piece.** Items **2** (variant-aware count), **3** (targeted recapture), and **4** (constellation review + tap-to-retake) together describe a single **constellation-based, variant-aware enrolment review / people view**. Build as one coherent change. The same constellation + variant-selector + per-pose-retake serves both the in-session review and re-opening an enrolled person from the list.

---

## Shipped

Batch 1 (2026-06-09) — all four shipped to `staging`, awaiting Carl's device validation:

| # | Item | PR |
|---|---|---|
| 1 | Responsibility note + versioned acknowledgment gate (wording C) | [#199](https://github.com/carlheinmostert/myClick/pull/199) |
| 2 | Variant-aware capture count + per-set breakdown | [#205](https://github.com/carlheinmostert/myClick/pull/205) |
| 3 | Targeted recapture (one set / one look, preserve the rest) | [#205](https://github.com/carlheinmostert/myClick/pull/205) |
| 4 | Constellation review + variant selector + tap-to-expand + per-pose Retake | [#205](https://github.com/carlheinmostert/myClick/pull/205) |

(Item details remain above as the record of what was decided and built.)
