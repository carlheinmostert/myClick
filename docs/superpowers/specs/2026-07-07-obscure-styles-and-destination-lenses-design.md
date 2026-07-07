# Obscure Styles and Destination Lenses — Design

## Table of contents

- [1. Why](#1-why)
- [2. Taxonomy: Styles vs Options](#2-taxonomy-styles-vs-options)
- [3. The v1 Styles](#3-the-v1-styles)
- [4. The Options](#4-the-options)
- [5. The style picker: radial style wheel](#5-the-style-picker-radial-style-wheel)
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

The classic. Three approved variants, all native CoreImage: **square** (`CIPixellate`), **hexagonal** (`CIHexagonalPixellate`), and **crystal / stained-glass** (`CICrystallize`). Self-explanatory to every user, culturally read as "anonymised" rather than "damaged", and the cheapest to render live. The **square variant is the factory default** (see [§6](#6-style-cascade)).

### 3.2 Painterly

One style, two approved variants — approved explicitly at the 2026-07-07 workshop review:

- **Watercolor washes:** `CIGaussianBlur` at radius ~10 on a ~210 px face crop, then `CIColorPosterize` at ~8 levels, then `CIBloom` (intensity ~0.5, radius ~8). The result reads as a painted suggestion of a person, not a redaction.
- **Paint dots:** pointillism (`CIPointillize`, radius ~12). A head becomes a cloud of paint dots — discrete dots against the washes' continuous colour, a distinct character within the same style.

Hard rule discovered in the workshop, binding on both variants: **no feature warping**. Warped or displaced facial features (turbulence displacement and its relatives) read as uncanny-scary — a melted face is worse than a smudge. Painterly treatments are applied over a diffuse base only; the underlying blur destroys identity before any painterly treatment is applied.

Rejected variant — **comic print** (`CIComicEffect`): rendered at the review and rejected. Harsh red/black halftone, unfriendly.

### 3.3 Sticker

A friendly face-sticker rendered **over an anonymity blur**. The layering matters: the sticker is decoration; the blur underneath is the privacy layer. If the sticker asset failed to composite, the photo would still be anonymised — the guarantee never rests on artwork.

The style includes **selecting the sticker glyph**: choosing Sticker on the style wheel ([§5](#5-the-style-picker-radial-style-wheel)) drills into the Sticker category, and the ring re-divides into the glyph variants — an initial set of friendly glyphs (smiley, star, heart), with a Click's own mascot artwork as the intended per-Click glyph later. The glyph choice is remembered like any style setting at every cascade level ([§6](#6-style-cascade)): app default, per-Click, per-photo / per-view. A class Click gets its mascot, a school Click its crest-adjacent character. What stays open is the glyph library's contents and brand fit (with Cat), plus the per-Click mascot pipeline ([§12](#12-open-questions)); the selection mechanic itself is decided.

### 3.4 Soft-focus / bokeh — on probation, likely cut

Single variant: disc bokeh.

Live `CIBokehBlur` experiments in the workshop showed that disc bokeh applied to a diffuse face crop is **visually indistinguishable from Gaussian** unless highlights are artificially boosted first (a `CIGammaAdjust` trick to manufacture specular points for the discs to bloom from). A style that cannot differentiate itself from the thing users dislike has no reason to exist. It stays on the list only pending a final keep-or-cut call ([§12](#12-open-questions)); the default assumption is cut.

## 4. The Options

Two options at v1, both invoked per photo at the Light Table. Access point for both — and for Styles — is the floating **Action Toolbar** (the pill): the Styles toggle blooms the **radial style wheel** ([§5](#5-the-style-picker-radial-style-wheel)), and Depth-of-field and Remove sit alongside it as icon-only toggles, per app convention.

### 4.1 Fake depth-of-field

Recognised people tack sharp; everything else melts into lens bokeh — the photo looks like it was taken at f/1.8 with the subject isolated, rather than obscured at all. Mechanics:

- Recognised people are isolated via Vision **person-instance segmentation** (`VNGeneratePersonInstanceMaskRequest`), proven in-workshop on a real bench photo. The correct instance is picked by the recognised face's point — the instance mask containing the matched face location.
- Everything outside the kept instances gets a lens-look blur.
- Stranger heads additionally get **anonymity-grade blur** blended into the lens look, so the result meets the [§9](#9-anonymity-gate) floor regardless of how gentle the scene bokeh is.

Multi-person and depth-tier specifics in [§8](#8-multi-person-depth-of-field-specifics).

### 4.2 Removal

Erase a stranger from the scene entirely via ML inpainting (LaMa — already benched on the wave board's row J, `feature/remove_people`). Removal is a **tool, toggled from the Action Toolbar**: toggling Remove enters a removal mode on the Light Table — removable strangers get a visible highlight treatment, and tapping a highlighted person removes them. Toggling the tool off (or Done) exits the mode. The reference model is Apple Photos Clean Up — tool mode, then tap the subject — which users already know. Honest fallback: when the person is too entangled with a kept subject for a plausible fill (overlapping bodies, held hands), the tap declines with a plain-English reason and the stranger stays obscured in the current style. Fail loud, never a silently bad fill. Removal remains a per-photo option — never a style, never cascaded.

Rejected: the initially-specified **per-stranger long-press action** — a hidden gesture on an invisible target — replaced by the explicit tool mode.

## 5. The style picker: radial style wheel

**Supersedes the flat rack.** Earlier drafts of this doc described the style picker as a **flat rack that "grows from the pill"** — a linear strip of style swatches unfurling from the Action Toolbar. That description is **retired**. In a live prototype workshop with Carl on 2026-07-07 (eight prototype iterations, blessed), the flat rack was replaced by a **radial style wheel**. Every mention of a "style rack" elsewhere in this doc now refers to this wheel.

### 5.1 Invocation and glyph

The wheel is invoked by the **Styles toggle in the floating Action Toolbar** (the pill), alongside the Depth-of-field and Remove toggles ([§4](#4-the-options)). The Styles icon is a **painter's-palette glyph**, matching the app's iconography. Toggling Styles on blooms the wheel; toggling it off dismisses (see [§5.4](#54-selection-and-dismissal)).

### 5.2 The donut

The wheel is a **solid donut overlaid on the photo**, positioned **off to the side** so the stranger being obscured stays visible while the user auditions styles. It is one filled shape, not a scatter of controls:

- A filled **center core disc**.
- **One concentric ring** around the core, divided into **touching wedge segments** (annular sectors). The wedges abut edge-to-edge — **no gaps, no floating circles, no separated chips**. The ring is a continuous band cut into slices.

Each **wedge is filled with a live preview** of that style — the style rendered on a sample face, consistent with the Settings swatches ([§6](#6-style-cascade)), so the wedge shows what the style actually does rather than naming it. **Exception — sticker wedges are glyph-only:** a sticker wedge shows just the **glyph on a plain backing** (smiley, star, heart — no sample face), because a sticker's identity *is* its glyph, not a face treatment. The anonymity blur still applies under the sticker on the real photo ([§3.3](#33-sticker), [§9](#9-anonymity-gate)); the glyph-only wedge is a picker affordance, not a claim that the sticker alone anonymises.

**Root layout:**

- **Root ring wedges:** App default, Mosaic, Painterly, Sticker.
- **Root core:** the palette icon.

### 5.3 Always two levels — drill by re-center

Screen space forbids a third ring, so the wheel is **always exactly two levels deep** and navigates by **drill-by-recenter at a constant radius** — the ring never grows a second band. Mechanic:

- Tapping a **wedge that has variants** animates that wedge **into the core**; the ring **re-divides into that category's variants** at the same radius. The core then shows **that category's preview**.
  - **Mosaic** to Square / Hex / Crystal.
  - **Painterly** to Watercolor / Dots.
  - **Sticker** to Smiley / Star / Heart.
- Tapping the **core** goes **back one level**. At the root level the core is **inert** (the palette icon; nothing to go back to).

This replaces the retired flat rack's linear scroll and the earlier Sticker "glyph strip" ([§3.3](#33-sticker)): the Sticker glyphs are now the Sticker category's variant wedges, reached by drilling into Sticker.

### 5.4 Selection and dismissal

- **Single tap a leaf** (a wedge with no further variants) — **applies that style to the photo's strangers live and keeps the wheel open**. The user auditions freely, tapping leaf after leaf, watching the off-to-the-side stranger re-render each time.
- **Double tap a leaf** — **commits**: closes the wheel and untoggles the Styles pill.
- **The Styles pill** (toggled off) and a **scrim tap** — **dismiss without an explicit commit**. The last applied style is **kept** (dismissal is not a cancel; auditioning already applied the style live).

Chrome and motion:

- The **selected leaf** carries the **single blue accent** (per the app's blue-for-actions rule); all other wheel chrome is **grey monochrome**.
- The wheel uses the **settings-style scale-in bloom** animation on appear.

## 6. Style cascade

Styles cascade because they only touch strangers ([§2](#2-taxonomy-styles-vs-options)). The layers, most general to most specific:

1. **Factory default: pixel mosaic, square variant.** Only touches strangers, self-explanatory, cheapest live render.
2. **App default:** configurable in Settings via **visual swatches** — a live-rendered sample row showing each style applied to a sample face, never a blank form or a dropdown of words (per repo conventions).
3. **Per-Click style:** a Click may carry a house style. It applies to (a) that Click's streamed copies and (b) Mode B batch exports under that Click's context. For Mode B, the batch grid previews entirely in the Click's style before export — the preview inherently shows exactly what leaves, WYSIWYG by construction.
4. **Per-photo override:** the Light Table style wheel, bloomed from the Action Toolbar pill's Styles toggle ([§5](#5-the-style-picker-radial-style-wheel)). Re-renders strangers live, pre-develop. Because originals are held (encrypted) until develop, style switching is **lossless up to the leak boundary** — flip styles freely, nothing is baked. After develop it is locked: develop remains the irreversible gate, unchanged.
5. **Per-photo-per-Click tweak:** the finest grain, edited through a pinned destination lens ([§7](#7-destination-lenses)).

Style-scoped settings ride the same cascade: the Sticker glyph ([§3.3](#33-sticker)) is remembered at every level — an app-default glyph, a per-Click glyph (the Click's mascot is the intended case), and a per-photo / per-view choice among the wheel's Sticker-category variant wedges ([§5.3](#53-always-two-levels--drill-by-re-center)).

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
- The active-view chip is **unmistakably marked**, and a table caption names the current view. The style wheel (bloomed from the Action Toolbar pill's Styles toggle, [§5](#5-the-style-picker-radial-style-wheel)) edits whatever view is active — your copy's per-photo override when no lens is on, that destination's per-photo-per-Click tweak when its lens is.
- **No hold or drag gestures anywhere in the lens mechanic.** There is no pin state and no "Viewing as — Done" ceremony; switching views is a plain tap, and returning to your copy is another.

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
- **The four-instance cap:** Apple's instance API returns at most the 4 most prominent people. Mitigation: re-run segmentation on crops centred around each recognised face and stitch the resulting masks, so a recognised person outside the top four is still recovered.
- **Physics honesty:** two subjects at very different depths both tack sharp is optically impossible — a real lens cannot do it, and a fake one that does looks fake. Either accept the impossibility (both sharp, mild uncanny), or scale sharpness by distance from the primary subject. Open tuning question ([§12](#12-open-questions)).
- **Quality tiers:** Mode A can use true capture-time depth (`AVDepthData`) as a higher-quality tier — real per-pixel depth drives the bokeh falloff. Segmentation-derived depth is the Mode B tier and the fallback for Mode A captures without depth data.

## 9. Anonymity gate

Fail-closed, per style. Every style must destroy identity; a style that merely decorates is not a style, it is a leak. The gate parameters are **per-style floors** that the renderer cannot be configured below:

- **Mosaic (all three variants):** a fixed block **count** per face — approximately 9 x 14 blocks regardless of face size in pixels. Block count, not block size: a large face at a fixed block size yields fine-grained pixelation, which is ML-reversible and must be impossible. The face is always reduced to the same coarse grid, whether the blocks are square, hexagonal, or crystal.
- **Painterly (both variants):** minimum smoothing radius / dot radius **relative to face size**. The gate rejects a too-gentle brush; a lightly-posterised recognisable face never leaves the renderer.
- **Sticker:** the underlying blur is the guarantee ([§3.3](#33-sticker)); the floor applies to that blur, and the glyph is free decoration above it.
- **Depth-of-field:** stranger heads get anonymity-grade blur regardless of the scene's bokeh radius. A subtle f/2.8 look on the background never dilutes the anonymisation of a stranger's face.

Unchanged and restated: **no persistent biometric for unconsented faces.** Style rendering consumes the same in-memory-only, zeroed-after-decision embeddings as before; nothing here creates or retains a biometric.

## 10. Spec ripples

Per the repo rule — *the triggering feature ships its own brand and protocol updates* — these are **in scope for the implementing feature** and land with it. Work items, not deferrals:

1. **Provenance stamp (ADR-0014, EXIF + XMP):** the obscuring-mode field gains the style/option vocabulary — style names (including "legacy" for pre-change Gaussian photos), applied options, and coverage of per-destination copies (each outgoing copy's stamp records the style it was actually rendered in).
2. **PROTOCOL.md (myclick-protocol repo):** the per-style anonymity-gate floors from [§9](#9-anonymity-gate) become normative protocol text.
3. **Head-cutout doc supersession:** the [2026-05-29 head-cutout spec](2026-05-29-head-cutout-obscuring-design.md) declared the obscure *fill* style out of scope; that note is superseded by this doc. A one-line pointer is added to that doc in the same commit as this one.
4. **Brand / "what we store":** unaffected. No new data classes; all rendering is on-device; the public storage claims do not change.

## 11. Workshop record

Decisions in this doc were made on a live visual board on 2026-07-07: real bench photos (bench cases 2 and 5, plus IMG_2409), real Vision instance segmentation, and real CoreImage filter renders — CSS-approximated only where noted during the session. Tried and dropped along the way:

- **Comic print** (`CIComicEffect`): rendered and rejected as a painterly variant — harsh red/black halftone, unfriendly ([§3.2](#32-painterly)).
- **Scary-painterly** (turbulence displacement): tried and rejected outright; this is where the **no-warping hard rule** ([§3.2](#32-painterly)) was set.
- **Removal as a per-stranger long-press** ([§4.2](#42-removal)): rejected at the continued review — a hidden gesture on an invisible target — replaced by the pill-toggled tool mode.
- **Flat style rack** (linear strip growing from the pill): the initially specified style picker; replaced across eight blessed prototype iterations by the **radial style wheel** ([§5](#5-the-style-picker-radial-style-wheel)).

No photos are embedded here; the renders lived on the workshop board.

## 12. Open questions

- **Soft-focus keep-or-cut:** final call on [§3.4](#34-soft-focus--bokeh--on-probation-likely-cut); default assumption is cut.
- **How variants surface in the UI:** flat swatches where every style+variant pair is one "look", vs nested style-then-variant picking. Not decided at the workshop.
- **Sticker glyphs:** glyph library contents + brand fit (with Cat); the per-Click mascot pipeline. The glyph-selection mechanic itself is decided ([§3.3](#33-sticker)).
- **Chip tap-target device verification:** both zones of the two-zone chip must be comfortably hittable in both orientations ([§7.5](#75-risk-to-verify)).
- **DoF depth-tier tuning:** accept both-sharp physics violation vs scale sharpness by distance from primary subject ([§8](#8-multi-person-depth-of-field-specifics)).
- **Style display names and copy:** founder-voice names for the picker (what does the user call "watercolor"?).
- **Per-Click style member visibility:** does a member see the Click's house style anywhere outside admin settings (e.g. on the Click's detail screen), or is it admin-only until a photo arrives rendered in it?
