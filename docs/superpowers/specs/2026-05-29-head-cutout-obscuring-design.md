# Head-Cutout Obscuring — Design

## Table of contents

- [1. Why](#1-why)
- [2. Principle](#2-principle)
- [3. Two qualities, one seam](#3-two-qualities-one-seam)
- [4. How the masks are built](#4-how-the-masks-are-built)
- [5. Fail-closed and graceful degradation](#5-fail-closed-and-graceful-degradation)
- [6. Privacy posture](#6-privacy-posture)
- [7. API and wiring](#7-api-and-wiring)
- [8. Testing](#8-testing)
- [9. Out of scope](#9-out-of-scope)

## 1. Why

Today the obscurer blurs a **rectangle** around each non-matched face (`FaceObscurer`, used by both the live `FrameProcessor` and the saved/review path). A rectangle is boxy: it blurs background it doesn't need to, and its straight edges can clip the head (ears, chin, hair) or leave a hard square that reads as crude. A mask that follows the **actual head shape** looks better and is more thoroughly anonymising — it can cover the whole head silhouette, hair included.

## 2. Principle

Change the obscure **shape**, not the obscure **decision**. The set of faces to blur (fail-closed, computed by the recognition pipeline) is unchanged. Only how each blurred region is masked changes. The improvement is concentrated where it matters most for privacy: the **saved photo**, which is the only artefact that leaves the device.

## 3. Two qualities, one seam

```mermaid
flowchart TD
    A[Image + blur set] --> B{Context}
    B -->|live viewfinder<br/>~30 fps| E[Feathered ellipse mask]
    B -->|saved / review<br/>one-shot| S[Person-segmentation<br/>head cutout, hair included]
    E --> Z[Gaussian blur inside mask]
    S --> Z
    Z --> O[Obscured image]
```

- **Live viewfinder — feathered ellipse.** An oval inscribed in (and slightly larger than) each face box, with a feathered edge. No machine-learning cost, so the preview stays smooth. Big visual win over a rectangle for near-zero compute.
- **Saved / review — person-segmentation head cutout.** Run Apple person segmentation on the still, intersect the silhouette with each blurred head region, feather, and blur within. The blur then follows the real outline including hair. The shutter path is not real-time, so it can afford this.

Both sit behind the existing `ImageObscuring` seam, so the recognition pipeline and review render are unaffected.

## 4. How the masks are built

**Ellipse (live):** for each box, an ellipse centred on the box, expanded modestly (≈10% width, more in height to reach the crown), edge feathered with a soft gradient so the blur blends rather than cutting a hard oval.

**Segmentation cutout (still):** once per image —
1. Run `VNGeneratePersonSegmentationRequest` (port/adapt homefit's `PersonSegmenter`) to get a person silhouette mask at image resolution.
2. For each box in the blur set, compute a **head region** = the box expanded upward (≈40% of box height) and slightly outward, to include hair/crown.
3. The per-face mask = `personSilhouette ∩ headRegion`. Union these across all blurred faces.
4. Feather the combined mask, then blur the original within it.

Restricting to the head region keeps members (whose boxes are not in the blur set) sharp even though the silhouette covers everyone. Overlap edge case (a member directly behind a stranger where silhouettes merge) is accepted; the head-region clamp keeps it local.

## 5. Fail-closed and graceful degradation

Obscuring must never reveal a face it was asked to hide. Shape degrades, coverage never does:

- If segmentation is unavailable or fails on the still → fall back to the **feathered ellipse**; if that fails → fall back to the **rectangle**. Always blur the full blur set.
- The mask must always **fully cover the face** within the box — expand-then-feather outward, never shrink inward — so no face pixels stay sharp. Background corners of the old rectangle need not be blurred; that is the point. For the segmentation cutout, the feathered ellipse mask is unioned in as a safety floor, so an imperfect silhouette can never leave the face exposed.
- Empty blur set → original returned unchanged (existing contract).

## 6. Privacy posture

- Segmentation runs **on-device** via Vision, in memory only. The mask is transient and discarded with the frame.
- **No new persisted data.** This does not touch the "embeddings only, never raw" rule; no biometric is created or stored. Strangers' pixels are blurred, not remembered.
- The "originals never touch disk" guarantee is unchanged — masking happens in the same in-memory window as today's blur.

## 7. API and wiring

Keep the `ImageObscuring` protocol (`obscure(_ image:blurring boxes:) -> CGImage?`). Provide two conforming implementations rather than a shape flag, so each is independently testable:

- `EllipseObscurer` (feathered ellipse) — injected into the live `FrameProcessor`.
- `SegmentationObscurer` (head cutout, wraps a `PersonSegmenter`; falls back to an `EllipseObscurer` internally) — injected into the capture/review path (`ReviewQueue` / `CaptureProcessor` render).

`ViewfinderModel` constructs the two obscurers and hands the right one to each path. `FaceObscurer` (rectangle) is retained as the final fallback inside the others. The blur-radius scaling logic (radius ∝ face width) carries over.

## 8. Testing

The decision pipeline already has coverage; tests here target mask composition, with the segmentation mask **injected** (don't depend on a real Vision model in unit tests):

- Ellipse: centre of the box is blurred; a corner just inside the box is closer to the original than with a rectangle (oval excludes corners); the box interior is fully covered.
- Segmentation compose: given an injected silhouette mask + a box, the output mask = silhouette ∩ expanded head region; pixels outside the silhouette but inside the box are not over-blurred, pixels inside both are blurred.
- Fail-closed: a nil/failed segmentation falls back to ellipse and still covers the full box; empty blur set returns the original.

## 9. Out of scope

- Changing *which* faces are blurred (recall passes live in the capture-pipeline spec).
- Per-face landmark contour masks (considered, rejected: Vision landmarks cover the face, not hair/skull).
- The obscure *fill* style (blur vs icon vs pixelate) — this spec is about shape only. *Superseded 2026-07-07: the fill style is now designed in [Obscure Styles and Destination Lenses](2026-07-07-obscure-styles-and-destination-lenses-design.md) (Gaussian retired from the picker; mosaic/watercolor/dots/sticker).*
