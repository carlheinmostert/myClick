# ADR 0044 — Refine's third brush pulls an unconsented person into the soft render; the face mosaic stays an always-on floor

*Status: **Accepted** (2026-07-13). Extends [ADR-0039](0039-refine-two-way-brush-per-person-face-only-obscure-override.md) (the two-way Refine brush and the face-only floor) and the 2026-07-08 context-aware obscure-region policy (the whole-body-melt decision recorded in the [obscure-styles design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) §4.1, normative in myclick-protocol `PROTOCOL.md` §7.13). Adds a **third brush mode** — a **soft-keep** ("pull into the soft render") brush — to the shared `PersonBrushMask`, alongside the existing depth-of-field Refine brush ([ADR-0039](0039-refine-two-way-brush-per-person-face-only-obscure-override.md)) and the erase/remove brush ([obscure-styles §4.2](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md)). It ships the **durable per-person Layer-2 state** that ADR-0039 §3.6 / §7 explicitly deferred: a per-person flag on `PocketRecord` / `ReviewFace`, threaded into `ObscureRegionPolicy.resolve` at **every render and develop site** — `WholePersonObscurer`, the depth-of-field engine, the destination-lens engine, and the seal/develop path. It does not weaken any privacy guarantee: the **face mosaic is the floor**, and no brush state can reach it. Spec-first per the repo rule — this ADR (and its companion diagram) precede code, and the obscure-region policy amendment lands with the feature. Relates to [ADR-0035](0035-photo-edit-undo-stack-and-burn.md) (the edit-op history the brush rides in), [ADR-0014](0014-unified-photo-provenance.md) (obscure-mode provenance is unchanged), and [ADR-0005](0005-capture-on-disk-posture.md) (the override is pre-develop and reversible, lossless up to the leak boundary).*

## Table of contents

