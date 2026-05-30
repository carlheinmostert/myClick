# ADR 0002 — Orientation-aware camera capture (portrait + landscape)

*Status: Accepted (2026-05-30). Portrait is correct-by-construction; the two landscape rows of the orientation map are DEVICE-TUNABLE pending on-device confirmation.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)

## 1. Context

The camera was portrait-only. `CameraSession.uprightOrientation()` was hard-coded — back camera `.right`, front `.leftMirrored` — and that single orientation was applied to both the live preview frame and the full-res capture via `CIImage(...).oriented(...)`. A landscape-held scene therefore came out rotated 90 degrees, and the app's build config did not allow landscape at all.

There is a load-bearing prior finding (kept): we rotate the **image** via `.oriented(CGImagePropertyOrientation)` rather than setting `connection.videoRotationAngle`, because connection-angle rotation proved **unreliable for the video-data output** (the live frames feeding the detection loop). That decision stands; only the *chosen* orientation needs to become orientation-aware.

Goal: the camera image upright in portrait and **both** landscapes (skip upside-down), for live preview AND capture, with correct front-camera mirroring, and the on-screen controls reflowed to the trailing edge in landscape like Apple Camera.

## 2. Decision

- **Source the angle from iOS 17 `AVCaptureDevice.RotationCoordinator`.** A coordinator is held on `CameraSession`, rebuilt inside `addInput(for:)` (so it refreshes on both `configure()` and `switchCamera()`), constructed with `previewLayer: nil` because we rotate the image ourselves. Its `videoRotationAngleForHorizonLevelCapture` (one of 0/90/180/270) is read **per-frame / per-capture** off the camera queue — it is a cheap, KVO-backed property documented as safe to read from any thread, so it tracks live physical rotation including mid-session.
- **Keep the proven `.oriented(...)` application.** The coordinator angle is used only as the *source of truth for orientation*; it is NOT set on the connection. We continue to bake the rotation into the image, so the video-data output path is unchanged.
- **One pure mapping function, anchored to portrait.** `CameraSession.orientation(forCaptureAngle:position:)` normalises the angle to the nearest of {0,90,180,270} and maps it (x camera position) to a `CGImagePropertyOrientation`:
  - **90 deg (portrait) — ANCHOR, correct-by-construction:** back `.right`, front `.leftMirrored` — byte-for-byte the old hard-coded values, so portrait cannot regress.
  - **0 deg / 270 deg (the two landscapes) — DEVICE-TUNABLE:** derived as the geometric 90-degree steps of the portrait anchor (back `.up`/`.down`; front the mirrored `.upMirrored`/`.downMirrored`). The simulator has no camera, so these are unverifiable off-device; they are flagged device-tunable in the code so a single row can be flipped if a landscape comes out rotated on device.
  - **180 deg (upside-down) — fallback:** unreachable from the UI (we allow portrait + both landscapes only); mapped to the portrait-upright value so a stray report never crashes or rotates wildly.
- **Vision is unchanged.** Detection runs on the already-upright `.oriented(...)` image (both the live `displayImage` and the captured `original`), so every `VNImageRequestHandler` keeps using `.up`. No orientation parameters were added to the detectors.
- **Enable landscape in the build config:** `INFOPLIST_KEY_UISupportedInterfaceOrientations = Portrait LandscapeLeft LandscapeRight` (no upside-down) on the `MyClick` target (`GENERATE_INFOPLIST_FILE` is on).
- **Reflow controls in landscape.** In `ViewfinderView`, `verticalSizeClass == .compact` is the landscape signal; the flip + shutter move to a trailing vertical bar with the shutter centred vertically (Apple-Camera style), while portrait keeps the original bottom bar untouched. The portrait-tuned coral `ShutterTrim` (which caps the shutter top and rides the live-viewport bottom seam) renders in **portrait only** — that geometry is meaningless on the trailing edge.

## 3. Alternatives considered

- **Set the RotationCoordinator angle on the connection (`videoRotationAngle`).** Rejected for the video-data output per the existing finding (unreliable there). We take the coordinator's angle as the source but apply it via `.oriented(...)`.
- **Derive orientation from `UIWindowScene.interfaceOrientation`.** Would require main-thread reads from the camera background queue and re-deriving the camera's physical mount. `RotationCoordinator` is purpose-built, accounts for the mount, and is queue-safe to read.
- **Hand-rolled `UIDevice.current.orientation` table.** More error-prone (ignores the physical camera mounting and reports face-up/face-down/unknown states); the coordinator already resolves these.
- **Adapt the coral trim to the trailing edge in landscape.** Deferred. The trim is a portrait device-tuned refinement; in landscape we show the plain shutter and leave a trailing-edge trim as a future polish item.

## 4. Consequences

- **Portrait is guaranteed; landscape has one open device check.** Portrait is correct-by-construction (no regression). Each landscape is correct-or-one-flip-away: Carl holds the phone in each landscape on device and, if a frame comes out rotated, flips that single row of the mapping. This is the only outstanding verification for the feature.
- **Landscape is now allowed app-wide.** Non-camera screens (enrolment, review, settings, roster) can also rotate; they rely on SwiftUI auto-layout and are usable-but-unpolished in landscape. Follow-up if any look wrong — or lock the non-camera screens to portrait later if we decide only the camera should rotate.
- **The mapping is pure and unit-testable.** `orientation(forCaptureAngle:position:)` is a static pure function; a cheap portrait-anchor regression test (90 deg -> `.right` / `.leftMirrored`) is a sensible future add to lock the contract.
- **Build trail:** build 48 (orientation-aware capture + enable landscape), build 49 (control reflow). The rigorous-pipeline shutter-latency parallelization shipped alongside in build 47 (independent of orientation).
