# ADR 0009 — Front-camera preview-only mirroring: stored/embedded frames are true orientation; enrolment-quality instrumentation before gating

*Status: Accepted (2026-06-17). Shipped on `feat/enrolment-true-orientation-quality-gate` (PR #289 to staging). Supersedes the front-camera mirroring behaviour decided in [ADR-0002](0002-orientation-aware-camera-capture.md) §2/§5 for everything except the live preview. Forward-only: existing front-camera enrolments are stale and require re-enrolment. The cryptographic/data-flow contract in `PROTOCOL.md` is unchanged — see [§4](#4-protocol-impact-no-cryptographic-contract-change).*

## Table of contents

1. [Context](#1-context)
2. [Decision A — front camera: preview mirrored, stored/embedded frames true (#287)](#2-decision-a--front-camera-preview-mirrored-storedembedded-frames-true-287)
3. [Decision B — instrument enrolment quality before gating (#282)](#3-decision-b--instrument-enrolment-quality-before-gating-282)
4. [Protocol impact: no cryptographic-contract change](#4-protocol-impact-no-cryptographic-contract-change)
5. [What this supersedes in ADR-0002](#5-what-this-supersedes-in-adr-0002)
6. [Alternatives considered](#6-alternatives-considered)
7. [Consequences](#7-consequences)

## 1. Context

Two enrolment-quality problems converged in the same wave.

**Front-camera frames were embedded mirrored.** [ADR-0002](0002-orientation-aware-camera-capture.md) anchored the camera orientation map so that the front camera resolves to a *mirrored* `CGImagePropertyOrientation` (`.leftMirrored` in portrait, the mirrored landscape rows alongside). That single orientation was applied to **both** the live preview frame and the captured frame, because at the time there was one orientation source feeding one `.oriented(...)` step. A mirrored preview is correct and expected — a selfie should read like a mirror — but it meant the pixels we *embedded, cropped, sidecar-sealed, and snapshotted* were the mirror image of the subject's true face. MobileFaceNet is not invariant under a horizontal flip: a left-right flip is not an isometry of the embedding space, so a face enrolled from mirrored pixels and the same face seen un-mirrored at recognition time produce genuinely different vectors. Front-camera enrolment was therefore matching against a systematically transformed template — a recognition-quality tax paid silently on every selfie-enrolled person. (Rear-camera capture was already true orientation, so only the front camera was affected.)

**Enrolment quality was unmeasured.** Recognition quality is enrolment quality (the recognition-bench work has repeatedly shown re-capture beats threshold-tuning). But the app had no per-capture or per-set signal for *how good* an enrolment actually was — no record of whether a capture's matcher crop was aligned on real eye landmarks or on the square-margin fallback, and no measure of how tightly a person's template set clusters. Without those numbers there is no principled place to set a user-facing quality gate, and any threshold picked now would be guessed, not calibrated.

Both are enrolment-quality changes; the triggering-feature rule means they ship together, with their brand/protocol implications owned by this feature.

## 2. Decision A — front camera: preview mirrored, stored/embedded frames true (#287)

**Split the one orientation into two.** `CameraSession.orientation(for:position:)` (the preview orientation, **mirrored** for the front camera — the selfie feel is preserved) is now distinct from a new `CameraSession.captureOrientation(for:position:)` (the **true**, un-mirrored orientation). The live preview keeps using the mirrored orientation; everything that persists or embeds uses the true one.

**True orientation is now the contract for the front camera on the persisted/embedded paths:**

- Mode-A still capture is stored in true orientation.
- Enrolment crop, embedding, sidecar ([ADR-0007](0007-encrypted-face-crop-sidecar.md)), and the retained review snapshot are all true orientation.

**How the true front crop is produced — flip then re-detect, not hand-flipped landmarks.** The winning enrolment frame is horizontally flipped to true orientation and then **re-run through Vision face detection** on the flipped pixels, so the eye/landmark labels come from native detection on the image we actually embed. We deliberately do **not** flip the pixels and algebraically mirror the previously-detected landmark coordinates. Hand-flipping coordinates is brittle: Vision's landmark labels are orientation-relative (a horizontal flip swaps the semantic left/right eye), the normalized-rect math has to be inverted exactly, and any off-by-one in that inversion produces a subtly mis-aligned matcher crop that degrades the embedding in a way that is invisible on screen. Re-detecting on the true pixels is correct by construction: the labels and rects describe the image they were computed on, which is the image MobileFaceNet sees. The extra detection pass runs once per confirmed capture, in memory, inside the enrolment session — a negligible cost for a correctness guarantee on the load-bearing artefact.

**This is forward-only.** Existing front-camera enrolments were embedded from mirrored pixels and are now stale. They are **not** migrated in place — they require **re-enrolment**. Because the flip is not an isometry for MobileFaceNet, the stored embeddings genuinely differ from what the true-orientation pipeline would produce; there is no on-device transform that turns a mirrored-frame embedding into the true-frame embedding without re-embedding from pixels (and re-embedding the *mirrored* sidecar crop would re-bake the same error). Rear-camera enrolments are unaffected and need no action.

## 3. Decision B — instrument enrolment quality before gating (#282)

This wave adds **measurement only**; the user-facing quality gate is deliberately deferred.

**Per-capture alignment provenance.** `QualityCapture` gains an `eyesAligned` field recording which alignment path produced the matcher crop — ArcFace eye-landmark alignment (true alignment) versus the square-margin fallback (no usable eye landmarks). It is added as a lenient-Codable optional, so existing rosters decode unchanged (old captures simply carry no value). It is logged per commit. It is **not** a biometric and not used in matching — it is a quality breadcrumb.

**Per-set cohesion.** A `SetQuality.cohesion` measure — the mean pairwise cosine similarity across a person's templates — is computed and logged at end-of-sweep, per look/variant **and** pooled across the set. High cohesion means the templates cluster tightly (a clean, consistent subject); low cohesion flags a set that mixes faces, angles, or junk.

Both are **developer-only logging** in this wave: surfaced in logs and the bench summary, not shown to the user and not enforcing anything.

**Why instrument before gating.** A user-facing gate needs a *calibrated* cohesion threshold — one validated against real enrolment data so it rejects genuinely-bad sets without rejecting good ones. The only data worth calibrating on is **post-#287 (true-orientation)** enrolment data, which does not exist until people re-enrol and a fresh recognition-bench run is taken over the new captures. Setting a gate on pre-#287 (mirrored) data would calibrate against the very defect this wave fixes. So we ship the instruments now, gather true-orientation data through re-enrolment + bench, and set the gate on real numbers in a later wave. Instrument before gating.

## 4. Protocol impact: no cryptographic-contract change

`PROTOCOL.md` (the public myclick-protocol repo) was read in full and **needs no change**, so none was made.

- **Stored-pixel orientation is not a protocol claim.** §4.8 defines the sidecar as "the exact image the embedding was computed from" and the matcher crop as "the exact image its embedding was computed from." It is silent on the *geometric orientation* (mirrored vs true) of those pixels — and that silence stays true: the sidecar is still exactly the image its embedding was computed from. #287 changes *which* pixels that is (true rather than mirrored, for the front camera), not the cryptographic relationship between the crop, the embedding, and the sidecar. The "one stored image per capture, never the full frame, never an unmasked wider crop" posture is untouched.
- **`eyesAligned` is non-biometric metadata, dev-logged only.** The protocol does not enumerate the `QualityCapture` schema, so adding an optional alignment-provenance field changes no documented contract. It is a quality breadcrumb in the same category as the `capturedAt` timestamp §4.8 already calls out as "metadata, not biometric" — it never leaves the device, is never an input to matching, and is logged for developers, not stored off-device.
- **`SetQuality.cohesion` is a derived dev metric**, computed in memory at end-of-sweep and logged; it persists nothing new and is not part of any stored artefact.

The server's view (§5), the key hierarchy (§3), the sidecar posture (§4.8), and the capture/import lifecycle (§8) are all unchanged. The only things that changed are the **orientation of stored pixels** for the front camera and the addition of a **non-biometric, dev-logged-only metadata field** — neither of which is part of the cryptographic or data-flow contract. No protocol edit was warranted, and inventing one would have been noise.

## 5. What this supersedes in ADR-0002

[ADR-0002](0002-orientation-aware-camera-capture.md) decided that one chosen orientation (mirrored for the front camera) is applied to **both** preview and capture via a single `.oriented(...)` step (§2) and re-affirmed that anchor through the build-50 interface-orientation amendment (§5). That single-orientation-for-both decision is **superseded for the front camera**:

- The **preview** orientation is unchanged — still mirrored, still anchored to the proven portrait constants. ADR-0002's preview behaviour stands.
- The **capture/embed/store** path no longer uses the mirrored preview orientation. It uses the new true `captureOrientation(for:position:)`. ADR-0002's portrait-anchor regression test (`CameraOrientationTests`) still pins the *preview* mapping; the new true mapping carries its own pinning.

Rear-camera behaviour in ADR-0002 is untouched (rear was already true on both paths). ADR-0002 remains the record for the orientation *source* (window-scene interface orientation, the `.oriented(...)` application choice, and the landscape-row tuning); this ADR records only the preview-vs-capture split and the true-orientation consequence for the front camera.

## 6. Alternatives considered

- **Hand-flip the detected landmarks instead of re-detecting.** Rejected (see [§2](#2-decision-a--front-camera-preview-mirrored-storedembedded-frames-true-287)): orientation-relative landmark labels and exact rect-inversion math make it brittle, and a subtle alignment error is invisible on screen but degrades the embedding. Re-detecting on the true pixels is correct by construction.
- **Re-embed-migration of existing front enrolments instead of re-enrolment.** The only data available to migrate from is the stored sidecar crop — which is itself the *mirrored* crop, so re-embedding it would re-bake the same defect. A true re-embed would require the original true-orientation pixels, which were never persisted (and must not be). Re-enrolment is the only correct recovery, and at this early-build/test-data stage the enrolled population is tiny and re-enrolment is cheap — so re-enrol is chosen over any migration path.
- **Mirror the preview too (embed and show true).** Rejected: a true-orientation live preview reads "backwards" to the user (a selfie that doesn't mirror feels wrong, the way every front-camera app mirrors the preview). The split preserves the expected selfie feel while fixing the embedded pixels.
- **Ship a cohesion gate now, calibrated on existing data.** Rejected: existing data is pre-#287 (mirrored) and would calibrate the gate against the defect being fixed. Instrument now, calibrate on true-orientation data, gate later.

## 7. Consequences

- **Re-enrolment required for front-camera enrolments.** Every person enrolled via the front camera before #287 carries mirrored-pixel embeddings and must be re-enrolled to get the true-orientation templates. This is the third documented forward-only enrolment reset in the project's history alongside the directed-capture reversal of #129; it is acceptable because the enrolled population is test-scale. Rear-camera enrolments are unaffected.
- **Bench fixtures must be re-exported after re-enrolment.** The recognition-bench roster fixtures are exported from real enrolments; they must be re-captured and re-exported (Settings → Developer → Export-roster → AirDrop) once people re-enrol on the true-orientation pipeline, so the bench measures the shipped behaviour, not the stale mirrored data.
- **Gate calibration is pending true-orientation bench data.** The user-facing enrolment-quality gate is deferred until `cohesion` and `eyesAligned` have been observed on a post-#287 bench run. The threshold lands in a later wave, on real numbers. Until then the metrics inform developers only.
- **One extra detection pass per confirmed front-camera capture.** The flip-and-re-detect step adds a single in-memory Vision pass per confirmed capture during enrolment. Negligible cost; correctness on the load-bearing artefact.
- **Rosters decode forward- and backward-compatibly.** `eyesAligned` is a lenient-Codable optional, so pre-#282 rosters decode with no value and post-#282 rosters carry the field; no migration of the roster format is needed.
- **The protocol spec is unchanged** ([§4](#4-protocol-impact-no-cryptographic-contract-change)). No `PROTOCOL.md` edit accompanies this ADR; the cryptographic/data-flow contract is stated to be unaffected here so that absence is on the record rather than an oversight.
- **References:** issues #287 (front-camera true orientation) and #282 (enrolment-quality instrumentation); both shipped on `feat/enrolment-true-orientation-quality-gate` via PR #289 to staging.