1. [Context](#1-context)
2. [Decision drivers](#2-decision-drivers)
3. [Decision](#3-decision)
   - [3.1 The two-layer model, restated as an invariant](#31-the-two-layer-model-restated-as-an-invariant)
   - [3.2 A third brush mode: soft-keep](#32-a-third-brush-mode-soft-keep)
   - [3.3 One shared PersonBrushMask for all three modes](#33-one-shared-personbrushmask-for-all-three-modes)
   - [3.4 A per-person, persisted soft-keep flag](#34-a-per-person-persisted-soft-keep-flag)
   - [3.5 Threaded into ObscureRegionPolicy.resolve at every render and develop site](#35-threaded-into-obscureregionpolicyresolve-at-every-render-and-develop-site)
   - [3.6 What the flag may not touch](#36-what-the-flag-may-not-touch)
4. [Why this does not weaken the privacy floor (POPIA s.11 / GDPR)](#4-why-this-does-not-weaken-the-privacy-floor-popia-s11--gdpr)
5. [The three body states, and how they render](#5-the-three-body-states-and-how-they-render)
6. [What this amends and what it leaves unchanged](#6-what-this-amends-and-what-it-leaves-unchanged)
7. [Consequences](#7-consequences)
8. [Relates to](#8-relates-to)

## 1. Context

A parent takes a soft, depth-of-field photo of their kid at a park. A stranger stands in the
background. Today myClick's depth-of-field render melts that stranger **whole-body** into the bokeh —
their whole traced silhouette dissolves. That is the right *default* in a soft scene (the 2026-07-08
context-aware policy: a whole-person melt reads natural, where a face-only smudge on a sharp body reads
aggressive). [ADR-0039](0039-refine-two-way-brush-per-person-face-only-obscure-override.md) then gave the
photographer one deliberate correction: **sharpen** a melted stranger to bring their **body back sharp**
onto the focal plane, face still mosaic'd — a background figure pulled into focus.

But there is a middle the sharpen brush cannot express. Sometimes the photographer does not want that
background person **in focus** — a crisp stranger competing with the subject looks wrong — they want them
**present but soft**: a natural out-of-focus figure that belongs to the scene, part of the bokeh, not an
aggressive dissolve. Body soft, face mosaic. Three visual outcomes, then, for one background stranger in
a soft shot: **melted whole-body** (default), **sharp body** (ADR-0039 sharpen), and the one this ADR
adds — **soft body**.

There is a second reason this feature exists now. ADR-0039's face-only override was resolved *live*, from
the brush, at render time; ADR-0039 §3.6 / §7 **deferred** any per-person state that has to survive to
persistence. A "keep this person soft" choice is exactly that kind of state: it must survive closing and
reopening the review, and it must render **identically** when the photo is developed and when it is
re-rendered through a destination lens — not just in the live preview. So this ADR is also where the
**durable, per-person Layer-2 state** that ADR-0039 deferred finally lands.

## 2. Decision drivers

- **Two layers, kept structurally distinct.** The **face mosaic** is the privacy floor (Layer 1 — always
  on for an unknown face). How much *more* of the person is softened (Layer 2 — whole-body vs face-only,
  and now *how* the body renders) is a look. This feature touches Layer 2 only. Conflating the two would
  be brand suicide, so the design keeps them separate in the shape of the types, not in a comment.
- **The photographer's aesthetic intent is legitimate.** "Keep this background figure present but soft,
  mosaic their face" is a composition choice, not a consent decision. It should be expressible, and it
  should be honest about what it does and does not do.
- **The floor must be structural, not a runtime check.** A privacy-critical guarantee that leans on a
  conditional somewhere is a guarantee waiting to regress. The face-floor is encoded in the *shape* of
  `ObscureRegionPolicy` and the *composition* of the render — there is no value that means "expose the
  face."
- **Persistence must be per-person and applied everywhere.** The choice is per person, must be durable,
  and must be read at **every** place a person's obscure extent is decided — the live preview, the develop
  seal, and each destination copy — so the sealed bytes never disagree with what the photographer
  reviewed.
- **Reuse the machinery we already trust.** Three brush modes share one `PersonBrushMask`; the floor-ward
  narrowing reuses ADR-0039's `manualFaceOnly` path; the head knockout that already guarantees no stranger
  face leaks is untouched. New wiring grows the *soft* region over a body; it never touches the head
  protections.
- **No silent fallbacks; do the right thing structurally.** Build the correct structure, fail closed, and
  record the amendment with the feature rather than deferring it.

## 3. Decision

### 3.1 The two-layer model, restated as an invariant

myClick has **two independent things that both look like "blur," and they must never be conflated:**

- **Layer 1 — the FACE MOSAIC. The privacy floor.** An unknown or unconsented face is **always**
  obscured. No brush, in any mode or state, may remove it or shrink below it. Deciding a person is one of
  yours is a *separate, consent-gated flow* (identify the face, add them to a Click) and is not reachable
  from any brush.
- **Layer 2 — the BODY beyond the face. Aesthetic.** Once the face is obscured, how the rest of the person
  renders — melted whole-body, sharp, or soft — is a look, never a privacy decision.

This ADR adds a **per-person manual choice on Layer 2 only**: pull a whole-body-melted stranger into the
soft render (body soft, face mosaic). It never touches Layer 1.

### 3.2 A third brush mode: soft-keep

The Refine tools gain a **soft-keep** brush — "pull the person into the soft render." Painting over a
whole-body-melted stranger's body **removes the aggressive whole-body melt and lets that body render as
the scene's natural depth-of-field softness** — a present, coherent, out-of-focus figure — while the
**face stays mosaic'd**. It is distinct from ADR-0039's sharpen, which brings the body onto the *sharp*
focal plane; soft-keep leaves the body *soft*, part of the bokeh.

It is an aesthetic extent control, **never a reveal**. The face is obscured in every brush state; the most
soft-keep can do to a stranger is body-soft-with-a-mosaic-face.

### 3.3 One shared PersonBrushMask for all three modes

The Light Table's per-person brushes — the depth-of-field **Refine** brush (sharpen / soften,
[ADR-0039](0039-refine-two-way-brush-per-person-face-only-obscure-override.md)), the **erase/remove**
brush ([obscure-styles §4.2](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md)),
and now **soft-keep** — all resolve through the **same `PersonBrushMask`**. A brush stroke maps to the
person(s) it covers; the mode decides what that coverage *means*. Soft-keep is added as a mode on the
existing mask, not a parallel gesture surface, so the person-hit-testing, the fail-closed geometry, and
the undo behaviour are the ones already proven.

### 3.4 A per-person, persisted soft-keep flag

Each face carries a per-person **`bodyKeptSoft`** flag, persisted on the `PocketRecord` / `ReviewFace`
sidecar (the same per-item, on-device, encrypted metadata the review set already keeps — additive,
**default off**, so every existing call site is byte-for-byte unchanged). It is durable by design: the
choice **survives closing and reopening** the review and is read again at develop, exactly like the rest
of a photo's per-face review state. This is the persisted per-person Layer-2 state that ADR-0039 §3.6
deferred; with it in place, ADR-0039's deferred active soften-erase stroke can later ride the same state
as a clean follow-up (out of scope here).

### 3.5 Threaded into ObscureRegionPolicy.resolve at every render and develop site

`bodyKeptSoft` is fed into `ObscureRegionPolicy.resolve` as a defaulted, opt-in input whose only power is
to **narrow that person's extent to `faceFocused`** — the floor (the same floor-ward move ADR-0039's
`manualFaceOnly` makes; there is no lower state to reach). Every place that decides a person's obscure
extent reads the flag, so the on-screen preview, the developed copy, and each destination copy agree:

- **`WholePersonObscurer`** — a soft-kept person is not melted whole-body; their body is left to the soft
  render and only the face is obscured.
- **The depth-of-field engine** — the soft-kept body is **not** added to the sharp mask (that is
  ADR-0039's sharpen); it stays in the bokeh layer, soft. The head stays in the unchanged
  knockout-and-obscure set.
- **The destination-lens engine** — a soft-kept stranger renders the same soft-body / mosaic-face way
  through any lens the photographer views, so the lens preview stays WYSIWYG.
- **The seal / develop path** — the sealed bytes are produced with the same resolved extent, so what
  develops is what was reviewed. Develop remains the irreversible leak boundary
  ([ADR-0005](0005-capture-on-disk-posture.md)); until then, soft-keep is fully reversible.

### 3.6 What the flag may not touch

- **It cannot reach Layer 1.** `ObscureRegionPolicy` is exactly `faceFocused` or `wholeBody` — there is no
  "none." `bodyKeptSoft` can only return `faceFocused`. The face is always obscured.
- **It does not relax consent re-blur.** The soft-keep flag is an aesthetic control on **strangers**
  (unconsented faces) in the photographer's own render. It does **not** flow into the destination-lens /
  Stream-seal re-blur of **consent-excluded recognised** subjects — a child opted into Click X but not
  Click Y is still melted in Y's copy, unchanged. Per-Click distribution consent stays a hard invariant
  (see the [obscure-styles design §7](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md)
  and [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)). Soft-keep can never
  become a path to un-melt a consent-excluded subject in someone else's copy.
- **It creates no biometric.** A soft-kept stranger is still a stranger. Their embedding is computed
  in-memory only for the obscure-or-keep decision and **zeroed immediately**; nothing about pulling their
  body into the soft render remembers them.

## 4. Why this does not weaken the privacy floor (POPIA s.11 / GDPR)

The whole feature lives above the floor, and the floor is what makes myClick's processing of an
unconsented child's image defensible:

- **The face is always obscured.** `bodyKeptSoft` changes only whether the **body** melts or softens —
  never whether the **face** is exposed. The stranger head stays in the same unconditional
  knockout-and-obscure set that already guarantees no unrecognised face leaks into a depth-of-field
  render. A bug in the new body wiring can only affect the body; the head protection is unchanged code.
- **No persistent biometric for an unconsented face.** myClick does not build a database of children it
  has no consent to remember. The soft-kept stranger's embedding is in-memory-only and zeroed after the
  decision. This is the **POPIA s.11 / GDPR legitimate-interest hook**: we process an unconsented face
  only transiently, only to *obscure* it, and we keep nothing.
- **It is a composition choice on already-anonymised pixels.** Once the face is mosaic'd, whether the body
  is a smear, a sharp figure, or a soft one is aesthetics — it decides nothing about a person's identity
  and reveals nothing about who they are.

Stated plainly, as the copy will be: *pulling a background person into the soft render brings their body
back into the picture — their face stays blurred.*

## 5. The three body states, and how they render

```mermaid
stateDiagram-v2
    direction LR
    [*] --> WholeBodyMelt: stranger in a soft (DoF) render, default
    WholeBodyMelt --> SoftBody: soft-keep brush (this ADR)
    WholeBodyMelt --> SharpBody: sharpen brush (ADR-0039)
    SoftBody --> WholeBodyMelt: soften / undo
    SharpBody --> WholeBodyMelt: soften / undo
    SharpBody --> SoftBody: soft-keep brush
    SoftBody --> SharpBody: sharpen brush

    note right of WholeBodyMelt
        FACE MOSAIC (Layer 1) — always on, every state, no exit
    end note
```

| Body state | Extent (`ObscureRegionPolicy`) | Body in the render | Face | Set by |
|---|---|---|---|---|
| Whole-body melt (default) | `wholeBody` | whole silhouette obscured / dissolved | mosaic | automatic, soft scene |
| Sharp body | `faceFocused` | traced **into the sharp mask** (in focus) | mosaic | sharpen brush (ADR-0039) |
| **Soft body** | `faceFocused` | **left in the bokeh (soft, present)** | mosaic | **soft-keep brush (this ADR)** |

Every row keeps the face obscured. The only thing the three states disagree about is the body.

## 6. What this amends and what it leaves unchanged

**Amends the obscure-region policy — record the amendment now (spec-first).** The context-aware
obscure-region decision recorded in [ADR-0039](0039-refine-two-way-brush-per-person-face-only-obscure-override.md),
the [obscure-styles design §4.1](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md),
and normatively in `PROTOCOL.md` §7.13 previously described **two** manual Layer-2 outcomes for a
softened stranger (whole-body melt, and ADR-0039's sharpen-to-face-only). This ADR adds a **third**: a
**persisted, per-person soft-keep** that leaves the body in the soft render with the face obscured. The
obscure-region ADR (0039) and §7.13 each need an amendment note to record this third state and that it is
floored at face-only — that amendment is **in scope for this feature** and lands with it, not in a later
sprint (per the repo's "the triggering feature ships its own protocol updates" rule).

**Unchanged:** the face obscure (Layer 1) in every state; the whole-body melt as the *automatic* default
in a soft scene; ADR-0039's sharpen behaviour; the consent-distribution re-blur semantics; the
fail-closed "coverage never less than the face obscure" guarantee; and the normal-sharp-photo
face-focused default. The automatic default is untouched — soft-keep is a deliberate per-photo,
per-person manual choice **on top** of it.

## 7. Consequences

- **`PROTOCOL.md` §7.13 (myclick-protocol repo)** gains a note that a **persisted per-person soft-keep**
  is an allowed Layer-2 state — the body renders soft while the face obscure is preserved — and is floored
  at face-only. The protocol note lands with the code (protocol-first rule).
- **A new persisted per-face field.** `bodyKeptSoft` on `PocketRecord` / `ReviewFace` — additive,
  on-device only, encrypted with the rest of the per-item sidecar, default off. No server data-flow, no
  new data class; the public "what we store" claims do not change.
- **`ObscureRegionPolicy.resolve` gains one defaulted input** and is read at every render + develop site
  ([§3.5](#35-threaded-into-obscureregionpolicyresolve-at-every-render-and-develop-site)). Every existing
  (consent-path) call site keeps its exact behaviour because the input defaults off.
- **Retired refusal, honest copy.** The soft-keep brush does not refuse over a stranger; the gentle notice
  is *"Their body's back, soft — the face stays blurred."*
- **Provenance-neutral.** Soft-keep is a Layer-2 aesthetic op; it does not change the identity-free
  provenance stamp's obscure-mode semantics beyond what the obscure-styles design already records
  ([ADR-0014](0014-unified-photo-provenance.md)).
- **A recognised sharp subject still anchors the render.** Soft-keep is *additive* on a depth-of-field
  render that already has at least one recognised kept-sharp subject; brushing only a stranger with no
  recognised subject kept still refuses, unchanged.
- **Tests.** The floor (extent can only reach `faceFocused`), the stranger-never-exposed guarantee,
  per-person independence, persistence across close/reopen, and develop/lens agreement are unit-tested
  off-device on the pure decision logic, exactly as ADR-0039's invariants are.
- **Diagram.** The [§5](#5-the-three-body-states-and-how-they-render) state diagram ships inline; a
  polished, interactive house-standard companion diagram (the three body states and the brush
  transitions, dark theme) is a follow-up for the Library.

## 8. Relates to

- [ADR-0039](0039-refine-two-way-brush-per-person-face-only-obscure-override.md) — the two-way Refine
  brush and the face-only floor; this ADR adds the third (soft) body state and the durable per-person
  state ADR-0039 deferred.
- [Refine two-way brush and face-only mosaic — design](../superpowers/specs/2026-07-12-refine-two-way-brush-and-face-only-mosaic-design.md) — the design ADR-0039 records; the same two-layer discipline applies here.
- [Obscure styles and destination lenses — design](../superpowers/specs/2026-07-07-obscure-styles-and-destination-lenses-design.md) §4.1 (the obscure-region policy this amends), §4.2 (the erase/remove brush), §7 (destination lenses and the consent re-blur invariant).
- [ADR-0035](0035-photo-edit-undo-stack-and-burn.md) — the edit-op undo history the soft-keep brush rides in.
- [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) — per-Click distribution consent, which soft-keep must not weaken.
- [ADR-0014](0014-unified-photo-provenance.md) — the identity-free provenance stamp, unchanged by a Layer-2 aesthetic op.
- [ADR-0005](0005-capture-on-disk-posture.md) — develop is the leak boundary; soft-keep is pre-develop and reversible.
