# Slice 6 — Mode B (school import) kickoff handover

> A fresh-session starting point for building Slice 6. The social foundation is live in production; this doc says where we are and how to begin Mode B without re-deriving context.

> **SUPERSEDED 2026-07-10 — historical handover only.** The manual single-Click picker described below is no longer authoritative. Mode B now automatically resolves the signed-in photographer's accepted, premises-scoped `can_capture` union (including unrestricted Clicks) and freezes it at batch start; there is no manual picker. See `myclick-protocol` §7.9 / [PR #11](https://github.com/carlheinmostert/myclick-protocol/pull/11), `CLAUDE.md`, and the current founding brief. The original handover text is preserved below as history.

## Table of contents

1. [Where we are (2026-06-22)](#where-we-are-2026-06-22)
2. [What Slice 6 is — Mode B](#what-slice-6-is--mode-b)
3. [What to reuse vs what is new](#what-to-reuse-vs-what-is-new)
4. [The design surface to brainstorm first](#the-design-surface-to-brainstorm-first)
5. [Rails for the next session](#rails-for-the-next-session)
6. [Suggested first move + skills](#suggested-first-move--skills)
7. [Pointers](#pointers)

---

## Where we are (2026-06-22)

The **entire Clicks social foundation (Slices 2–4) plus the UX wave is LIVE IN PRODUCTION** — backend (Supabase prod `wmfunnzchykqkkeuqmev`, migrations 0006–0033) and code (git `main`). It got there through an adversarial **pre-production privacy gate** that caught and forced fixes for two real holes (a guardianship consent-bypass and a revocation flaw) before promotion. Do not re-explain that history — it is captured in the memory file [[project_clicks_ux_wave2_2026_06_21]] and in the migrations + ADRs. The recognition engine is device-proven across two real accounts (the first cross-account capture, [[project_first_real_capture_2026_06_21]]).

Open, NOT part of Slice 6 (don't fold them in): three stacked feature issues for a later `/manage-issues` sweep — [#360](https://github.com/carlheinmostert/myClick/issues/360) (auto-sync local-only enrolments), [#361](https://github.com/carlheinmostert/myClick/issues/361) (offline own-family recognition), [#362](https://github.com/carlheinmostert/myClick/issues/362) (drill-down notifications; design spec already on `main` at `docs/superpowers/specs/2026-06-22-drill-down-notifications-design.md`). Slice 5 (Premises) is half-built (the recognition union already does on-device point-in-polygon; the premises *management UI* is unbuilt).

## What Slice 6 is — Mode B

The **school import workflow** — the schools-as-v1.0 thesis and the closed-beta recruitment hook. Authoritative product description: founding brief **§ "Mode B — Import processing"** ([docs/myClick_founding_brief.md](../myClick_founding_brief.md), ~line 146) and the **off-site-events** subsection (§5). In one line: import a batch of externally-taken photos, pick a Click context, and myClick obscures every face not in that Click's opted-in roster and writes the obscured versions out.

The non-negotiable posture (from CLAUDE.md "Two postures, both honest"): **myClick never keeps a copy of the imported original** — process in-memory, write the obscured version, original never retained; **no persistent biometric for unconsented faces** (their embeddings are computed in-memory and zeroed after the obscure-or-keep decision). Mode B is framed as an **upgrade to the school's existing spreadsheet-and-Photoshop touch-up workflow**, NOT a concession on the Mode A guarantee. It is audit-logged per photo (the POPIA-defensible angle).

The one structural difference from Mode A worth holding onto: **the Click context is an EXPLICIT manual choice at import time** — the only place in the product where the recognition context isn't computed from photographer identity, because imported photos weren't taken under anyone's myClick identity (CLAUDE.md, "Recognition set is computed from photographer identity ... Mode B is the explicit exception").

## What to reuse vs what is new

**Reuse (already built + now production-proven):**
- The recognition + obscure pipeline (Vision face detection → MobileFaceNet embedding → match against a roster → blur/icon non-matches). Mode B runs the SAME matcher, just on imported pixels against a chosen Click's roster.
- The Click model + the E2EE roster decrypt (`BackendRosterProvider` / `GroupKeyService.recoverContentKey` / `fetchRosterCiphertext`) — decrypting a Click's opted-in roster is the same operation; Mode B just picks ONE Click explicitly instead of the premises-scoped union.
- The fail-closed discipline (uncertain face → obscure).

**New for Slice 6:**
- A **batch import** entry (PHPicker / Files / AirDrop / "Open in myClick" share-sheet target) for N photos.
- An **explicit Click-context picker** at import time.
- A **batch in-memory processing** pass (decode → detect → embed → match against the chosen roster → obscure → hold obscured output; original never written).
- The **review-by-grid** UI (the batch as a grid; per-photo review; per-face correction; the develop/export decision — note the develop-is-the-leak-boundary rule [[feedback_develop_is_the_leak_boundary]] applies to the export step, gate bulk export).
- **Export** of obscured photos (to Apple Photos or a chosen folder for institutional accounts) + per-photo audit log / EXIF tagging.
- The **school account + asymmetric Click** framing (a `marketing@<school>` account, admin + admin-selected capturers, the opted-in-children roster).

## The design surface to brainstorm first

These are the open decisions a brainstorm/grill should resolve before any code (don't assume answers — they're genuine forks):
- Import sources for v1 (camera roll only? + Files/AirDrop? + a share-sheet "Open in myClick" target?).
- Where the Click-context choice lives + how the asymmetric school ACL interacts with it (who can run a Mode B batch under a school Click).
- The review-by-grid interaction model (per-photo vs per-face correction; the bulk "export all" gate; how a mis-obscured/mis-kept face is corrected and whether that correction is remembered).
- The export target + the audit-log / EXIF schema (what's logged, where, POPIA-defensibility).
- Whether Mode B introduces ANY new server data-flow (it should NOT — it's in-memory + export; if it touches the data model, protocol-spec-first). Off-site events (§5) may pull in Slice 5 premises.
- Memory budget / performance for a large batch (process incrementally, never hold all originals; the matcher is the same on-device pipeline).

## Rails for the next session

The standing rules that govern how to work here (full set in [CLAUDE.md](../../CLAUDE.md) + the memory index `MEMORY.md`):
- **Ask before coding.** Propose, then wait for Carl's explicit "go" (he stacks requests; a design answer is not a go). Run coding in sub-agents to keep the main thread conversational.
- **Code → `staging`, docs → `main`.** App/engineering code branches off `staging` and flows back via PR→CI (`Build & test (iOS simulator)`, self-hosted runner, Mac awake). Documents commit direct to `main` via a worktree off `main` (never the shared checkout); every new doc gets a `library.json` line + `python3 scripts/build-library.py`.
- **Protocol-spec-first** for any crypto/data-flow change; **the triggering feature ships its own protocol/brand updates**.
- **Device-truth** for crypto/camera (sim has no Enclave/camera); `xcodegen generate` before any device build; never hand-edit `BuildInfo.swift` (auto-stamped); ask before any device install.
- **Privacy is the product.** Anything bound for production goes through an adversarial privacy gate first (the pattern that caught the Slice 2–4 holes — see the re-gate workflow scripts in this session's transcript dir).
- **Supabase:** drive it via MCP — apply additive/idempotent migrations to the standing `staging` branch (`gjwsgizrruxhviuffhqj`), promote to production (`wmfunnzchykqkkeuqmev`) via `merge_branch` only on Carl's go.
- Long sub-agents have been hitting transient API-connection deaths; if one dies mid-task its work is usually intact in its worktree — finish/verify in the main thread rather than re-dispatching.

## Suggested first move + skills

1. **Confirm with Carl** where Slice 6 starts (full Mode B, or a thin first slice — e.g. camera-roll import → pick Click → obscure → export, deferring AirDrop/audit-log/EXIF). Decompose if it's too big for one spec.
2. **`superpowers:brainstorming`** (or `grill-me`) to resolve the design surface above into a design doc under `docs/superpowers/specs/`.
3. **`superpowers:writing-plans`** to turn the spec into a bite-sized plan, then build (sub-agent-driven), reusing the recognition/obscure pipeline.
4. Run the **privacy gate** before any production promotion of Mode B (it touches biometrics + export).

## Pointers

- Product: [docs/myClick_founding_brief.md](../myClick_founding_brief.md) § "Mode B — Import processing" + §5 off-site events. [CLAUDE.md](../../CLAUDE.md) Architecture principles + Mode B domain note.
- State + history: memory `MEMORY.md` → [[project_clicks_ux_wave2_2026_06_21]] (the production launch + privacy gate), [[project_next_target_social_foundation]] (the slice ordering), [[project_first_real_capture_2026_06_21]].
- Reuse code: `ios/MyClick/Backend/BackendRosterProvider.swift`, `ios/MyClick/Crypto/GroupKeyService.swift` (roster decrypt), the Mode A obscure/capture pipeline in `ios/MyClick/Camera/` + `ios/MyClick/Review/`.
- Library: this doc lives under "Process & archive" in [docs/library/index.html](../library/index.html).
