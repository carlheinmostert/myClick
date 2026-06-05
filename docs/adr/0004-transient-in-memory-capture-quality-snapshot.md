# ADR 0004 — Transient in-memory snapshot for capture-quality calibration: no image retention (even in debug), debug readout compiled out of release

*Status: Proposed (2026-06-05). Records the privacy posture for the capture-quality instrumentation design ([2026-06-05-capture-quality-instrumentation-design.md](../superpowers/specs/2026-06-05-capture-quality-instrumentation-design.md)). Refs #42.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)

## 1. Context

myClick's recognition quality depends on enrolment quality, and we want to score and qualify each enrolment capture. The natural way to make a quality score trustworthy to a human is to show them the image the score came from — "this is the frame that scored 0.4" — so they can calibrate their judgement and decide whether to keep or redo the capture.

But myClick keeps no photos. Privacy is the product, and the standing guarantee is that originals never touch disk: the Mode A post-shutter review already shows an in-memory frame and discards it; embeddings, not images, are the only biometric artefact ever persisted. So showing the operator a scored frame collides directly with "retain nothing."

There is a second, narrower temptation aimed at engineers: a debug build that *persists* the scored frames so we can sit down later and eyeball score-vs-image correlation. That is exactly the kind of "just for debugging" escape hatch that becomes a leak of children's faces in git history, in a TestFlight build, or in a device backup. For a children's-privacy brand that is existential, and it sits squarely against CLAUDE.md's "no embarrassing hacks" and "fail-closed" posture.

We need a way to let a human see the frame behind a score, on every capture, **without retaining the frame** and **without a debug exception** to the no-retention rule.

## 2. Decision

The scored frame is a **transient, in-memory-only snapshot**, identical in lifecycle to the Mode A review frame:

- During enrolment, after a pose auto-captures, the screen **freezes on that snapshot** and shows its quality score; the operator taps **Accept** or **Retake**.
- The frame is held **in memory only**. It is **zeroed the instant the operator confirms** (Accept or Retake). It is **never written to disk and never written to Photos**.
- **No image is persisted in any build configuration.** There is explicitly **no debug escape hatch** that writes frames to disk — not in Debug, not in TestFlight, not in release. The rule is uniform across build configurations.
- The **engineer-facing debug readout** (per-frame sub-signals and the set-level summary — *numbers*, never images) lives behind a **default-OFF toggle in a Settings "Developer" section that is compiled out of App Store release builds**. The **headline score and the Accept/Retake confirm are always-on product** and ship in release; only the breakdown is build-gated.
- **Calibration that genuinely needs images alongside scores happens on the test bench**, against a corpus where photos legitimately exist (it is a controlled test corpus, not end-user children's faces captured in the field). The shared scorer lives in `RecognitionKit`, so the number the bench computes against a stored image is the identical number the live app shows on its transient frame.

In short: the operator (and, in debug, an engineer) can see "the frame that scored 0.4" on every capture, with **zero retention and no asterisks**, because the frame's entire life is the confirm screen.

## 3. Alternatives considered

- **Persist the scored frame in debug builds only**, to eyeball score-vs-image correlation offline. **Rejected.** A "debug-only" image of a child's face is still a child's face on disk, one TestFlight invite or device backup away from leaking, and contradicts "no embarrassing hacks, no secrets in git history" and "fail-closed." The legitimate need it serves — correlating scores against images — is fully met on the bench corpus, where images are supposed to exist.
- **Show only the number, never the frame.** Rejected: it leaves the score uncalibrated for the human. The operator cannot tell whether a 0.4 means "fix the lighting" or "the model is being harsh," so they cannot make a good Accept/Retake decision. The transient frame is what makes the score actionable, and it costs us no retention.
- **Ship the debug breakdown in release behind a hidden toggle.** Rejected: a privacy product must not ship a screen that exposes capture internals (raw pose, sharpness, the matcher's consistency view) to end users, hidden or not. Compiling the Developer section out of release is the honest posture.

## 4. Consequences

- The operator gets the calibration they need to judge a capture, and we keep the no-retention guarantee intact and explainable in one sentence — no "we keep it just for a moment" caveat, because nothing is kept.
- The enrolment confirm frame inherits the exact lifecycle the Mode A review already proved out (in-memory, zeroed on dismissal), so there is one consistent rule across the app: scored/reviewed frames live in memory only and die on confirm.
- The "no persisted-frame debug escape hatch" is a **standing constraint**, not a one-off: any future capture-debugging feature that is tempted to write a frame to disk must be redirected to the bench corpus instead. This ADR is the record to point at.
- Image-vs-score calibration moves to the bench, which is the right home for it anyway — a repeatable corpus beats ad-hoc field captures, and the shared `RecognitionKit` scorer guarantees the bench and the live app agree on the number.
- Release builds are smaller and leak-proof by construction: the Developer section and the sub-signal breakdown are not in the binary at all, so there is no runtime path — hidden or otherwise — to expose capture internals to an end user.
- A build-time verification is added to the release checklist: confirm the Developer section is absent from a release configuration.
