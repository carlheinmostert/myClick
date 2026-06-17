# How myClick sees faces

*The on-device detection and recognition pipeline, end to end.*

This is a guide to how a frame of pixels becomes a decision: keep this face and name it, or obscure it. The code in `ios/RecognitionKit` and `ios/MyClick` is the source of truth; this document is a map of it, kept honest about what ships today versus what is planned.

## Table of contents

1. [In one minute](#1-in-one-minute)
2. [The two paths at a glance](#2-the-two-paths-at-a-glance)
3. [Stage by stage](#3-stage-by-stage)
   - [Detection](#detection)
   - [Crop preparation (alignment)](#crop-preparation-alignment)
   - [Embedding](#embedding)
   - [Matching](#matching)
   - [Obscure-or-keep and the privacy invariants](#obscure-or-keep-and-the-privacy-invariants)
4. [Where it lives in code](#4-where-it-lives-in-code)
5. [References](#5-references)

---

## 1. In one minute

The whole idea fits in a sentence. A frame comes in. We find every face. For each face we ask one question: is this one of your people? If yes, the face stays sharp and gets a name. If no, the face is obscured.

<img src="explainers/pipeline-overview.svg" alt="A frame comes in, the detector finds every face, and each face is sent through a decision: one of your people, kept and labelled, or a stranger, obscured.">

There are two ways a frame can arrive. One is the live viewfinder, where the camera is running and the screen shows you, in real time, which faces are recognised. The other is the still you just shot, processed once, carefully, before it lands in the review tray. Two capture modes, but one recognition brain underneath: the same crop, the same embedding, the same matching.

The privacy posture is the part worth saying plainly: a face you do not recognise is never remembered. We compute just enough about it, in memory, to decide that it is a stranger, and then we throw that away. We do not keep a quiet database of children we have no consent to recognise.

## 2. The two paths at a glance

<img src="explainers/pipeline-two-paths.svg" alt="Two columns. The live viewfinder path runs a single-pass detector on every frame. The post-shutter still path runs a full-frame pass plus tiles plus rotations plus a planned second detector plus a head fallback, then merges. Both feed the same crop, embed, and match kernel.">

The **live viewfinder path** is built to be fast. On every frame it runs one single-pass face detector, then for each face it crops, embeds, and matches, and draws the recognised names as an on-screen overlay. No tiles, no rotated passes, no second detector. It has one frame's worth of time and it has to keep up with the camera, so it does the minimum that is still honest. This path lives in `FrameProcessor.swift`.

The **post-shutter still path** is built to be thorough. It runs once per photo, so it can afford to be exhaustive. It runs the full-frame detector, then the same detector again on a 5 x 5 grid of overlapping tiles (so a small face that is a speck in the whole frame is large enough to be found inside one tile), then a handful of rotated passes (so a tilted or sideways head appears upright in at least one pass), then — wired but not yet shipped — a second, independent detector, and finally a person-detection head fallback that blurs the head region of any body where no face was confirmed. All of those candidate boxes are merged into one box per face, and only then does each face go through the same crop, embed, and match. This path lives in `CaptureProcessor.swift`.

Why the difference? The live path must keep pace with a moving camera; the still runs once and can spend the time. Importantly, every extra pass on the still side can only ever *add* a candidate box, which can only ever cause *more* blur, never less. Over-detecting is safe; under-detecting is the failure we will not risk.

That last point is the **fail-closed contract**, and it is worth stating exactly:

- If the detector errors out on a still, the whole capture is rejected. Nothing enters the review tray. We would rather lose the photo than let an unchecked one through.
- The rotated passes, the second detector, and the head fallback are all fail-*soft*: if one of them errors, it simply contributes nothing. They can only add blur, so a failure there is safe.
- If a single face is found but cannot be turned into an embedding, that face is treated as a stranger and obscured. "Cannot decide" always resolves to "obscure."

## 3. Stage by stage

The kernel that both paths share is three steps: take the face crop, turn it into a number (an embedding), and compare that number to the people you have enrolled. Detection is what finds the faces in the first place; the still path wraps a lot of extra recall around detection but hands the same crops to the same kernel.

### Detection

Detection uses Apple's Vision framework: `VNDetectFaceRectanglesRequest` finds face bounding boxes (and, on Neural-Engine hardware, the head pose used by enrolment). That single-pass detector is the whole of detection on the live path.

The still path stacks more recall on top of it:

<img src="explainers/detection-stack.svg" alt="A vertical stack: full-frame pass, then 5x5 overlapping tiles, then rotation passes, then a planned second detector, all merged by non-max suppression. An inset shows the minFaceRatioInTile floor: a face filling at least 6 percent of the tile's short side is kept, a smaller one is discarded.">

- **Full-frame pass.** The detector on the whole image. This pass is never floor-filtered, so the big foreground faces are always found.
- **5 x 5 overlapping tiles.** The image is split into a 5 x 5 grid with 20% overlap on each side, and the detector runs on each tile. A face too small to be found in the whole frame is proportionally larger inside a tile. To suppress junk, an in-tile detection is kept only if it is at least `minFaceRatioInTile` of the tile's short side. The committed value is **0.06** — a face must fill at least 6% of the tile's short side. This is the "Tuned" preset from the [tiling explainer](explainers/detection-tiling-explainer.html), calibrated on bench test case 8: the finer grid alone did not recover the small faces (at grid 5 they still only reach ~7-11% of a tile), so lowering the floor is the load-bearing lever and the finer grid supports it. (Think of each tile as a cardboard tube, and the floor as the line for "too tiny to trust.") Only in-tile detections face this floor; the full-frame pass does not.
- **Rotation passes.** The full frame is rotated by `[30, -30, 90, -90]` degrees, detected upright in each rotation, and the boxes are mapped back. The +/-30 pair recovers moderately tilted heads; the +/-90 pair makes a near-sideways or reclined head appear upright in one pass so the detector can lock it.
- **Box union (NMS).** All candidate boxes from all passes are de-duplicated with one non-max-suppression step into a single box per face. It uses an IoU threshold of **0.4** plus a containment (intersection-over-smaller) threshold of **0.6**, so a sub-region box — for example a tile that found only the eyes — is folded into the full-face box instead of being judged and blurred separately.
- **Second detector (planned).** There is a wired seam for one or more additional, independent detectors that would run on the upright full-res frame, their boxes unioned in before the final merge, so a face would have to evade *both* engines to slip through. **This is not shipped.** The default is an empty list, so behaviour is Vision-only today. The lead candidate is YuNet (small, Apache-2.0, CoreML-convertible). A dropped-in CoreML detector adopts the same `FaceDetecting` protocol with no other change, and runs fail-soft.

A known, honest gap: faces turned fully away from the camera (hard profiles, high yaw) are not detected by Vision at all, and tiling and rotation do not recover them. That is precisely the failure the planned second detector targets. The interactive [tiling explainer](explainers/detection-tiling-explainer.html) shows two such profile faces that no amount of tiling or floor-tuning will catch.

The still path also runs a **person-segmentation head fallback** (`VNDetectHumanRectanglesRequest`): for any detected body whose head region holds no confirmed face, it blurs where the face must be — "we see a person, we could not lock the face, so we hide the head." It is blur-only (no embed, no match) and fail-soft.

### Crop preparation (alignment)

This is the one place where today's code is simpler than you might expect, and it is worth being precise about.

<img src="explainers/face-alignment.svg" alt="Today the detected face box is resized straight to a 112 by 112 crop and embedded. A planned eye-landmark alignment path is shown ghosted: map the two eyes onto fixed canonical targets so every face is upright before embedding, with a square-margin crop as the fallback when eyes are not found.">

**Today (shipped):** the face crop is taken straight from the detection box and resized to the model's 112 x 112 input. There is no rotation correction and no eye-targeting — a tilted or angled face is fed to the model tilted. This is why angled faces tend to graze the matching threshold, and it is a deliberate simplification carried over from the recognition spike, where landmark alignment was explicitly left out (see the [recognition-spike spec](superpowers/specs/2026-05-28-recognition-spike-design.md), section 12).

**Planned:** an eye-landmark alignment step. When both eyes are available, a 2-point similarity transform maps them onto the canonical ArcFace eye targets (left eye at roughly column 38.3, right eye at roughly column 73.5, both at row 51.7 on the 112 x 112 output), so every face is rotated and framed the same way before embedding. When eyes are not available, the fallback is a square crop expanded by a 25% margin around the box. This is tracked work, not current behaviour. There is no `FaceAlignment.swift` in the tree today, and `FaceBox` carries no landmarks.

### Embedding

The aligned (today: resized) crop goes to MobileFaceNet, a small CoreML model bundled as a resource. The contract:

- **Input:** Float32, shape (1, 3, 112, 112), NCHW, RGB, per-channel normalised as `(pixel - 127.5) / 128.0`.
- **Output:** a 512-dimensional vector, L2-normalised. As a value type that is `Embedding` (dimension 512); as a wire blob it is 2048 bytes (512 floats x 4 bytes).

The privacy point lives here. The crop used to produce the vector is transient. For a stranger, nothing is stored at all — the embedding exists only long enough to make the keep-or-obscure decision and is then discarded. For an enrolled person, only the vector is kept, never the pixels. Enrolment crops are zeroed from memory once the enrolment is confirmed.

### Matching

<img src="explainers/face-matching.svg" alt="A 512-dimensional probe vector is compared by cosine similarity to each enrolled person's templates, taking the max per person. The roster's best score is checked against the 0.30 threshold: at or above is a match and shows the name, below is a stranger and is obscured.">

Each enrolled person has several pose templates (each a 512-d embedding; the spike targets around six per person). Matching is cosine similarity, which for these unit-length vectors is just their dot product. For each person we take the **max** similarity over their templates, then the roster's single best score is compared to the threshold:

- at or above the threshold -> a match; the person's name is shown and the face stays sharp;
- below -> a stranger; the face is obscured.

The threshold is the single most safety-critical number in the system. The committed value is `RecognitionConfig.matchThreshold = 0.30`, calibrated on real faces (one-template same-person cosine around 0.38, stranger around 0.10, so 0.30 sits in the gap; multi-template enrolment lifts the genuine score further). The `Matcher` itself takes the threshold as a constructor argument — the app injects `RecognitionConfig.matchThreshold`, and the bench uses the same value — so there is one knob, set in one place. Final calibration against this model's score distribution is still an open, bench-driven decision; treat 0.30 as the current setting, not a settled constant.

The match result always reports the best score it considered (`similarity`), whether or not it cleared the threshold. That unconditional best-score readout is what the test bench uses to run threshold sweeps and see where genuine matches and strangers actually fall.

### Obscure-or-keep and the privacy invariants

The keep-or-obscure decision is made in the shared kernel, the same way on both paths. A face that matches stays sharp; everything else is obscured. The contract, stated as invariants:

- **Fail-closed.** Detector error on a still rejects the whole capture. A face that cannot be embedded is obscured. "Cannot decide" is always "obscure."
- **No persistent biometric for unrecognised faces.** A stranger's embedding is computed in memory, used for the decision, and discarded. We never build a record of faces we have no consent to remember.
- **Embeddings only, never pixels.** The only biometric artefact ever persisted is the 2048-byte vector, and only for people who are enrolled. Enrolment crops are zeroed on confirm.
- **Extra recall is one-directional.** Every additional detection pass can only add blur, never remove it.

## 4. Where it lives in code

The code is the source of truth. This table is a guide to it. Note one naming point up front: there is no single `RecognitionEngine` type. The shared recognition kernel is `DefaultRecognitionPipeline` in `RecognitionPipeline.swift`; the live and still orchestration live in the two app-side processors.

| Stage | File(s) |
| --- | --- |
| Shared kernel (detect / embed / match seam) | `ios/RecognitionKit/Sources/RecognitionKit/RecognitionPipeline.swift` |
| Live orchestration (single-pass) | `ios/MyClick/Recognition/FrameProcessor.swift` |
| Still orchestration (tiles + rotations + head fallback + planned second detector) | `ios/MyClick/Camera/CaptureProcessor.swift` |
| Vision single-pass detector (rectangles + pose) | `ios/RecognitionKit/Sources/RecognitionKit/FaceDetector.swift` |
| Tiling (grid / overlap / minFaceRatioInTile) | `ios/RecognitionKit/Sources/RecognitionKit/TiledFaceDetector.swift` |
| Rotation passes and de-rotation | `ios/RecognitionKit/Sources/RecognitionKit/ImageRotation.swift`, `RotatedBoxMapping.swift` |
| Box union (NMS: IoU + containment) | `ios/RecognitionKit/Sources/RecognitionKit/BoxMerging.swift` |
| Detection output type | `ios/RecognitionKit/Sources/RecognitionKit/FaceBox.swift` |
| Crop / embedding (resize to 112x112, normalise, MobileFaceNet) | `ios/RecognitionKit/Sources/RecognitionKit/MobileFaceNetEmbedder.swift` (canonical), `FaceEmbedder.swift` (adapter) |
| Embedding type (512-d, cosine, L2 norm) | `ios/RecognitionKit/Sources/RecognitionKit/Embedding.swift` |
| Matching and threshold | `ios/RecognitionKit/Sources/RecognitionKit/Matcher.swift`, `MatchResult.swift` |
| Roster entries and multi-pose templates (no pixels) | `ios/RecognitionKit/Sources/RecognitionKit/EnrolledPerson.swift` |
| App-side recognition tuning (threshold) | `ios/MyClick/RecognitionConfig.swift` |

A planned eye-landmark alignment step (its own `FaceAlignment` type) is not in the tree today; today's crop is the plain resize inside `MobileFaceNetEmbedder.swift`.

## 5. References

- Interactive companion: [detection-tiling-explainer.html](explainers/detection-tiling-explainer.html) — drag the grid and floor sliders to see which faces survive.
- [Recognition spike design spec](superpowers/specs/2026-05-28-recognition-spike-design.md) — the original detect / embed / match design; section 12 records the deliberately-deferred decisions (landmarks omitted, template count, threshold calibration).
- [Rigorous capture pipeline design spec](superpowers/specs/2026-05-29-rigorous-capture-pipeline-design.md) — the still-path upgrade (tiles, rotations, head fallback, second-detector seam).
- Roster-encryption protocol — the normative spec lives in the separate public `myclick-protocol` repository (`PROTOCOL.md`), which is intentionally excluded from this repo's mirror; it is not a local file here.
- ADRs: [ADR-0004](adr/0004-transient-in-memory-capture-quality-snapshot.md) (transient in-memory capture-quality snapshot, no image retention), [ADR-0005](adr/0005-capture-on-disk-posture.md) (capture on-disk posture), [ADR-0003](adr/0003-open-source-posture-private-working-public-mirror.md) (open-source posture).
- Tracked recognition work (GitHub issues):
  - #130 — Detection recall: profile / yaw-angled faces never detected; needs a second detector (the planned-detector gap above).
  - #51 (closed) — Detection recall: faces not detected are never obscured (privacy fail-open); the origin of the tiling work.
  - #44 (closed) — Standardise the face crop + align to landmarks (the planned alignment step above).
  - #98 — Still-path recognition crop does not match the enrolment crop.
  - #104 — Calibrate the recognition match threshold on the bench.
