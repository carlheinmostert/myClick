# Video and Live Photo — capture and Light Table UI

*Design note · 2026-07-08 · Founder-approved. The product/UI decisions that ride with [ADR-0034](../../adr/0034-video-and-live-photo-async-pocket-render.md) (video and Live Photo via async pocket-render). The crypto and data-flow decisions live in the ADR and in `PROTOCOL.md` §8; this note is the interface side — how capture mode is chosen, how the FloatingToolPill grows, how a Live Photo's key photo is set, and how a consent change surfaces as an attention badge that gates develop.*

*Terminology, per the founder ruling: **render** = the on-device background obscuring step (produces the safe obscured version); **develop** = committing a safe image into Apple Photos (the iCloud-leak boundary); **publish** = sharing to a Click's Stream (E2EE, not a leak). This note's Light-Table gate is a **develop** gate — the commit into Apple Photos.*

## Table of Contents

1. [What this covers](#1-what-this-covers)
2. [Capture mode — the Photo / Video / Live selector](#2-capture-mode--the-photo--video--live-selector)
3. [The FloatingToolPill is a self-expanding multi-row capsule](#3-the-floatingtoolpill-is-a-self-expanding-multi-row-capsule)
4. [Setting a Live Photo's key photo in the loupe](#4-setting-a-live-photos-key-photo-in-the-loupe)
5. [The attention badge — consent changes that gate develop](#5-the-attention-badge--consent-changes-that-gate-develop)
6. [Open questions](#6-open-questions)

---

## 1. What this covers

Adding video and Live Photo capture ([ADR-0034](../../adr/0034-video-and-live-photo-async-pocket-render.md)) touches four interface surfaces. This note settles each:

- how the photographer picks Photo vs Video vs Live at the camera;
- how the FloatingToolPill grows to hold that choice (and everything else it holds);
- where and how a Live Photo's key photo gets set;
- how a consent change that lands after capture reaches the photographer's eye and blocks an unsafe develop.

None of this is crypto. The privacy contract is in the ADR. This is the feel.

## 2. Capture mode — the Photo / Video / Live selector

Capture mode is a **three-way Photo / Video / Live selector living in the FloatingToolPill**, always visible. The photographer should never have to hunt for whether they are about to take a still, a clip, or a Live Photo — the current mode is on screen at all times.

**Two redundant signals, always both present:**

1. **The pill's mode indicator** — the pill shows which of the three modes is active.
2. **The shutter changes its look per mode** — the shutter button itself is drawn differently for Photo, Video, and Live, so the mode reads from the primary control you are about to press, not only from the selector.

The two signals are deliberately redundant: mode is a load-bearing fact (a wrong-mode press wastes the moment), so we signal it twice, in two places the eye is already resting.

**The selector's mode-option icons are miniatures of the shutter in that mode.** The Photo option is a tiny Photo-shutter; the Video option is a tiny Video-shutter; the Live option is a tiny Live-shutter. The icon *is* the button, at two sizes — pick the small one and the big one at the bottom becomes it. This makes the selector self-explaining (you can see what the shutter will become) and ties the two redundant signals together into one visual family, so they never drift apart into two unrelated glyph sets.

## 3. The FloatingToolPill is a self-expanding multi-row capsule

The FloatingToolPill is **one capsule that grows rows in place**. Tapping a control does not open a separate slab or a floating panel beside the pill — the capsule itself **grows a new row**, staying one continuous rounded outline with an **internal seam** between rows. It reads as a single object that got taller, not as a stack of two objects.

This is the single grammar for every expanding control on the pill:

- **Mode** (Photo / Video / Live) — tap opens a row of the three shutter-miniatures.
- **Styles** — the current Styles slab (`StyleRackView`) **migrates into this grammar**: instead of its own separate slab, Styles becomes a self-expanding row of the same capsule.
- **Key photo** (Live Photo only, in the loupe — see [§4](#4-setting-a-live-photos-key-photo-in-the-loupe)) — the scrub row grows from the pill.
- **Zoom** — the zoom control expands as a row in the same capsule.

All four share the one grammar: **tap a control → the capsule grows a row in place, one continuous outline with an internal seam, never a detached slab.** Consolidating Styles (and mode, key-photo, zoom) into this one behaviour means the pill has a single, learnable expansion language rather than four different ways of revealing more controls.

Migrating `StyleRackView` into the self-expanding capsule is part of this feature's scope, not a later refactor — the mode selector and the Styles rack must share the grammar from the first build, or the pill teaches two conflicting expansion behaviours.

## 4. Setting a Live Photo's key photo in the loupe

A Live Photo has a **key photo** — the single still frame Apple Photos shows when the Live Photo is at rest. The photographer sets it **in the loupe** (the `LightTableInspectEditor`), not at capture time:

- **The Key-photo control is contextual** — it appears **only for Live Photo items**. A still or a plain video has no key photo, so the control is absent for them. It shows up on a Live Photo item and nowhere else.
- **Selection scrubs the obscured clip.** The Key-photo control expands a scrub row **via the pill's expanding-row grammar** ([§3](#3-the-floatingtoolpill-is-a-self-expanding-multi-row-capsule)); dragging scrubs through the clip to pick the frame. Crucially it scrubs the **obscured** clip — the photographer is choosing a key frame from the safe, rendered version, never from the untouched original. (The original is only ever in the encrypted pocket; the loupe shows the render output.)

So: key-photo selection is a loupe-only, Live-Photo-only affordance, and it reuses the same capsule-row mechanism the rest of the pill uses.

## 5. The attention badge — consent changes that gate develop

An item can change safety *after* it was captured — most importantly, someone's consent can change while the clip sits on the Light Table waiting to be developed. That change has to reach the photographer's eye, and it has to **block** an unsafe develop, not merely inform it.

**The badge.** A per-item **attention badge** sits on the Light Table picture. It carries **consent changes** first (and is built to carry other "needs-your-eye" signals later — it is the general attention channel, not a consent-only widget).

**Roll-up.** One item's badge **rolls up as a single count** to two places:

- the **Light Table entry** (the surface-level "you have things to look at" count);
- the **app icon** (the springboard badge — the count reaches the photographer even with the app closed).

The count is the number of items needing attention, surfaced consistently at every level so the same fact is not represented three different ways.

**Clearing requires reading.** The badge is not cleared by a glance or by opening the item. It requires **tap → read → OK**: the photographer taps the badge, reads what changed, and explicitly acknowledges. Only that acknowledgement clears it. This is deliberate friction — a consent change is exactly the moment we do not want a reflexive dismiss.

**Acknowledgement gates develop.** The acknowledgement is **load-bearing**: an item carrying an unacknowledged consent change **cannot be developed** until its badge is acknowledged. This is the UI face of the ADR-0034 §2.8 hard develop gate. And it is asymmetric, matching the consent semantics:

- **Reveals can be manually re-hidden.** If the change is that a face became *recognised* (may now be shown), the photographer can still choose to keep it hidden — a reveal is a permission, not a requirement.
- **Revocations cannot be overridden.** If the change is that a face must now be *obscured* (consent withdrawn), acknowledgement does not offer a way to keep showing it. The revocation stands; the acknowledgement is only that the photographer has seen it. Fail-closed, in the UI as in the pipeline.

## 6. Open questions

- Exact visual form of the three shutter-miniatures (how Photo / Video / Live read at icon size while still reading as the big shutter) — for the brand sprint / on-device feel prototyping.
- The internal-seam treatment of the self-expanding capsule (weight, inset) — a feel dial to prototype off-device before building.
- Whether the attention badge's later non-consent signals (e.g. a failed render, a missed-face flag) share the exact same tap-read-OK clearing or get a lighter dismiss — deferred until those signals exist.
