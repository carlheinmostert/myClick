# YuNet secondary face detector (vendored)

## Table of contents

1. [What this is](#what-this-is)
2. [Validation status (2026-06-07, on Mac — issue #131)](#validation-status-2026-06-07-on-mac--issue-131)
3. [Provenance](#provenance)
4. [License](#license)
5. [ONNX -> CoreML conversion (exactly what was done)](#onnx---coreml-conversion-exactly-what-was-done)
6. [The CoreML model contract](#the-coreml-model-contract)
7. [The decode contract](#the-decode-contract)
8. [Assumptions — status after the 2026-06-07 Mac validation (issue #131)](#assumptions--status-after-the-2026-06-07-mac-validation-issue-131)
9. [Regenerating the model / wiring into the build](#regenerating-the-model--wiring-into-the-build)

---

## What this is

YuNet is the secondary face detector that fills Apple Vision's profile / yaw-turned / small-face
recall gap (issue #130). Vision (even Rev3 on the Neural Engine) does not fire on a face turned away
from the camera, so that face is never classified and never obscured — a **fail-open** privacy miss.
YuNet handles non-frontal faces far better; its boxes are unioned with Vision's in
`RecognitionEngine.recognizeStill` (the thorough still path only) and de-duplicated by the existing
`BoxMerging` NMS.

This directory vendors the **source ONNX model**, its **MIT license**, and a **reproducible
conversion script**. The converted CoreML model lives at
`../../Sources/RecognitionKit/Resources/YuNetFace.mlpackage` (a build resource). The Swift that runs
it is `YuNetFaceDetector.swift`; the pure anchor-decode is `YuNetDecoder.swift`.

> **This was authored in a Linux cloud session with no Xcode / no CoreML runtime.** The model
> converts and is structurally valid, but it has **never been run** here, and recall has **not** been
> measured. Everything below is either verified-as-math (the decode, unit-tested in
> `YuNetDecoderTests`) or an **unverified assumption** (section 7) that Carl must confirm on a Mac /
> device via the bench. Do not treat "it builds" or "recall improved" as established — they are not.

## Validation status (2026-06-07, on Mac — issue #131)

Built and bench-validated on a Mac (Xcode 26.5, coremltools 9, torch 2.7.0). YuNet was **completely
non-functional as committed** — three independent defects, all now fixed — and now detects correctly.
It nonetheless ships **OFF behind a feature switch** (a dev-only Settings > Developer toggle; production
reads `RecognitionConfig.secondaryDetectorEnabled == false`; the bench gates it on `MYCLICK_YUNET=1`),
because on the current bench it earns **no measured recall** over the Part-A floor-fix + rotation passes
and can over-blur a non-face subject. Re-enable to validate on profile-heavy footage, then flip the
default once the lift is demonstrated.

Three bugs fixed (the first two were NOT in the assumption list below — they masked everything else):

1. **Packaging (`Package.swift`).** `.process("…YuNetFace.mlpackage")` made SwiftPM *flatten* the
   package's internals (`Manifest.json` + `Data/.../model.mlmodel` + `weights/`) into the resource-bundle
   root, so no `YuNetFace.*` resource survived for the loader to find and YuNet silently fail-soft'd to
   nothing. Fixed: `.copy(...)` ships the `.mlpackage` verbatim; the loader compiles it on the fly
   (`MLModel.compileModel`), same as MobileFaceNet.
2. **Non-contiguous output read (`YuNetFaceDetector.floats`).** CoreML returns the head tensors with a
   PADDED inner stride — e.g. an `[1, 6400, 1]` head reports strides `[204800, 32, 1]` (32-wide ANE
   alignment), so the real anchors sit at physical offsets 0, 32, 64, … The old reader walked the backing
   buffer linearly, gathering mostly padding from the image's first ~200 anchors, so the objectness head
   read as all-zeros → `sqrt(cls·obj)` ≈ 0 → zero detections at any threshold. Fixed: `floats` now walks
   the DECLARED strides (a contiguous array is just the special case).
3. **Model toolchain (A7).** Regenerated `YuNetFace.mlpackage` with the pinned, tested toolchain (torch
   2.7.0, coremltools 9) per section 8, replacing the untested torch-2.12 build. The output-name rename
   was verified correct by value-matching the CoreML outputs against the torch reference.

## Provenance

| | |
| --- | --- |
| Model | `face_detection_yunet_2023mar.onnx` |
| Source | OpenCV Zoo — `models/face_detection_yunet/` (Git LFS) |
| Upstream model | ShiqiYu/libfacedetection.train (`tasks/task1/onnx/yunet.onnx`) |
| Fetched from | `https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_detection_yunet/face_detection_yunet_2023mar.onnx` |
| Size | 232,589 bytes (~0.23 MB) |
| SHA-256 | `8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4` |
| ONNX | ir_version 6, opset 11, producer `pytorch 1.7` |

The `2023mar` variant has a **fixed** `1x3x640x640` input (the `2026may` variant is dynamic-shape but
needs OpenCV 5.x's runtime; we don't use it). Fixed shape is simpler and cleaner to convert.

## License

**MIT** — `Copyright (c) 2020 Shiqi Yu <shiqi.yu@gmail.com>`. Full text in `./LICENSE`. MIT permits
commercial use, so YuNet is clear for myClick. (SCRFD / RetinaFace were ruled out: InsightFace's
pretrained weights are non-commercial research only.) The MIT notice ships in the repo here; keep it
alongside the model.

## ONNX -> CoreML conversion (exactly what was done)

coremltools >= 7 removed the direct ONNX frontend, and coremltools 9 only accepts TensorFlow or
PyTorch (TorchScript). The clean, dependency-light route for this PyTorch-exported, fixed-shape model:

```
ONNX --(onnx2torch)--> torch.nn.Module --(jit.trace)--> TorchScript --(coremltools)--> .mlpackage
```

No onnx-runtime / onnx-tf / TensorFlow involved, and **nothing onnx-runtime ships in the app** (hard
constraint: Apple-native CoreML only). `torch` + `onnx2torch` are **build-time only**.

`convert_yunet_to_coreml.py` in this directory is the runnable script. It:

1. reads the ONNX graph output names (`cls_8 cls_16 cls_32 obj_8 obj_16 obj_32 bbox_8 bbox_16 bbox_32
   kps_8 kps_16 kps_32`) — their **order** is the source of truth for which converted output is which;
2. converts ONNX -> torch (`onnx2torch`), traces at `(1, 3, 640, 640)`;
3. `ct.convert(..., convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17)`;
4. **renames** coremltools' auto-generated outputs (`var_762`, ...) back to the ONNX names, in graph
   order, so the Swift decoder addresses them by stable name (`cls_8` ...), not by tool-version-specific
   `var_NNN`;
5. saves the `.mlpackage` and reloads its spec to confirm the names stuck.

**What actually ran in the cloud session that produced the committed `.mlpackage`:**
`coremltools 9.0`, `onnx 1.21.0`, `onnx2torch 1.5.15`, **`torch 2.12.0+cu130`**. coremltools 9 has only
been *tested* up to torch 2.7.0, and it warned about the mismatch. The conversion did **not** error and
the saved model is structurally valid (mlProgram; input `input` `[1,3,640,640]`; 12 correctly-named
FP16 outputs with the expected shapes). But a too-new torch can convert cleanly and still be
numerically wrong. **Treat the committed `.mlpackage` as UNVALIDATED.** If the bench shows it
mis-detecting, regenerate it on a Mac with the pinned, tested toolchain (section 8) before debugging
the Swift.

## The CoreML model contract

* **Input** `input`: Float (NCHW) `[1, 3, 640, 640]`. (IO is FP16 in the converted model; the Swift
  side builds the `MLMultiArray` in the model's own input dtype.)
* **Outputs** (12), per stride `s in {8, 16, 32}`:
  * `cls_s`  `[1, N_s, 1]`  — face-class score, **already sigmoid-activated** (in 0...1).
  * `obj_s`  `[1, N_s, 1]`  — objectness/IoU score, sigmoid-activated (0...1).
  * `bbox_s` `[1, N_s, 4]`  — box regression `(dx, dy, dw, dh)`.
  * `kps_s`  `[1, N_s, 10]` — 5 landmark `(x, y)` regressions.
  * where `N_8 = 80*80 = 6400`, `N_16 = 40*40 = 1600`, `N_32 = 20*20 = 400`.

The model is a pure tensor -> tensor function. Resize, channel order, value range, and anchor decode are
deliberately **kept in Swift** (reviewable + tunable without re-converting).

## The decode contract

Implemented in `YuNetDecoder.swift`, unit-tested in `YuNetDecoderTests.swift` (pure math, no CoreML).
For grid cell `(row r, col c)` at stride `s`:

* **confidence** = `sqrt(cls * obj)` (OpenCV `FaceDetectorYN` rule); below the threshold -> dropped.
* **box** (model-input pixel space, top-left origin):
  `cx = (c + dx)*s`, `cy = (r + dy)*s`, `w = exp(dw)*s`, `h = exp(dh)*s`, rect `(cx - w/2, cy - h/2, w, h)`.
* **landmarks**: `lx = (c + kps.x)*s`, `ly = (r + kps.y)*s` (no exp).
* coordinates are mapped back to original image pixel space by the inverse of the detector's resize
  (`orig = (model - pad)/scale` per axis), so `FaceBox.rect`/eyes match `FaceDetector.boxes(...)`.

## Assumptions — status after the 2026-06-07 Mac validation (issue #131)

Each was a guess from the OpenCV/libfacedetection reference that could not be run in the cloud session.
They are ordered by how badly a wrong guess hurts. **All knobs live in Swift — none need re-converting
the model.** Status below reflects what the Mac/bench validation actually showed.

* **A1 — input channel order + value range** *(highest risk).* **CONFIRMED CORRECT.**
  `YuNetFaceDetector.preprocess` feeds **BGR, raw 0...255, no mean/normalisation**. On a real face the
  torch reference scored 0.93 (cls 0.87, obj 0.998) with BGR 0...255; RGB also worked frontally but
  FAILED on profile faces (0.16), and any `/255` or `(x-127.5)/128` normalisation collapsed objectness to
  ~0.003 (no detections). So BGR-raw-0...255 is the right and only good choice — leave it.
* **A2 — eye left/right mapping.** **Appears correct (not adversarially tested).** With YuNet on, the
  faces it won in NMS that were enrolled stayed *recognised* (no 180-degree-rotation match collapse, the
  #98 failure mode), so `leftEye <- point 0` is not obviously swapped. Re-confirm on a near-frontal face
  only YuNet catches when validating interactively.
* **A3 — anchor order.** **CONFIRMED** row-major (`i -> (i/cols, i%cols)`): decoded boxes land on the
  actual faces in the bench renders (not transposed/shuffled).
* **A4 — preprocessing orientation.** **CONFIRMED:** boxes are not vertically mirrored (faces land
  upright in the renders).
* **A5 — resize mode.** **CONFIRMED** stretch (independent x/y scale, no pad) detects correctly; no need
  to switch to letterbox.
* **A6 — score threshold.** Default `0.6` (OpenCV's is `0.9`), lowered to favour recall (#130). On the
  bench, real faces scored **0.79–0.94** and a non-face false positive (a pet) scored **0.643** — so
  raising to **~0.70** cleanly separates them. Left at 0.6 for now (YuNet is gated OFF); revisit when
  validating the lift. Tune via `YuNetFaceDetector(confidenceThreshold:)`.
* **A7 — the converted model is numerically correct.** **RESOLVED:** regenerated with the pinned torch
  2.7.0 / coremltools 9 toolchain (section 8) and validated end-to-end via `coremltools.predict`
  (obj 0.998 on a real face). The output-name rename was verified by value-matching CoreML outputs to the
  torch reference, so the positional rename in the convert script is correct for this model.

Bench outcome against the original acceptance gate (issue #130): case 8 (`IMG_2008`) **already** recovers
its profile faces from the Part-A floor-fix + rotation passes (5 faces with OR without YuNet), so YuNet
added no unique face on this bench; `IMG_2015` stays detected; the clean portraits showed one
false-positive *regression* — YuNet blurred a pet (`IMG_2103`, the cat). Measured per-photo still-path
cost on a Mac debug build was ~0.12s. Net: the floor-fix is the validated win here; YuNet ships gated OFF
until a profile-heavy bench case demonstrates its benefit.

## Regenerating the model / wiring into the build

The model is already at `../../Sources/RecognitionKit/Resources/YuNetFace.mlpackage` and registered in
`Package.swift`. To regenerate it cleanly on a Mac (recommended before trusting the committed binary):

```sh
cd ios/RecognitionKit/Vendor/YuNet
python3 -m venv .venv && source .venv/bin/activate
pip install "torch==2.7.0" onnx onnx2torch "coremltools>=8,<10"
python3 convert_yunet_to_coreml.py \
    --onnx face_detection_yunet_2023mar.onnx \
    --out  ../../Sources/RecognitionKit/Resources/YuNetFace.mlpackage
```

The `Package.swift` resource entry is already present:

```swift
.process("Resources/YuNetFace.mlpackage")
```

SwiftPM compiles the `.mlpackage` to `.mlmodelc` at build time; `YuNetFaceDetector` loads it from
`Bundle.module`. If the model is ever absent, `YuNetFaceDetector` throws (logged once, loudly) and the
secondary union contributes nothing — capture stays byte-for-byte Vision-only (fail-soft).
