# Slice 1 — Local recognition spike: design spec

*Status: approved (design locked 2026-05-28). This document transcribes the approved design; it is the build-time source of truth for Slice 1. The cross-session progress tracker is [docs/implementation-plan.md](../../implementation-plan.md).*

## Table of contents

1. [Purpose and what this proves](#1-purpose-and-what-this-proves)
2. [Scope](#2-scope)
3. [Platform and constraints](#3-platform-and-constraints)
4. [Architecture overview](#4-architecture-overview)
5. [The RecognitionPipeline seam](#5-the-recognitionpipeline-seam)
6. [New myClick components](#6-new-myclick-components)
7. [The three paths (data flow)](#7-the-three-paths-data-flow)
8. [Privacy invariants kept in the spike](#8-privacy-invariants-kept-in-the-spike)
9. [Reuse plan: lifting homefit's pipeline](#9-reuse-plan-lifting-homefits-pipeline)
10. [Success criteria](#10-success-criteria)
11. [Testing approach](#11-testing-approach)
12. [Open decisions for the writing-plans step](#12-open-decisions-for-the-writing-plans-step)
13. [Explicitly out of scope](#13-explicitly-out-of-scope)

---

## 1. Purpose and what this proves

Slice 1 is a **keepable on-device recognition spike**. In plain English: enrol two or three consenting adults on the phone, point the camera at them, and watch the people it knows stay sharp while everyone else's face is blurred — live in the viewfinder, and in the photo that lands in Apple Photos when you press the shutter.

It exists to retire the **single biggest technical kill-risk** before any backend, crypto, sharing, or Clicks work begins: *can on-device face recognition reliably tell "my people" from strangers, drive a convincing obscuring pipeline, and do it fast enough to feel like a real camera?* If the answer is no, nothing else about myClick matters, so we prove it first and cheaply.

"Keepable" means the code is built clean enough to survive into the real product — specifically, the recognition core sits behind one well-defined interface (the future shared-library seam, see [§5](#5-the-recognitionpipeline-seam)). Crypto, backend, Clicks, premises, and UI polish are deliberately **not** in this slice.

## 2. Scope

**In scope (locked — "Scope B"):**

- **Enrolment** of 2-3 consenting adults locally on the device, each captured as a small set of multi-angle face templates.
- **Live viewfinder obscuring:** a real camera preview where enrolled faces stay sharp and every other detected face is blurred in near-real-time.
- **Shutter capture:** pressing the shutter writes the **obscured** full-resolution photo to Apple Photos. The original full-res frame is held in memory only, processed in memory, and zeroed immediately — it is never written to disk.

This scope stresses recognition across multiple people, angles, lighting, and distance, and it exercises the Mode-A capture path end to end (camera -> detect -> embed -> match -> obscure -> save).

**Out of scope** is enumerated in [§13](#13-explicitly-out-of-scope). The short version: no backend, no encryption, no Clicks/membership, no premises/geofencing, no Mode B import, no video, no billing, no production UI.

## 3. Platform and constraints

- **Language / UI:** Swift + SwiftUI.
- **Min target:** iOS 17+, iPhone 12+ (A14+ Neural Engine). Runs **on device** — the simulator has no camera and no Neural Engine, so device verification is required for the recognition and viewfinder claims.
- **Frameworks:** AVFoundation (capture), Vision (face detection), CoreML (MobileFaceNet embedding), CoreImage (obscuring), Accelerate (vector math), Photos (save). No third-party SDKs.
- **Name-agnostic:** trademark is not cleared, so do not hard-code "myClick" into the bundle identifier or module names. Use an abstracted product/module name and a single themeable accent colour; brand assets are placeholders.
- **Test population:** Carl's own face plus consenting adults only. No third-party children until the legal stack (DPIA, Information-Regulator registration) is in place — that gate blocks *launch*, not *building*.
- **Solo capacity:** the slice is phased thin; it does the one risky thing and stops.

## 4. Architecture overview

The system is two layers plus an output sink:

- **`RecognitionPipeline` (the seam)** — the pure computer-vision/ML core: detect faces, embed a face crop into a vector, match a vector against the enrolled roster. This is lifted from homefit and is the boundary we will later extract into a shared public Swift package. myClick code touches *only* this interface, never the homefit internals behind it.
- **myClick spike code (new)** — the camera layer, enrolment flow, local plaintext store, obscuring, and the SwiftUI viewfinder + shutter. This is the app around the seam.
- **Apple Photos** — the only persistent output, and only ever the obscured image.

Node fill: amber = new myClick code; light-blue = recognition pipeline reused from homefit behind the seam. Edge colour marks the path: green = viewfinder (live recognise-and-obscure loop to the screen); blue = shutter (capture -> obscured photo to Photos; reuses the live trunk, diverging only at the output); orange = enrolment.

```mermaid
flowchart TB
    subgraph NEW["myClick spike — new code"]
        cam["Camera layer<br/>AVCaptureSession<br/>viewfinder frames + photo output"]
        enrol["Enrolment<br/>capture frames -> N templates / person"]
        store["Local store (plaintext)<br/>enrolled Persons + templates"]
        obscure["Obscuring<br/>CoreImage blur on non-matched faces<br/>fail-closed"]
        ui["Viewfinder + shutter (SwiftUI)"]
    end
    subgraph PIPE["RecognitionPipeline interface — the shared-lib seam"]
        detect["Face detection<br/>Vision VNDetectFaceRectangles"]
        embed["Embedder — REUSED from homefit<br/>MobileFaceNet CoreML -> 512-float"]
        match["Matcher — REUSED<br/>cosineSimilarity + threshold"]
    end
    photos[("Apple Photos<br/>obscured output only")]

    cam -->|frames| detect
    detect -->|face crops| embed
    embed -->|embeddings| match
    store -->|roster| match
    match -->|match / no-match| obscure
    cam -->|source frame| obscure
    obscure -->|live overlay| ui
    obscure -->|on shutter: full-res, original zeroed| photos
    enrol -->|face crops| embed
    embed -->|templates| store

    classDef reused fill:#e7f0ff,stroke:#58a,color:#000;
    classDef newc fill:#fff3d6,stroke:#caa,color:#000;
    class detect,embed,match reused;
    class cam,enrol,store,obscure,ui newc;

    linkStyle 0,1,2,3,4,5,6 stroke:#2e8b57,stroke-width:2px;
    linkStyle 7 stroke:#2a6fdb,stroke-width:2.5px;
    linkStyle 8,9 stroke:#cc7a00,stroke-width:2px;
```

## 5. The RecognitionPipeline seam

This is the most important boundary in the slice — get it clean and the later shared-library extraction is a move, not a rewrite. The seam takes images in and returns results out. It knows nothing about cameras, app state, crypto, storage, or UI.

### 5.1 Types

```swift
// A 512-dimensional, L2-normalised face embedding.
// Backing storage is the 2048-byte (512 x Float32) blob the model emits.
struct Embedding {
    let values: [Float]          // length 512, unit L2 norm
    var blob: Data { ... }       // 2048-byte little-endian Float32 view
    init(blob: Data)             // parse + defensive re-normalise
}

// One detected face in an image, in that image's pixel coordinates.
struct FaceBox {
    let rect: CGRect             // face bounding box in image pixels
    // landmarks intentionally omitted for the spike (see §12)
}

// A person enrolled locally, with their multi-angle templates.
struct EnrolledPerson: Identifiable {
    let id: UUID
    var name: String
    var templates: [Embedding]   // ~N multi-angle templates (see §12)
}

// The outcome of matching one embedding against the roster.
struct MatchResult {
    let person: EnrolledPerson?  // nil => no match => treat as stranger
    let similarity: Double       // best cosine similarity considered
    let isMatch: Bool            // similarity >= threshold
}
```

### 5.2 Protocol

```swift
protocol RecognitionPipeline {
    /// Detect faces in an image. Vision VNDetectFaceRectangles.
    func detectFaces(in image: CGImage) -> [FaceBox]

    /// Embed a (roughly tight) face crop into a 512-float L2-normalised vector.
    /// Resize-to-112x112 + normalisation happen inside.
    func embed(face: CGImage) throws -> Embedding

    /// Match one embedding against the enrolled roster.
    /// Default policy: score each person as the MAX cosine similarity over
    /// their templates; the best-scoring person above threshold wins;
    /// otherwise person = nil (stranger).
    func match(_ embedding: Embedding, against roster: [EnrolledPerson]) -> MatchResult
}
```

### 5.3 Embedder contract (fixed by the model — do not drift)

- **Input:** Float32 `(1, 3, 112, 112)` NCHW, RGB, normalised `(pixel - 127.5) / 128.0`.
- **Output:** Float32 `(1, 512)`, L2-normalised (re-normalise defensively on read).
- **Similarity:** `cosineSimilarity(a, b) = dot(a, b)` because both inputs are unit-norm.
- **Blob:** 2048 bytes (512 x 4). `modelVersion = 1`.

These are the homefit `MobileFaceNetEmbedder` contract verbatim; the spike must not silently change preprocessing or dimensions.

### 5.4 Matching policy (spike default)

- Score each enrolled person as the **maximum** cosine similarity between the probe embedding and any of that person's templates.
- The highest-scoring person whose score is `>= threshold` is the match; ties are not expected with 2-3 people, but if two are within a small epsilon, take the higher score.
- No person clears the threshold -> `isMatch = false`, `person = nil` -> the face is a stranger -> it gets obscured.
- The threshold is a single tunable constant, calibrated empirically during the spike (see [§12](#12-open-decisions-for-the-writing-plans-step)).

## 6. New myClick components

Each is a focused unit with one job. They talk to the pipeline only through the [§5](#5-the-recognitionpipeline-seam) protocol.

### 6.1 Camera layer

- Owns the `AVCaptureSession`: a video-data output for the live viewfinder stream and a photo output for full-resolution capture.
- Publishes viewfinder frames (as `CVPixelBuffer`/`CGImage`) to the recognition + obscure loop on a background queue.
- Provides a `capturePhoto()` that returns the full-resolution frame **in memory** for the shutter path — it does not save anything itself.
- Handles camera permission and the front/back camera choice (back camera is the default for the spike).

### 6.2 Enrolment

- Captures a person one at a time. **Exactly-one-face gate:** a frame is only accepted as an enrolment sample when the detector finds exactly one face (zero or multiple faces -> reject with guidance).
- Collects roughly N multi-angle templates per person (N starting around 6, tuned in-spike — see [§12](#12-open-decisions-for-the-writing-plans-step)), embedding each accepted crop and storing the vector.
- After embedding, the enrolment frame is dropped from memory — we keep the vector, not the picture.
- Produces an `EnrolledPerson` and hands it to the local store.

### 6.3 Local store (plaintext)

- Persists the roster — `[EnrolledPerson]` with names and templates — as plain `Codable` to the app's container.
- **Crypto is deliberately deferred.** This store is plaintext on purpose for the spike; it is replaced wholesale by the Secure-Enclave-backed encrypted store in a later slice. It must be a small, swappable unit so that replacement is clean.
- Supplies the roster to the matcher and supports add / rename / delete of enrolled people.

### 6.4 Obscuring

- Applies a **CoreImage Gaussian blur to the face regions of non-matched faces only** (face-only, not whole-body — whole-body looks aggressive).
- **Fail-closed**, at the granularity of a face: any detected face that is not a positive match is blurred. If the pipeline cannot decide, it obscures.
- **Frame-level fail-closed:** if processing a frame fails outright (e.g. detection throws), the viewfinder must not present an unprocessed clear frame, and the shutter must not save one — see [§7](#7-the-three-paths-data-flow).
- Used by both the live path (preview overlay) and the shutter path (full-res output), so it operates on a CGImage + the set of boxes-to-blur and returns the obscured image.

### 6.5 Viewfinder + shutter (SwiftUI)

- The single screen: a live camera preview with blur applied to strangers, a shutter button, and a minimal way to reach enrolment and manage the roster.
- Deliberately unpolished — system defaults, one themeable accent, no brand chrome.
- On shutter, drives the [§7.2](#72-shutter-path-blue) flow and confirms the obscured save (or surfaces a fail-closed error).

## 7. The three paths (data flow)

### 7.1 Viewfinder path (green — live)

1. Camera emits a viewfinder frame.
2. On a **background queue, throttled to ~15-20 fps** (not every frame — detection/embed/match is the expensive part), run: detect faces -> embed each face crop -> match each against the roster.
3. Compute the set of boxes for non-matched faces.
4. Obscure those boxes over the preview and show it.

Known spike-level tradeoff: because detection is throttled and asynchronous, fast motion can briefly desync a face from its last-known box. Fail-closed means we err toward over-blurring during that lag; validating that this still "feels real" is part of the success bar. Tune the throttle to balance smoothness against lag.

### 7.2 Shutter path (blue — capture)

1. Capture the **full-resolution** frame into memory.
2. Run the same detect -> embed -> match trunk on the full-res frame (not the downscaled preview — the saved photo must be obscured on its own pixels).
3. Obscure all non-matched faces on the full-res image.
4. Write **only the obscured** image to Apple Photos.
5. **Zero the original** full-res frame from memory immediately; it is never written to disk.
6. If any step fails such that we cannot guarantee a correctly-obscured result, **abort the save and surface an error** — never fall back to writing the original.

### 7.3 Enrolment path (orange)

1. Camera frame -> detect.
2. Accept only if exactly one face is present.
3. Embed the single face crop -> append the template to the in-progress person.
4. Repeat until ~N multi-angle templates are collected.
5. Persist the `EnrolledPerson` to the local store; drop the frames.

## 8. Privacy invariants kept in the spike

Even though crypto and backend are deferred, the spike must already honour the product's load-bearing privacy guarantees, because they are pipeline-shaped, not storage-shaped:

- **Originals never touch disk.** In the shutter path the unobscured full-res frame exists in memory only, is processed in memory, and is zeroed immediately; only the obscured output is written.
- **No persistent biometric for unrecognised faces.** Embeddings computed for non-enrolled (stranger) faces are used in memory for the obscure-or-keep decision and then discarded — never stored. We do not build a database of people we have no consent to remember.
- **Enrolment keeps the vector, not the image.** Enrolment frames are dropped after the template embedding is extracted.
- **Fail-closed everywhere.** Uncertainty resolves to obscuring, never to exposing.

The one thing the spike does **not** yet do is encrypt the stored templates — that is the explicit, scoped deferral in [§6.3](#63-local-store-plaintext), replaced in a later crypto slice.

## 9. Reuse plan: lifting homefit's pipeline

The recognition core already exists, debugged, in homefit. We **reuse, not rebuild**.

- **Model in hand:** `MobileFaceNet.mlmodel` — no TFLite conversion needed. Source copies live at `/Users/chm/dev/TrainMe/app/ios/Runner/MobileFaceNet.mlmodel` and `/Users/chm/dev/TrainMe/tools/safe-mode-v2-bench/Sources/SafeModeBench/MobileFaceNet.mlmodel`.
- **Clean, dependency-light source to lift** (from `/Users/chm/dev/TrainMe/tools/safe-mode-v2-bench/Sources/SafeModeBench/`): `MobileFaceNetEmbedder.swift`, `PersonSegmenter.swift`, `SafeModeV2Pipeline.swift`, `SafeModeV2VideoPipeline.swift`, `Package.swift`. These depend only on CoreML / CoreImage / Vision / Accelerate.
- **How it is adapted:** the embedder and matcher are wrapped to implement the [§5](#5-the-recognitionpipeline-seam) `RecognitionPipeline` protocol. myClick code calls the protocol; the homefit-derived code is the concrete implementation behind it. `PersonSegmenter` is for whole-body segmentation and is **not** needed for the face-only spike — lift only what the seam requires.
- **The shared-library extraction is deferred, deliberately.** Later — when neither homefit nor myClick is mid-flight — the pure detect/embed/match core (image in, result out; no app/crypto/storage) is extracted into a standalone **public** Swift package that both apps depend on. Public is fine: homefit's "Safe Mode" benefits from the same auditability. This refactor is **not** part of Slice 1; the slice just keeps the boundary clean so the later move is cheap.

## 10. Success criteria

On an iPhone 12 or newer, with 2-3 enrolled adults:

- Enrolled people stay **sharp**; strangers are **reliably blurred** across varied angles, lighting, and distance.
- The viewfinder sustains roughly **15-20 fps** and feels like a real camera, not a slideshow.
- The blur is **convincing** — a stranger's face is genuinely obscured, not merely softened.
- **False accepts are rare** (a stranger rendered sharp is the worst failure; fail-closed should make this the rare direction).
- The shutter produces a correctly-obscured photo in Apple Photos, with the original provably never written to disk.

Kid-level accuracy is explicitly **not** part of this bar — that is for the closed beta later, with proper consent. The spike is validated on consenting adults.

If these hold, the #1 kill-risk is retired and we proceed to the backend/crypto slices. If recognition or real-time feel cannot be made to work, we have learned that cheaply, before building anything on top.

## 11. Testing approach

- **Pipeline unit tests (simulator-friendly):** the seam is pure functions over images, so it is testable without a camera. Feed fixed face images through `embed` and assert: output length 512, unit norm, deterministic blob; `cosineSimilarity` of a face with itself ~1.0; same-person crops score high, different-person crops score low; `match` returns the right person above threshold and `nil` below it. Use a small set of bundled consenting-adult test images.
- **Obscuring unit tests:** given an image and a set of boxes, assert the output differs (is blurred) inside the boxes and is unchanged outside; assert the fail-closed branch (unknown/empty match -> blur).
- **Enrolment gate test:** zero-face and multi-face frames are rejected; exactly-one-face is accepted.
- **Privacy assertions:** the shutter path writes exactly one asset and the original buffer is released/zeroed; no temp file is created on disk.
- **Device verification (manual, required):** the recognition reliability, fps, and blur-convincingness claims are validated by Carl on a physical iPhone 12+, since the simulator cannot exercise the camera or Neural Engine. Use TDD where it fits the pure units; the device run is the acceptance gate for the success criteria.

## 12. Open decisions for the writing-plans step

These are intentionally left for the planning/implementation step to settle; flagged here so they are not forgotten:

- **Repo location.** New dedicated iOS app repository vs a subdirectory in the `myClick` repo. **Recommendation: a dedicated iOS app repo** — the iOS app is its own deliverable and is slated to be public later. To confirm at planning time.
- **Template count.** Start around **6** multi-angle templates per person; tune empirically.
- **Match threshold.** A single cosine-similarity constant, **calibrated in-spike** against the success bar (minimise false accepts first).
- **Blur method.** Confirm **CoreImage Gaussian blur** is convincing enough at the face region; this is the planned approach.
- **Branch name.** Ask Carl for the branch name (his convention: `feat/` prefix) before substantive code.

## 13. Explicitly out of scope

Not in this slice (each is a later slice or deliberately deferred):

- No backend / Supabase, no network calls.
- No encryption of stored templates (plaintext local store, [§6.3](#63-local-store-plaintext)).
- No Clicks, membership, group keys, or sharing.
- No premises, geofencing, or active-Clicks chip.
- No Mode B (batch import of externally-taken photos).
- No video capture (photo only).
- No billing / licences.
- No production UI, brand assets, onboarding, or settings beyond the minimum to enrol and shoot.
- No post-shutter review screen or per-capture Click exclusion (Mode-A product feature, later).
