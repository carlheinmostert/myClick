# Capture-quality instrumentation — design spec

*Status: resolved in a grilling session 2026-06-05; awaiting build. Phase 1 of a two-phase plan. Builds on [2026-05-29-guided-enrolment-design.md](2026-05-29-guided-enrolment-design.md) and the recognition spike ([2026-05-28-recognition-spike-design.md](2026-05-28-recognition-spike-design.md)). The privacy posture for the frozen review frame is recorded separately in [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md). Refs #42.*

## Table of contents

1. [The problem, in plain English](#1-the-problem-in-plain-english)
2. [The resolved approach: instrument first, gate later](#2-the-resolved-approach-instrument-first-gate-later)
3. [The enrolment flow (Phase 1)](#3-the-enrolment-flow-phase-1)
4. [The privacy posture](#4-the-privacy-posture)
5. [The score](#5-the-score)
6. [What we persist: a labelled quality record](#6-what-we-persist-a-labelled-quality-record)
7. [Set-level representativeness (instrument only)](#7-set-level-representativeness-instrument-only)
8. [The debug readout](#8-the-debug-readout)
9. [One source of truth: the scorer lives in RecognitionKit](#9-one-source-of-truth-the-scorer-lives-in-recognitionkit)
10. [Phasing](#10-phasing)
11. [Decision log](#11-decision-log)
12. [Open build-time details (known-unresolved, not blockers)](#12-open-build-time-details-known-unresolved-not-blockers)
13. [Components touched](#13-components-touched)
14. [Acceptance and device-test plan](#14-acceptance-and-device-test-plan)
15. [Out of scope](#15-out-of-scope)

## 1. The problem, in plain English

myClick's face recognition is only ever as good as the faces we enrol. Two things have to be right. Each individual shot has to be *good* — sharp, well lit, the face large enough and looking the right way. And the set of six shots has to be *representative* — genuinely varied angles that are still consistently the same person, so the matcher has a fair picture of someone from more than one direction.

The obvious way to judge any of that is to look at the photos. But myClick deliberately keeps no photos — privacy is the product. So we have a real tension: **how do we score and qualify a capture without ever retaining the image we scored?**

This spec is the resolved answer. The short version: we let the operator see the exact frame that earned a score *at the moment it is captured*, hold it in memory only, and throw it away the instant they decide. They get the calibration they need — "so *that* is what a 0.4 looks like" — and we keep our promise that no image is retained.

## 2. The resolved approach: instrument first, gate later

The temptation is to set a quality threshold now and refuse anything below it. We are deliberately not doing that. We just lived through a mis-set gate in the enrolment flow (the auto-advance that rushed the operator), and the lesson stuck: **you do not guess a threshold; you measure first, then set it from real numbers.**

So Phase 1 changes *nothing* about gating. It **measures** quality, **surfaces** it to the operator, and **gives the operator control** over whether to keep each capture. Thresholds and automatic gates arrive in Phase 2, calibrated from the data Phase 1 collects — not from a hunch.

## 3. The enrolment flow (Phase 1)

Per pose, the flow becomes:

1. The operator holds the target angle (Straight, Left, Right, Up, Down, Smile — unchanged from guided enrolment).
2. A **live headline quality score** updates in the viewfinder while they hold it.
3. The frame **auto-captures when the angle matches the target** — existing guided-enrolment behaviour, unchanged.
4. The screen **freezes on that captured snapshot**, showing it together with its score.
5. The operator taps **Accept** or **Retake**.
   - **Accept** keeps the embedding for that pose and advances to the next pose.
   - **Retake** discards the captured embedding and redoes the same pose.

This single change does two useful things at once. It fixes the long-standing "the enrolment rushes me / the auto-advance is unrelenting" complaint — the operator is now in control of every keep/discard. And it hands us **score-vs-image calibration on every single capture**, because the operator (and, in debug, an engineer) sees the actual frame next to the number it produced.

The freeze-and-confirm sits *after* the existing pose-gated auto-snap; it does not replace the pose detection or the auto-capture timing.

## 4. The privacy posture

The frozen snapshot is held **in memory only** and is **zeroed the instant the operator taps Accept or Retake**. It is never written to disk, never written to Photos — exactly like the Mode A post-shutter review screen, which already shows an in-memory frame and discards it.

Because the frame is transient, the operator can see "the frame that scored 0.4" on every capture with **zero retention and no asterisks**. There is no "we keep it just for a moment to help you" caveat to explain, because there is nothing kept.

There is explicitly **no debug escape hatch that persists frames** — not in release builds, and not in debug builds either. The rule is the same in every build configuration: the frame lives in memory for exactly as long as the confirm screen is up, then it is gone. Calibration that genuinely needs images alongside scores happens on the **test bench**, against a corpus where photos legitimately exist (see [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md)).

## 5. The score

The operator sees **one headline number**: Apple's `VNDetectFaceCaptureQuality` (`faceCaptureQuality`, a `0..1` value), shown as `0..100`.

We use Apple's single quality value on purpose. Apple's model derives it from blur, exposure, occlusion, expression and pose *together* — it is the number Apple built specifically to rank "which of these face crops is the most usable", which is exactly our question. One number is also the right amount of information for a non-engineer operator: higher is better, watch it climb, capture when it is good.

Behind the **debug readout only**, we additionally compute and show sub-signals so an engineer can see *why* a score is low:

- **sharpness** (a focus/blur proxy on the face region);
- **face pixel size** (how large the detected face is in the frame — a small face is a weak embedding);
- **pose error** (the angular distance between the measured head pose and the target angle for this pose);
- **raw yaw / pitch** (the underlying Vision pose estimate).

The operator sees one number; the engineer sees the breakdown. The headline is the product; the breakdown is a diagnostic.

## 6. What we persist: a labelled quality record

Today `EnrolledPerson` is:

```
EnrolledPerson { id: UUID, name: String, templates: [Embedding] }
```

`templates` is an **unlabelled bag of six embeddings** — we know there are six, but not which is the Left, which is the Up, nor how good any of them was. That throws away exactly the information this feature exists to capture.

We upgrade the model so **each capture is labelled** with its pose and its quality at capture time. Conceptually:

```
EnrolledPerson { id, name, captures: [QualityCapture] }

QualityCapture {
  pose:      Pose      // Straight | Left | Right | Up | Down | Smile
  embedding: Embedding // unchanged: 512-d, L2-normalised (2048-byte blob)
  score:     Double    // headline faceCaptureQuality, 0..1, at capture time
  yaw:       Double    // radians, at capture time
  pitch:     Double    // radians, at capture time
}
```

**No images, ever** — only the pose label, the embedding we already kept, the headline score, and the two pose angles. This is the durable, on-device answer to "how well is *this* person enrolled?", and it is the data the bench correlates against real recognition outcomes (does a low-scored capture actually mis-recognise more often?).

The migration runs **now**, while rosters are throwaway test data. `roster.json` is plaintext today (crypto is a separately-deferred slice — see `RosterStore`), and there are only a handful of test people enrolled, so this is the cheapest moment it will ever be to change the shape. The exact on-disk migration shape (in-place re-decode vs. version-stamped reload, and whether old unlabelled rosters are migrated or discarded) is a build-time detail — see §12.

## 7. Set-level representativeness (instrument only)

From the persisted embeddings and angles we compute three set-level numbers and show them **in the debug readout only**. In Phase 1 we **act on none of them** — they are instruments, not gates.

1. **Consistency** — does each pose's embedding match the *other* poses' embeddings above the recognition threshold? An outlier here (one pose that does not match its siblings) is a subtly bad capture the per-frame image score may have missed — e.g. a half-occluded face that was still sharp and well lit.
2. **Spread** — are the six embeddings *not* near-identical? All-identical is the guided-enrolment failure mode we already fixed (six frontal frames in one blink); this number is the standing check that the fix is holding and the angles are genuinely varied. Recognition then only works head-on.
3. **Coverage** — did the captured yaw/pitch actually span the six target angles, or did the operator under-rotate and we accepted near-frontal frames for Left and Right?

Auto-flagging a redo on any of these is explicitly a **later** decision, made once we have real numbers to set a sensible boundary. Phase 1 only watches.

## 8. The debug readout

A **default-OFF toggle** in a Settings **"Developer"** section. The entire Developer section — toggle and the breakdown it governs — is **compiled out of App Store release builds**. It is present only in Debug and TestFlight builds.

The toggle governs **only** the engineer-facing material: the per-frame sub-signal breakdown (§5) and the set-level summary (§7). The **headline score and the Accept/Retake confirm are always-on product** — they ship in release and are not behind any toggle.

The principle: a privacy product should not ship a screen that exposes capture internals (raw pose, sharpness, the matcher's view of consistency) to end users. Those internals are for us, during development, and they leave the binary entirely at release.

## 9. One source of truth: the scorer lives in RecognitionKit

The quality scorer — headline plus sub-signals plus the set-level computations — lives in **`RecognitionKit`**, the shared package the live app and the test bench both depend on. This guarantees the app and the bench compute the **identical** number for the same input. If the bench says a capture scores 0.62, the live viewfinder says 0.62 too, because it is the same code. Any divergence would make the bench's correlations meaningless.

## 10. Phasing

**Phase 1 (now)**
- Live headline score in the viewfinder during the hold.
- Snapshot **Accept/Retake** confirm after each pose's auto-capture.
- **Labelled-capture model** (`QualityCapture`) + roster migration.
- Headline score (`faceCaptureQuality`, shown `0..100`).
- **Debug readout** — Settings "Developer" toggle, default-OFF, compiled out of release — with the per-frame sub-signal breakdown and the set-level summary.
- Scorer in **RecognitionKit**.
- **No gating.** Nothing is refused; the operator decides every keep.

**Phase 2 (later)**
- A **target score** the viewfinder will not auto-fire below. This turns Accept into *auto-accept-when-good*: a clean capture is kept without a tap, and the operator only confirms (Retake) on marginal captures. The target is set from Phase 1's collected scores, not guessed.

**Later still**
- **Acting** on the set-level numbers — e.g. auto-flagging an embedding-outlier pose for redo — once Phase 1 has produced enough real data to set the boundary.

**Bench experiment (parallel, empirical)**
- The **Smile** pose currently does not verify a smile: it fires when the face is centred and so mislabels a plain neutral frontal face as "Smile". The open question is whether Smile earns its slot at all versus spending that sixth capture on another angle. This is decided **empirically from the quality data**, not by gut — the bench will show whether the Smile capture pulls its weight in recognition outcomes.

## 11. Decision log

The audit trail of what was resolved in the session and why, each with its one-line rationale:

- **Instrument first, gate later.** Do not guess thresholds; we just lived through a mis-set gate (the auto-advance) and resolved to measure before we gate.
- **Transient snapshot, no retention.** Show the operator the exact frame that earned the score, in memory only, zeroed on confirm — privacy with no asterisks, and it is what resolves "judge the score without keeping a photo" via the live frame itself.
- **Single headline score.** One operator-facing number (`faceCaptureQuality`); the right amount of information for a non-engineer, and it is Apple's purpose-built "is this face crop usable" value.
- **Persist a labelled record.** `QualityCapture { pose, embedding, score, yaw, pitch }` — a durable on-device audit of enrolment quality, fuel for the bench's correlations, and it cleans up the unlabelled six-embedding bag.
- **Set-level instrument-only.** Compute consistency/spread/coverage and show them, but act on none of them in Phase 1 — auto-flagging a redo is a later call made on real numbers.
- **Debug stripped from release.** The breakdown and set summary live behind a default-OFF Developer toggle that is compiled out of App Store builds — a privacy product must not expose capture internals to end users.
- **Smile deferred to the bench.** Whether the Smile pose earns its slot (it does not actually verify a smile today) is decided empirically from the quality data, not by gut.
- **One scorer in RecognitionKit.** The live app and the bench share the scorer so they compute the identical number — without this the bench's correlations are meaningless.
- **No debug escape hatch that persists frames.** Even in debug builds, no frame is written to disk; image-vs-score calibration that needs pictures happens on the bench corpus where photos legitimately exist (see [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md)).

## 12. Open build-time details (known-unresolved, not blockers)

These are settled during the build, not before it. None blocks starting.

- **Third Vision pass cost.** `faceCaptureQuality` is an additional Vision request on top of the existing detect + embed passes. The live in-viewfinder score must be **throttled** (compute on a subset of frames so the preview stays smooth); the **full, authoritative** score is computed once on the captured frame at freeze time. Exact throttle cadence is tuned on device.
- **The roster migration shape.** Whether to migrate old unlabelled `templates: [Embedding]` rosters in place (assigning best-guess pose labels and a sentinel score) or to discard them and re-enrol — acceptable to discard given the rosters are throwaway test data. To be decided when the migration is written.
- **How Accept/Retake meshes with the existing end-of-flow redo.** Guided enrolment already lets the operator tap a completed pose icon to redo just that one. The new per-capture Accept/Retake and that end-of-flow per-pose redo must compose cleanly (the end-of-flow redo should re-run the same Accept/Retake confirm). Resolved during the build.

## 13. Components touched

Indicative; firmed up during the build.

- **`RecognitionKit`** — new quality scorer (headline `faceCaptureQuality` + sub-signals + set-level consistency/spread/coverage), shared by the app and the bench. New `QualityCapture` type; `EnrolledPerson` gains the labelled `captures` (replacing the unlabelled `templates` bag, with the migration).
- **`RecognitionKit/FaceDetector`** — add the `VNDetectFaceCaptureQuality` request alongside the existing detect/landmark passes (throttled live; full on the captured frame).
- **`MyClick/Enrolment/EnrolmentModel`** — extend the pose state machine with a per-pose **Confirm** state (hold the captured embedding + frame + score in memory; Accept advances, Retake discards and re-arms the pose). Zero the in-memory frame on confirm.
- **`MyClick/Enrolment/EnrolmentView`** — live headline score during the hold; freeze-frame confirm screen with score + Accept/Retake; gated debug breakdown + set-level summary.
- **`MyClick/Store/RosterStore`** — persist the labelled `QualityCapture` records; run the one-time migration.
- **Settings** — new "Developer" section with the default-OFF readout toggle, compiled out of release via a build configuration check.
- **`ios/testbench`** — consume the shared `RecognitionKit` scorer; correlate persisted scores against recognition outcomes.
- **Untouched:** matcher, embedder, the Mode A capture path, the viewfinder recognition overlay.

## 14. Acceptance and device-test plan

This feature is camera-dependent: the **simulator can only compile-check it** — there is no real face, no real focus, no real `faceCaptureQuality` signal in the simulator. **Real validation is on-device**, walked by Carl when he is back at a phone.

Numbered device-test list (scoped to this change):

1. Build to phone; open enrolment and start a pose. A **live headline score** appears in the viewfinder and **climbs in good light** (move into better light / hold steadier and watch it rise).
2. Hold a target pose; the capture **freezes on the snapshot** with a score shown next to it.
3. Tap **Accept**: the flow **advances** to the next pose, keeping that capture.
4. On the next pose, tap **Retake**: the same pose **redoes** (the capture is discarded, the pose re-arms).
5. Confirm the snapshot is **never saved**: after a full enrolment, check Photos and the app's file storage — there is **no captured frame** anywhere, only the roster of embeddings + scores.
6. In **Settings → Developer**, enable the readout toggle: the **per-frame sub-signal breakdown** (sharpness, face size, pose error, raw yaw/pitch) and the **set-level summary** (consistency, spread, coverage) become visible. Disable it: they disappear.
7. Confirm enrolment **still works end to end** — i.e. issue **#42 (the capture pipeline) is not regressed**: a full six-pose enrolment completes, the person lands in the roster, and a Mode A capture still recognises them.

(A release-build sanity check — that the Developer section is genuinely absent from a release/App Store configuration — is a build-time verification rather than a hands-on device step.)

## 15. Out of scope

Setting any quality threshold or gate (Phase 2); acting on the set-level numbers (later); resolving the Smile pose's fate (bench experiment); persisting any image in any build; crypto on the roster (separately deferred); changes to the matcher, embedder, Mode A capture path, or the viewfinder recognition overlay.
