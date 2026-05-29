# Review-screen manual face capture (pinch-zoom + tap-to-reverse-detect) — design spec

*Status: drafted 2026-05-29 (Carl's request, during the overnight pipeline wave). A review-screen (Slice 1.5 step B) enhancement — the human backstop for the last recall gap. Builds on [2026-05-29-rigorous-capture-pipeline-design.md](2026-05-29-rigorous-capture-pipeline-design.md) and [2026-05-29-review-screen-design.md](2026-05-29-review-screen-design.md).*

## Table of contents

1. [Why](#1-why)
2. [Interaction](#2-interaction)
3. [Reverse-detection tiers (the core)](#3-reverse-detection-tiers-the-core)
4. [Data model and obscuring](#4-data-model-and-obscuring)
5. [Integration with the review screen](#5-integration-with-the-review-screen)
6. [Privacy invariants](#6-privacy-invariants)
7. [Decisions for morning review](#7-decisions-for-morning-review)
8. [Out of scope](#8-out-of-scope)

## 1. Why

The rigorous capture pipeline maximises detection recall (tiling, over-detect bias, rotation, temporal union, segmentation fallback, dual detector), but it can never be perfect — a face shown on a TV, a steep profile, a heavily occluded or very small face can still slip through. The review screen is the human backstop. Today the human can re-blur a **detected** face by tapping its marker, but a face the machine **never detected** has no marker: the user can plainly see it yet has no way to hide it. This feature lets the user zoom in, find the missed face, tap it, and have it obscured — the human catching what the algorithm missed, which is the whole point of the review step.

## 2. Interaction

- **Pinch to zoom** the photo in the review card; **drag to pan** when zoomed in. **Double-tap** toggles fit <-> zoom.
- **Triage swipes** (left=save / down=discard / up=skip / right=undo) stay active only at **fit (zoom == 1)**. When zoomed in, a drag **pans** and triage is suspended — pinch back to fit to triage. This avoids the gesture clash between "swipe to decide" and "drag to pan." (Decision — see §7.)
- **Tap behaviour:**
  - Tap on an existing **detected** face marker -> toggle its blur (unchanged from today).
  - Tap on the photo **away from any marker** -> **reverse-detect** a face at that point and add it to the blur set (§3). Tapping while zoomed in is the expected path (the user has zoomed to the missed face).

## 3. Reverse-detection tiers (the core)

On a tap at screen point P, mapped through the current zoom/pan to full-resolution image coordinates, run a **fail-closed tier chain** that reuses existing components and always results in *something* obscured:

1. **Detect (precise).** Crop a region around P at **full resolution** (region size a fraction of the image, scaled by the current zoom so a zoomed-in tap crops tighter) and run the existing Vision `FaceDetector` on the crop. A face missed in the global passes is frequently detectable locally because it is now large in-frame. If a face is found near P, add its outline (mapped back to image coords). This is the literal "reverse detection" Carl described.
2. **Segment (fallback).** If no face is found, run `PersonSegmenter` / human-rectangle detection around P; if a head/person silhouette is present, obscure the derived **head region**. (Shares the step-D segmentation work.)
3. **Manual ellipse (final fallback).** If nothing is detected, drop a **default-sized blur ellipse centred on P** so the user can ALWAYS hide what they can see. The dropped ellipse is **moveable and resizable for fine-tuning** (locked 2026-05-29): drag its body to reposition it onto the head, and drag a handle (or pinch) to resize — so the user can dial it precisely over a face the detectors couldn't outline. It stays adjustable until save; removable by tapping it like any other obscured region.

The tiers mirror the pipeline's own fail-closed philosophy: best-effort precise, but a tap never silently does nothing.

## 4. Data model and obscuring

- `ReviewFace` gains a `source` (`.detected` / `.manual`) and an optional `shape` (`.rect` / `.ellipse`) so the on-demand obscurer renders the right shape. Manual additions are `isMatch = false, isHidden = true`.
- The obscurer already supports rect / feathered-ellipse / segmentation shapes (`FaceObscurer` / `EllipseObscurer` / `SegmentationObscurer`) — reuse; no new obscuring code.
- A manually-added face is removable the same way detected ones toggle (tap it to reveal/remove), so an accidental tap is undoable.

## 5. Integration with the review screen

- `ReviewQueue` gains `addManualFace(atImagePoint:in:)` (name TBD): runs the tier chain against the current item's **in-memory original**, appends a hidden `ReviewFace`, and the obscured render picks it up immediately.
- `ReviewView` adds zoom/pan state + a `MagnificationGesture` (composed with the existing drag/tap), and extends `handleTap` so empty-area taps route to reverse-detection while marker taps keep toggling.
- The detection work runs on demand off the main thread; show a brief inline spinner if a crop-detect takes a beat.

## 6. Privacy invariants

Unchanged and consistent with the pipeline: reverse-detection runs on the **in-memory original** only; nothing new is written to disk; **no embeddings are computed** for manual captures (they are blur-only — we are hiding, not recognising); the original is still zeroed on save/discard. This is purely additive obscuring (more blur, never less) — fail-closed.

## 7. Decisions for morning review

- Zoom/triage arbitration: suspend triage while zoomed (recommended) vs allow both.
- Reverse-detect crop size and whether it scales with the zoom factor.
- Manual-ellipse default size (the moveable + resizable behaviour is locked, 2026-05-29).
- Always-on tap-to-add (recommended — marker-vs-empty already disambiguates) vs an explicit "add face" mode toggle.
- Manual-add blur shape: feathered ellipse to match the head-cutout style (recommended) vs rectangle.

## 8. Out of scope

Video; Mode B import; changes to the automated capture pipeline (that is steps C/D/E, separate); recognising manually-added faces (blur-only by design).
