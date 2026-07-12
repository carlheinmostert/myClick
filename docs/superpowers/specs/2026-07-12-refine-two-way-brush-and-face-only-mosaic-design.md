# Refine as a Two-Way Brush, and the Face-Only Mosaic — Design

## Table of contents

1. [Why](#1-why)
2. [The two obscuring concepts (never conflate them)](#2-the-two-obscuring-concepts-never-conflate-them)
3. [The invariant](#3-the-invariant)
4. [The Refine two-way brush](#4-the-refine-two-way-brush)
5. [How the face-floor is enforced structurally](#5-how-the-face-floor-is-enforced-structurally)
6. [Render mechanics — body sharp, face mosaic](#6-render-mechanics--body-sharp-face-mosaic)
7. [Scope boundaries and deliberate non-goals](#7-scope-boundaries-and-deliberate-non-goals)
8. [Testing the invariant](#8-testing-the-invariant)
9. [Spec ripples](#9-spec-ripples)
10. [Relationship to the 2026-07-08 whole-body-melt decision](#10-relationship-to-the-2026-07-08-whole-body-melt-decision)

---

## 1. Why

A parent takes a soft, depth-of-field photo of their kid at a park. A stranger stands in the
background. Today myClick's depth-of-field render melts that stranger **whole-body** into the bokeh —
they dissolve into the blur, which is the right default when you have not decided anything about them
(a whole-person melt reads natural in a soft scene, where a face-only smudge on a sharp body would read
aggressive — the 2026-07-08 policy, see [§10](#10-relationship-to-the-2026-07-08-whole-body-melt-decision)).

But sometimes the photographer *wants* that background person visibly present in the composition — a
figure in the scene, part of the shot — just not identifiable. They want the person's **body back in
focus** while their **face stays mosaic'd**.

This spec makes the aesthetic Focus/Refine brush **two-way** (soften and sharpen), and defines what
sharpening a whole-body-melted stranger does: it **shrinks that one person's obscure extent from
whole-body down to face-only**. Their body returns to the composition; their face stays obscured. It is
an aesthetic extent control — never a reveal, never a consent action.

## 2. The two obscuring concepts (never conflate them)

myClick has **two independent things that both look like "blur."** Keeping them separate is the whole
point of this design.

**Layer 1 — the FACE MOSAIC. This is the privacy floor.**
An unknown or unconsented face is **always** obscured. No aesthetic tool may ever remove it or shrink
below it. Revealing a person — deciding they are one of yours — is a *separate, consent-gated flow*
(identify the face, add them to a Click). It is not part of this feature and is not reachable from any
brush.

**Layer 2 — the OBSCURE EXTENT beyond the face. This is aesthetic.**
Once the face is obscured, how much *more* of the person is softened is a look, not a privacy decision:

- **Whole-body** — the person's whole traced silhouette melts into the scene. The default in a softened
  (depth-of-field) render.
- **Face-only** — only the face region is obscured; the body renders normally (sharp, in a DoF scene).
  The default in a normal sharp photo.

This feature adds a **per-person manual override on Layer 2 only**: the Refine brush's sharpen direction
can move one specific person from whole-body down to face-only. It never touches Layer 1.

## 3. The invariant

Three rules, each enforced in code and proven in tests. None is negotiable.

1. **Face-only is the HARD FLOOR.** Refine may shrink a person's obscure region from whole-body *toward*
   face-only, but **never below** face-only. Coverage never drops under the face obscure (fail-closed).
   The extent decision is a two-value type — `faceFocused` or `wholeBody` — with **no third "none" value**,
   so no combination of inputs can express "expose the face."

2. **An unknown/unconsented face is ALWAYS obscured, in every brush state.** This feature changes only
   whether the **body** is melted — never whether the **face** is exposed. A stranger under the sharpen
   brush has their body brought back sharp; their face is knocked out of the sharp region and obscured by
   the *same* machinery that already guarantees no stranger face leaks into a depth-of-field render.

3. **It is an aesthetic extent control, not a reveal.** There is no path from any brush action to an
   un-obscured unrecognised face. A stranger can never be "kept sharp" the way a recognised, consented
   member is; the most a brush can do to a stranger is body-sharp-with-a-mosaic-face.

A fourth, structural property falls out of the model and is also tested:

4. **Per-person independence.** Refining person A never changes person B's extent. Each person's Layer-2
   state is resolved independently from the brush.

## 4. The Refine two-way brush

The Refine brush lives inside the **Depth-of-field** edit sub-menu (it is meaningless without a softened
render — in a sharp photo everyone is already face-focused). It has always been "auto-first-then-brush":
depth-of-field opens with every recognised person auto-kept sharp, and the brush is how you *correct*
that. This feature makes the correction **bidirectional** and extends it to strangers.

**Sharpen (the focus direction) — bring a person toward sharp:**

- On a **recognised member**: keep them fully sharp — face and body (unchanged; this is a consented
  person, Layer 1 does not apply to them).
- On a **whole-body-melted stranger**: shrink their extent to **face-only** — their **body returns
  sharp** to the composition while their **face stays mosaic'd**. This is the new behaviour. It is not a
  reveal: the face is still obscured.

**Soften (the blur direction) — push a person toward melted:**

- On a **sharp recognised member**: drop them from the kept set — they melt whole-body into the bokeh.
- On a **face-only-refined stranger**: clear the override — they return to the whole-body melt.

The face is obscured for a stranger in **every** direction and state. Soften can only ever *grow*
coverage back toward whole-body; sharpen can only ever *shrink* it down to — and stopping at — face-only.

**Copy.** When the sharpen brush brings a stranger's body back, the gentle notice is honest about what
happened and what did not: *"Their body's back — the face stays blurred."* The old rejection nudge
("that person isn't in your Click, so they stay blurred") is retired for the sharpen-on-a-stranger case,
because we no longer refuse — we refine.

## 5. How the face-floor is enforced structurally

The invariant is not a runtime check that could be forgotten. It is built into the shape of the types
and the composition of the render, so a future edit cannot quietly break it.

- **The extent type cannot express "expose the face."** `ObscureRegionPolicy` is an enum of exactly
  `faceFocused` and `wholeBody`. The per-person manual override is a boolean input to its `resolve`
  function whose only power is to force the return value **down to `faceFocused`** — the floor. There is
  no return path below it, for any input.

- **A stranger can never enter the "keep fully sharp" set.** `PersonBrushResolver` resolves a brush into
  a `keptFaceIDs` set (recognised people who render fully sharp, face included) and a separate
  `refinedToFaceOnlyIDs` set (strangers the brush touched, who get body-sharp-only). A stranger candidate
  is *structurally* ineligible for `keptFaceIDs` — the resolver only ever routes a non-recognised face
  into `refinedToFaceOnlyIDs`. So no brush geometry, however sloppy, can make a stranger's face sharp.

- **The render knocks every stranger head out of the sharp region, refined or not.** The depth-of-field
  renderer already completes the kept-subject mask by *knocking out* every stranger head region (so a
  ragged or over-grown instance mask can never surface a sharp stranger face) and then obscures those
  heads (fail-closed — a head melts only on positive confirmation the bokeh already anonymises it). A
  face-only-refined stranger's **body** is added to the sharp mask, but their **head stays in the exact
  same knockout-and-obscure set** as any other stranger. The refine path only ever *grows the sharp
  region over the body*; it never touches the head protections. Even if the new wiring had a bug, the
  face would still be obscured by the unchanged head machinery.

## 6. Render mechanics — body sharp, face mosaic

Concretely, in the depth-of-field render path:

- The set of rects whose **bodies are traced sharp** = recognised kept people **plus** the face-only-
  refined strangers. Person-instance segmentation traces each of those bodies into the sharp mask.
- The set of **stranger heads** (knocked out of the sharp mask, then conditionally obscured) is
  **unchanged** — it still includes every stranger, including the refined ones.
- Result for a refined stranger: their body silhouette is sharp; their head is knocked back to the bokeh
  layer and obscured (a mosaic patch blended into the blur, or dissolved by deep-enough bokeh — either
  way anonymised). Body present, face mosaic. Exactly the intent.

Because a refined stranger's own (now-sharp) body sits on the focal plane, their head is treated as
"on the sharp plane" and is obscured with an explicit style patch rather than trusted to the bokeh alone
— the strongest of the two fail-closed arms.

This composes with the existing whole-person melt and the consent re-blur paths without changing them
(see [§7](#7-scope-boundaries-and-deliberate-non-goals)).

## 7. Scope boundaries and deliberate non-goals

- **The distribution-consent re-blur paths are untouched.** The per-person face-only override is an
  *aesthetic* depth-of-field refinement. It does **not** flow into the destination-lens or Stream-seal
  re-blur of consent-excluded recognised subjects — those keep the whole-body melt under a softened
  render, unchanged. The override is added as a defaulted, opt-in input to the shared extent policy, so
  every consent call site keeps its existing behaviour byte-for-byte.

- **Depth-of-field only.** Refine-to-face-only is meaningful only in a softened scene (in a sharp photo
  the extent is already face-focused). The brush is surfaced only inside the depth-of-field sub-menu.

- **A recognised sharp subject still anchors the render.** Refining a stranger is *additive* on top of a
  depth-of-field render that already has at least one recognised kept-sharp subject (the auto-kept set
  seeds the brush, so this holds in the normal flow). Brushing *only* a stranger, with no recognised
  subject kept, still refuses with "brush over the people you want to keep sharp" — unchanged fail-closed
  behaviour.

- **Deferred: the active soften-erase stroke.** This pass expresses "soften" as *exclusion* — a person
  not under the sharpen brush stays (or returns to) whole-body melt, and undo reverses a refine. A
  distinct erase-stroke gesture that melts one specific currently-sharp person while others stay sharp
  needs per-person sharpen state that touches persistence (the edit-op vocabulary / PROTOCOL); it is a
  clean follow-up, not part of the privacy-critical core, and is deliberately out of scope here.

## 8. Testing the invariant

The load-bearing logic is pure and unit-tested off-device (the camera-less simulator cannot run Vision
segmentation, but it runs Core Image and the pure decision logic). The tests prove each rule of
[§3](#3-the-invariant):

- **Face-floor, extent policy:** for every combination of the extent inputs, the manual face-only
  override yields exactly `faceFocused` — never anything below — and the un-overridden softened/melted
  cases still yield `wholeBody`. The two-value type has no "none" case to assert against.
- **Face-floor, brush resolver:** a stranger under the sharpen brush lands in `refinedToFaceOnlyIDs` and
  is proven **absent** from `keptFaceIDs`, in every mix of recognised + stranger candidates.
- **Sharpen shrinks and stops:** a whole-body stranger resolves to face-only under sharpen and cannot go
  below (there is no lower state to resolve to).
- **Per-person independence:** refining stranger A leaves stranger B whole-body and recognised person C
  untouched.
- **Render composition (stubbed masker, runs on the simulator):** a face-only-refined stranger renders
  **body sharp** yet **head blurred** — including the adversarial case where the instance mask wrongly
  claims the whole frame is sharp, where the head knockout still keeps the face obscured (no face leak).

## 9. Spec ripples

- **PROTOCOL.md** (myclick-protocol repo): §7.13 (obscure region is context-dependent) gains a note that
  the per-person **manual face-only override** is an allowed *narrowing* of the extent — from whole-body
  to face-only — and is floored there: the manual override can only shrink Layer-2 coverage, never remove
  the Layer-1 face obscure. The protocol-first update lands with the code, per the "protocol spec first,
  code second" rule.
- **ADR:** recorded as [ADR-0039](../../adr/0039-refine-two-way-brush-per-person-face-only-obscure-override.md)
  (this feature's decision record), which amends the 2026-07-08 whole-body-melt policy with the
  per-person manual override toward face-only.
- **Obscure Styles design** ([2026-07-07](2026-07-07-obscure-styles-and-destination-lenses-design.md)
  §4.1): the "auto-first-then-brush" depth-of-field refinement is now bidirectional and extends to
  strangers (this spec is the delta).

## 10. Relationship to the 2026-07-08 whole-body-melt decision

The 2026-07-08 founder-approved policy ([Obscure Styles §4.1](2026-07-07-obscure-styles-and-destination-lenses-design.md),
normative in PROTOCOL.md §7.13) established that obscuring is **context-aware**: face-focused in a normal
sharp photo (a whole-body blur there reads aggressive), whole-body when the person is already being
softened (under depth-of-field, a fully-melted stranger, or a consent-excluded subject inside a softened
destination render — where a whole-person melt reads natural).

This feature **amends** that policy with one addition: within a softened render, the photographer may
manually **narrow** a specific person's extent from whole-body back to **face-only**, bringing that
person's body into the composition while the face stays obscured. The automatic default is unchanged
(whole-body in a soft scene); this is a deliberate per-photo, per-person override on top of it. The floor
established on 2026-07-08 — coverage never less than the face obscure — is preserved exactly: face-only is
where the narrowing stops.
