# YuNet secondary face detector (vendored)

## Table of contents

1. [What this is](#what-this-is)
2. [Provenance](#provenance)
3. [License](#license)
4. [ONNX -> CoreML conversion (exactly what was done)](#onnx---coreml-conversion-exactly-what-was-done)
5. [The CoreML model contract](#the-coreml-model-contract)
6. [The decode contract](#the-decode-contract)
7. [Unverified assumptions — validate on a Mac](#unverified-assumptions--validate-on-a-mac)
8. [Regenerating the model / wiring into the build](#regenerating-the-model--wiring-into-the-build)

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

## Unverified assumptions — validate on a Mac

Each of these is a guess from the OpenCV/libfacedetection reference that could not be run here. They are
ordered by how badly a wrong guess hurts. **All knobs live in Swift — none need re-converting the model.**

* **A1 — input channel order + value range** *(highest risk).* `YuNetFaceDetector.preprocess` feeds
  **BGR, raw 0...255, no mean/normalisation** (the OpenCV `blobFromImage` default the model was served
  with). If recall is poor, try **RGB**, and/or a `(px-mean)/std` normalisation. One-line change in
  `preprocess`.
* **A2 — eye left/right mapping.** YuNet landmark order is assumed `[0]=right eye, [1]=left eye, [2]=nose,
  [3]=right mouth, [4]=left mouth`. `FaceBox.leftEye` (the image-left eye, per `FaceAlignment`'s
  canonical targets) is set from YuNet point 0. A **swap** would 180-degree-rotate the aligned crop and
  crater the match score (the #98 failure mode) — recognised people detected only by YuNet would come
  back blurred. Check on a near-frontal face YuNet catches that Vision missed.
* **A3 — anchor order.** Assumed **row-major** over the feature grid (`i -> (i/cols, i%cols)`), matching
  an `NCHW -> [N, H*W, C]` reshape and OpenCV's prior generation. If boxes land transposed/shuffled,
  this is why.
* **A4 — preprocessing orientation.** `preprocess` reuses MobileFaceNet's PROVEN full-canvas draw with
  **no vertical flip** (memory row `y` == image row `y`, top-left origin), which is what the top-left
  decode assumes. Reused deliberately to avoid new flip risk, but confirm boxes aren't vertically
  mirrored.
* **A5 — resize mode.** **Stretch** (independent x/y scale, no padding) — matches OpenCV's reference and
  reuses the proven preprocessing path. A letterbox (aspect-preserving) alternative would pass a uniform
  scale + pad to the decoder; switch only if stretch hurts recall.
* **A6 — score threshold.** Default `0.6` (OpenCV's default is `0.9`); lowered to favour recall (#130),
  since an extra box only adds blur (safe/fail-closed) while a missed face is a fail-open. Tune via
  `YuNetFaceDetector(confidenceThreshold:)`.
* **A7 — the converted model is numerically correct.** See the toolchain note above; regenerate with
  pinned torch 2.7.0 if the bench disagrees.

The acceptance gate is the bench (issue #130): case 8 (`IMG_2008`) should recover the **two profile
faces** the floor-fix alone can't, `IMG_2015` should stay detected, and the 8 clean portraits should
show **no false-positive regression**. Also record the per-photo still-path latency delta.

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
