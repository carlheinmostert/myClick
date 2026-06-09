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

**Status:** **APPROVED (Carl, 2026-06-09) — ready to build at roll-out.** Locked: wording **C** (the firmer steward framing); the acknowledgment gate fires at the **first enrol attempt** and again on any material wording change (versioned); the note **persists as the standing footer** afterward. (Build detail: the footer may show a one-line distillation of C, with the full C on the acknowledgment sheet + the "Why only family?" expansion.)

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

## Shipped

_(none yet — items move here as the batch ships)_
