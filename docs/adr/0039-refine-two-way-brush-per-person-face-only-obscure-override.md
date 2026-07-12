# ADR 0039 — Refine is a two-way brush; a per-person manual override may narrow the obscure extent to face-only

*Status: **Accepted** (2026-07-12). Amends the 2026-07-08 context-aware obscure-region policy (the whole-body-melt decision recorded in the [obscure-styles design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) §4.1, normative in myclick-protocol `PROTOCOL.md` §7.13). Adds a per-photo, per-person **aesthetic** override that narrows a softened person's obscure extent from whole-body down to face-only, and makes the depth-of-field Refine brush bidirectional. It does not weaken any privacy guarantee — face-only is the floor. Full design in the [Refine two-way brush and face-only mosaic design](../superpowers/specs/2026-07-12-refine-two-way-brush-and-face-only-mosaic-design.md). Relates to [ADR-0035](0035-photo-edit-undo-stack-and-burn.md) (the edit-op history this refinement rides in), [ADR-0014](0014-unified-photo-provenance.md) (obscure-mode provenance), and [ADR-0005](0005-capture-on-disk-posture.md) (lossless up to the leak boundary).*

## Table of contents

1. [Context](#1-context)
2. [Decision drivers](#2-decision-drivers)
3. [Decision](#3-decision)
4. [Why this does not weaken the privacy floor](#4-why-this-does-not-weaken-the-privacy-floor)
5. [What this amends and what it leaves unchanged](#5-what-this-amends-and-what-it-leaves-unchanged)
6. [Consequences](#6-consequences)
7. [Relates to](#7-relates-to)

## 1. Context

The 2026-07-08 founder-approved policy made obscuring **context-aware**. In a normal sharp photo the
obscured region is **face-focused** — a whole-body blur there reads aggressive. When a person is already
being softened (under depth-of-field, a fully-melted stranger, or a consent-excluded subject inside a
softened destination render), the obscured region is the **whole traced body** — a whole-person melt
reads natural in a soft scene. That decision is a single shared function
(`ObscureRegionPolicy` / `WholePersonObscurer`), fail-closed so coverage is never less than the face
obscure.

The policy set the *automatic* extent. It did not give the photographer a way to say, for one specific
person in a softened shot, "keep their body in the composition, just mosaic the face." A stranger in a
depth-of-field photo is melted whole-body — which is the right default, but sometimes the photographer
wants that background figure present, not dissolved. The existing Refine brush was also one-directional:
it only ever *kept recognised people sharp*, and it *rejected* a stroke over a stranger with a nudge
("that person isn't in your Click"), because keeping a stranger "sharp" would have exposed their face.

This ADR records the decision to make Refine two-way and to let it narrow a stranger's extent to
face-only — bringing the body back while the face stays obscured — without ever creating a path to an
un-obscured unrecognised face.

## 2. Decision drivers

- **Two obscuring concepts, kept distinct.** The face mosaic is the privacy floor (Layer 1 — always on
  for an unknown face). How much *more* of the person is softened (Layer 2 — whole-body vs face-only) is
  a look. This feature touches Layer 2 only. Conflating them would be brand suicide, so the design keeps
  them structurally separate.
- **The photographer's aesthetic intent is legitimate.** "Keep this background figure present, mosaic
  their face" is a composition choice, not a consent decision. It should be expressible.
- **The floor must be structural, not a runtime check.** A privacy-critical guarantee that depends on a
  conditional somewhere is a guarantee waiting to regress. The face-floor is encoded in the *shape* of
  the types and the *composition* of the render.
- **Reuse the existing fail-closed machinery.** The depth-of-field renderer already knocks every stranger
  head out of the sharp region and obscures it. "Body sharp, face mosaic" should ride that machinery
  rather than invent a parallel one — so the face protection is the same, already-proven code.
- **No silent fallbacks; do the right thing structurally.** Build the correct structure; log the deferred
  extension rather than half-ship it.

## 3. Decision

1. **The Refine brush is bidirectional.** Sharpen brings a person toward sharp; soften pushes them toward
   melted. On a recognised member, sharpen keeps them fully sharp (face and body); on a whole-body-melted
   **stranger**, sharpen narrows their obscure extent to **face-only** — body sharp, face mosaic. Soften
   returns a person toward the whole-body melt.

2. **A per-person manual face-only override is added to the shared extent policy.** `ObscureRegionPolicy`
   gains an optional `manualFaceOnly` input whose only power is to force the extent down to `faceFocused`
   — the floor. It is defaulted off, so every existing (consent-path) call site keeps its exact behaviour.

3. **The brush resolver routes a sharpened stranger to a distinct face-only set.**
   `PersonBrushResolver` returns `refinedToFaceOnlyIDs` (strangers the sharpen brush touched) separately
   from `keptFaceIDs` (recognised people kept fully sharp). A stranger is *structurally* ineligible for
   `keptFaceIDs`.

4. **The render brings the refined stranger's body into the sharp mask while their head stays in the
   knockout-and-obscure set.** The depth-of-field renderer accepts the face-only-refined rects, traces
   their bodies sharp, and leaves their heads in the exact same stranger-head knockout + conditional
   obscure it already runs — so the face is always obscured.

5. **The consent-distribution re-blur paths are untouched.** The override is aesthetic; it does not flow
   into the destination-lens / Stream-seal re-blur of consent-excluded recognised subjects.

6. **Deferred (logged, not shipped):** a distinct active soften-erase stroke that melts one specific
   currently-sharp person while others stay sharp. It needs per-person sharpen state that touches the
   edit-op / PROTOCOL persistence; this pass expresses soften as exclusion (not-sharpening / undo).

## 4. Why this does not weaken the privacy floor

- **The extent type has no "expose the face" value.** `ObscureRegionPolicy` is exactly `faceFocused` or
  `wholeBody`. `manualFaceOnly` can only return `faceFocused`. There is no lower state to reach.
- **A stranger can never be kept fully sharp.** The resolver never places a non-recognised face in the
  fully-sharp set; the most it can do is body-sharp with the head obscured.
- **The head knockout is unchanged and unconditional.** Every stranger head — refined or not — is knocked
  out of the sharp mask and obscured (fail-closed: obscured unless the bokeh already anonymises it). The
  refine path only *grows the sharp region over the body*; a bug in it cannot expose a face, because the
  head protection is the same code that already guards every depth-of-field render.
- **Proven in tests.** The extent floor, the stranger-never-kept guarantee, per-person independence, and
  the render composition (body sharp / head blurred, including the adversarial all-sharp-mask case) are
  unit-tested off-device.

## 5. What this amends and what it leaves unchanged

**Amends:** the 2026-07-08 policy's *automatic-only* extent. The automatic default is unchanged
(whole-body in a soft scene); this adds a deliberate per-photo, per-person manual narrowing on top of it,
floored at face-only.

**Unchanged:** the face obscure (Layer 1) in every state; the whole-body melt as the automatic default;
the consent-distribution re-blur semantics; the fail-closed "coverage never less than the face obscure"
guarantee; and the normal-sharp-photo face-focused default.

## 6. Consequences

- **PROTOCOL.md §7.13** gains a note that a per-person manual override may *narrow* the extent to
  face-only and is floored there. The protocol note lands with the code (protocol-first rule).
- **The retired rejection nudge.** Sharpening a stranger no longer refuses; the copy becomes an honest
  "their body's back — the face stays blurred."
- **A recognised sharp subject still anchors a depth-of-field render.** Refining a stranger is additive;
  brushing only a stranger with no recognised subject kept still refuses, unchanged.
- **One more provenance-neutral edit.** The refine is a Layer-2 aesthetic op; it does not change the
  identity-free provenance stamp's obscure-mode semantics beyond what the obscure-styles design records.

## 7. Relates to

- [Refine two-way brush and face-only mosaic — design](../superpowers/specs/2026-07-12-refine-two-way-brush-and-face-only-mosaic-design.md) — the full design.
- [Obscure styles and destination lenses — design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) §4.1 — the 2026-07-08 policy this amends.
- [ADR-0035](0035-photo-edit-undo-stack-and-burn.md) — the edit-op undo history the refine rides in.
- [ADR-0014](0014-unified-photo-provenance.md) — obscure-mode provenance.
- [ADR-0005](0005-capture-on-disk-posture.md) — lossless up to the leak boundary (the override is pre-develop, reversible).
