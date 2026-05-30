# ADR 0001 — Review-screen zoom: UIScrollView with native marker subviews

*Status: Accepted (2026-05-30). Supersedes the hand-rolled SwiftUI zoom in the review screen.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)

## 1. Context

The post-shutter review screen lets the user pinch-zoom a photo to inspect it and tap missed faces to blur them (manual face capture). The first implementation did zoom/pan in pure SwiftUI (`scaleEffect` + `offset` + a hand-rolled pan clamp + `MagnificationGesture`). On device this felt **jarring** versus Apple Photos (no momentum, no rubber-band, anchored-pinch wrong) and the pan slipped past the image edges.

We moved the photo onto a native `UIScrollView` (build 42) to get the Photos-grade feel for free. That fixed the feel and tethering — but it orphaned the face **markers/handles** into a SwiftUI overlay that had to *track* the scroll view's live zoom transform. Across several rounds (builds 42-44) that overlay could not reliably follow the UIKit transform: markers didn't scale with the photo, a tapped blur landed offset from the finger, you couldn't add while zoomed, and the overlay fought the pinch. Each patch fixed one symptom and left/introduced another.

Root cause: **a SwiftUI overlay cannot reliably track a `UIScrollView`'s live zoom/pan.** Patching it is whack-a-mole.

## 2. Decision

- The review photo is hosted in a **`UIScrollView`** (`ZoomableImageView`, a `UIViewRepresentable`) for native pinch / pan / momentum / rubber-band / double-tap.
- The face markers, the manual-blur ellipses, and their move/resize/delete handles live as **native UIKit subviews of the scroll view's zooming content view** (the same view returned by `viewForZooming`). Because they are children of the zoomed view, they **scale and pan with the photo for free** — no transform-sync. Marker positions are in the image's coordinate space; interactive handles + the dashed stroke are counter-scaled by `1/zoomScale` to stay constant on-screen size.
- **Data stays in SwiftUI.** `ReviewQueue` / `ReviewModel` / `ManualFaceCapture` remain the source of truth and keep their unit tests. The UIKit layer only renders markers and reports interactions (add / select / move / resize / delete / toggle) back via callbacks.
- **Triage** (Save/Discard/Skip/Undo swipes + the fold/shatter/skip/undo exit animations) stays in SwiftUI, gated to fit (`scrollView.isScrollEnabled = zoomScale > min` frees the single-finger triage pan at fit; the scroll view owns pan when zoomed). Pinch is never blocked.

## 3. Alternatives considered

- **Keep the SwiftUI overlay tracking the scroll transform** (builds 42-44). Rejected: structurally fragile; could not keep markers glued to the photo through a live pinch; repeated patching did not converge.
- **Revert to the pure-SwiftUI zoom** (build 41). Markers tracked correctly there (they were inside the scaled card), but the zoom *feel* was the jarring thing we set out to fix. Rejected as the long-term answer; kept only as the emergency fallback.

## 4. Consequences

- Photos-grade zoom feel AND correct marker tracking, because both the image and its annotations share one coordinate space.
- Cost: the marker rendering + manual-capture interaction is re-implemented in UIKit (the annotation layer), with a SwiftUI<->UIKit callback boundary to `ReviewQueue`. More UIKit surface to maintain, but the model/logic (and its tests) are untouched.
- The hand-rolled SwiftUI zoom helpers (`fitPoint`, `clampPan`, the SwiftUI `ManualFaceMarker` overlay) are retired.
- Feel/interaction is validated on device; coordinate conversions are kept pure and unit-tested.
