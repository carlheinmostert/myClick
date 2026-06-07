# How myClick sees faces

*The on-device detection and recognition pipeline, end to end.*

## Table of contents

1. [In one minute](#1-in-one-minute)
2. [The two paths at a glance](#2-the-two-paths-at-a-glance)
3. [Stage by stage](#3-stage-by-stage)
   - [Detection](#detection)
   - [Alignment (shipped)](#alignment-shipped)
   - [Embedding](#embedding)
   - [Matching](#matching)
   - [Obscure-or-keep and privacy invariants](#obscure-or-keep-and-privacy-invariants)
4. [Where it lives in code](#4-where-it-lives-in-code)
5. [References](#5-references)

---

## 1. In one minute

Here is the whole thing in plain English. A frame comes in — a live preview frame, or the full-resolution photo you just took. myClick finds *every* face in it. For each face it asks one question: **is this one of your people?** If yes, the face stays sharp and we put their name on it. If no, the face is obscured.

That is it. There are two ways a frame can arrive — the live viewfinder and the photo you take with the shutter — but there is only **one recognition brain** behind both. Same way of deciding "yours or a stranger", every time.

<img src="explainers/pipeline-overview.svg" alt="Frame in, find every face, for each face ask is this one of your people, then keep and label or obscure">

One privacy sentence, stated plainly: **faces of people you do not recognise are never remembered.** When the pipeline meets a face it doesn't know, it works out just enough, in memory, to decide "hide this" — and then throws that working away. We do not build a quiet database of other people's children.

And when in doubt, it hides. If anything in the chain can't make a confident call — the detector won't run, a face can't be cropped, the model that reads faces is unavailable — the face is obscured rather than shown. We would always rather over-hide than leak.

## 2. The two paths at a glance

The two paths exist because they answer two different questions.

The **live viewfinder** has to keep up with the camera. It runs on *every* preview frame, so it has to be fast: one detection pass, then the shared crop -> align -> embed -> match step per face, then names drawn on the preview. Speed is the constraint.

The **post-shutter still** runs *once*, on the photo you actually kept, so it can afford to be thorough. It throws everything at the frame to make sure no face slips through: a full-frame pass, a 3x3 grid of overlapping tiles (so small faces get big enough to find), a set of rotation passes for tilted and sideways heads, an app-side person-segmentation "head fallback" for bodies whose face it couldn't lock, and a planned second detector. All of those passes are merged into one box per face, and then — crucially — each face goes through the **exact same** crop -> align -> embed -> match kernel the live path uses.

<img src="explainers/pipeline-two-paths.svg" alt="Two columns: live viewfinder single-pass fast, post-shutter still many passes thorough, both feeding one shared crop align embed match kernel, with a fail-closed note">

Why split them at all? Because recall (finding faces) is expensive and you can't do the thorough version 30 times a second, but recognition (deciding who a found face is) must be *identical* on both paths or the live preview and the saved photo would disagree about who's a stranger. So we spent the cost where it's affordable — once, after the shutter — and kept the decision shared.

**Fail-closed, stated plainly:** the thorough path's first pass (the tiled detector) is load-bearing. If it throws, the whole still returns nothing and nothing enters the review screen — no half-checked photo is ever shown. The extra recall passes (rotations, the planned second detector) are fail-*soft*: if one of them fails it simply contributes no boxes, which can only ever mean *more* coverage is missing, never that a stranger is revealed. A face that gets found but can't be cropped or read is treated as a stranger and hidden.

## 3. Stage by stage

### Detection

Detection finds *where* the faces are. It runs Apple's Vision framework in two passes on the same frame: `VNDetectFaceRectanglesRequest` for the face box plus head pose (yaw / pitch / roll, which enrolment's pose gate needs), then `VNDetectFaceLandmarksRequest` over those same faces for the **eye-centre landmarks** alignment uses. Each detected face is carried as a `FaceBox` that holds the rectangle and, when available, the two eye points.

On the live path that is the whole story: one pass. The **still path** adds three things on top:

- **Tiling.** The frame is cut into a 3x3 grid of overlapping tiles (overlap 0.2) and the detector is run on each tile as well as on the whole frame. A face that is too small for Vision to spot in the full frame becomes proportionally large inside its tile. Tile detections must clear a size floor (`minFaceRatioInTile = 0.15`) so spurious tiny boxes from low-context edge crops are dropped — but the **full-frame pass is never floor-filtered**, so a genuinely small real face the whole-frame pass already caught is kept.
- **Rotation passes.** The full frame is rotated to `[30, -30, 90, -90]` degrees, the detector is run on each rotation, and the boxes are mapped back to the upright frame. The +/-30 pair recovers moderately tilted heads; the +/-90 pair makes a near-sideways or reclined head appear upright in a rotated pass so the detector locks it.
- **Box union.** All the candidate boxes from every pass are merged by non-max suppression so each real face ends up as one box. Two boxes collapse if they overlap past an IoU of 0.4 *or* if one sits mostly inside the other (containment / intersection-over-smaller above 0.6) — the containment test catches a tile that found only the eyes of a face whose full box is also present. When the kept (largest) box lacks eye landmarks but a suppressed overlapping box has them, the eyes are salvaged onto the kept box, so alignment still has the points it needs.

<img src="explainers/detection-stack.svg" alt="Vertical detection stack: full-frame pass, 3x3 overlapping tiles with the minFaceRatioInTile floor, rotation passes, a planned second detector, and box union by NMS, with an inset showing a face that fills at least the floor fraction of a tile being kept and a sub-floor face discarded">

The inset in that diagram is the size floor made visual: think of a tile as a cardboard tube. A face has to fill at least the floor fraction (0.15) of the tube's short side to count; anything smaller is discarded as noise.

> **Planned: a second detector.** There is a ready seam (`secondaryDetectors`) for a second, independent face detector whose boxes would be unioned in before the merge, so a face would have to evade *both* engines to slip through. It defaults to empty today — behaviour is Vision-only — and **YuNet is the lead candidate** (small, Apache-2.0, CoreML-convertible). This is **planned, not shipped**, and is tracked in issue #130. It is the main lever for the known **profile / side-face gap**: hard profiles are only partially handled today via the +/-90 rotation passes, with no profile-specific model.

### Alignment (shipped)

Alignment turns a detected face into a standardised crop the recognition model can read. This is **shipped** on staging, and it matters more than it sounds: it is what lets a tilted or slightly off-angle face still score as a match instead of grazing the threshold.

The preferred route uses the eye landmarks. Given the two eye centres, a **2-point similarity transform** (rotate + uniform scale + translate) maps them onto fixed canonical eye targets — the standard ArcFace 5-point template's eye columns, left `(38.2946, 51.6963)` and right `(73.5318, 51.6963)` — inside a 112x112 output. The face comes out upright and consistently framed regardless of head tilt or how loose the detection box was.

When eye landmarks are unavailable (for example the Simulator's fallback detector, or any detector that doesn't emit landmarks), it falls back to a **square-margin crop**: expand the box by 25% on every side, square it about the centre, clamp to the image, and render to the same 112x112. Either way the embedder receives the same canonical size, and **enrolment runs the identical alignment**, so a person's stored templates and the live probe always live in the same space.

<img src="explainers/face-alignment.svg" alt="Shipped face alignment: a tilted detected face with two eye dots, a 2-point similarity transform, a 112x112 canonical square with the eye targets level, and a shipped fallback square-margin crop at plus 25 percent, both producing the same 112x112 model crop">

### Embedding

The embedder turns the aligned crop into a number that represents the face. It is **MobileFaceNet**, run on-device via CoreML. The crop is drawn to 112x112, fed in as a `(1, 3, 112, 112)` NCHW Float32 tensor, with each channel normalised as `(pixel - 127.5) / 128.0`. Out comes a **512-dimensional, L2-normalised vector** — `2048 bytes` on the wire (512 floats x 4 bytes). Comparing two of these is a single dot product (`vDSP_dotpr`), which equals cosine similarity because both vectors are unit-norm.

The privacy point lives here. **The crop is transient** — it exists in memory for the duration of the embed and is not kept. **Strangers store nothing**: their vector is computed only to make the hide decision, then discarded. **Enrolled people store only the vector, never the pixels** — the face image that produced an enrolment template is held in memory during enrolment and zeroed the instant you confirm. The embedding is the *only* biometric artefact that ever persists, and it persists encrypted (see the protocol spec referenced below).

### Matching

Matching decides *who* a face is. Each enrolled person carries several **pose templates** (straight, left, right, and so on — multiple angles captured during enrolment). For a probe face, the matcher computes cosine similarity against every template of every person and takes, per person, the **maximum** similarity over that person's templates. The single best-scoring person across the whole roster is compared against the threshold:

> **`Matcher.defaultThreshold = 0.40`.** This is the single source of truth — the app's `RecognitionConfig.matchThreshold` and the test bench both derive from it, so there is exactly one number to tune. The calibration note in the code reads: *strangers score <=~0.32, genuine matches >=~0.47; 0.40 sits in the clean gap (precision 1.00, recall 0.67 on the labelled set)*, calibrated on the test bench (issue #104).

If the best score is at or above 0.40 it is a **match** (the face stays sharp and shows the name); below it, the face is a **stranger** and is obscured.

<img src="explainers/face-matching.svg" alt="Matching: a 512-d L2-normalised probe vector, a roster of three enrolled people each with two or three pose templates, cosine similarity probe vs template taking the max per person, and a threshold gauge at 0.40 where best score above the line is a match showing the name and below the line is a stranger obscured">

Alongside the production verdict, the matcher *always* records the **best candidate** — the highest-scoring roster person and their score — even when that face is classified a stranger. Production ignores these fields (it reads only the threshold-gated name and match flag); they exist purely as telemetry so the **test bench can sweep the threshold** and compute precision / recall offline at thresholds a face would otherwise have been collapsed to "stranger" under. The bench drives the same `RecognitionEngine` the phone runs and reads the same `defaultThreshold`, so it measures what the phone will actually do.

### Obscure-or-keep and privacy invariants

The keep-or-obscure decision is made *from* the recognition result, just after the shared kernel returns. On the live path, matches feed the on-screen "trust display" (box + name, overlay only, never baked into a saved frame) and everything else — strangers and any face the engine couldn't decide — goes into the obscure pass. On the still path, each face becomes a review entry: a match starts shown with its name; a stranger starts hidden.

The invariants the whole pipeline upholds:

- **Fail-closed contract.** A detector throw on the load-bearing pass returns nothing, and nothing enters review. A face that can't be cropped or embedded is returned as a non-match (hidden) and flagged `embedFailed`. If *every* detected face in a capture failed to embed, the embedding model is wholly down (for example CoreML failed to load), so the whole capture is flagged "recognition unavailable" and the review screen warns you, rather than silently handing back your own people blurred (issue #59).
- **No persistent biometric for unrecognised faces.** A stranger's embedding is computed in memory solely to make the obscure decision, and then it is gone. We never write a vector for a face we don't have consent to remember.
- **Enrolment crops are zeroed on confirm.** During enrolment the frames and crops live only in memory, lock-guarded, and are zeroed on confirm — and equally on reset, leave, recapture, and teardown. No frame, crop, or snapshot is written to disk. The persisted artefact is the encrypted embedding, nothing more.
- **The head fallback is blur-only.** The still path's person-segmentation step blurs the head region of any detected body whose face it could not lock. It runs no embed and no match — it is pure fail-closed coverage ("we see a person, we couldn't find the face, so we hide where the face must be").

## 4. Where it lives in code

The code is the source of truth; this document is a guide to it. Constants quoted above were read from the staging tree and may drift — when this doc and the code disagree, trust the code.

| Stage | File(s) in `ios/RecognitionKit/Sources/RecognitionKit/` (unless noted) |
| --- | --- |
| Orchestrator (both paths + shared kernel) | `RecognitionEngine.swift` (`recognizeLive`, `recognizeStill`, private `recognise`) |
| Pipeline seam (detect / embed / match) | `RecognitionPipeline.swift` |
| Detection (Vision rectangles + landmarks, pose, eyes) | `FaceDetector.swift`, `FaceBox.swift` |
| Tiling (still path first pass) | `TiledFaceDetector.swift` |
| Rotation passes | `ImageRotation.swift`, `RotatedBoxMapping.swift` |
| Box union / NMS (IoU + containment, eye salvage) | `BoxMerging.swift` |
| Alignment (eye-based transform + square-margin fallback) | `FaceAlignment.swift` |
| Embedding (MobileFaceNet CoreML) | `MobileFaceNetEmbedder.swift` (canonical), `FaceEmbedder.swift` (adapter), `Embedding.swift` |
| Matching (max-over-templates, threshold) | `Matcher.swift`, `MatchResult.swift` |
| Roster entries (multi-pose templates, no pixels) | `EnrolledPerson.swift`, `QualityCapture.swift`, `SetQuality.swift`, `CaptureQualityScorer.swift` |
| App: live viewfinder wrapper | `ios/MyClick/Recognition/FrameProcessor.swift` |
| App: still wrapper + head fallback + review item | `ios/MyClick/Camera/CaptureProcessor.swift` |
| App: threshold config (derives from `Matcher.defaultThreshold`) | `ios/MyClick/RecognitionConfig.swift` |
| Test bench (drives the same engine; threshold sweep) | `ios/testbench/runner/Sources/TestBenchRunner/` (`EngineDriver.swift`, `ThresholdSweep.swift`) |

## 5. References

- **Tiling / size-floor interactive explainer** — [`explainers/detection-tiling-explainer.html`](explainers/detection-tiling-explainer.html). Shows the tube-and-floor idea and the two profile faces Vision cannot find (the gap the planned second detector targets).
- **Recognition spike design spec** — [`superpowers/specs/2026-05-28-recognition-spike-design.md`](superpowers/specs/2026-05-28-recognition-spike-design.md). The build-time source of truth for the recognition slice; the pipeline seam, the three data-flow paths, and the privacy invariants kept in the spike.
- **Rigorous capture pipeline design** — [`superpowers/specs/2026-05-29-rigorous-capture-pipeline-design.md`](superpowers/specs/2026-05-29-rigorous-capture-pipeline-design.md). The thorough still path (tiling, rotations, second-detector seam, head fallback).
- **Roster-encryption protocol** — lives in the separate public **`myclick-protocol`** repo (`PROTOCOL.md`), not in this repo. It defines how the 2048-byte embeddings are end-to-end encrypted and the in-memory-only "Flow A" enrolment posture.
- **ADRs** (`docs/adr/`) — [ADR-0002 (orientation-aware camera capture)](adr/0002-orientation-aware-camera-capture.md) underpins the upright-frame assumption every stage relies on; [ADR-0001 (review-screen zoom)](adr/0001-review-zoom-uiscrollview-native-markers.md) covers how the still path's per-face decisions are surfaced; [ADR-0003 (open-source posture)](adr/0003-open-source-posture-private-working-public-mirror.md) explains why this code is auditable.
- **Tracked recognition work (GitHub issues):**
  - #130 — Detection recall: profile / yaw-angled faces never detected (fail-open) — needs a second detector. *(the planned YuNet seam)*
  - #104 — Calibrate the recognition match threshold using the bench. *(where 0.40 came from)*
  - #98 — Post-shutter (still) recognition path does not match enrollment crop.
  - #50 — Recognition precision: a stranger is matched as a known person (false accept).
  - #44 — Recognition quality: standardise the face crop + align to landmarks. *(closed — the shipped alignment)*
  - #59 — CaptureProcessor silently obscures enrolled people when CoreML is unavailable. *(closed — the "recognition unavailable" flag)*
  - #51 — Detection recall: faces not detected are never obscured. *(closed — drove the tiling + rotation recall passes)*
  - #118 — RecognitionConfig.matchThreshold has no automated tests.
