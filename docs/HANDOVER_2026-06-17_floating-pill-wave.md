# Handover — floating-tool-pill wave merged to staging (2026-06-17)

## Table of Contents

1. [Where we are](#where-we-are)
2. [What landed](#what-landed)
3. [The AH feedback wave (notable items)](#the-ah-feedback-wave-notable-items)
4. [Open items](#open-items)
5. [Blockers and debt](#blockers-and-debt)
6. [Verification](#verification)
7. [Where to pick up](#where-to-pick-up)

---

## Where we are

The merged-toolbar + tool-card + Light Table loupe/strip overhaul — driven by an ad-hoc feedback wave (items AH1 through AH34) across builds ~461 to 498 — is merged to `staging` via PR #278. A build off staging stamps as ~509. Device-confirmed on Carl's iPhone through build 498 (AH11–AH25, AH27, AH29–AH34 all passed on device).

Nothing is promoted to `main` yet — the staging→main step remains the device-QA + privacy-review gate. Two AH items are still open (both device-feel), and the wave carried a couple of fresh blockers and a small protocol debt that the next session should pick up.

## What landed

- **Merged toolbar.** The old always-on status HUD and the draggable tool pill fused into ONE free-floating horizontal bar (status toggles | tool button | drag grip) used on the viewfinder and all Light Table surfaces. It free-floats — no edge-snap — with per-surface and per-orientation memory; you can drag the bar by the tool button as well as by the grip.
- **Floating nav chips.** The viewfinder's system navigation bar was replaced with fixed floating People / Clicks / Settings chips, rendered BELOW the draggable pill so the pill can never get trapped under chrome. This fixed a stuck-toolbar regression where the system bar swallowed the pill's touches. The viewfinder is portrait-locked, so the chips stay put while only their glyphs counter-rotate.
- **Tool card.** Single-source `ToggleSpec` glyphs, two-line tiles (name + On/Off) with a transient hint, face-in-box Blur / Face-Markers icons, a centred Keep-all glyph, and the autosize bug fixed.
- **Light Table loupe + strip.** Face markers and recognised-person names render on BOTH the strip and the loupe (the name now survives persist→reopen via a new optional `FaceRecord.name`). A placed manual mask carries a STABLE `FaceRecord.id` so it auto-selects on open with its move / resize / delete handles. Strip placement is TAP-LOCATED — un-projected through the aspect-fill — and blurring a recognised face CLEARS its identity (name + match). The STRIP is now interactive without zooming: a tap on a face marker pops the "Who is this?" menu IN PLACE (blur / unblur + identify, run through fail-closed session methods that mirror the mask-placement orchestration), a tap on empty photo places a blur in place, and double-tap is the only thing that zooms into the loupe (to fine-tune).

## The AH feedback wave (notable items)

The bulk of the wave — AH1–AH15, AH17–AH24, AH27, AH30, AH31 — was toolbar + card UI polish, and all of it passed on device. The hard ones:

| Item | What it was | Outcome |
|---|---|---|
| AH16 / AH25 | Placed-mask selection (no handles on reopen) | **Done.** Real cause: `FaceRecord` had no id, so the placed mask's id never matched on reopen → it was never selected → no buttons. Fixed with a stable persisted id. |
| AH26 | Loupe shred animation (cut/keep swipe) | **STILL OPEN** — see below (issue #276). |
| AH28 | Handle-drag haptic | Partially done — the buzz was inaudible because Core Haptics intensity is multiplicative and the warm player was held at base intensity 0; that's fixed, but the touch-down latency is **STILL OPEN** (issue #277). |
| AH32 | Tap-located strip placement | **Done.** |
| AH33 | Blur clears identity | **Done.** |
| AH34 | Strip face menu + place-in-place without zoom | **Done.** |

## Open items

- **AH26 (issue #276) — loupe in-place shred.** The loupe cut/keep swipe must shred the photo IN PLACE as you drag, not slide it off then shred nothing. Failed 3 times. The real diagnosis: the loupe's decision gesture does a 1:1 `decisionDrag` offset-slide, so the photo detaches and slides away and the release-time shred plays on nothing. The shred must be DRIVEN BY DRAG PROGRESS (like the strip's feed), photo staying in place. Device-feel.
- **AH28 (issue #277) — handle-haptic touch-down.** Fire the handle-drag buzz on touch-DOWN without a `minimumDistance: 0` high-priority gesture (that zero-distance gesture starved EVERY loupe tap — markers, chrome buttons, place / select — a critical regression that was reverted in Stage 1). Device-feel.

## Blockers and debt

- **Simulator is unrunnable (issue #272).** The app fatal-errors on launch on the iOS Simulator — `CaptureSidecarStore.production()` can't get its keychain key (error `-34018`), and `MyClickApp`'s eager `@StateObject viewfinder` triggers that regardless of launch arg. So ALL debug rigs (`LightTableReproHarness` etc.) crash on the sim and sim-based screenshot verification is blocked. Came in with the sidecar rebase. Verify on device until fixed.
- **CI gate is FLAKY.** PR #270 restored the enrolment + imaging tests to the gate; they fail intermittently on the self-hosted runner with `createImageAtIndex … [-62]` image-decode errors (a DIFFERENT `EnrolmentModelTests` fails each run) — only in the full suite. PR #278 needed a CI re-run to go green. This will block every staging PR until those tests are made robust (the enrolment / directed-capture session's territory).
- **Protocol note due at staging→main.** AH25 + AH27 persist `id` and `name` on `FaceRecord` inside the per-item sidecar (ADR-0008). Privacy-inert — roster metadata, never written into the saved photo — but a one-line `PROTOCOL.md` / data-model note should land with the staging→main promotion.

## Verification

Device-confirmed through build 498. The standard CI-identical suite is green (735 tests, 0 failures). PR #278 went green on a CI re-run (the flaky enrolment tests). All face actions on the strip and loupe run through the same fail-closed path — the in-memory original is decrypted, modified, re-obscured, persisted — and the clear original is never written or surfaced on any failure.

## Where to pick up

AH26 + AH28 are the only AH items left (both device-feel, both need on-device iteration). Write the PROTOCOL note before staging promotes to main. And the simulator crash (#272) plus the flaky CI gate are worth fixing soon because they slow everything down.
