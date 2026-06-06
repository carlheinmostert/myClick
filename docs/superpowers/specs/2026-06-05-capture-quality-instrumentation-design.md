# Capture-quality instrumentation — design spec

*Status: resolved in a grilling session 2026-06-05; built and refined across device iterations (builds 74-77, 2026-06-06). Phase 1 of a two-phase plan. Builds on [2026-05-29-guided-enrolment-design.md](2026-05-29-guided-enrolment-design.md) and the recognition spike ([2026-05-28-recognition-spike-design.md](2026-05-28-recognition-spike-design.md)). The privacy posture for the in-memory review snapshots is recorded separately in [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md). Refs #42.*

*Some decisions below were superseded by what device testing taught us. Superseded items are kept and marked, not deleted — the decision log (§11) and the device-testing subsection (§3a) are the honest record. Phase 2 auto-capture-at-a-threshold is tracked as #86.*

## Table of contents

1. [The problem, in plain English](#1-the-problem-in-plain-english)
2. [The resolved approach: instrument first, gate later](#2-the-resolved-approach-instrument-first-gate-later)
3. [The enrolment flow (Phase 1)](#3-the-enrolment-flow-phase-1)
3a. [Device-testing refinements (builds 74-77)](#3a-device-testing-refinements-builds-74-77)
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

The obvious way to judge any of that is to look at the photos. But myClick deliberately writes no photos to disk — privacy is the product. So we have a real tension: **how do we score, qualify, and let the operator review/redo a capture without ever writing the image to disk?**

This spec is the resolved answer. The short version: the operator captures each pose manually, sees the exact frame that earned a score, can come back to any pose and redo it during the sitting, and we hold those frames in **session memory only** and zero them at the session boundary. They get the calibration they need — "so *that* is what a 40/100 looks like" — and we keep our promise that no image is ever written to disk (the lifecycle is in [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md)).

## 2. The resolved approach: instrument first, gate later

The temptation is to set a quality threshold now and refuse anything below it. We are deliberately not doing that. We just lived through a mis-set gate in the enrolment flow (the auto-advance that rushed the operator), and the lesson stuck: **you do not guess a threshold; you measure first, then set it from real numbers.**

So Phase 1 changes *nothing* about gating. It **measures** quality, **surfaces** it to the operator, and **gives the operator control** over whether to keep each capture. Thresholds and automatic gates arrive in Phase 2, calibrated from the data Phase 1 collects — not from a hunch.

## 3. The enrolment flow (Phase 1)

> **Superseded framing.** This section originally described an **auto-capture-then-Accept/Retake** flow. Device testing replaced it with **manual capture** (operator taps a shutter) plus **session-memory review/redo of any pose**. The current flow is in [§3a](#3a-device-testing-refinements-builds-74-77); auto-capture-at-a-threshold is deferred to Phase 2 (#86). The paragraphs below are kept for the decision trail.

Per pose, the flow becomes (original draft):

1. The operator holds the target angle (Straight, Left, Right, Up, Down, Smile — unchanged from guided enrolment).
2. A **live headline quality score** updates in the viewfinder while they hold it.
3. The frame **auto-captures when the angle matches the target** — existing guided-enrolment behaviour, unchanged.
4. The screen **freezes on that captured snapshot**, showing it together with its score.
5. The operator taps **Accept** or **Retake**.
   - **Accept** keeps the embedding for that pose and advances to the next pose.
   - **Retake** discards the captured embedding and redoes the same pose.

This single change does two useful things at once. It fixes the long-standing "the enrolment rushes me / the auto-advance is unrelenting" complaint — the operator is now in control of every keep/discard. And it hands us **score-vs-image calibration on every single capture**, because the operator (and, in debug, an engineer) sees the actual frame next to the number it produced.

The freeze-and-confirm sits *after* the existing pose-gated auto-snap; it does not replace the pose detection or the auto-capture timing.

## 3a. Device-testing refinements (builds 74-77)

What was actually built and decided on device (2026-06-06) — these are the **current** Phase 1 behaviours, and they supersede the auto-capture framing above where they conflict.

**Capture is manual, not automatic.** The operator holds the pose, watches the **live headline score and directional guidance**, and **taps a shutter** when they are happy with it. There is no auto-fire on a threshold in Phase 1. Auto-capture-at-a-threshold is deferred to **Phase 2 (#86)** — and even there it ships **always with a manual option**, never as the only path. The reasoning that drove this: an auto-fire is only as good as the threshold behind it, and we resolved (instrument-first) not to set a threshold from a hunch. Manual capture lets us collect the score data with the operator in full control, then calibrate the auto-threshold from real numbers.

**The per-pose flow is now:**

1. The operator selects/holds the target pose (Straight, Left, Right, Up, Down, Smile).
2. The **live headline score** (the pose-aware composite — see [§5](#5-the-score)) and **directional guidance** ("lift your chin", "turn a touch", "hold it") update live.
3. The operator **taps the shutter** when satisfied. That frame's embedding + labelled score are captured for the pose.
4. The capture is held in **session memory** (see [§4](#4-the-privacy-posture) and [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md)). The operator can **tap any captured pose's icon at any time during the sitting to review the snapshot and redo it** — review/redo is no longer a one-shot Accept/Retake gate immediately after each capture; it is available for any pose, any time, until the session ends.

**Review/redo any pose via session-memory snapshots.** Captured frames live in memory for the whole sitting so the operator can go back to, say, the Left pose, look at what they actually captured, and retake it without restarting. The privacy lifecycle for this wider retention window is recorded in [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md): in-memory only, never to disk, zeroed at the session boundary.

**Auto-save on leaving enrolment.** Leaving the enrolment screen (back-swipe) **auto-saves** the captured poses — they persist even without an explicit Save tap, in keeping with the house rule of never making the operator save manually. A **partial enrolment (one or more poses captured) is saved**; we do not require the full six poses to persist a person. (This also commits the session boundary that zeroes the in-memory snapshots — see ADR-0004.)

**Directional guidance replaces static pose-name hints.** Instead of a static label ("now do Left"), the screen computes the **live angle delta** between the head's current pose and the target and tells the operator **what to do about it**: lift the chin, lower the head, turn a touch left/right, or hold it when they are on target. The guidance is derived from the same yaw/pitch the pose-aware score uses.

**Layout.** A **clean video viewport on top** with the live preview, and a **panel below** carrying everything else: the headline score, the directional guidance, the capture/flip controls, and (when the Developer toggle is on) the debug readout. The **shutter is enlarged** and the camera **flip is an icon** in the control row. This keeps the operator's eyes on a clean face preview while all the instrumentation sits in its own region underneath.

## 4. The privacy posture

> **Refined on device (2026-06-06).** The original posture zeroed the snapshot the instant the operator confirmed each pose. To support **review/redo of any pose during the sitting**, the captured snapshots are now retained in **session memory** for the duration of the enrolment session. This is a **wider retention window of the same guarantee** — still in memory only, still never to disk — recorded in full in [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md), refined with Carl's explicit approval.

The captured snapshots are held **in memory only**, for the duration of the enrolment **session**, so the operator can tap any pose's icon to review and redo it. They are **never written to disk, never written to Photos**, and **never leave the device** — the same in-memory-only posture the Mode A post-shutter review uses, just held across the sitting rather than a single confirm screen.

All retained snapshots are **zeroed at the session boundary**: on explicit save, on **auto-save when leaving enrolment**, on starting the next person (reset), on leaving the screen (stop), and on a per-pose retake. The **only persisted biometric artefact is the embedding** (inside the labelled `QualityCapture` record — see [§6](#6-what-we-persist-a-labelled-quality-record)); the snapshots are transient session memory.

Because no frame is ever written to disk, the operator can see "the frame that scored 0.4" for any pose, any time in the sitting, with **zero on-disk retention and no asterisks**. There is no "we keep it on disk just for a moment" caveat to explain, because nothing is ever written to disk.

There is explicitly **no debug escape hatch that persists frames** — not in release builds, and not in debug builds either. The rule is the same in every build configuration: frames live in session memory and die at the session boundary; nothing is written to disk. Calibration that genuinely needs images alongside scores happens on the **test bench**, against a corpus where photos legitimately exist (see [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md)).

## 5. The score

> **Superseded on device (2026-06-06).** The original design made the headline Apple's `faceCaptureQuality`. Device testing showed that metric is **frontality-biased**: it can rate a correct *angled* pose (a good Left or Up) *lower* than a wrong near-frontal one, because Apple built it to rank "most usable head-on crop", not "closest to the angle I asked for". For a guided, multi-angle enrolment that is precisely the wrong bias. The headline is now a **pose-aware composite**; Apple's value is a **debug-only reference**.

The operator sees **one headline number**, the **pose-aware composite**, computed as:

```
headline      = poseQuality * imageQuality        // 0..1, shown as N/100

poseQuality   = closeness of the measured head angle to THIS pose's target angle   // 0..1
imageQuality  = blend of sharpness + luminance + face framing                      // 0..1
```

- **`poseQuality`** measures how close the head's measured yaw/pitch is to **this pose's** target angle. A perfect Left scores high *on Left*; a frontal face scores low *on Left*. This is what makes the number mean "you are doing the pose I asked for", which `faceCaptureQuality` cannot express.
- **`imageQuality`** blends **sharpness** (focus/blur on the face region), **luminance** (exposure — not too dark, not blown out), and **face framing** (the face is large enough and well-placed in the frame). All sub-signals are `0..1`.
- The two multiply, so the headline is high **only when both are high** — a sharp, well-lit frame that is the *wrong* angle scores low, and a perfectly-angled frame that is dark or blurry scores low. The product, shown as `N/100`, is the one number the operator watches and the directional guidance (see [§3a](#3a-device-testing-refinements-builds-74-77)) explains.

**Why this, and why we did not keep Apple's number as the headline.** This is the instrument-first principle paying off: we shipped the instrumentation, looked at real captures, and *saw* that `faceCaptureQuality` rewards frontality regardless of the pose we asked for — it literally cannot tell a correct angled pose from a wrong one. So we built a composite whose pose term is anchored to the *requested* angle. `faceCaptureQuality` is now computed and shown **in the debug readout only**, as a reference value to compare our composite against; it is no longer the product-facing headline.

Behind the **debug readout only**, we compute and show the sub-signals so an engineer can see *why* a score is low:

- **poseQuality** and its inputs — **pose error** (angular distance between measured head pose and this pose's target) and **raw yaw / pitch** (the underlying Vision pose estimate);
- **imageQuality** and its inputs — **sharpness**, **luminance**, and **face framing / face pixel size** (how large the detected face is — a small face is a weak embedding);
- **`faceCaptureQuality`** — Apple's value, kept as a **debug reference** to compare the composite against.

The operator sees one number; the engineer sees the breakdown plus Apple's reference value. The headline composite is the product; the breakdown is a diagnostic.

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
  score:     Double    // headline pose-aware composite (poseQuality * imageQuality), 0..1, at capture time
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

The toggle governs **only** the engineer-facing material: the per-frame sub-signal breakdown (§5, including Apple's `faceCaptureQuality` as a reference value) and the set-level summary (§7). The **headline composite score and the manual capture / review / retake controls are always-on product** — they ship in release and are not behind any toggle. On device the breakdown sits in the **panel below the video viewport** (see [§3a](#3a-device-testing-refinements-builds-74-77)) when the toggle is on.

The principle: a privacy product should not ship a screen that exposes capture internals (raw pose, sharpness, Apple's reference value, the matcher's view of consistency) to end users. Those internals are for us, during development, and they leave the binary entirely at release.

## 9. One source of truth: the scorer lives in RecognitionKit

The quality scorer — headline plus sub-signals plus the set-level computations — lives in **`RecognitionKit`**, the shared package the live app and the test bench both depend on. This guarantees the app and the bench compute the **identical** number for the same input. If the bench says a capture scores 0.62, the live viewfinder says 0.62 too, because it is the same code. Any divergence would make the bench's correlations meaningless.

## 10. Phasing

**Phase 1 (now — built, builds 74-77)**
- Live headline score in the viewport during the hold — the **pose-aware composite** (`poseQuality * imageQuality`), shown `0..100`.
- **Manual capture:** the operator taps an enlarged **shutter** when happy; no auto-fire (deferred to Phase 2 / #86).
- **Directional guidance** (lift chin / lower head / turn a touch / hold it) from the live angle delta.
- **Session-memory snapshots:** tap any captured pose's icon to **review and redo** it; in-memory only, zeroed at the session boundary (see [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md)).
- **Auto-save on leaving enrolment** (back-swipe); partial (>=1 pose) enrolments persist.
- **Layout:** clean video viewport on top, panel below for score / guidance / controls / debug readout; enlarged shutter, flip as an icon.
- **Labelled-capture model** (`QualityCapture`) + roster migration.
- **Debug readout** — Settings "Developer" toggle, default-OFF, compiled out of release — with the per-frame sub-signal breakdown (and Apple's `faceCaptureQuality` as a reference value) and the set-level summary.
- Scorer in **RecognitionKit**.
- **No gating.** Nothing is refused; the operator decides every keep.

**Phase 2 (later — #86)**
- **Auto-capture at a target score:** a **target** the viewport can auto-fire at, so a clean capture is kept without a tap and the operator only intervenes on marginal ones. The target is set from Phase 1's collected scores, not guessed — and auto-capture **always ships alongside a manual capture option**, never as the only path.

**Later still**
- **Acting** on the set-level numbers — e.g. auto-flagging an embedding-outlier pose for redo — once Phase 1 has produced enough real data to set the boundary.

**Bench experiment (parallel, empirical)**
- The **Smile** pose currently does not verify a smile: it fires when the face is centred and so mislabels a plain neutral frontal face as "Smile". The open question is whether Smile earns its slot at all versus spending that sixth capture on another angle. This is decided **empirically from the quality data**, not by gut — the bench will show whether the Smile capture pulls its weight in recognition outcomes.

## 11. Decision log

The audit trail of what was resolved in the session and why, each with its one-line rationale. The entries below are the **2026-06-05 grilling-session** resolutions; some were later superseded on device — see the dated [Device-testing refinements](#device-testing-refinements-builds-74-77-2026-06-06) block at the end of this section for the corrections.

- **Instrument first, gate later.** Do not guess thresholds; we just lived through a mis-set gate (the auto-advance) and resolved to measure before we gate.
- **Transient snapshot, no retention.** Show the operator the exact frame that earned the score, in memory only, zeroed on confirm — privacy with no asterisks, and it is what resolves "judge the score without keeping a photo" via the live frame itself.
- **Single headline score.** One operator-facing number (`faceCaptureQuality`); the right amount of information for a non-engineer, and it is Apple's purpose-built "is this face crop usable" value.
- **Persist a labelled record.** `QualityCapture { pose, embedding, score, yaw, pitch }` — a durable on-device audit of enrolment quality, fuel for the bench's correlations, and it cleans up the unlabelled six-embedding bag.
- **Set-level instrument-only.** Compute consistency/spread/coverage and show them, but act on none of them in Phase 1 — auto-flagging a redo is a later call made on real numbers.
- **Debug stripped from release.** The breakdown and set summary live behind a default-OFF Developer toggle that is compiled out of App Store builds — a privacy product must not expose capture internals to end users.
- **Smile deferred to the bench.** Whether the Smile pose earns its slot (it does not actually verify a smile today) is decided empirically from the quality data, not by gut.
- **One scorer in RecognitionKit.** The live app and the bench share the scorer so they compute the identical number — without this the bench's correlations are meaningless.
- **No debug escape hatch that persists frames.** Even in debug builds, no frame is written to disk; image-vs-score calibration that needs pictures happens on the bench corpus where photos legitimately exist (see [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md)).

### Device-testing refinements (builds 74-77, 2026-06-06)

Appended, not rewritten — these supersede some entries above; the originals stay as the trail of how we got here.

- **Manual capture, not auto-capture (supersedes "Snapshot Accept/Retake after auto-capture").** The operator taps a shutter when happy; auto-capture-at-a-threshold is deferred to **Phase 2 (#86)** and will always keep a manual option. Rationale: instrument-first means collecting scores with the operator in control before we trust any auto-fire threshold.
- **Pose-aware composite headline (supersedes "Single headline score = `faceCaptureQuality`").** Headline is `poseQuality * imageQuality`; Apple's `faceCaptureQuality` is demoted to a debug reference. Rationale: instrument-first surfaced that Apple's metric is frontality-biased — it cannot tell a correct angled pose from a wrong near-frontal one, which is exactly the distinction a guided multi-angle enrolment needs.
- **Session-memory snapshots + review/redo any pose (refines "transient snapshot, no retention").** Snapshots are retained in memory for the whole sitting so any pose can be reviewed and retaken; still never written to disk; zeroed at the session boundary. The privacy lifecycle is in [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md) (refined with Carl's explicit approval). The narrower "zeroed the instant the operator confirms" lifecycle is superseded.
- **Directional guidance (new).** Live "lift chin / lower head / turn a touch / hold it" computed from the angle delta, replacing static pose-name hints. Rationale: tells the operator what to *do*, not just which pose is next.
- **Auto-save on leaving enrolment (new).** Back-swipe persists captured poses without an explicit Save; partial (>=1 pose) enrolments are saved. Rationale: house rule — never make the operator save manually.
- **Two-region layout (new).** Clean video viewport on top, score/guidance/controls/debug-readout in a panel below; enlarged shutter, flip as an icon. Rationale: keep the operator's eyes on a clean face preview, with all instrumentation in its own region.

## 12. Open build-time details (known-unresolved, not blockers)

These were settled during the build (builds 74-77), not before it. None blocked starting.

- **Vision pass cost.** The pose-aware composite and the `faceCaptureQuality` reference are Vision work on top of the existing detect + embed passes. The live in-viewport score is **throttled** (computed on a subset of frames so the preview stays smooth); the **full, authoritative** score is computed on the captured frame at shutter time. Throttle cadence tuned on device.
- **The roster migration shape.** Whether to migrate old unlabelled `templates: [Embedding]` rosters in place (assigning best-guess pose labels and a sentinel score) or to discard them and re-enrol — acceptable to discard given the rosters are throwaway test data. Decided when the migration was written.
- **Per-pose review/redo (resolved on device, supersedes the original Accept/Retake-vs-end-of-flow question).** Rather than a per-capture Accept/Retake confirm composed against a separate end-of-flow redo, the built flow keeps every capture in **session memory** and lets the operator **tap any pose's icon at any time** to review and redo it — one unified review/redo path, not two. See [§3a](#3a-device-testing-refinements-builds-74-77) and [ADR-0004](../../adr/0004-transient-in-memory-capture-quality-snapshot.md).

## 13. Components touched

Indicative; firmed up during the build.

- **`RecognitionKit`** — new quality scorer (headline **pose-aware composite** `poseQuality * imageQuality` + sub-signals + Apple's `faceCaptureQuality` as a debug reference + set-level consistency/spread/coverage), shared by the app and the bench. New `QualityCapture` type; `EnrolledPerson` gains the labelled `captures` (replacing the unlabelled `templates` bag, with the migration).
- **`RecognitionKit/FaceDetector`** — pose/sharpness/luminance/framing inputs for the composite, plus the `VNDetectFaceCaptureQuality` reference, alongside the existing detect/landmark passes (throttled live; full on the captured frame).
- **`MyClick/Enrolment/EnrolmentModel`** — manual-capture pose state machine: hold the captured embedding + frame + score per pose in **session memory**; tapping a pose's icon re-opens it for review/redo (replacing the captured frame and zeroing the old one); **directional guidance** from the live angle delta; **auto-save on leaving enrolment** (partial >=1 pose persists); zero all in-memory frames at the session boundary.
- **`MyClick/Enrolment/EnrolmentView`** — two-region layout (clean video viewport on top; panel below with the live headline composite, directional guidance, enlarged shutter, flip-as-icon, and the gated debug breakdown + set-level summary); review/redo any captured pose by tapping its icon.
- **`MyClick/Store/RosterStore`** — persist the labelled `QualityCapture` records; auto-save partial enrolments; run the one-time migration.
- **Settings** — new "Developer" section with the default-OFF readout toggle, compiled out of release via a build configuration check.
- **`ios/testbench`** — consume the shared `RecognitionKit` scorer; correlate persisted scores against recognition outcomes.
- **Untouched:** matcher, embedder, the Mode A capture path, the viewfinder recognition overlay.

## 14. Acceptance and device-test plan

This feature is camera-dependent: the **simulator can only compile-check it** — there is no real face, no real focus, no real pose signal in the simulator. **Real validation is on-device**, walked by Carl at a phone (validated across builds 74-77).

Numbered device-test list (scoped to this change):

1. Build to phone; open enrolment and select a pose. A **live headline score** (the pose-aware composite) appears, **climbs as you get the angle right and the light/focus improve**, and **drops on a wrong angle even when sharp and well-lit** (the composite is pose-aware, not frontality-biased).
2. **Directional guidance** updates live — "lift your chin / lower your head / turn a touch / hold it" — and matches what you actually need to do to hit the target angle.
3. **Manual capture:** tap the **shutter** when happy. The capture is kept for that pose; there is **no auto-fire** at a threshold (that is Phase 2 / #86).
4. **Review/redo any pose:** tap a captured pose's **icon** to review its snapshot, then **retake** it — confirm you can do this for any pose at any time in the sitting, not just immediately after capturing it.
5. **Auto-save on leaving:** capture one or more poses, then **back-swipe out of enrolment**. Re-open the person — the captured poses **persisted without an explicit Save**, including a **partial** (fewer than six) enrolment.
6. Confirm the snapshot is **never written to disk**: after enrolling, check Photos and the app's file storage — there is **no captured frame** anywhere, only the roster of embeddings + scores. (Session-memory frames are zeroed at the session boundary per ADR-0004.)
7. In **Settings → Developer**, enable the readout toggle: the **per-frame sub-signal breakdown** (poseQuality + pose error + raw yaw/pitch; imageQuality + sharpness + luminance + face framing; Apple's `faceCaptureQuality` reference) and the **set-level summary** (consistency, spread, coverage) become visible in the panel below the viewport. Disable it: they disappear.
8. Confirm enrolment **still works end to end** — i.e. issue **#42 (the capture pipeline) is not regressed**: a six-pose enrolment completes, the person lands in the roster, and a Mode A capture still recognises them.

(A release-build sanity check — that the Developer section is genuinely absent from a release/App Store configuration — is a build-time verification rather than a hands-on device step.)

## 15. Out of scope

Setting any quality threshold or gate, and **auto-capture at a target score** (Phase 2 / #86 — and always shipped with a manual option); acting on the set-level numbers (later); resolving the Smile pose's fate (bench experiment); **writing any image to disk in any build** (session-memory snapshots are in-memory only — ADR-0004); crypto on the roster (separately deferred); changes to the matcher, embedder, Mode A capture path, or the viewfinder recognition overlay.
