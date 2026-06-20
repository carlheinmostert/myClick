# WWDC 2026 — impact on myClick's face pipeline (research, 2026-06-11)

## Table of Contents

1. [WWDC 2026 (June 8-12, 2026) — relevance to myClick](#wwdc-2026-june-8-12-2026--relevance-to-myclick)
2. [1. Vision framework — face detection / landmarks / pose / quality / tracking](#1-vision-framework--face-detection--landmarks--pose--quality--tracking)
3. [2. Segmentation / subject isolation](#2-segmentation--subject-isolation)
4. [3. Public face-embedding / face-recognition / people API](#3-public-face-embedding--face-recognition--people-api)
5. [4. CoreML / ML stack — the big one: Core AI](#4-coreml--ml-stack--the-big-one-core-ai)
6. [5. OS versioning and device floor](#5-os-versioning-and-device-floor)
7. [6. Camera / AVFoundation](#6-camera--avfoundation)
8. [7. Privacy / App Store policy on biometric or face data](#7-privacy--app-store-policy-on-biometric-or-face-data)
9. [Verdict](#verdict)

---

Researched 2026-06-11 (web sources, post-keynote). Commissioned while approving the encrypted face-crop sidecar (feedback stack item 7) — decision (d), re-embedding on a model upgrade, is directly informed by the Core AI findings. Verdicts: no Apple face-embedding API (we keep owning the model); current CoreML MobileFaceNet safe on iOS 27; Core AI (PyTorch -> .aimodel, iOS 27+) is the likely runtime for a future embedder; one new segmentation tool relevant to slice b2; no new face-tracking primitives, subject-lock design unchanged.

# WWDC 2026 (June 8-12, 2026) — relevance to myClick

**Event facts:** Keynote Monday June 8, 2026, Apple Park. Announced: iOS 27, iPadOS 27, macOS 27 "Golden Gate", watchOS 27, visionOS 27, tvOS 27; betas same day, public release in the fall. Software-only keynote, dominated by the rebuilt Siri (built around Google Gemini models running in Private Cloud Compute) and Tim Cook's farewell as CEO. Sources: [Engadget recap](https://www.engadget.com/2189698/everything-announced-at-apples-wwdc-2026-keynote/), [MacRumors recap, 2026-06-08](https://www.macrumors.com/2026/06/08/wwdc-2026-recap/), [TechCrunch, 2026-06-09](https://techcrunch.com/2026/06/09/wwdc-2026-everything-announced-on-siri-ai-os-27-apple-intelligence-and-more/), [developer.apple.com/wwdc26](https://developer.apple.com/wwdc26/).

## 1. Vision framework — face detection / landmarks / pose / quality / tracking

**Announced:** The only Vision session this year is "What's new in image understanding" ([WWDC26 session 237](https://developer.apple.com/videos/play/wwdc2026/237/)). New items: (a) **`GenerateIterativeSegmentationRequest`** ("tap-to-segment", below), (b) **Vision now available on watchOS**, (c) saliency-based cropping highlighted (the objectness saliency request itself predates 2026), (d) Vision OCR/barcode exposed as tools inside Foundation Models. **No new or changed face-detection, face-landmarks, head-pose, face-capture-quality, or tracking APIs were announced.** Facial analysis and object tracking were mentioned only as existing capabilities. The session, [Apple's official ML what's-new page](https://developer.apple.com/machine-learning/whats-new/), and the [WWDC26 iOS guide](https://developer.apple.com/wwdc26/guides/ios/) list nothing new for tracking. (visionOS 27 did enhance *reference-object* tracking — rigid 3D objects via RealityKit, [session 283](https://developer.apple.com/videos/play/wwdc2026/283/), with some iOS support — but that is for physical objects with 3D models, not faces.)

**Impact on myClick:** Nothing found/announced for face tracking. Our "lock onto one face and track across frames" design still rests on the existing primitives (`VNTrackObjectRequest` / `TrackObjectRequest`, or detection + our own association). No redesign trigger.

## 2. Segmentation / subject isolation

**Announced:** **`GenerateIterativeSegmentationRequest`** — interactive "tap-to-segment" of *any* object, seeded by a point, bounding box, lasso, or scribble, refinable by adding/subtracting points; returns a pixel-buffer mask; requires an on-device model download via `downloadAssets` / `assetStatus` ([session 237](https://developer.apple.com/videos/play/wwdc2026/237/)). It is presented as an interactive still-image editing tool, not a real-time per-frame camera-preview API. No successor to `VNGeneratePersonInstanceMaskRequest` and no real-time person-instance variant was announced.

**Impact on myClick:** Genuinely useful for the subject-only feature: we can seed it with a face/torso bounding box (no user tap required) to get a one-person mask on a captured frame or in review. For the live preview path, iOS 17's `VNGeneratePersonInstanceMaskRequest` remains the tool; tap-to-segment is the higher-quality still/review-pass option. Caveats: 2026-OS-generation availability and a model-asset download (an offline/fail-closed consideration for us).

## 3. Public face-embedding / face-recognition / people API

**Nothing found/announced.** No face-identification, face-embedding, or PhotoKit "people" API was opened to third parties at WWDC 2026 — checked Apple's [ML what's-new](https://developer.apple.com/machine-learning/whats-new/), the [WWDC26 iOS guide](https://developer.apple.com/wwdc26/guides/ios/), session 237, and tech-press coverage. Photos' new "AI reframing"/"Spatial Reframing" editing uses Apple's facial recognition internally but remains private ([Geeky Gadgets](https://www.geeky-gadgets.com/ios-27-features-wwdc-2026/)). The Foundation Models framework gained image inputs ("the on-device model gains vision", [session 241](https://developer.apple.com/videos/play/wwdc2026/241/)) — but that is an LLM describing images, not an identity/embedding API, and is unusable for biometric matching.

**Impact on myClick:** Status quo holds — we keep owning the embedder (MobileFaceNet today, better model later). Apple gave us no replacement.

## 4. CoreML / ML stack — the big one: Core AI

**Announced (confirmed at WWDC, after March rumors):** **Core AI**, a new on-device inference framework — the one powering Apple Intelligence — now public: memory-safe Swift API (`AIModel`), new **`.aimodel`** format, PyTorch conversion via a `coreai-torch` Python package, ahead-of-time compilation, fine-grained memory control, zero-copy data paths, stateful execution (KV caches), dedicated Instruments + visual debugger, full CPU/GPU/Neural Engine use. Sessions: ["Meet Core AI" (324)](https://developer.apple.com/videos/play/wwdc2026/324/), 325, 326; [State of the Union (102)](https://developer.apple.com/videos/play/wwdc2026/102/). **Core ML is NOT deprecated:** Apple's sessions contain no deprecation statement; press analysis confirms Core ML and Core AI coexist in iOS 27 with no announced sunset date, UIKit/SwiftUI-style ([byteiota, ~2026-06-08](https://byteiota.com/apple-core-ai-replaces-core-ml-migrate-or-miss-out/); rumor antecedents: [9to5Mac, 2026-03-01](https://9to5mac.com/2026/03/01/apple-replacing-core-ml-with-modernized-core-ai-framework-for-ios-27-at-wwdc/)). The shown conversion path is PyTorch→`.aimodel`; no Core ML→Core AI converter and no TFLite path was shown. MLX separately gained Metal 4, GPU Neural Accelerators, and distributed training ([ML what's-new](https://developer.apple.com/machine-learning/whats-new/)).

**Impact on myClick:** Our TFLite→CoreML MobileFaceNet keeps working on iOS 27 — no breakage. But Core AI is clearly where new runtime capability lands now; a *future* better embedder would ideally ship as PyTorch→`.aimodel` — which is iOS 27+ only (new framework this cycle), so on a min-iOS-17 target it would have to be a conditional fast-path alongside the CoreML model, or wait until our floor rises.

## 5. OS versioning and device floor

**Announced:** The 2026 release is **iOS 27** (skipping nothing — 26 was the 2025 release). iOS 27 supports **iPhone 11 and newer** plus iPhone SE 2/3 — i.e., the same floor as iOS 26, no iPhones dropped this year ([MacRumors, 2026-06-08](https://www.macrumors.com/2026/06/08/apple-releases-ios-27-beta-1/), [TechCrunch](https://techcrunch.com/2026/06/09/wwdc-2026-everything-announced-on-siri-ai-os-27-apple-intelligence-and-more/)). watchOS/iPadOS/tvOS dropped some older devices. Mac side: Intel support is finished; **Xcode 27 is Apple-silicon-only**, and once an app is recompiled with Xcode 27 the option to opt out of the Liquid Glass design is **removed** ([State of the Union](https://developer.apple.com/videos/play/wwdc2026/102/)). New Siri/Apple Intelligence requires iPhone 15 Pro+ — irrelevant to us.

**Impact on myClick:** iPhone 12 / iOS 17 floor is comfortably inside support; nothing forces a floor change. One flag: whenever we move CI/dev to Xcode 27, the app auto-adopts Liquid Glass on iOS 26+ devices — a UI-audit task, not a blocker.

## 6. Camera / AVFoundation

**Announced (three WWDC26 sessions):**
- ["Build a responsive camera app that launches quickly" (303)](https://developer.apple.com/videos/play/wwdc2026/303/) — Deferred Start (`automaticallyRunsDeferredStart`, `isDeferredStartEnabled`; appears to be iOS 26-era API given a consolidated best-practices treatment — version tagging in summaries was inconsistent, verify in docs), hardware-cost/system-pressure guidance, and new-in-iOS-27 **`AVProVideoStorage`** for deterministic high-data-rate video writes (works with `AVAssetWriter`).
- ["Implement high resolution photo capture" (304)](https://developer.apple.com/videos/play/wwdc2026/304/) — new `AVCaptureResolvedSettings.photoProcessingTimeRange`; new-in-iOS-27 `fastCapturePrioritization` on `AVCapturePhotoOutput` (iPhone 16/17: auto-downgrades Quality→Balanced during rapid bursts, routes through deferred processing); responsive-capture/`captureReadiness` best practices.
- ["Support the Center Stage front camera" (341)](https://developer.apple.com/videos/play/wwdc2026/341/) — adopting the square-sensor front camera (iPhone 17 hardware; `dynamicAspectRatio` from iOS 26).

**Impact on myClick:** No disruptive changes — all additive. Worth noting for our pipeline: `fastCapturePrioritization` and deferred photo processing change *when* a final photo arrives on new iPhones (our in-memory obscure-then-write flow should be built against proxy/deferred delivery semantics), and Deferred Start is a free camera-launch win. `AVProVideoStorage` may matter later for ProRes/Flow-B video.

## 7. Privacy / App Store policy on biometric or face data

**Nothing biometric-specific found at WWDC 2026.** No new App Review rule or entitlement around on-device face data was announced. Adjacent but distinct: (a) the guideline 5.1.2(i) requirement to disclose and get explicit permission before sharing personal data with *third-party AI* predates WWDC (November 2025 guideline update — [TechRepublic](https://www.techrepublic.com/article/news-apple-app-review-guidelines-ai-data-sharing/)) and doesn't touch us (no third-party AI, no data sharing); (b) iOS 27 makes **child accounts mandatory under 13** with age-tailored safeguards to 18 ([MacRumors recap](https://www.macrumors.com/2026/06/08/wwdc-2026-recap/)) — worth tracking for school-Click onboarding copy, not for our pipeline.

## Verdict

(a) **Embedding-model upgrade outlook — mildly improved, decision validated.** No Apple face-embedding API appeared, so we still own the model; but Core AI (PyTorch→`.aimodel`, iOS 27+) is now the obvious deployment target for the *next* embedder, and Core ML is not deprecated, so the current MobileFaceNet CoreML model is safe. Storing encrypted face crops for future re-embedding was the right call — the better-model path now has a first-class Apple runtime waiting.
(b) **Subject-only segmentation — one real new tool.** `GenerateIterativeSegmentationRequest` (seedable by box, not just tap) is a high-quality one-subject mask for stills/review on iOS 27+; live preview still means `VNGeneratePersonInstanceMaskRequest` (iOS 17). Plan: instance-mask live, tap-to-segment as the 27+ quality pass.
(c) **Face-tracking/lock design — unchanged.** No new Vision tracking primitives at WWDC 2026; build on existing `TrackObjectRequest`/detection-association as designed.
