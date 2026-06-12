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

**Status:** **SHIPPED — PR #205, on staging 2026-06-09 (awaiting device validation).** Code-review note (2026-06-11): the in-session variant set selector portion of this item did not actually land — the model banks per-set snapshots (`completedReviews`/`completedThumbnails`) but no view reads them, so after starting a variant pass the earlier sets are unviewable and unretakeable in-session. Carried into the next batch (see item 5 note and #164 trail); status stays SHIPPED for the parts that landed. The selector shipped in PR #217 (2026-06-11).

**Feedback (2026-06-09, device).** After capturing all the poses, the review shows a flat **grid** of the pictures, and you have to **scroll down** to find the glasses / sunglasses sets. It's clunky — the grid loses the spatial meaning the capture screen has, and stacking a grid per variant means scrolling to find anything.

**Proposed UI.** Keep the **geometrically-spaced constellation** (the same spatial layout as capture) for the review, not a flat grid. Variants become a **selector at the top** (Bare · Reading · Sunglasses) that switches which set's constellation is shown — not a scroll-down. **Tap a pose's thumbnail → it expands inline (below the picture) with a larger view + a "Retake" button** for that one pose (that pose, in the currently-selected variant). The Retake is item 3's targeted recapture, surfaced exactly where you review.

**Related — these three are one piece.** Items **2** (variant-aware count), **3** (targeted recapture), and **4** (constellation review + tap-to-retake) together describe a single **constellation-based, variant-aware enrolment review / people view**. Build as one coherent change. The same constellation + variant-selector + per-pose-retake serves both the in-session review and re-opening an enrolled person from the list.

---

### 5. Enrolment trigger — subject lock + clear-winner + dominance floor

