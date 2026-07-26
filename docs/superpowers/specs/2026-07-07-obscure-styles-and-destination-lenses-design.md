# Obscure Styles and Destination Lenses — Design

## Table of contents

- [1. Why](#1-why)
- [2. Taxonomy: Styles vs Options](#2-taxonomy-styles-vs-options)
- [3. The v1 Styles](#3-the-v1-styles)
- [4. The Options](#4-the-options)
- [5. The style picker: cascading multi-level select toolbar](#5-the-style-picker-cascading-multi-level-select-toolbar)
- [6. Style cascade](#6-style-cascade)
- [7. Destination lenses](#7-destination-lenses)
- [8. Multi-person depth-of-field specifics](#8-multi-person-depth-of-field-specifics)
- [9. Anonymity gate](#9-anonymity-gate)
- [10. Spec ripples](#10-spec-ripples)
- [11. Workshop record](#11-workshop-record)
- [12. Open questions](#12-open-questions)

## 1. Why

The shipped obscuring style — a Gaussian blur inside the feathered head-silhouette mask from the [head-cutout spec](2026-05-29-head-cutout-obscuring-design.md) — reads as **censorship**. A grey smudge announces that something was removed; it becomes the most eye-catching element in the frame; and it makes people not want the photo at all. That last point is direct founder feedback from the 2026-07-07 workshop, and it is fatal: an obscured photo nobody wants to keep defeats the purpose of the app. The photo is the product. Privacy that ruins the photo is privacy nobody uses.

The workshop verdict: **Gaussian is retired from the picker entirely.** It survives in code only as "legacy" vocabulary, so provenance records of photos developed before this change still resolve to a name. No user can select it going forward.

The consequence is a design principle: the **aesthetics of obscuring is product-critical**, on the same tier as the fail-closed decision itself. This doc replaces the single blur with a small family of styles that make strangers look *stylised* rather than *redacted*, plus two deliberate per-photo capabilities, plus the Light Table mechanism that keeps every outgoing copy honest.

## 2. Taxonomy: Styles vs Options

The core insight of the workshop (Carl's framing): there are two distinct kinds of "what happens to the photo", and they must not be mixed.

- **Styles** answer *"what do strangers look like?"* A style touches **only stranger heads** — the pixels the pipeline was going to obscure anyway. Because a style can never surprise the user about the rest of the photo, styles are safe to **cascade**: a factory default, an app default, a per-Click house style, a per-photo override (see [§6](#6-style-cascade)). Style-scoped settings — such as the Sticker style's glyph choice ([§3.3](#33-sticker)) — cascade with the style. Switching styles changes the texture of the anonymisation, never the decision or the scope.

- **Options** answer *"what should happen to THIS photo?"* An option changes pixels beyond stranger heads — melting a background into bokeh, erasing a person from the scene. Options are **deliberate per-photo moments at the Light Table**: never defaults, never cascaded, never applied by anything other than an explicit user action on the specific photo.

The dividing line is scope of effect. Anything that stays inside the stranger-head mask may participate in the cascade; anything that reaches outside it must be asked for, photo by photo.

## 3. The v1 Styles

All styles run on-device. All are subject to the per-style anonymity floors in [§9](#9-anonymity-gate).

### 3.1 Pixel mosaic

The classic. Three approved variants, all native CoreImage: **square** (`CIPixellate`), **hexagonal** (`CIHexagonalPixellate`), and **crystal / stained-glass** (`CICrystallize`). Self-explanatory to every user, culturally read as "anonymised" rather than "damaged", and the cheapest to render live. *(The factory default a fresh install ships with is **painterly watercolor**, not a mosaic variant — see [§6](#6-style-cascade).)*

### 3.2 Painterly

One style, two approved variants — approved explicitly at the 2026-07-07 workshop review:

- **Watercolor washes:** `CIGaussianBlur` at radius ~10 on a ~210 px face crop, then `CIColorPosterize` at ~8 levels, then `CIBloom` (intensity ~0.5, radius ~8). The result reads as a painted suggestion of a person, not a redaction.
- **Paint dots:** pointillism (`CIPointillize`, radius ~12). A head becomes a cloud of paint dots — discrete dots against the washes' continuous colour, a distinct character within the same style.

Hard rule discovered in the workshop, binding on both variants: **no feature warping**. Warped or displaced facial features (turbulence displacement and its relatives) read as uncanny-scary — a melted face is worse than a smudge. Painterly treatments are applied over a diffuse base only; the underlying blur destroys identity before any painterly treatment is applied.

Rejected variant — **comic print** (`CIComicEffect`): rendered at the review and rejected. Harsh red/black halftone, unfriendly.

### 3.3 Sticker

A friendly face-sticker rendered **over an anonymity blur**. The layering matters: the sticker is decoration; the blur underneath is the privacy layer. If the sticker asset failed to composite, the photo would still be anonymised — the guarantee never rests on artwork.

The style includes **selecting the sticker glyph**: choosing Sticker in the style picker ([§5](#5-the-style-picker-cascading-multi-level-select-toolbar)) opens the Sticker category, appending a row of glyph-variant chips — an initial set of friendly glyphs (smiley, star, heart), with a Click's own mascot artwork as the intended per-Click glyph later. The glyph choice is remembered like any style setting at every cascade level ([§6](#6-style-cascade)): app default, per-Click, per-photo / per-view. A class Click gets its mascot, a school Click its crest-adjacent character. What stays open is the glyph library's contents and brand fit (with Cat), plus the per-Click mascot pipeline ([§12](#12-open-questions)); the selection mechanic itself is decided.

### 3.4 Soft-focus / bokeh — on probation, likely cut

Single variant: disc bokeh.

Live `CIBokehBlur` experiments in the workshop showed that disc bokeh applied to a diffuse face crop is **visually indistinguishable from Gaussian** unless highlights are artificially boosted first (a `CIGammaAdjust` trick to manufacture specular points for the discs to bloom from). A style that cannot differentiate itself from the thing users dislike has no reason to exist. It stays on the list only pending a final keep-or-cut call ([§12](#12-open-questions)); the default assumption is cut.

## 4. The Options

Two options at v1, both invoked per photo at the Light Table. Access point for both — and for Styles — is the floating **Action Toolbar** (the pill): the Styles button drops the **cascading multi-level select toolbar** ([§5](#5-the-style-picker-cascading-multi-level-select-toolbar)), and Depth-of-field and Remove sit alongside it as icon-only toggles, per app convention.

### 4.1 Fake depth-of-field

Recognised people tack sharp; everything else melts into lens bokeh — the photo looks like it was taken at f/1.8 with the subject isolated, rather than obscured at all. Mechanics:

- Recognised people are isolated via Vision **person-instance segmentation** (`VNGeneratePersonInstanceMaskRequest`), proven in-workshop on a real bench photo. The correct instance is picked by the recognised face's point — the instance mask containing the matched face location.
- Everything outside the kept instances gets a lens-look blur.
- **Conditional stranger obscure (founder-approved 2026-07-08, supersedes "styled heads composite regardless of scene blur").** A stranger head is obscured in the photo's style **only if the local bokeh at that head does not already anonymise it**. If the scene blur there is deep enough to meet the [§9](#9-anonymity-gate) per-head floor, the stranger **melts into the bokeh with no style patch** — a crisp mosaic/watercolor patch floating in soft blur looks wrong and defeats the depth-of-field. A stranger **too close to the focal/sharp plane** (or too large for the blur at its size) is **still obscured, but blended into the bokeh** — obscured on the clean frame *before* the scene blur, so the same blur carries over the fill (soft, depth-matched), never a crisp patch. **Fail-closed:** a head melts only on positive confirmation the blur meets the floor *and* the head is off the sharp plane; anything unconfirmed is obscured.
- **Context-aware obscure region — whole-body under a softened render (founder-approved 2026-07-08, amends "face-only obscuring, whole-body looks aggressive").** myClick's default is FACE-FOCUSED obscuring, because a whole-body blur in a sharp photo reads aggressive. But when a person is *already* being softened, the obscured region is the **whole traced body**, not just the head — in a soft scene whole-person reads natural. Three cases carry whole-body: a person under depth-of-field, a fully-melted stranger, and — the gap this closes — **a consent-excluded subject inside a softened destination render**. A subject recognised at capture but not a member of the viewed destination lens is sharp whole-body in the reviewed DoF render; face-only re-blur would leave a visible sharp body, so under DoF they are melted whole-body into the same bokeh as the DoF strangers. The body is traced from the face via person-instance segmentation (the same `VNGeneratePersonInstanceMaskRequest` the DoF option uses); **fail-closed**, the melt always covers at least a conservative expanded torso region, so a segmentation miss only ever grows coverage — never less than the face obscure. The single decision (softened OR melted-stranger ⇒ whole-body; else face-focused) is shared across the obscure / DoF / destination-lens render paths, and the sealed publish bytes carry the same rule so they agree with the on-screen lens. A **normal sharp photo stays face-focused** — unchanged. Normative in PROTOCOL.md [§7.13](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md#713-obscure-region-is-context-dependent).

Multi-person and depth-tier specifics in [§8](#8-multi-person-depth-of-field-specifics). Normative in PROTOCOL.md [§7.12](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md#712-depth-of-field-the-scene-blur-may-satisfy-the-anonymity-floor).

### 4.2 Removal

Erase a person from the scene entirely via ML inpainting (LaMa — already benched on the wave board's row J, `feature/remove_people`). Removal is a **tool, toggled from the Action Toolbar**: toggling Remove enters a removal mode on the Light Table; the user arms an erase brush and paints over the person to remove. A centre-screen confirm runs before the erase. Toggling the tool off (or Done) exits the mode. The reference model is Apple Photos Clean Up — tool mode, then indicate the subject — which users already know.

**Who can be removed (founder-approved 2026-07-09, build 1568):** strangers *and* your own recognised people. Removing a consented person from your own photo leaks nothing and creates no biometric — it is a legitimate edit (e.g. one of your people wandered into a shot). A recognised target gets a **named confirm** ("Remove Lauren from this photo?"); a stranger / undetected person gets the generic "Remove this person?". The earlier hard refuse ("only strangers can be removed") is retired.

**Honest entanglement fallback (unchanged):** when erasing the target would smear a person being *kept* (overlapping bodies, held hands — `RemovalEntanglement`, strict threshold 0.04), the erase declines with a plain-English reason and nothing changes. Fail loud, never a silently bad fill. That guard is about pixel damage to a neighbour, not about whose face it is. Removal remains a per-photo option — never a style, never cascaded.

Rejected: the initially-specified **per-stranger long-press action** — a hidden gesture on an invisible target — replaced by the explicit tool mode.

## 5. The style picker: cascading multi-level select toolbar

**Supersedes the radial style wheel.** Earlier drafts of this doc described the style picker as a **radial style wheel** — a solid donut of wedge segments, drilling by re-center at a constant radius. That wheel was prototyped with Carl on 2026-07-07 and **rejected by the founder — "too round"**. It is retired. The chosen picker is a **cascading multi-level select toolbar**: the floating Action Toolbar pill grows *south* into a stack of option rows as the user drills. Every earlier mention of a "style wheel", "donut", "ring", or "wedge" as the picker now refers to this toolbar. (The wheel is recorded as a rejected iteration in [§11](#11-workshop-record).)

Crucially, this picker is a **generic, reusable component**, not a style-specific control — see [§5.5](#55-architecture-generic-multi-level-select-component). The style picker is merely its first consumer.

### 5.1 Invocation and glyph

The picker is invoked by the **Styles button in the floating Action Toolbar** (the pill), alongside the Depth-of-field and Remove toggles ([§4](#4-the-options)). The Styles icon is a **painter's-palette glyph**, matching the app's iconography. Tapping the palette button drops the picker's first row of options **below the pill**; tapping it again (or committing, [§5.4](#54-selection-and-dismissal)) collapses the picker.

### 5.2 Grows south as one seamless panel

The Action Toolbar pill is **docked near the top** of the surface. Tapping the palette (Styles) button drops the **level-1 options as a row directly below the pill**. Each drill into a category **appends the next level's row below that** — the toolbar **grows south**, gaining height, as **one seamless panel**:

- **No gaps** between the pill and the option rows, or between rows. The pill and every open row read as a single continuous surface that has grown taller, not as separate floating controls.
- Rows stack top-to-bottom in drill order: the pill, then level-1 (categories), then — once a category is opened — level-2 (that category's variants) below it. Collapsing a level removes its row and the panel shrinks back up.

The panel replaces the retired wheel's donut/ring geometry entirely: there is no radius, no wedge, no re-center. Drilling is **appending a row**, not rotating a ring.

### 5.3 Round chips, no text, live previews

Options are **round chips** laid out along each row:

- **Style chips show the live preview swatch** — the style rendered on a sample face by the **same renderer as Settings** ([§6](#6-style-cascade)), so the chip shows what the style actually does rather than naming it.
- **Sticker chips are glyph-only discs** — just the **glyph on a plain backing** (smiley, star, heart — no sample face), because a sticker's identity *is* its glyph, not a face treatment. The anonymity blur still applies under the sticker on the real photo ([§3.3](#33-sticker), [§9](#9-anonymity-gate)); the glyph-only chip is a picker affordance, not a claim that the sticker alone anonymises.
- **No text on chips.** The chip is the swatch or the glyph; identity is carried visually, never by a label.
- The **selected chip and its active drill path** carry the **single blue accent** (per the app's blue-for-actions rule) — the chip in each open row that leads to the current selection is accented, so the drill path reads top-to-bottom; all other chips are **grey monochrome**.

**Level-1 (category) row:** App default, Mosaic, Painterly, Sticker.

**Level-2 (variant) rows**, appended below when a category is opened:

- **Mosaic** to Square / Hex / Crystal.
- **Painterly** to Watercolor / Dots.
- **Sticker** to Smiley / Star / Heart.

This replaces both the retired wheel's drill-by-recenter and the earlier Sticker "glyph strip" ([§3.3](#33-sticker)): the Sticker glyphs are now the Sticker category's level-2 variant chips, revealed by opening Sticker.

### 5.4 Selection and dismissal

- **Single tap a leaf** (a chip with no further variants) — **applies that style to the photo's strangers live and keeps the picker open**. The user auditions freely, tapping leaf after leaf, watching the stranger re-render each time; the panel stays open at its current depth.
- **Double tap a leaf** — **applies and collapses**: the picker collapses and the Styles pill deactivates.
- A **transient label** flashes the selection — **"Variant · Category"** (e.g. "Watercolor · Painterly") — for **~1.5-2 seconds**, then fades. It is a confirmation flash, not persistent chrome, and never a label on the chip itself.
- Tapping the **Styles pill** (to deactivate) and a **scrim tap** both **dismiss without an explicit commit**. The last applied style is **kept** (dismissal is not a cancel; auditioning already applied the style live).

Motion: the picker uses the **settings-style scale-in bloom** as each row appears; rows animate in below the pill and the panel height grows with them.

### 5.5 Architecture: generic multi-level select component

The picker is a **generic, data-driven component** — there are **no style types baked into it**. It renders and drives a **node tree**, where each node carries:

- an **icon or preview** to render on its chip (an arbitrary view — a live style swatch, a glyph disc, or anything else a consumer supplies),
- optional **children** (the next level's nodes; a node with children is a drillable category, a node without is a leaf), and
- a **leaf action** (what applying that leaf does).

The component exposes two callbacks:

- **`onSelect`** — fired on a single tap of a leaf (apply live, keep open).
- **`onCommit`** — fired on a double tap of a leaf (apply and collapse).

The component owns only the interaction and the south-growing panel layout ([§5.2](#52-grows-south-as-one-seamless-panel)), the round-chip rendering of each node's supplied icon/preview ([§5.3](#53-round-chips-no-text-live-previews)), the active-path accent, and the transient selection label. It knows nothing about ObscureStyle.

The **style picker is the first consumer.** It maps the ObscureStyle catalog into the generic node tree — categories (Mosaic, Painterly, Sticker) become parent nodes whose children are their variants; each style/variant node's icon is its live preview swatch (or glyph disc for stickers); each leaf's action applies that ObscureStyle to the photo's strangers. Other floating-toolbar scenarios (future multi-level selections off the Action Toolbar) reuse the same component by supplying their own node tree and callbacks.

## 6. Style cascade

Styles cascade because they only touch strangers ([§2](#2-taxonomy-styles-vs-options)). The layers, most general to most specific:

1. **Factory default: painterly watercolor.** The softest, most photo-native obscuring a fresh install ships with (a base blur destroys identity before the painterly treatment). Only touches strangers. *(Migration-safe: this is the fresh-install / no-existing-preference value only — a user who already picked a style keeps their choice; the persisted app-default token is never overwritten.)*
2. **App default:** configurable in Settings via **visual swatches** — a live-rendered sample row showing each style applied to a sample face, never a blank form or a dropdown of words (per repo conventions).
3. **Per-Click style:** a Click may carry a house style. It applies to (a) that Click's streamed copies and (b) Mode B batch exports under that Click's context. For Mode B, the batch grid previews entirely in the Click's style before export — the preview inherently shows exactly what leaves, WYSIWYG by construction.
4. **Per-photo override:** the Light Table style picker, dropped from the Action Toolbar pill's Styles button ([§5](#5-the-style-picker-cascading-multi-level-select-toolbar)). Re-renders strangers live, pre-develop. Because originals are held (encrypted) until develop, style switching is **lossless up to the leak boundary** — flip styles freely, nothing is baked. After develop it is locked: develop remains the irreversible gate, unchanged.
5. **Per-photo-per-Click tweak:** the finest grain, edited through an active destination lens ([§7](#7-destination-lenses)).

Style-scoped settings ride the same cascade: the Sticker glyph ([§3.3](#33-sticker)) is remembered at every level — an app-default glyph, a per-Click glyph (the Click's mascot is the intended case), and a per-photo / per-view choice among the picker's Sticker-category variant chips ([§5.3](#53-round-chips-no-text-live-previews)).

Resolution is **per (photo, destination)**:

- An outgoing copy to a Click renders with: that Click's style, then any per-photo-per-Click tweak on top.
- The user's **local developed copy** renders with: the app default, then any per-photo override on top.

## 7. Destination lenses

The genuinely new Light Table capability.

### 7.1 The problem

Per-destination rendering already exists in two forms: per-Click styles (this doc) and the existing per-Click **consent re-blur** (Layer 2 — a child opted into Click X but not Click Y is re-obscured in Y's copy; a hard invariant). Both previously happened **invisibly, after review**. That breaks the Light Table's covenant: *you saw exactly what leaves*. The user reviewed one render and the app shipped several different ones.

There is also a plain UI problem: destination chips today are arm-only controls. Two separate things must be legible on a chip — *where you are looking* (which render the table shows) and *what is armed* (which destinations will receive) — and conflating them into one visual state cannot work.

### 7.2 The design

The photo on the table opens as **your copy** (local render, [§6](#6-style-cascade)). Each destination chip becomes a **lens** onto that destination's exact outgoing render — armed or not.

Interaction mechanic — **decided: two-zone toggle chips** (revised at the 2026-07-07 prototype review, same workshop — see [§7.4](#74-rejected-alternatives) for the press-to-peek mechanic this replaces):

- Each destination chip is a **split control** with two tap zones. A compact **"live" zone** at the chip's right end toggles the destination **armed** for publish. Tapping the **chip body** anywhere else toggles that Click as the **active view** — the table flips to that Click's exact outgoing render (its house style, its consent set).
- **Radio behaviour:** at most one active view at a time. Activating another chip switches the view; tapping the active chip's body again returns the table to your copy.
- **Viewing is independent of arming.** Peek at a destination without arming it; arm a destination without looking through it.
- The style picker (dropped from the Action Toolbar pill's Styles button, [§5](#5-the-style-picker-cascading-multi-level-select-toolbar)) edits whatever view is active — your copy's per-photo override when no lens is on, that destination's per-photo-per-Click tweak when its lens is.
- **No hold or drag gestures anywhere in the lens mechanic.** There is no pin state and no "Viewing as — Done" ceremony; switching views is a plain tap, and returning to your copy is another.

#### 7.2.1 Visual design — the two-section chip (chip-polish, founder-approved 2026-07-08)

The split control's visual form (approved mockup: `chip-two-section-2`):

- **One rounded rect per Click, split by a hairline** into two sections. The **lens section** (left, 2/3 of the chip) carries the Click name, the recognised-count, and a small **eye glyph** while this lens is active (the eye's space is always reserved, so activation never re-wraps the chip row). The **LIVE section** (right, 1/3, **full chip height** — not an inner pill) is the arm toggle.
- **All state lives in the section backgrounds.** The chip perimeter is a static hairline that never changes with state — no rings, no borders-as-state. Armed LIVE = **red fill**; **active lens = LIQUID GLASS** (build 1526) — the SAME glass object as the photo, so the trigger and the photo effect feel like one. Because the chip sits on the flat dark STREAMS panel with nothing to refract, it reads by its **highlights**, not refraction: the same slow animated specular sheen as the photo plate, a bright glassy top-edge lip, and a subtle cool tint (real iOS 26 `glassEffect` underneath; a brightened translucent material below 26), plus the white text and eye glyph. Inert sections = neutral dark. *(An earlier flat-glass chip was rejected on device because, with no refractive content on the dark panel, it read as plain white-on-black — the moving specular sheen + tint is what now carries the glass read.)*
- **The lens state renders ON THE PHOTO, not on the chip** — as **LIQUID GLASS** (founder pivot, device review of build 1526). The earlier gentle treatment (a `CIBumpDistortion` centre-magnify + `CIVignette` + a white glass-rim border) read **too subtle**, and the border read as generic UI. While a destination lens is active the **displayed lens preview** is instead made to look like it sits under rippling liquid glass, via three cues:
  - **Rippling refraction** — a soft caustic-ish displacement map (a `CIRandomGenerator` noise field Gaussian-blurred to broad, liquid blobs) drives `CIDisplacementDistortion`, so the photo visibly ripples/refracts. Amplitude is **moderate** — a peek, not destruction; faces stay readable.
  - **Brightness + saturation lift** — a subtle `CIColorControls` pass (brightness +, saturation up), the "lit from within" glass glow.
  - **Animated specular sheen** — a slow diagonal bright streak sweeps across the plate on a ~3.4s loop (`TimelineView`-driven, `.plusLighter`), the signature "the glass is alive" cue. On **iOS 26** the same moving streak additionally carries the real SwiftUI `glassEffect`, masked to the streak so the refraction stays confined to the highlight (the photo has real content there to refract); below iOS 26 the bright streak stands alone.
  - **No border/rim** — the old white specular frame is **removed** entirely.
  Together with the corner label the treatment makes the temporary peek unmistakable. **Preview-only, by construction:** the treatment is applied at presentation time to the on-screen render; the sealed/published bytes come from the pocket's reviewed copy via the seal path and are **never treated**. The base view ("As Taken") carries no treatment and no sheen.
- *(History 2026-07-08: (a) the active lens section was first flat iOS 26 Liquid Glass on the chip — dropped after device review because, on the flat dark panel with no refractive content, it read as plain white-on-black. The fix was NOT to abandon chip glass but to make it read by its **highlights** (animated sheen + tint + edge) — see the active-lens bullet above — landing alongside the photo effect so the two match. (b) The first on-photo treatment — `CIBumpDistortion` + `CIVignette` + a white glass-rim — was itself dropped as too subtle in favour of the liquid-glass treatment above.)*
- **Red = live** — a deliberate colour exception, standing alongside *blue = action* as the only sanctioned functional colours. **No blue anywhere on the chip.** The old green/red coverage-count colouring retires with the old chip; the count is neutral ink.
- **Corner lens label on the photo** (bottom-right, white on a subtle scrim, always present while the publish surface is mounted): default **"Lens: As Taken"** with a subtle solid underline under "As Taken"; while a lens is active, **"Lens: \<Click name\>"** — plain, no underline. Tapping "As Taken" opens a small **anchored popover listing the photo's contributing Clicks** by name (the recognition context at capture — ADR-0014's provenance set; a Mode B photo lists its single import Click; a photo with no recorded context says so plainly: *"No Click context recorded for this photo."*). Tap-away dismisses; the active-lens label opens nothing. The old top **"Viewing …" caption in the Streams header is removed** — the corner label is the single naming surface.
- **Haptic pairing:** arming (LIVE section) fires a firmer impact (`.medium`); a lens flip fires a lighter one (`.light`). Arming is a commitment, a lens is an inspection — the hand feels the difference.

### 7.3 Trust bonus

Called out explicitly because it is the quiet win: the lens makes the **consent layer visible for the first time**. A parent can tap the class-Click chip and *see* that a non-member child is obscured in that Click's copy before sending. Until now the consent re-blur was a promise in the spec; the lens turns it into something you watch happen.

Corollary rule: consent re-blur for a destination renders **in that copy's style**. A mosaic photo gains mosaic'd faces — never a foreign Gaussian smudge appearing only in the outgoing copy. One copy, one coherent texture.

### 7.4 Rejected alternatives

- **A — press-to-peek:** hold a chip to peek at its render, hold-then-drag-up to pin it for editing behind a "Viewing as \<Click\> — Done" bar. This was the initially decided mechanic; it failed interactive prototype review — hold gestures rejected by founder. Rejected.
- **B — lens strip:** a persistent row of per-destination thumbnails. Explicit and always-visible, but permanent chrome on a surface whose whole character is an uncluttered table; rejected.
- **C — flip-the-photo swipe:** swipe the photo sideways to page through destination renders. Beautiful, but the Light Table's sideways gesture already pages the day, the conflict is unresolvable, and the affordance is undiscoverable; rejected.

### 7.5 Risk to verify

With no hold or drag gestures in the mechanic, gesture starvation is off the table. The remaining risk is **small tap targets**: the live zone is a compact region at the chip's right end, and both zones of the split control need comfortable hit areas in **both orientations**. **Device verification is required before the two-zone chip is final.** If the zones prove hard to hit reliably on the real gesture stack, the chip layout gets rethought; the lens concept (per-destination WYSIWYG at the Light Table) stands regardless.

## 8. Multi-person depth-of-field specifics

- **Union of instances:** the union of all recognised instances' masks stays sharp. Per-pixel, so interleaved stranger/subject bodies (a stranger's arm across your child's shoulder) resolve correctly.
- **All-sharp or all-melted, never half (device-reported fix, 2026-07-08).** A partially-occluded recognised person (a seatbelt or hand across the torso at distance) whose instance mask comes back incomplete would render *half-in-focus* — torso sharp, the rest melted. The kept mask is therefore **completed** before compositing: a morphological close fills interior holes and a modest dilation bridges small edge gaps, so the whole recognised person is sharp. Conversely, a stranger is **never** admitted to the sharp mask: where segmentation is ragged or over-grown, stranger head regions are knocked back to the blurred layer, so no sharp patch of a stranger's face can leak through a mask error. This is a **privacy** guarantee, not a cosmetic one — everyone not confidently a kept subject melts.
- **The four-instance cap:** Apple's instance API returns at most the 4 most prominent people. Mitigation: re-run segmentation on crops centred around each recognised face and stitch the resulting masks, so a recognised person outside the top four is still recovered.
- **Physics honesty:** two subjects at very different depths both tack sharp is optically impossible — a real lens cannot do it, and a fake one that does looks fake. Either accept the impossibility (both sharp, mild uncanny), or scale sharpness by distance from the primary subject. Open tuning question ([§12](#12-open-questions)).
- **Quality tiers:** Mode A can use true capture-time depth (`AVDepthData`) as a higher-quality tier — real per-pixel depth drives the bokeh falloff. Segmentation-derived depth is the Mode B tier and the fallback for Mode A captures without depth data.

## 9. Anonymity gate

Fail-closed, per style. Every style must destroy identity; a style that merely decorates is not a style, it is a leak. The gate parameters are **per-style floors** that the renderer cannot be configured below:

- **Mosaic (all three variants):** a fixed block **count** per face — approximately 9 x 14 blocks regardless of face size in pixels. Block count, not block size: a large face at a fixed block size yields fine-grained pixelation, which is ML-reversible and must be impossible. The face is always reduced to the same coarse grid, whether the blocks are square, hexagonal, or crystal.
- **Painterly (both variants):** minimum smoothing radius / dot radius **relative to face size**. The gate rejects a too-gentle brush; a lightly-posterised recognisable face never leaves the renderer.
- **Sticker:** the underlying blur is the guarantee ([§3.3](#33-sticker)); the floor applies to that blur, and the glyph is free decoration above it.
- **Depth-of-field (conditional, per PROTOCOL.md §7.12):** a stranger head is obscured **unless the local bokeh at that head already meets the per-head floor** — a deep-enough scene blur *is* the anonymisation, and the head melts with no style patch. A head too close to the sharp plane is still obscured, blended into the blur (obscure before the scene blur so it carries over), never a crisp patch. Fail-closed: a head melts only on positive confirmation; anything unconfirmed is obscured, and a stranger is never admitted to the sharp mask.

Unchanged and restated: **no persistent biometric for unconsented faces.** Style rendering consumes the same in-memory-only, zeroed-after-decision embeddings as before; nothing here creates or retains a biometric.

## 10. Spec ripples

Per the repo rule — *the triggering feature ships its own brand and protocol updates* — these are **in scope for the implementing feature** and land with it. Work items, not deferrals:

1. **Provenance stamp (ADR-0014, EXIF + XMP):** the obscuring-mode field gains the style/option vocabulary — style names (including "legacy" for pre-change Gaussian photos), applied options, and coverage of per-destination copies (each outgoing copy's stamp records the style it was actually rendered in).
2. **PROTOCOL.md (myclick-protocol repo):** the per-style anonymity-gate floors from [§9](#9-anonymity-gate) become normative protocol text (§7.10). The conditional depth-of-field rule ([§4.1](#41-fake-depth-of-field)/[§8](#8-multi-person-depth-of-field-specifics)) lands as **§7.12** — the scene blur may satisfy the per-head floor (deep-bokeh strangers melt, close ones blend, fail-closed), amending §7.10's original "regardless of scene blur".
3. **Head-cutout doc supersession:** the [2026-05-29 head-cutout spec](2026-05-29-head-cutout-obscuring-design.md) declared the obscure *fill* style out of scope; that note is superseded by this doc. A one-line pointer is added to that doc in the same commit as this one.
4. **Brand / "what we store":** unaffected. No new data classes; all rendering is on-device; the public storage claims do not change.

## 11. Workshop record

Decisions in this doc were made on a live visual board on 2026-07-07: real bench photos (bench cases 2 and 5, plus IMG_2409), real Vision instance segmentation, and real CoreImage filter renders — CSS-approximated only where noted during the session. Tried and dropped along the way:

- **Comic print** (`CIComicEffect`): rendered and rejected as a painterly variant — harsh red/black halftone, unfriendly ([§3.2](#32-painterly)).
- **Scary-painterly** (turbulence displacement): tried and rejected outright; this is where the **no-warping hard rule** ([§3.2](#32-painterly)) was set.
- **Removal as a per-stranger long-press** ([§4.2](#42-removal)): rejected at the continued review — a hidden gesture on an invisible target — replaced by the pill-toggled tool mode.
- **Flat style rack** (linear strip growing from the pill): the initially specified style picker; replaced across eight prototype iterations by the radial style wheel, which was itself then rejected (below).
- **Radial style wheel** (a solid donut of wedge segments, drilling by re-center at a constant radius): prototyped as the successor to the flat rack, then **rejected by the founder — "too round"**. Replaced by the **cascading multi-level select toolbar** ([§5](#5-the-style-picker-cascading-multi-level-select-toolbar)) — the panel that grows south from the Action Toolbar pill — which is now the decided picker.

No photos are embedded here; the renders lived on the workshop board.

## 12. Open questions

- **Soft-focus keep-or-cut:** final call on [§3.4](#34-soft-focus--bokeh--on-probation-likely-cut); default assumption is cut.
- **How variants surface in the UI:** flat swatches where every style+variant pair is one "look", vs nested style-then-variant picking. Not decided at the workshop.
- **Sticker glyphs:** glyph library contents + brand fit (with Cat); the per-Click mascot pipeline. The glyph-selection mechanic itself is decided ([§3.3](#33-sticker)).
- **Chip tap-target device verification:** both zones of the two-zone chip must be comfortably hittable in both orientations ([§7.5](#75-risk-to-verify)).
- **DoF depth-tier tuning:** accept both-sharp physics violation vs scale sharpness by distance from primary subject ([§8](#8-multi-person-depth-of-field-specifics)).
- **Style display names and copy:** founder-voice names for the picker (what does the user call "watercolor"?).
- **Per-Click style member visibility:** does a member see the Click's house style anywhere outside admin settings (e.g. on the Click's detail screen), or is it admin-only until a photo arrives rendered in it?
