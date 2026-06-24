# Handover — myClick Streaming UI rework (2026-06-24)

A design-only session that reworked the **post-v1.0 myClick Streaming** UI from "we thought we
finished" to genuinely finished, and turned up one open implementation thread. This document lets a
fresh (local) session pick up without re-reading the chat.

## Table of contents

1. [TL;DR](#1-tldr)
2. [State of play: branches and PRs](#2-state-of-play-branches-and-prs)
3. [The locked model (everything decided this session)](#3-the-locked-model-everything-decided-this-session)
4. [The one open thread: ActionToolbar for the Stream's per-photo actions](#4-the-one-open-thread-actiontoolbar-for-the-streams-per-photo-actions)
5. [What Carl is doing right now](#5-what-carl-is-doing-right-now)
6. [Files touched](#6-files-touched)
7. [Operational notes and gotchas](#7-operational-notes-and-gotchas)
8. [Suggested next steps, in order](#8-suggested-next-steps-in-order)

---

## 1. TL;DR

The streaming feature is **post-v1.0, conceptual** — nothing here ships in v1.0. This session reworked
its UI design and wrote it into the spec, the ADR, the data model, the lifecycle diagram, and two HTML
mockups. The design is complete. **One implementation-style thread remains open:** Carl wants the
Stream's per-photo actions to reuse the existing **ActionToolbar pattern** (the `FloatingToolPill`),
not the bespoke tap-in sheets the mockups currently show. He is reviewing the mockups in Safari and
will give feedback before that change is made.

## 2. State of play: branches and PRs

Two open **draft** PRs hold all the work. Both are docs-only; CI is green / docs-only.

- **PR #434** — branch `docs/streaming-publish-model` (head `28729e2` at handover). The spec rework:
  `docs/myclick-streaming.md`, `docs/adr/0016-...md`, `docs/data-model.md`, the redrawn
  `docs/diagrams/myclick-streaming-lifecycle.html`, and Library rebuild.
- **PR #436** — branch `docs/streaming-ui-mockup` (head `8565a30` at handover). Two self-contained
  offline HTML mockups: `docs/mockups/streaming-lighttable-publish.html` (publish surface) and
  `docs/mockups/streaming-stream-screen.html` (Stream surface).
- **This handover** — branch `docs/handoff-streaming-ui`, off `origin/main`.

To continue the design work, check out `docs/streaming-publish-model` (the spec) and
`docs/streaming-ui-mockup` (the mockups). Neither is merged yet; Carl reviews docs before merging to
`main`.

Base reality: `origin/main` is `6902a2d`. **Local `main` is stale** (`e6d1269`, behind origin) — base
any new work on `origin/main`, not local `main`.

## 3. The locked model (everything decided this session)

All of this is written into `docs/myclick-streaming.md` (§6, §13, §14, §15) and `ADR-0016` (§2.3,
§2.4); the data model carries the storage (§4.4, §7.10).

**Publish surface (the Light Table):**
- The Light Table is both a **work surface** and a **to-do list you clear** — dealing with a photo
  removes it from the strip.
- **Gesture grammar:** up = the laser-curtain **Shred** (delete); **down = dispatch**; sideways =
  browse/page; **tap-in** = the loupe (fix/blur) + arm destination chips + Retract.
- **Destinations are chips on the photo:** its **contributing Clicks** (the recognition-context Clicks
  the provenance stamp records, ADR-0014) plus a **My Photos** chip (the Download destination). **One
  downward flick dispatches** to every armed destination at once and **clears the photo from the
  to-do list** (no spring-back, no re-drag).
- **Arming defaults:** one contributing Click -> pre-armed; several -> pre-arm the **most-coverage**
  Click (most sharing-on members it keeps clear); **no clear winner (a tie) -> arm nothing, force a
  choice**; **My Photos off by default** (tunable).
- **Instant landing, window-long retraction:** the old developing/fixed + cool-off model is **dropped**.
  A shared photo is downloadable the instant it lands; recall is **Retract** (a deliberate tap-in, never
  a swipe) for the **whole retention window** — pulls back every copy not yet Downloaded; Downloaded
  copies are forward-only.
- **First share into a given Click** raises a one-time blast-radius confirm.
- **Verbs, locked:** Share / Download / Retract / Shred. "Develop" is **retired entirely** (Download is
  the save-to-Photos action).

**Routing (which Click a photo goes to):**
- Sharing is a **deliberate per-Click choice** — one, some, or all of the photo's contributing Clicks —
  **never auto-fanned** into every Click the subjects appear in. **One blob per Click.**
- The target Click **need not contain everyone** in the photo; non-members are blurred (the §6 photo
  rule).

**Receive surface (the Stream):**
- The Stream is a **top-level surface, a peer to the camera** (Stream on the **left**, camera on the
  **right**). Cross between them with an **edge handle** (not a full-screen swipe — that would collide
  with the strip's horizontal paging). The Light Table's published collage is a **second door** in.
- Browsing is **one merged chronological timeline** across all subscribed Clicks.
- **Per-Click filter pills** = a **pure display filter** (tap to show/hide; the pill set equals the
  Clicks you subscribe to; a multi-Click photo shows once; "+N" overflow).
- **Outbound | Inbound toggle:** the Stream holds both your published (outbound) and received (inbound)
  photos. Your own sent photos appear **once under Outbound**, never echoed back as inbound. The pills
  filter within the chosen side.
- **receive_scope (Off / Just-mine / Everything)** is a **durable parameter of the Click
  subscription**, set on the Click's surface — **not** a browse pill. "Everything" is gated by Click
  shape (any member in a symmetric Click; staff/admins only in an asymmetric school Click).
- **Per-photo actions follow direction:** Download on either side; **Retract only on outbound** (your
  own shares).
- The seen-map (the §15 attention scrubber) spans the merged timeline and honours the active pills.
- **The Light Table's bottom strip shows outbound only**, capped to the screen real estate, and is a
  door into the Stream's Outbound side.

**Rejected this session (recorded in ADR-0016 §3):** the developing/fixed two-state + cool-off;
deferred delivery (download-as-intent at expiry); a non-destructive Share that springs the photo back
onto the strip (breaks the clearable queue); auto-routing into every Click the subjects appear in.

## 4. The one open thread: ActionToolbar for the Stream's per-photo actions

**Carl's instruction (verbatim intent):** the per-photo actions must use the **same ActionToolbar
pattern** used on the camera and the Light Table, with contextually correct toggles and actions —
**not** the bespoke tap-in sheets the Stream mockup currently shows.

The pattern is the **FloatingToolPill**:
- `ios/MyClick/Review/LightTable/Pill/ToolPillModel.swift` — the pure model (read this first).
- `ios/MyClick/Review/LightTable/Pill/FloatingToolPill.swift` — the SwiftUI view.
- Used today on the viewfinder and Light Table (strip / loupe-at-fit / loupe-zoomed) via the
  `PillSurface` enum.

Key facts about the pattern, relevant to applying it to the Stream:
- A draggable, edge-snapping bar that floats above content and opens a **tool card**.
- `PillTool` has two kinds: **`.toggle`** (one tap flips a live on/off state read via an `isOn`
  closure — never a cached bool) and **`.action`** (a destructive/irreversible finalizer gated by the
  two-tap **arm-confirm** `ActionGate`, ~3s window; a single tap only arms it).
- Toggles are defined once in a `ToggleSpec` catalogue so the card and the status HUD never drift.
- `PillSurface` is a `String`-keyed enum (`viewfinder`, `table`, `loupeAtFit`, `loupeZoomed`) driving
  per-surface tool registration and position persistence.

How it likely maps to the Stream's per-photo context (proposal, confirm with Carl):
- A new `PillSurface` case (e.g. `streamPhoto`) — or a Stream-photo-specific tool set.
- **Download** = an `.action` (it crosses the iCloud-leak boundary, so the arm-confirm gate fits; a bulk
  "Download all" already gets the loud confirm in the model).
- **Retract** = an `.action` with arm-confirm, shown **only on outbound (your own) photos**.
- Any contextual **toggles** (e.g. nothing obvious per-photo yet — the direction/scope live elsewhere;
  do not force toggles that do not belong).
- The Stream mockup's two bespoke tap-in sheets (`streaming-stream-screen.html`, Frame 5) and the
  doc/ADR per-photo wording should then be updated to describe the pill, not sheets.

This was **not started** — the model file was read, nothing was changed. Hold for Carl's mockup
feedback first (it may reshape the tool set).

## 5. What Carl is doing right now

Carl asked to open the two mockups in Safari and is **standing by to give feedback**. (Note: this
session runs in a remote Linux container with no browser/GUI, so it could not open Safari; the mockup
HTML files were delivered to Carl directly and he opens them himself.) Incorporate his feedback before
or together with the ActionToolbar change.

## 6. Files touched

On `docs/streaming-publish-model` (PR #434):
- `docs/myclick-streaming.md` — status note; §6 routing pointer; §11 copy; **§13 fully rewritten**;
  §14 (scope-vs-filter); **§15 with new §15.1 / §15.2 / §15.3**; §17 decisions rows; §19 sequence.
- `docs/adr/0016-streaming-relay-distribution-and-light-table-publish.md` — status note; §2.1; **§2.3
  rewritten**; §2.4; §3 alternatives; §4 consequences.
- `docs/data-model.md` — §4.4 (drops `StreamBlob.state`); §7.10 (`revoke_stream_blob` ->
  `retract_stream_blob`, `state = 'fixed'` gates removed).
- `docs/diagrams/myclick-streaming-lifecycle.html` — redrawn for the instant-landing model.
- `docs/library/library.json` + `docs/library/index.html` — descriptions updated, Library rebuilt.

On `docs/streaming-ui-mockup` (PR #436):
- `docs/mockups/streaming-lighttable-publish.html` — publish surface (chips, bays, dispatch, no-clear-
  winner, blast-radius confirm, loupe; bottom strip labelled outbound-only/capped).
- `docs/mockups/streaming-stream-screen.html` — Stream surface (merged timeline, pills,
  Outbound|Inbound toggle, seen-map, edge-handle nav, per-photo sheets, receive-scope panel).

## 7. Operational notes and gotchas

- **The PR-watch cron is session-only.** A recurring hourly check-in (re-checking #434 and #436 for CI
  failures / review comments / merge state) was running, but it lives only in *this* session's memory
  and dies when this session ends. The local session should re-establish PR watching if wanted, or just
  check the two PRs manually.
- **Parallel background sub-agents need worktree isolation.** Two non-isolated background agents shared
  the working tree this session and tangled each other's git state (one checked out a branch under the
  other mid-edit). Recovered, nothing lost. Lesson: when running parallel agents that touch git, use the
  Agent tool's `isolation: "worktree"`. The later mockup agents used it and were clean.
- **Library discipline:** every doc gets one line in `docs/library/library.json`, then
  `python3 scripts/build-library.py` regenerates `index.html`. Do not hand-edit `index.html`.
- **PROTOCOL.md is still unwritten.** The normative relay-and-distribution cryptography lives in the
  separate `myclick-protocol` repo (not in scope this session). Protocol-spec-first: it must be authored
  before any streaming *code* is written. This is the gating step before implementation, well beyond the
  current UI-design work.
- This is all **post-v1.0**. Do not let it pull focus from the v1.0 social-Click foundations.

## 8. Suggested next steps, in order

1. Read Carl's feedback on the two mockups; apply changes to the mockups (on `docs/streaming-ui-mockup`,
   PR #436) and to the spec/ADR where the feedback changes a decision.
2. Apply the **ActionToolbar** change: model the Stream's per-photo actions as the `FloatingToolPill`
   (Download / Retract as arm-confirm actions; Retract outbound-only), update the mockup's per-photo
   sheets and the §15 / ADR §2.4 per-photo wording to match.
3. When Carl is happy, mark PRs #434 and #436 ready / merge to `main` (docs convention).
4. Only after the UI/spec settle and PROTOCOL.md is authored does any implementation begin — and that
   is gated on the v1.0 social-Click foundations being solid.