**Status:** **SHIPPED — PR [#215](https://github.com/carlheinmostert/myClick/pull/215), on staging 2026-06-11 (awaiting device validation).** Dials as built: dominanceFloor 0.12, subjectTrackIoU 0.3, grace 1.5s, reacquire streak 6 — all TODO(tune-on-device).

**Origin (2026-06-11, code review batch 2 + design discussion).** The wave's subject-only gating picks "the subject" fresh every frame by prominence ("biggest face wins", 1.6x margin). It has no frame-to-frame memory, so a child stepping close to the lens mid-window *becomes* the subject by the pipeline's own rule and can be embedded and banked into the enrollee's profile (code-review finding 1). Segmentation/blur cannot fix this — they follow the same per-frame pick.

**Agreed design.** The capture trigger fires only when ALL THREE hold:
1. **Subject lock (new — the identity rule).** The face chosen when the harvest arms is tracked geometrically frame-to-frame (box continuity — a face cannot teleport at 30fps). Lock lost (occlusion, photobomber) -> any open window cancels and the trigger goes quiet until the locked subject is back as the clear subject. Geometry only: bystanders are still never embedded, not even to be rejected.
2. **Clear winner (built — the ambiguity rule).** The existing 1.6x relative dominance gate from slice b1; ambiguous frames keep failing closed.
3. **Dominance floor (new — the framing rule, Carl's proposal).** The subject must fill at least X% of the frame (person mask once b2's segmentation exists; face-box fraction until then). Makes background faces structurally ineligible and strengthens embeddings. X is a device-tuned dial ("80" is the conversational placeholder, not the calibrated value).

**Scope note for b2.** When the preview blur (b2, #193) lands, the same subject mask must also be applied to the review-snapshot crops — code-review finding 12 (bystander pixels in the wide context snapshots). Recorded here so b2's scope cannot miss it.

---

### 6. Review correction — proximity guard on the tapped face

**Status:** **SHIPPED — PR [#214](https://github.com/carlheinmostert/myClick/pull/214), on staging 2026-06-11 (awaiting device validation).** Shipped alongside: occlusion inference + seam threading, rear-camera yaw-sign fix, honest storage-failure outcomes, live roster refresh after teach, legacy-prune exemption, cell-protected capture cap (code-review findings 2/3/4/5/7/9/14).

**Origin (2026-06-11, code review batch 2).** In the "Who is this?" flow, if the tapped face fails Vision re-detection but another face sits inside the context crop, the service silently teaches the *nearest other face* to the chosen member (code-review finding 2) — the second path by which a bystander's biometric can be persisted.

**Proposed.** The re-detected face box must substantially overlap the face box the user actually tapped (IoU/containment threshold); otherwise refuse honestly — un-blur nothing, teach nothing, and say so ("Couldn't read that face — nothing was added to <name>'s profile."). Small, surgical; prerequisite (with item 5) for item 7.

---

### 7. Encrypted face-crop sidecar — see what's enrolled

**Status:** **approved (Carl, 2026-06-11) — awaiting "go" with the batch.** Decisions: (a) principle revision CONFIRMED — "embeddings only, never raw" becomes "embeddings + your own enrolment crops, encrypted, on-device, user-visible"; (b) **default-on**; (c) aligned matcher crop (as recommended); (d) re-embedding stored crops on a model upgrade is an **allowed use, to be named in the protocol**. **SHIPPED — PR [#217](https://github.com/carlheinmostert/myClick/pull/217), on staging 2026-06-11 (awaiting device validation).** Includes the item-4 in-session review set selector.

**Feedback (2026-06-11, Carl).** Now that we have an internal encrypted store, save a JPG of each face sample so the growing collection can be reviewed and bad or stale captures retaken.

**Why it matters.** You can't audit an embedding: today the roster is unreviewable, so a wrong or stale capture is invisible forever. Stored crops make the biometric set inspectable ("these are the 30 faces we hold for Lauren"), make staleness visible as kids grow, let the app re-embed on a future embedding-model upgrade instead of forcing full re-enrolment, and turn the person-card constellation into real pictures. It is also the recovery path for anything that ever slips the item 5/6 gates.

**Proposed design.** One encrypted JPG sidecar per `QualityCapture` — the tight aligned matcher crop only (~10-30 KB; the gallery shows exactly what the recognition system sees, nothing more). AES-GCM with a per-file key wrapped by the Secure Enclave; `NSFileProtectionComplete`; excluded from backup; never exported, never synced, never leaves the device; crypto-shredded the moment its capture is pruned, evicted, retaken, or the person deleted (1:1 lifecycle — no orphaned pictures). This deliberately revises "embeddings only, never raw": the PROTOCOL.md section, an ADR, and the brand-copy ("what we store") updates ship WITH this feature, per the triggering-feature-owns-its-updates rule. `QualityCapture` also gains `capturedAt` (needed for staleness regardless).

**Decisions for Carl:**
- (a) Confirm the principle revision ("embeddings only" -> "embeddings + your own enrolment crops, encrypted, on-device, user-visible").
- (b) Default-on (gallery as the transparency feature) or opt-in.
- (c) Crop scope: aligned matcher crop (recommended) vs wider context crop.
- (d) Is re-embedding stored crops on a model upgrade an allowed use, named in the protocol?

**Gate:** items 5 and 6 land first — we do not start persisting pictures while either bystander path is open.

---

### 8. Corrections vs occupied cells — evidence must beat the photo-score proxy

**Status:** **SHIPPED — PR [#219](https://github.com/carlheinmostert/myClick/pull/219), on staging 2026-06-11 (awaiting device validation).** Option **B** locked: a contested cell holds the best sweep capture AND the best taught correction (max-matching means recall only improves; bounded at <= 2 per cell; corrections keep the 0.50 bar). Requires the protocol §4.7 budget amendment (prune-best-per-cell -> per-cell {best sweep + best correction}), which ships with this build.

**Origin (2026-06-11, Carl's design probe).** The correction feature exists for faces that were NOT recognised — but if the failing look's grid cell is already occupied, the correction must beat the incumbent on the photo-quality composite to survive prune-best-per-cell. A posed sweep capture often outscores a candid real-life correction on photo quality, so the correction can be silently discarded in exactly the case where the incumbent is proven unrepresentative. Key observation: at teach time, every stored capture — including the cell incumbent — has just failed to clear the matching bar against the corrected face (that is why it was blurred). The correction is direct recognisability evidence; the photo score is only a proxy. Empty-cell corrections (the common, self-targeting case) are unaffected — they only need the 0.5 quality gate.

**Options:**
- **A — evidence wins:** a taught correction always replaces its cell's incumbent. Clean, bounded as today; risk: an edge-of-cell miss can evict an incumbent that still covers the cell centre.
- **B — contested cells hold both (recommended):** a cell may hold one sweep capture AND one best correction. Max-over-captures means recall only improves; bounded at <= 2 per cell; corrections keep the stricter 0.50 bar; nothing proven-useful evaporates. Requires a small protocol §4.7 budget amendment (prune-best-per-cell -> per-cell {best sweep + best correction}), shipped with the change per the triggering-feature rule.
- **C — status quo:** keep best-per-cell on photo score; revisit after the bench representativeness work (#87).

**Related:** spec §25 open dial "window selection / embedding-agreement check"; issue #87; the bench's photo-quality-vs-recognisability regression (spec §3).

**Approved UI (2026-06-11).** One face per constellation position, depth only where it exists:
- The **front card is always the enrolled sweep capture**; a taught correction in the same cell **peeks out behind it** (offset card edge — shape first; the single accent colour means 'taught' and nothing else).
- **Tap the stack -> expanded two-up view**: both pictures with provenance and dates ('Enrolled · 8 June' / 'Taught · 11 June'), per-picture actions — **Re-take** (re-records the pose into the sweep slot via targeted recapture) and **Remove** (discards the taught capture and crypto-shreds its sidecar; steward control).
- Corrections that filled an **empty** cell sit alone and look like any cell; their 'Taught' provenance shows on expand.
- The person-card breakdown line gains the taught count: 'bare 10 · reading glasses 10 · taught 3'.
- **Card-chips unification (Carl, 2026-06-11):** PersonDetailView's stacked one-section-per-set layout is replaced by the same variant **chip selector** used on the capture and in-session review screens — one constellation, chip-switched, with the targeted-Recapture affordance contextual to the selected chip. One gesture everywhere. (Note: taught cards all live on the Bare chip — corrections carry no variant name.)

Build note: the expanded view's Re-take uses the per-set scoped recapture (the single-pose pre-target collides with the mid-harvest recapture guard by design).

### 9. Matcher crops at strong poses are very tight — cosmetic fact or alignment flaw?

**Status:** **stacked (bench-gated — no decision needed yet).**

**Feedback (2026-06-11, device).** In the new sidecar gallery, the "Bare — down-right" crop cuts off the mouth and ears. Carl asks whether many captures are cropped this heavily.

**Answer (the cosmetic half).** Yes, by design: the gallery shows the exact eye-anchored aligned crop the embedding is computed from (decision (c) on item 7; protocol §4.8 stores nothing wider). Alignment centres and scales on the eye landmarks; at strong pitch/yaw the eye line shifts within the face, so the lower face falls outside the window. Down/diagonal/profile cells crop heavily; frontal cells look fuller. The display is honest and unchanged.

**The open question (the substantive half).** Eye-anchored 2D alignment is calibrated for near-frontal geometry. If it over-zooms at extreme poses, it discards facial area on exactly the cells that are already weakest (diagonals/profiles) — a recognition-quality issue, not cosmetics, surfaced only because the gallery made the matcher's input visible. **Bench experiment:** compare recognition on diagonal/profile probes between current alignment and a pose-aware margin (wider crop window as |yaw|/|pitch| grows), using the standard roster + the regression fixtures. If pose-aware margin wins, the change is in FaceAlignment (RecognitionKit) with a protocol-neutral footprint (the sidecar then naturally stores the improved crop).

**Related:** spec §3 (photo-quality vs recognisability), §25 open dials; the recognition-bench workflow; sidecar display rule (protocol §4.8) unchanged either way.

---

### 10. Gallery should show the wide picture with the dashed matcher-crop box (like the in-session review)

**Status:** **SHIPPED — PR [#230](https://github.com/carlheinmostert/myClick/pull/230), on staging 2026-06-11 (awaiting device validation — the blur dials are feel-loop territory).** Carl called the b2 wave: build blind, validate on device (the feel-loop tunes the dials).

**Feedback (2026-06-11, device).** Carl expected the person-card gallery to show the wider picture with the matcher crop marked as a dashed rectangle — the pattern he requested in batch 1 and which DID ship for the in-session review grid (#205). The gallery instead shows only the tight matcher crop.

**Why the difference.** The gallery can only show what is persisted, and the sidecar persists only the aligned matcher crop (item 7 decision (c) — recorded as the recommendation Carl did not object to, now being revisited on device evidence). The in-session review's wide snapshot lives in session memory only and is zeroed at teardown. The wider context box is also where bystander pixels can occur (code-review finding 12); persisting it unmasked would weaken protocol §4.8 ("never the full frame, never a wider context crop").

**Options:**
- **A — keep as is:** gallery = matcher crop; the wide+dashed view stays in-session only.
- **B — masked context crop, sequenced after b2 (recommended):** once the subject-only mask (slice b2, #193) exists, the sidecar stores the bystander-MASKED context crop + matcher-rect metadata; the gallery renders wide picture + dashed matcher box, identical to the review pattern. Protocol §4.8 amendment ships with it. b2 becomes the prerequisite.
- **C — unmasked context crop now:** same UI immediately, accepting interim bystander pixels in encrypted storage (advised against).

**Related:** item 7 decision (c); finding 12; slice b2 (#193, device-bound, not yet built); protocol §4.8.

Build note: ships b2 slice 1 (#193 — subject-only preview blur, box-based) and closes code-review finding 12 (masked snapshots) in the same wave. Dials: subjectBlurRadius 24, subjectRegionMargin 0.35, subjectEdgeFeather 0.12 — first guesses. The feather ramps inward, so nothing outside the subject region is ever sharper than the blur.

---

## Shipped

Batch 1 (2026-06-09) — all four shipped to `staging`, awaiting Carl's device validation:

| # | Item | PR |
|---|---|---|
| 1 | Responsibility note + versioned acknowledgment gate (wording C) | [#199](https://github.com/carlheinmostert/myClick/pull/199) |
| 2 | Variant-aware capture count + per-set breakdown | [#205](https://github.com/carlheinmostert/myClick/pull/205) |
| 3 | Targeted recapture (one set / one look, preserve the rest) | [#205](https://github.com/carlheinmostert/myClick/pull/205) |
| 4 | Constellation review + variant selector + tap-to-expand + per-pose Retake | [#205](https://github.com/carlheinmostert/myClick/pull/205) |

Batch 2 (2026-06-11) — shipped to `staging`, awaiting Carl's device validation. All merged on a local CI-equivalent gate (401-test integration run + 418-test sidecar run, 0 failures) — GitHub macOS runners were billing-blocked; CI re-validates on next push. Protocol PR myclick-protocol#4 and ADR-0007 landed first (spec-first). Item 8 merged through the now-hard CI gate (self-hosted runner, branch protection active); protocol myclick-protocol#5 landed first.

| # | Item | PR |
|---|---|---|
| 5 | Subject lock + dominance floor + recapture guards | [#215](https://github.com/carlheinmostert/myClick/pull/215) |
| 6 | Correction integrity + budget protection | [#214](https://github.com/carlheinmostert/myClick/pull/214) |
| 7 (+4 gap) | Encrypted face-crop sidecar + review set selector | [#217](https://github.com/carlheinmostert/myClick/pull/217) |
| — | Matcher qualifying-rank + tier-aware bench sweep (review findings 6/15) | [#213](https://github.com/carlheinmostert/myClick/pull/213) |
| 10 (+b2, finding 12) | Subject-only blur, masked snapshots, wide masked sidecars | [#230](https://github.com/carlheinmostert/myClick/pull/230) |
| 8 | Contested cells (two-seat budget) + stacked-peek gallery + card chips | [#219](https://github.com/carlheinmostert/myClick/pull/219) |

(Item details remain above as the record of what was decided and built.)
