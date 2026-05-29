# Rigorous Capture Pipeline — design spec

*Status: approved by Carl 2026-05-29 (during the on-device test loop). A new slice ("Slice 1.5") that upgrades the **shutter** path of the recognition spike. Builds on [2026-05-28-recognition-spike-design.md](2026-05-28-recognition-spike-design.md) and [2026-05-29-guided-enrolment-design.md](2026-05-29-guided-enrolment-design.md).*

## Table of contents

1. [Why](#1-why)
2. [Principle: trade time for recall, off the main thread](#2-principle-trade-time-for-recall-off-the-main-thread)
3. [Architecture](#3-architecture)
4. [The recall stack](#4-the-recall-stack)
5. [Merge and decide](#5-merge-and-decide)
6. [Post-shutter review screen](#6-post-shutter-review-screen)
7. [Performance and measurement](#7-performance-and-measurement)
8. [Privacy invariants](#8-privacy-invariants)
9. [Build sequence (device checkpoint per lever)](#9-build-sequence-device-checkpoint-per-lever)
10. [Open questions for the plan](#10-open-questions-for-the-plan)
11. [Out of scope](#11-out-of-scope)

## 1. Why

The live viewfinder runs a fast, best-effort detector to stay smooth (~15-20fps), and the shutter currently freezes one of those live frames. Device testing showed the limitation: a hard face (a face shown on a TV) flickered in and out live and was missed on the single captured frame, so it was saved unblurred. The obscuring guarantee is bounded by **detection recall** — we can only blur faces we detect. The shutter is not real-time constrained, so it is the right place to spend compute and maximise recall before anything is written to Photos.

## 2. Principle: trade time for recall, off the main thread

The capture path optimises for **recall** (catch every face, especially small / off-angle / screen / occluded), not speed. The user presses the shutter; the full-resolution frame is queued and processed on a background queue with the heavy passes below; the camera stays fully responsive and can keep shooting. The only felt cost is the wait before *that* photo is ready to review (target a second or three; measured on device). A human review step then sits between the algorithm and the Photos library.

## 3. Architecture

- **`CaptureProcessor`** (new, app target) — the rigorous, async capture pipeline. Distinct from the live `FrameProcessor`; the live path is unchanged. Shares the `RecognitionKit` seam (detect / embed / match) and adds the recall passes. Signature roughly `func process(_ image: CGImage, roster: [EnrolledPerson]) async -> CaptureResult`, where `CaptureResult` carries the obscured image plus the list of detected face regions and each one's keep/blur decision (the review screen consumes this).
- **Async capture queue** — the shutter captures the full-res frame into memory and enqueues a processing job; processing runs off the main thread; a published "processing" count drives a small "preparing..." indicator. Multiple shots can queue.
- **`CaptureService`** is updated to drive `CaptureProcessor` (replacing the single-pass `FrameProcessor` on the shutter path) and to hand its result to the review screen, which saves on confirm.
- The live viewfinder, matcher, embedder, and enrolment are untouched.

## 4. The recall stack

All passes produce candidate face regions in the full-res image's coordinates; they are merged in [§5](#5-merge-and-decide).

1. **Full-res tiling.** Vision internally downsamples large images, so a small face stays tiny even at full res. Split the image into overlapping tiles and detect per tile at high effective resolution, then merge. The biggest lever for small / distant / background faces.
2. **Over-detect bias.** In capture mode, accept **lower-confidence** detections. A wrongly-blurred face is harmless (and the review screen can undo it); a missed face is the real failure. Bias toward blur.
3. **Rotation passes.** Run detection on a few in-plane rotations (e.g. 0, +/-30 degrees, optionally +/-90) and map boxes back. Catches tilted / sideways heads the upright pass misses.
4. **Burst / temporal union.** Union the captured frame's detections with the face regions already found in the recent live preview frames (carried forward, cheap), and optionally a short burst around the shutter. Directly recovers the "detected a moment ago, missed at the freeze" flicker.
5. **Person-segmentation head fallback.** Use Apple person segmentation / human-rectangle detection (reusing homefit's `PersonSegmenter`). For any detected **person body** without a confirmed face, obscure the **head region** anyway — "we see a person, we couldn't lock the face, so we obscure where the face must be."
6. **Second detector (dual engine).** Run a dedicated face-detection CoreML model (candidate: YuNet / SCRFD / RetinaFace, a small open-licence model converted to CoreML) **in addition** to Vision, and **union** the results. A face must evade *two independent detectors* to slip through — a genuine recall gain and an honest trust claim. Sourcing/converting the model is its own sub-task with a fallback (ship without it if conversion is infeasible).

## 5. Merge and decide

- **Merge:** all candidate face regions from all passes and both detectors are de-duplicated with non-maximum suppression (overlap by IoU above a threshold collapses to one box). Rotation/tile boxes are mapped back to the original image's coordinates first.
- **Decide (per merged face):** crop -> embed -> match against the roster. If it matches an enrolled person, keep it sharp; otherwise add it to the blur set (fail-closed). Stranger embeddings are used for the decision and discarded.
- **Segmentation fallback:** person head-regions with no confirmed face are added to the blur set (fail-closed).
- Obscure the blur set on the full-res image using the existing size-scaled `FaceObscurer`.

## 6. Post-shutter review screen

The human backstop. After processing, show the obscured result with each detected face marked. The user can:
- **Tap a sharp face to blur it** (catch anything the machine kept that they want hidden) and tap a blurred region to reveal it (undo an over-blur of someone they recognise).
- **Save** -> writes the final obscured image to Photos; **Discard** -> nothing is written.
The async processing wait naturally lives here ("preparing your photo"). The unobscured original is discarded once the user saves or discards.

## 7. Performance and measurement

The passes multiply (tiles x detectors x rotations x frames), so naive serial execution could be several seconds. Keep it to "a second or three" by: running passes **in parallel** across the Neural Engine / GPU / cores; **reusing** the live detections for the temporal pass rather than re-detecting; and **not blindly cross-multiplying** every technique (e.g. tiling + dual-detector on the primary frame; rotations on the full frame only; burst from cached live boxes). **Measure wall-clock on device after each lever** (the build-number drops in §9) and tune before adding the next. Because it is async, processing never blocks the camera.

## 8. Privacy invariants

Unchanged from Slice 1, and strengthened:
- The unobscured original lives in memory only (in the queue during processing, and until the review screen saves/discards); **never written to disk**. Slightly longer in-memory lifetime than the instant path.
- Stranger embeddings are computed for the decision and discarded; never persisted.
- **Fail-closed**, now stronger: undetected-but-segmented persons get their head obscured; the review screen lets a human catch anything automated recall missed.
- If processing fails such that a guaranteed-obscured result cannot be produced, save nothing.

## 9. Build sequence (device checkpoint per lever)

Each step is a build-number drop installed on device; we measure recall + wall-clock before the next.
- **A.** Async capture queue + `CaptureProcessor` + **tiling + over-detect bias** (Vision only; no new model, no new screen). First real recall win; measures the async time.
- **B.** **Post-shutter review screen** (human backstop; absorbs the async wait).
- **C.** **Rotation passes + burst/temporal union.**
- **D.** **Person-segmentation head fallback** (reuse homefit `PersonSegmenter`).
- **E.** **Second detector (dual engine)** — source/convert a CoreML face detector, union with Vision. Biggest lift; ship without it if infeasible.

## 10. Open questions for the plan

- Tile grid + overlap (start ~3x3 with ~20% overlap; tune for the recall/time balance).
- Rotation angle set (start 0, +/-30; add +/-90 if needed).
- Over-detect confidence floor.
- Which second-detector model (YuNet is small, Apache-2.0, CoreML-convertible — lead candidate) and the conversion path.
- Review-screen interaction details (manual blur add/remove granularity).
- NMS IoU threshold.
All settled in writing-plans / tuned on device.

## 11. Out of scope

The live viewfinder path (unchanged); video; enrolment (done); the match threshold (separate, ~0.30); any backend/crypto/Clicks work. This slice is the on-device capture quality only.
