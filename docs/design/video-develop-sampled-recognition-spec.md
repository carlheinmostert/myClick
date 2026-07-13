# Video Develop — Sampled Recognition Speed-Up (spec)

> Status: **Design signed off** (founder, 2026-07-13) · Triggered by workline X · stack item **X63**
> Date: 2026-07-13 · Owner: video-develop pipeline
> Visual: Library → Design studies → *Video develop — sampled recognition (proposed)* (`docs/diagrams/video-develop-sampled-recognition.html`).
> Ratification: an ADR + a `PROTOCOL.md` §8.14–8.15 delta land with the implementation, after bench verification.

## Table of Contents

1. [Why this exists](#why-this-exists)
2. [Measured evidence](#measured-evidence)
3. [Root cause](#root-cause)
4. [Goals and non-goals](#goals-and-non-goals)
5. [The privacy invariant (must never break)](#the-privacy-invariant-must-never-break)
6. [Design](#design)
7. [Why this stays fail-closed](#why-this-stays-fail-closed)
8. [PROTOCOL delta (§8.14–8.15)](#protocol-delta-8148-15)
9. [Bench acceptance criteria](#bench-acceptance-criteria)
10. [Open decisions for sign-off](#open-decisions-for-sign-off)
11. [Alternatives considered](#alternatives-considered)
12. [Rollout, risks, test plan](#rollout-risks-test-plan)

---

## Why this exists

Developing a captured video into its obscured copy is far too slow to be usable. On device (iPhone 17 Pro, build 1688) a short clip crawls for many seconds and a longer clip for over two minutes. The develop never *hangs* — it completes — but the wait makes the headline video feature feel broken, and because the Light Table only lets you settle on a video once it has finished developing, a slow develop also locks you out of reaching the clip (see [X62](#) — the reachability half).

This spec proposes making video develop several times faster **without weakening the privacy guarantee** that every stranger is obscured.

## Measured evidence

A per-pass stopwatch was added to the renderer (build 1688, commit `fb73efd9`, temporary) and two real develops were captured on device:

| clip | frames | total develop | **Pass 1 — recognise** | Pass 2 — blur/segment |
|------|--------|---------------|------------------------|-----------------------|
| longer | 486 | **142.6 s** | **114.1 s (80%)** · 226 ms/frame | 28.5 s · 43 ms/frame |
| ~1 s | 56 | **11.0 s** | **10.1 s (92%)** · 171 ms/frame | 0.8 s · ~0 ms/frame (no faces to blur) |

The recognise pass (Pass 1) is **80–92% of develop time**, at **~170–226 ms per frame**. The blur/segment pass (Pass 2) is secondary and near-zero when a frame has no face to hide.

## Root cause

Video develop is a two-pass streaming render. **Pass 1 runs the full still-photo recognition on every single frame** — the same *tiled, full-resolution* detector the viewfinder and single-photo capture use, built to catch small/distant faces in one carefully-composed still. Running that per frame is the cost: a 486-frame clip is 486 full recognitions.

This is not a regression from a previously-fast implementation — the whole two-pass video path was introduced in one commit (`19323171`) and has always recognised every frame. It *feels* like a regression because video is the only surface that multiplies the ~200 ms per-photo recognition cost by hundreds of frames.

## Goals and non-goals

**Goals**
- Cut video develop time by several times (target: a short clip develops in ~1–2 s, a 10 s clip in a handful of seconds, not tens-to-hundreds).
- Preserve the fail-closed privacy guarantee exactly (see invariant below).
- No change to single-photo capture/develop, live preview, or Mode B import.

**Non-goals**
- Changing the obscure look, the roster, the matching threshold, or Pass 2's silhouette blur.
- Real-time obscured *recording* (the sealed-original + offline-develop posture stays — it is what keeps no recoverable cleartext original on disk).

## The privacy invariant (must never break)

> **On every rendered frame, every face-bearing region is either (a) covered by a *confident keep* verdict that applies to that frame, or (b) obscured.** A face that is detected-but-not-confidently-kept is obscured. A region where detection could not run or could not decide is obscured (fail-closed).

Any speed-up must hold this frame-by-frame. "We only looked every N frames" is **not** an acceptable reason for a stranger to be sharp on an un-looked frame.

## Design

The core idea: **separate cheap *localisation* (where are the faces?) from expensive *identification* (who is this?)**. Do the cheap part on every frame; sample the expensive part.

### 1. Detect every frame (cheap), audit deeply on change

- **Localisation — every frame.** A single-pass (non-tiled) face **detector on a downscaled frame** finds face boxes. Cheap, runs on all frames, so no face-bearing region is ever un-localised. This cheap pass doubles as a **change sensor**.
- **Deep audit — triggered by change, not a clock.** Run the expensive step (full tiled detector + embed + roster-match) only when the cheap pass signals the scene changed in a way that could alter who is present: a **new** face box appears, the **face count** changes, two tracks **cross / merge** (identity may have swapped), or a track **moves/resizes past a threshold**. Plus a **1-second timer floor** — a deep audit runs at least every ~1 s even if nothing tripped, to catch slow drift.
- **The deep audit does two jobs:** (a) **identify** each face (keep vs obscure), and (b) **catch what the cheap pass missed** — if its full-quality detector finds a face with no cheap track, that face is backfilled.
- **Backtrack corrects the plan.** Develop is **offline** — the whole blur plan is built before any pixel is rendered — so the audit can reach *back*: identity resolved late → fix earlier frames; a cheap-pass miss caught → obscure the gap frames since the last audit. Nothing sharp is ever written, because the plan is finalised first. (`VideoTrackAnalyser` already links detections into IoU tracks and backtrack-corrects on identity; this extends the backtrack to detection misses.)
- **Cost tracks risk.** A calm, static scene coasts on carried verdicts and develops fast; a busy scene (crossings, motion) automatically spends more audits — exactly where identity is uncertain.

The strong hypothesis (the 1 s clip still cost 171 ms/frame with ~no faces to blur) is that the **tiled detector** dominates the ~200 ms. Step 0 of implementation is a one-build measurement splitting detect-vs-embed, to confirm where to spend the effort.

### 2. Downscale for detection

Detection does not need full 1080p/4K. Detect on a bounded longest-side (candidate: 720–960 px) and scale boxes back to full resolution for Pass 2. Full-res pixels are still what gets blurred; only the *analysis* input shrinks. (This is the one dial with a fail-closed cost — a too-small input can miss tiny faces — so it is bench-gated, below.)

### 3. Pass 2 unchanged

Pass 2 still blurs, per frame, exactly the boxes the timeline marks obscure, with the existing silhouette segmentation. It already early-returns at ~0 ms on frames with nothing to hide. (A later, separate optimisation could reuse a track's silhouette mask across nearby frames, but it is out of scope here.)

### 4. Fail-closed floor (the safety net)

Independent of sampling: **any detected face without a confident keep verdict on its track is obscured on that frame.** New/unmatched tracks start obscured and only flip to keep when a sampled identification confidently matches. If detection returns nothing usable on a frame (detector error), that frame obscures whole-frame, as today.

## Why this stays fail-closed

- A stranger who walks in is **detected on the very first frame they appear** (detection is every-frame) and, having no confident keep verdict, is **obscured immediately** — before any identification runs.
- Identification can only ever **promote** a track from the default (obscure) to keep, and only on a confident match. Sampling identification less often can therefore only make us obscure *more*, never less — it cannot turn a stranger sharp.
- **Track hijack at a crossing.** The one way carrying a verdict could leak is if two people swap places and a kept track is wrongly continued onto a stranger. The cheap pass *sees* the crossing (overlapping/ambiguous boxes) and forces a deep re-check there, so the stranger is re-evaluated (and, unmatched, obscured) instead of inheriting the keep — change-triggered audits close a hole a fixed clock would leave open.
- **Offline backtrack makes misses recoverable.** The deep audit is a periodic full-quality check on the cheap pass; when it finds a face the cheap pass missed, we backtrack-obscure the frames since the last audit, and because no pixel has been rendered yet, no sharp frame ever reaches the saved clip. This is what lets the cheap pass be genuinely cheap.
- The **residual** risk is a face so small the cheap pass *never* detects it that also appears and vanishes *entirely between* two deep audits. That is a detector-recall question, not a cadence one, and it is gated by the bench acceptance test (recall must not drop versus the every-frame full-res baseline); if a case slips, tighten the timer or the downscale.

## PROTOCOL delta (§8.14–8.15)

`PROTOCOL.md` (public `myclick-protocol` repo, PR-gated) §8.14–8.15 currently describes Pass 1 as per-frame recognition. It gains:

- Localisation cadence (every frame) vs identification cadence (sampled: first-appearance + every N + on-motion), stated as normative.
- The fail-closed floor as a normative rule ("detected-not-confidently-kept ⇒ obscure, every frame").
- The detection downscale bound as an implementation parameter with a recall constraint.

This delta is **owed as a protocol PR** and lands with the implementation (per "the triggering feature ships its own protocol updates").

## Bench acceptance criteria

The recognition bench (`ios/testbench/`, threshold 0.40) gates the change. Before merge:

- **Recall (privacy):** on the bench video/frame set, the sampled+downscaled path must obscure **every** face the every-frame full-res baseline obscures — **zero** new sharp strangers. This is the hard gate.
- **Precision (usefulness):** kept people stay kept — no material increase in a recognised person being wrongly blurred versus baseline.
- **Speed:** report develop time and per-frame recognise cost before/after; target ≥ several-times faster on the standard bench clip.
- Per house rule, report the cohesion gate (#282) and threshold sweep (#296) on the run.

## Open decisions for sign-off

| # | Decision | Recommendation |
|---|----------|----------------|
| D1 | Detect **every frame** (cheap) vs detect every Nth + track between | **Every frame, cheaper detector.** Safest for fail-closed; only the detector cost changes, not the cadence. |
| D2 | Deep-audit cadence | **Change-triggered** — new face / crossing / count change / big motion — with a **~1 s timer floor** backstop; not a fixed clock. Tune thresholds on bench. |
| D3 | Detection **downscale** longest side | Start 960 px; drop toward 720 only if the bench recall gate stays green. |
| D4 | Acceptance bar | **Zero** new missed strangers vs baseline (non-negotiable); speed is best-effort within that. |

## Alternatives considered

- **Interpolate boxes between sampled detections (no per-frame detect).** Fastest, but a face appearing for fewer than N frames could be missed → violates the invariant. Rejected as the default; detection stays every-frame.
- **Reuse capture-time live recognition.** The recorded clip is sealed as the raw original and re-analysed offline (privacy posture); there is no per-frame capture-time timeline to reuse. Not available.
- **GPU/one-pass detector swap only (no sampling).** Helps but likely insufficient alone at ~200 ms/frame; combine with sampling.
- **Reduce to one streaming pass.** Possible later (fold analyse+render), but the dominant cost is the Vision work, not the second decode; deferred.

## Rollout, risks, test plan

1. **Measure** the detect-vs-embed split (one diagnostic build) to target effort.
2. **Implement** behind the existing worker; land the `PROTOCOL.md` delta PR alongside.
3. **Bench-verify** against the acceptance criteria (recall gate is blocking).
4. **Device-retest** speed + a manual "walk a stranger through frame" clip to confirm they are obscured on entry.
5. Land **X62** (reach/scroll the developing tile with its live bar) so any residual develop time is non-blocking.

**Risks:** downscaled detection missing tiny/distant faces (mitigated by the recall gate + generous obscure); fast motion between identification samples (mitigated by motion-triggered re-identify + every-frame detect + fail-closed default).
