# Handover — recognition-bench deep-dive + front-camera mirror bug; CI saga resolved (2026-06-17)

## Table of contents

1. [Resume here — next-session plan](#resume-here)
2. [What landed this session (merged to staging)](#what-landed)
3. [The recognition investigation (the meat)](#recognition-investigation)
4. [The parked issue queue (work these in order)](#parked-issues)
5. [Bench state — how to resume the workbench](#bench-state)
6. [Key code references](#key-code)
7. [System hygiene note](#system-hygiene)

---

## Resume here

This session was a deep recognition-quality investigation on the directed-capture enrolment data, plus it resolved a multi-layer CI breakage. Everything engineering-wise is merged and **staging is green**. The output is a clean Triage queue.

**Start the next session with the front-camera mirror bug, then work down the queue:**

1. **#287 — front-camera mirror** (mirror the preview only; store + embed TRUE orientation). START HERE.
2. **#274 — recognition crop fallback** on crowd/distant faces (the core use case).
3. **#282 — enrolment quality gate** (cohesion + alignment).
4. **#280 — re-enable parallel CI** once the decode-starvation flake is root-caused (serialize is the interim; CI maintenance, lowest priority).

All four are bare in Triage on Project #4.

---

## What landed

Two PRs merged to `staging` (gate is green):

- **PR #275 — CI fixes (three layers).** (a) `CameraSession` stays dormant under XCTest (`isHostedTest` runtime gate, checked after `SimRig.active`) so the enrolment tests run camera-free; (b) the CI run is **serialized** (`-parallel-testing-enabled NO`) — parallel sim clones starved synthetic-frame decode (`CGImage [-62]`) and crashed the self-hosted runner; (c) `EnrolmentModelTests.drainMain()` now uses a deterministic FIFO sentinel (`enqueue-after + wait(for:)`) instead of a fixed 20 ms `RunLoop` pump that raced the async `subjectLockLost` publish and flaked on the loaded runner.
- **PR #273 — bench telemetry (decision-neutral).** `RecognizedFace.eyesAligned` reports which crop path each face took (eye-aligned vs the square-margin fallback); the bench records it per face, the run summary prints the align/fallback rate, and the `--ci` gate flags any should-match face that fell back. Also adds per-capture pose-score telemetry (every probe's cosine vs every enrolled capture, tagged with pose/yaw/pitch). `summarize-run.py` (the workbench skill) was updated direct on `main`.

**CI is currently SERIALIZED** for stability — #280 tracks restoring parallel once the decode starvation is root-caused.

---

## Recognition investigation

The bench was rebuilt on the latest staging and run against the directed-capture roster (`roster 5.json`: lauren, Cat, Carl, Member 0B8E; lauren = 11 bare + 10 "New look" captures). Findings, in order of usefulness:

- **lauren is the only weak enrollee; Carl and Cat are solid.** Carl 0.70–0.79, Cat 0.69; lauren straddles the 0.40 line (hits 0.46–0.57, misses 0.31–0.39).
- **Per-capture quality does NOT predict recognition; set cohesion does.** lauren's per-capture `faceCaptureQuality` was high (0.52–0.98) on a set whose embeddings barely agree. Cohesion = mean pairwise cosine of a person's own captures:
  - lauren bare 0.26 (some captures anti-correlated), New look 0.51, **bare↔New-look cross 0.26**, combined 0.31.
  - Carl 0.66, Cat 0.48.
  - The combined number hides everything — measure **per-look and cross-look**, not just the pool.
- **The New look helped lauren** (it's a cohesive 0.51 cluster): solo hit 0.46→0.52; misses 0.32→0.38 and 0.34→0.39 (toward the line). Max-pooling means a second cohesive look can only add recall.
- **"Member 0B8E" is a second, unnamed enrolment of Carl** (Carl↔0B8E mean 0.50 / max 0.75 vs ~0.1–0.25 against anyone else). Roster hygiene: merge/rename it.
- **Recognition crop fallback (#274):** 36% of bench faces fell back to the unaligned square-margin crop (the score-cratering path), concentrated on **group/distant faces** — exactly myClick's crowd-shot use case. Bench uses macOS Vision; the true on-device rate must be confirmed (the `eyesAligned` signal from #273 is the instrument).
- **Front-camera mirror (#287):** `CameraSession.orientation(for:.front)` applies a mirrored `CGImagePropertyOrientation` (`.leftMirrored` etc.), and the same frame feeds preview + stored crop + embedding — so the roster stores/shows people horizontally flipped and the embeddings are mirrored vs true-orientation recognition photos. A flip experiment (flip the test photos, re-run) showed the matcher is **flip-tolerant** (scores moved only ±0.01–0.08, consistent with MobileFaceNet's flip-augmented training) — so the mirror is probably **not** a major recognition lever today, but it is wrong-by-construction. Fix = mirror the preview only, store/embed true orientation (matches Apple's default: mirrored preview, un-mirrored save).

**Net story on lauren:** her weakness is enrolment **cohesion/conditions**, not crop fallback (her solo shots eye-align fine) and not the mirror (matcher tolerates it). The lever is a more cohesive enrolment — which the New look demonstrated.

---

## Parked issues

Work in this order:

- **#287 — Front camera: mirror the preview only; store + embed TRUE orientation.** Decouple the preview (keep mirrored, selfie-feel) from the captured/stored/embedded frame (true orientation). Fixes the flipped roster + sets up correct re-enrolment. Acceptance: preview stays mirrored; stored matcher-crop/sidecar + embedding are true; a re-enrol shows the person the right way round. Supersedes the earlier "flip-augmentation" idea (fix the source, not augment around it).
- **#274 — Recognition: face-alignment falls back to the unaligned crop on ~36% of bench faces (group/distant).** Confirm the true on-device fallback rate (device probe on the recognition path using `eyesAligned`), then fix: why eyes aren't found on small/angled faces (detector revision / min-face-size / detection resolution), and/or make the fallback crop less harmful.
- **#282 — Enrolment quality gate: cohesion (set-level) + alignment (per-capture).** First task: log `eyesAligned` per enrolment capture on device (confirms the enrolment fallback rate AND feeds the gate). Then a cohesion gate (calibrate threshold: Carl 0.66 works, lauren 0.29 doesn't, Cat 0.48 borderline) with a graceful path for hard subjects (children embed more variably), plus a per-capture alignment re-prompt.
- **#280 — Re-enable parallel CI.** Root-cause the synthetic-frame `CGImage [-62]` decode starvation under parallel sim clones (likely a decoded-frame lifecycle/retain issue in the test frame helpers), then drop `-parallel-testing-enabled NO`. Serial is the reliable interim.

---

## Bench state

The workbench is rebuilt and current; resume via the `myclick-workbench` skill (`spin-workbench.sh`).

- Warm worktree `.claude/worktrees/bench-warm` (branch `staging-eval`) holds the warm Swift `.build` — always run there, never the main checkout.
- Inputs: 13 test photos in `ios/testbench/input/` (main checkout, gitignored). Roster: `ios/testbench/fixtures/roster.json` = `roster 5.json` (lauren bare+New-look, Cat, Carl, Member 0B8E).
- Threshold 0.40 (`Matcher.defaultThreshold`). Recognition quality = enrolment quality — fix near-misses with better/more-cohesive captures, not by dropping the threshold.
- The instrumentation (pose-score + `eyesAligned`) is now merged, so `summarize-run.py` reports the alignment fallback rate every run.
- To re-export a fresh roster: device Settings → Developer → Export roster → AirDrop into `ios/testbench/fixtures/` (or drop in `~/Downloads`, latest file).

---

## Key code

- `ios/MyClick/Camera/CameraSession.swift` — `orientation(for:position:)` (the `.front` → `*Mirrored` mapping = #287), `cgImage(from:)` (applies `.oriented`), `pinConnectionMirroringOff()`, `isHostedTest` (the CI camera gate).
- `ios/RecognitionKit/Sources/RecognitionKit/FaceAlignment.swift` — `alignedCropReportingEyeAlignment` (eye-align vs square-margin fallback), `marginFraction` 0.25, canonical ArcFace eye targets (#274).
- `ios/RecognitionKit/Sources/RecognitionKit/Matcher.swift` — cosine = dot of L2-normalised 512-d embeddings, `classBests`, `defaultThreshold` 0.40.
- `ios/RecognitionKit/Sources/RecognitionKit/RecognitionEngine.swift` — `RecognizedFace.eyesAligned` (the #273 signal).
- `ios/MyClick/Enrolment/EnrolmentModel.swift` — `offer`/`harvest`/`publishMaskedPreview` (frame → embed + masked snapshot), `cameraIsFront` (yaw-sign only, not an image flip).
- `.github/workflows/ios-ci.yml` — the serialized test invocation (#280 to revisit).

---

## System hygiene

The dev/CI machine (`chm-mac-mini`, 16 GB, doubles as the self-hosted CI runner) was resource-tight this session: disk 91% full, swap under pressure, plus an orphaned simulator and ~24 GB of accumulated agent/`wf_*` worktrees and ~14 GB DerivedData. A resource-starvation flake caused a CI "lost communication with the server" failure on #273's first attempt (the retry passed). A cleanup pass ran (orphan sim, stale worktrees, DerivedData). If CI flakes with a comms-loss or `[-62]`, suspect resource pressure, not the code.
