# RecognitionKit

## Table of Contents

1. [What this is](#what-this-is)
2. [Canonical ownership of the embedder](#canonical-ownership-of-the-embedder)
3. [Public surface](#public-surface)
4. [The CoreML model ships with the package](#the-coreml-model-ships-with-the-package)
5. [How homefit consumes RecognitionKit](#how-homefit-consumes-recognitionkit)
6. [Building](#building)

---

## What this is

RecognitionKit is the Swift Package that owns myClick's on-device face
recognition: face detection, alignment, the MobileFaceNet embedder, matching,
and capture-quality scoring. The myClick iOS app links it as a local SwiftPM
package (see `ios/project.yml`).

It builds and runs identically on iOS and macOS — the embedder uses only
CoreML, CoreImage, and Accelerate — so the package can be exercised on a Mac
bench as well as on device.

## Canonical ownership of the embedder

`MobileFaceNetEmbedder` — the single most privacy-critical type in the
product, the one that turns a face crop into the 2048-byte vector that
uniquely identifies a person — is **canonically owned here**.

Historically two manually-synced copies existed: this one and
`app/ios/Runner/MobileFaceNetEmbedder.swift` in the homefit (TrainMe) repo.
Any divergence between them (a normalisation tweak, the float16 to float32
vImage path, the Swift 6 temporary-pointer fix) is a silent correctness and
privacy risk. RecognitionKit is now the one canonical artefact; bug fixes land
here once and flow to every consumer.

Do not reintroduce a second copy. Any change to inference behaviour
(normalisation, dtype handling, preprocessing, the model itself) is reviewed as
a sensitive biometric change.

## Public surface

The embedder is exported as public API so external consumers can use it
directly:

- `MobileFaceNetEmbedder` — `public final class`, singleton via
  `MobileFaceNetEmbedder.shared`.
  - `embed(face: CGImage) throws -> Data` — returns the 2048-byte
    (512 × FP32, little-endian, L2-normalised) embedding blob.
  - `static func cosineSimilarity(_ a: Data, _ b: Data) -> Double` — dot
    product of two unit-norm embedding blobs.
  - `static let embeddingDimension` / `embeddingByteLength` / `modelVersion`.
- `MobileFaceNetEmbedderError` — `public enum` of failure cases (fail-loud; no
  silent fallbacks).

myClick's app consumes the embedder indirectly through the higher-level public
types (`FaceEmbedder`, `RecognitionPipeline`, `RecognitionEngine`, `Matcher`,
`Embedding`). homefit consumes `MobileFaceNetEmbedder` directly (see below).

## The CoreML model ships with the package

`Sources/RecognitionKit/Resources/MobileFaceNet.mlmodel` is bundled via
`resources: [.process(...)]` in `Package.swift`. SwiftPM compiles it to
`.mlmodelc` at build time and the embedder loads it from `Bundle.module`. An
external consumer that depends on RecognitionKit gets the model automatically —
nothing extra to vendor.

A second model, `Sources/RecognitionKit/Resources/YuNetFace.mlpackage`, ships
the same way (note: it MUST be a `.copy` resource, not `.process` — see
`Package.swift`). It backs `YuNetFaceDetector` — the secondary face detector that
fills Apple Vision's profile / yaw-turned face recall gap (issue #130), unioned
into `RecognitionEngine.recognizeStill` only (never the live viewfinder), and ONLY
when the caller registers it: the app and bench gate it behind a feature switch
that is OFF by default (issue #131 — it is functionally correct but unvalidated as
a net benefit). It is converted from a vendored MIT-licensed ONNX model;
provenance, the exact ONNX -> CoreML conversion path, the decode contract, and the
assumption list (with the 2026-06-07 Mac validation status) all live in
`Vendor/YuNet/README.md`. The pure anchor-decode (`YuNetDecoder`) is unit-tested
without a CoreML runtime; the model-backed detector is fail-soft (a missing/broken
model contributes nothing).

## How homefit consumes RecognitionKit

This is the cross-repo follow-up to complete the shared-embedder migration
(myClick issue #73, Option A). **It is a change in the homefit (TrainMe) repo,
not here.**

In the homefit repo:

1. Add RecognitionKit as a tag-pinned git dependency (pin to a tag, never a
   floating branch, so the biometric code is reproducible):

   ```swift
   .package(url: "https://github.com/carlheinmostert/myclick-ios.git",
            exact: "<tag>")
   ```

   (Use whichever published mirror/remote exposes RecognitionKit; pin with
   `exact:` or a narrow version range.)

2. Add the `RecognitionKit` product to the `Runner` target's dependencies.

3. Replace `import` sites and delete the local
   `app/ios/Runner/MobileFaceNetEmbedder.swift`. homefit's call sites use
   `MobileFaceNetEmbedder.shared`, `.embed(face:)`, and
   `MobileFaceNetEmbedder.cosineSimilarity(_:_:)` — all now public here — so
   they map across directly. The model resource comes from the package, so
   homefit can also drop its vendored `MobileFaceNet.mlmodel`.

4. Verify byte-for-byte embedding parity against the pre-migration build on a
   known face crop before merging.

After step 3 there is exactly one copy of the embedder in existence.

## Building

```sh
cd ios/RecognitionKit
swift build
swift test
```
