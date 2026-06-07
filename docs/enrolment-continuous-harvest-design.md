# myClick — Enrolment Continuous-Harvest Design

*Engineering design note · 2026-06-07 · Author: Carl-Hein Mostert (drafted by sub-agent)*

This note describes the redesign of the face-enrolment capture flow from a discrete "hit each pose,
hold it, advance" drill to a continuous harvest that fills six look-slots as the subject moves
naturally. The data model and matching are unchanged: enrolment still produces exactly six embeddings
per person, and the `RecognitionKit` matcher still scores a live embedding against all of a person's
templates by maximum cosine similarity. Only the capture experience and the in-memory handling of
crops change.

Companion references:

- `docs/v1-ux-spec.md` — the durable user-facing UX spec.
- `docs/adr/0005-capture-on-disk-posture.md` — the capture on-disk posture (Mode A / Flow A vs Flow B).
- `CLAUDE.md` — architecture principles (on-device first, embeddings only, fail-closed, no silent
  fallbacks).

## Table of Contents

1. [Why change it](#why-change-it)
2. [Old capture model vs new](#old-capture-model-vs-new)
3. [The six slots](#the-six-slots)
4. [Deepened left and right](#deepened-left-and-right)
5. [The quality gate](#the-quality-gate)
6. [Slot-fill feedback](#slot-fill-feedback)
7. [Directional nudge](#directional-nudge)
8. [Review and single-slot targeted recapture](#review-and-single-slot-targeted-recapture)
9. [Privacy posture](#privacy-posture)
10. [Files touched](#files-touched)
11. [Open question](#open-question)
12. [On-device tuning checklist](#on-device-tuning-checklist)

## Why change it

The old flow marched the user through one pose at a time: it printed an instruction ("Slowly turn
your head LEFT"), waited for that exact pose to be held for four consecutive frames, buzzed, then
advanced to the next. It works, but it feels like a compliance test, and it does not match the most
common real situation — a parent enrolling a small child by orbiting them with the phone, or moving
the child's head, rather than asking a toddler to "hold still and look up". The continuous harvest
turns the same six templates into a by-product of natural movement: the user just keeps the face in
view and moves, and the slots fill themselves.

## Old capture model vs new

| | Old (discrete drill) | New (continuous harvest) |
| --- | --- | --- |
| Order | Strictly sequential: straight, then left, then right, ... | Any order; slots fill as the angle appears |
| Trigger | Target pose held 4 frames | A still-empty slot's angle bucket is hit by a quality-passing frame |
| User task | Aim and hold each pose on cue | Just keep the face in view and move naturally |
| Stability | Rigid 4-frame pose hold | A quality gate (sharpness + size) plus a light 2-frame sharp streak |
| Failure mode | Stalls until the user nails the pose | Silently skips bad frames; one calm nudge if a slot stays empty |

The capture order and the six target slots are identical to before; only the way they are filled
changes.

## The six slots

The `EnrolmentPose` enum is unchanged in cases and order: `straight` (front), `left`, `right`, `up`,
`down`, `smile`. Internally they are now thought of as six **slots**, each either empty or holding one
in-memory face crop. The harvester maintains the set of still-empty slots and, for each usable frame,
captures the first still-empty slot (in canonical order) whose angle bucket the live head pose
satisfies. Because a frontal face satisfies both `straight` and `smile`, canonical order means a
frontal frame fills `straight` first; `smile` is filled later once `straight` is taken (the smile
bucket remains lenient — Vision's face-rectangle pass cannot verify an actual smile, so the bucket is
just a wider frontal window, exactly as before).

## Deepened left and right

The old turn threshold was `0.22` radians of yaw — a gentle turn. The harvest wants a clearly stronger
three-quarter view so the left/right templates are genuinely off-axis and add real angular coverage to
the matcher. The threshold is raised to `0.32` and lives as a single named, commented tunable:

```
// EnrolmentModel.swift
// TODO(tune-on-device): three-quarter turn threshold; tuned with Carl on a real device.
static let turnThreshold: Double = 0.32
```

`matches(...)` defaults its `turn` parameter to `EnrolmentModel.turnThreshold`, so the deepened value
flows everywhere. Center (`0.12`), nod (`0.16`), and smile-center (`0.30`) are unchanged. The exact
`0.32` value is a starting point to be tuned with Carl on a real device — the simulator has no real
face feed, so head-pose thresholds cannot be validated there.

## The quality gate

`RecognitionKit/FaceQualityGate.swift` is a new pure, unit-tested struct. It answers two questions
about a candidate frame's single detected face, from the image alone (no model, no network, no disk):

1. **Face size** — `faceIsLargeEnough(faceRect:frameSize:)`: the face's short side must be at least
   `minFaceFraction` (default `0.18`) of the frame's short side, so the 112x112 embedding crop is not
   an upscaled blur.
2. **Sharpness** — `cropIsSharp(_:)` / `sharpness(of:)`: the variance-of-Laplacian focus measure of
   the (downsampled) crop must clear `minSharpness` (default `8.0`). A motion-blurred mid-turn frame
   has little high-frequency content and scores low, so it is skipped.

Single-face / face-present checks stay in the model (it holds the detection array). All three
thresholds are commented `TODO(tune-on-device)` tunables. The measure is content- and
resolution-dependent, so `minSharpness` in particular must be tuned on a real device against real
faces.

Crucially, a frame that fails the gate is **silently dropped** — never captured to "make progress".
This is the "no silent fallbacks / fail-closed" principle applied to enrolment: we would rather wait
for a good frame than store a bad template.

## Slot-fill feedback

The capture screen shows the live preview above a row of six slots:

- **Empty slot** — a faint dashed rounded-rectangle outline with the look's small icon and label
  (Front / Left / Right / Up / Down / Smile). It hints which look it is waiting for.
- **Filled slot** — the actual cropped-face thumbnail, appearing with a subtle scale + opacity
  transition (a spring), NOT a colour change. State is conveyed by the presence of the thumbnail and
  by motion, never by red/green or any colour semantics.

Progress is implicit in the strip; a small "N of 6 captured" line sits below it as a secondary signal.
There is no percentage bar. A light success haptic fires on each capture.

## Directional nudge

The live screen stays quiet by default. The nudge area is a single fixed-height line that is empty
most of the time. Only when a usable face is present but pointed at no still-needed slot for a short
run of frames (`nudgeAfterFrames`, default 12) does a single calm hint appear, naming the next empty
slot ("Turn your head left"). One hint at a time, plain and calm. When no usable face is present at
all, the nudge clears — we never nudge an empty room.

## Review and single-slot targeted recapture

When all six slots are filled, the view switches to the review screen:

- The six thumbnails are shown together in a 3-column grid, each labelled with its look.
- The name field is the same inline-editable affordance as the capture screen: a sensible default name
  is already populated under a dashed underline, edited in place, with no Save button and no blank
  form.
- Tapping a thumbnail clears ONLY that slot and returns to capture in **targeted recapture** mode: the
  harvester hunts for that one look only, ignoring every other angle, showing the singular nudge for
  that look. It grabs one good frame, drops it back into the slot, and returns to review. The other
  five slots are untouched.
- **Confirm** embeds each of the six in-memory crops via `pipeline.embed(face:)` (in canonical slot
  order), builds the `EnrolledPerson` with the six templates, hands it to the caller to persist via
  `RosterStore`, then zeroes the crops. If the set is somehow incomplete or any embed fails, it
  returns nil and persists nothing — fail loud, never a partial person.
- **Cancel / back / dismiss** zeroes the crops and discards; nothing is persisted. Confirmation is the
  only path to persistence (the old auto-save-on-disappear behaviour is removed).

## Privacy posture

This flow upholds the product's core promise:

- **No frame, crop, or video is ever written to disk during enrolment.** Everything is in memory.
- The six face crops are held in memory only — as `CGImage`s in a single lock-guarded dictionary
  inside `EnrolmentModel`. The only references live there.
- **Zeroing is deferred from "the instant each crop is taken" to "the set at confirm".** This is a
  deliberate, documented change from the old flow, which embedded each pose immediately. The new flow
  keeps the raw crops in memory through the review screen so the user can redo a single slot, then
  embeds and zeroes the whole set at confirm. It is still memory-only and still never touches disk.
- Zeroing is made explicit and robust via `zeroCrops()` (clear the dictionary, releasing the
  CoreGraphics backing buffers) and is called on confirm, on reset, and on the view's `onDisappear`
  (covering cancel, back, and the view being dismissed mid-flow). It is idempotent.
- The stored artifact remains exactly the existing six embeddings per person. No persistent store of
  frames is built. No biometric is created for any face that is not the enrolment subject.

## Files touched

- `ios/RecognitionKit/Sources/RecognitionKit/FaceQualityGate.swift` — new pure quality gate
  (variance-of-Laplacian sharpness + face-size geometry), with tunable thresholds.
- `ios/RecognitionKit/Tests/RecognitionKitTests/FaceQualityGateTests.swift` — new unit tests (flat vs
  checkerboard sharpness; face-size geometry; fail-closed on zero frame size).
- `ios/MyClick/Enrolment/EnrolmentModel.swift` — rewritten as the continuous-harvest state machine
  (slots, quality gate, in-memory crops, phase incl. targeted recapture and review, deepened turn
  threshold, explicit zeroing).
- `ios/MyClick/Enrolment/EnrolmentView.swift` — rewritten with the six-slot strip (thumbnail fill
  animation, no colour state), the single calm nudge, and the review screen with per-slot recapture
  and the inline name field.
- `ios/MyClickTests/EnrolmentModelTests.swift` — updated for the renamed completeness check and the
  deepened turn threshold.

## Open question

Whether the in-memory-until-confirm timing (crops held through review, embedded and zeroed at confirm,
never on disk) warrants a one-line note in the public `myclick-protocol/PROTOCOL.md` or a short ADR.
The previous posture embedded-and-zeroed each crop immediately; this note records the shift. Flagging
it for a decision — not editing the protocol repo or writing an ADR here.

## On-device tuning checklist

These cannot be validated on the simulator (no real face feed) and are tuned with Carl on a device:

1. `EnrolmentModel.turnThreshold` (start `0.32`) — confirm the three-quarter left/right view feels
   right and is reachable without strain; confirm the yaw sign is correct for both front and rear
   cameras.
2. `FaceQualityGate.minSharpness` (start `8.0`) — set the floor so genuinely sharp faces pass and
   mid-motion blur is rejected.
3. `FaceQualityGate.minFaceFraction` (start `0.18`) — set the minimum face size for a faithful crop.
4. The sharp-streak length (`2`) and `nudgeAfterFrames` (`12`) — confirm the slots fill promptly
   without flukey mid-motion captures, and that the nudge is calm, not nagging.
