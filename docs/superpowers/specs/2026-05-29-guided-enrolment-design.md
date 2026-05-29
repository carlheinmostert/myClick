# Guided enrolment — design spec

*Status: approved by Carl 2026-05-29 (verbal, during the on-device test loop). A refinement of Slice 1's enrolment, prompted by device feedback: the old flow captured all 6 templates in a single blink, yielding 6 near-duplicate frames. Enrolment quality is load-bearing for the recognition validation, so the intake must produce genuinely distinct, known angles. Builds on [2026-05-28-recognition-spike-design.md](2026-05-28-recognition-spike-design.md).*

## Table of contents

1. [Problem](#1-problem)
2. [Approach](#2-approach)
3. [Poses](#3-poses)
4. [Pose detection (no depth sensor needed)](#4-pose-detection-no-depth-sensor-needed)
5. [Enrolment state machine](#5-enrolment-state-machine)
6. [UI](#6-ui)
7. [Either camera](#7-either-camera)
8. [Haptics](#8-haptics)
9. [Components touched](#9-components-touched)
10. [On-device tuning](#10-on-device-tuning)
11. [Out of scope](#11-out-of-scope)

## 1. Problem

The Slice 1 enrolment embedded a template on every accepted frame, so six templates were captured within a fraction of a second — six near-identical frontal frames. That defeats multi-angle enrolment and gives the matcher poor, redundant data. Since the recognition validation depends on intake quality, enrolment is upgraded to a guided, pose-gated flow before further validation.

## 2. Approach

Guided, auto-snap on detected pose (chosen over manual-tap and pure motion-gating). The screen prompts one pose at a time; when it detects the user is holding that pose, it auto-captures one template, fires a haptic, ticks the pose's icon, and advances. Each capture is gated on a genuinely different, known head pose, which guarantees distinct angles. The user can tap a completed pose icon to redo just that one.

## 3. Poses

Six poses: **Straight, Left, Right, Up, Down, Straight-and-smile**. The five directional poses cover the useful angular range; the sixth adds expression variety (captured frontally — the smile is encouraged, not verified).

## 4. Pose detection (no depth sensor needed)

Head pose comes from **Vision** (`VNDetectFaceRectanglesRequest`, revision 3), which estimates **yaw** (left/right), **pitch** (up/down), and **roll** (tilt) from the ordinary 2D image. **No TrueDepth/LiDAR is used or required** — this works on front and rear cameras alike. The detector is extended to carry yaw/pitch/roll on its result; the matcher and embedder are untouched and do not use pose.

Pose targets (radians; thresholds + signs are constants, tuned on device — see §10):
- Straight / Smile: `|yaw| < ~0.12` and `|pitch| < ~0.12`
- Left: `yaw` beyond a magnitude in the left direction; Right: the opposite sign
- Up: `pitch` beyond a magnitude upward; Down: the opposite sign

## 5. Enrolment state machine

- An ordered list of target poses; one is "current".
- Per live frame: detect the single face; if its yaw/pitch satisfy the current target, increment a hold counter; if the pose breaks, reset the counter. When the pose is held for ~3-4 consecutive matching frames (debounce against blurry mid-movement frames), capture one embedding for that pose, fire the haptic, store it, and advance to the next *uncaptured* pose.
- Templates are stored per pose so redo can replace a single one. Enrolment is complete when all six poses have a template and a name is entered.
- `finishedPerson()` returns `EnrolledPerson(name:, templates: the six embeddings)`.
- The exactly-one-face requirement is retained: a frame with zero or multiple faces never advances a pose.

## 6. UI

`EnrolmentView` (rebuilt):
- **App bar = the name (create-first, no blank form):** the app bar shows the person's **editable name itself** — a unique default like "Member 57C6" with a **dashed underline**, tap to rename inline — instead of a static "Enroll a Person" title. The person exists immediately; there is **no Save button**. This puts the name at the top, reclaiming the bottom space the old name field used (device feedback), and follows the project-wide create-first convention (see CLAUDE.md). The unique suffix is for clarity (the roster keys on a UUID, not the name). Persistence is automatic: saved when all six poses are captured (and on "Next Person" / leaving the screen).
- **Top:** live preview (upright; mirrored on the front camera).
- **Middle:** the current instruction in large text (e.g. "Turn your head LEFT") and a **row of six pose icons**. The active pose **pulses (repeating)** and is drawn in a **highlight colour shared with the instruction text above it**, so it's unambiguous which icon the instruction refers to (placeholder colour: system orange, pending the brand accent). Completed poses show a green check. Tapping a completed icon clears it and makes it the current target (redo).
- **A camera-flip button** (see §7).
- **Bottom:** a **"Next Person"** button, enabled once all six poses are captured **and the name is unique**. It saves the current person and resets to a fresh one (new default name, poses cleared) without leaving the screen.
- **Unique names:** the name must not duplicate an existing enrolled person's name. On a clash, "Next Person" / auto-save is **blocked** and an inline "name already in use" hint shows until the user renames. (The roster keys on a UUID so a duplicate wouldn't corrupt storage, but two same-named people is poor UX — device feedback.)

## 7. Either camera

Enrolment supports both cameras with an on-screen flip:
- **Front (selfie):** default — best for enrolling yourself.
- **Rear:** for enrolling someone you're pointing the phone at (e.g. a squirming child held in front of you).

Pose detection is identical on both. The front camera is mirrored, which inverts the apparent yaw sign, so the left/right pose test is **camera-mirroring-aware** (the sign flips when the front, mirrored camera is active). Tuned on device.

## 8. Haptics

A success haptic (`UINotificationFeedbackGenerator`, `.success`) fires the instant each pose is captured, on the main thread. This lets the user know the snap happened and they can stop posing without watching the screen — essential when turning your head away from the display.

## 9. Components touched

- `RecognitionKit/FaceBox`: add optional `yaw`, `pitch`, `roll` (radians). Backward-compatible — existing `FaceBox(rect:)` callers are unaffected.
- `RecognitionKit/FaceDetector`: set request revision 3; populate yaw/pitch/roll from `VNFaceObservation`.
- `MyClick/Enrolment/EnrolmentModel`: rewritten as the pose state machine (targets, hold-to-confirm, per-pose templates, redo, haptic, camera flip + mirror-aware pose signs).
- `MyClick/Enrolment/EnrolmentView`: rebuilt (instruction + icon row + redo + flip button).
- `MyClick/Camera/CameraSession`: already supports `switchCamera()`; reused.
- Untouched: matcher, embedder, `FrameProcessor`, `CaptureService`, viewfinder.

## 10. On-device tuning

Like the camera rotation, the **yaw/pitch sign and thresholds are confirmed on device** and adjusted (one-line constant changes). First device test verifies: does "turn left" trigger when the user turns left (on both cameras), are the thresholds comfortable, and is the hold-to-confirm debounce long enough to avoid blurry captures but short enough to feel responsive.

## 11. Out of scope

Verifying the smile expression; liveness/anti-spoofing; capturing more than six poses; tuning the match threshold (separate, already ~0.30); any change to the viewfinder, matcher, embedder, or capture path.
