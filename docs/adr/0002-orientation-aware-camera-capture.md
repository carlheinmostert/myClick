# ADR 0002 — Orientation-aware camera capture (portrait + landscape)

*Status: Accepted (2026-05-30), amended build 50 and again build 2361. Orientation is sourced from the **interface orientation** anchored to the proven portrait constants (see [the build-50 amendment](#5-amendment-build-50--reverted-from-rotationcoordinator-to-interface-orientation)) — though since issue #167 the capture lane resolves that interface orientation from the physical device orientation rather than reading it off the window scene, so section 5's "window scene" wording is historical. Portrait is pinned by a unit test; the two landscape rows remain DEVICE-TUNABLE pending on-device confirmation. Since build 2361, rotation is **held for the duration of a video recording** (see [section 6](#6-amendment-build-2361--rotation-is-held-while-a-video-is-recording)).*

> **Amendment note (build 50):** the original decision below sourced orientation from `AVCaptureDevice.RotationCoordinator` and **regressed portrait on device** (it came out rotated 90 degrees). Section 5 records the fix. Sections 1-4 are kept as the historical record of the approach that failed and why.

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)
5. [Amendment (build 50) — reverted from RotationCoordinator to interface orientation](#5-amendment-build-50--reverted-from-rotationcoordinator-to-interface-orientation)
6. [Amendment (build 2361) — rotation is held while a video is recording](#6-amendment-build-2361--rotation-is-held-while-a-video-is-recording)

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

## 5. Amendment (build 50) — reverted from RotationCoordinator to interface orientation

**What went wrong.** On device, build 48 came out **rotated 90 degrees in portrait** — the one orientation that had always been correct. The decision in section 2 anchored the angle map on the assumption "portrait = `videoRotationAngleForHorizonLevelCapture` of 90 degrees -> `.right`". On the real device the coordinator reports a *different* angle in portrait, so portrait mapped to `.up`/`.upMirrored` (identity) and the native-landscape sensor buffer was shown un-rotated. The fault was twofold: (1) the orientation source (the coordinator's angle convention) **could not be verified in the simulator** because the simulator has no camera, so the wrong assumption shipped untested; and (2) there was **no unit test pinning the portrait case**, so nothing caught the regression.

**The fix (build 50).** Source the upright orientation from the active **`UIWindowScene.interfaceOrientation`** instead of the coordinator's angle:

- The interface orientation is one of exactly portrait / landscapeLeft / landscapeRight (our allowed set) — never face-up/unknown — so it is a reliable, well-defined signal.
- It is read on the main thread (an `orientationDidChange` observer + an initial read in `configure()`), cached under an `NSLock`, and read by the camera queue under the same lock.
- A pure static `orientation(for: UIInterfaceOrientation, position:)` maps it to a `CGImagePropertyOrientation`, **anchored so `.portrait` returns the proven `.right` (back) / `.leftMirrored` (front)** — byte-for-byte the original hard-coded values, so portrait is correct-by-construction. The two landscape rows remain device-tunable.
- `RotationCoordinator` and the angle table were removed. Vision is still fed the already-upright image (`.up`).

**The guard that was missing.** `MyClickTests/CameraOrientationTests.swift` now pins the contract: `orientation(for: .portrait, .back) == .right` and `(.portrait, .front) == .leftMirrored`, plus the landscape table values. These run in the simulator (no camera needed) — the regression class is now caught at test time, not on Carl's phone.

**Lesson for future camera work:** never source a load-bearing behaviour from something that can only be validated on a physical device without a unit test pinning the known-good case. Anchor to a proven constant; let the device only *tune* the unverifiable rows, never *define* the verified one.

## 6. Amendment (build 2361) — rotation is held while a video is recording

**The user-visible change.** Start recording a video, then turn the phone: nothing rotates. The camera
chrome and the live preview both hold the orientation the clip started in, and a short line appears on the
recording HUD reading "Rotation is held while recording", which fades after a few seconds. Stop recording
and rotation works normally again. This applies to **Video only** — Live Photos finish in about a second
and a half and have no recording HUD, so pinning the interface for them would be a hold with nothing on
screen to explain it.

**Why hold at all.** A movie track carries exactly **one** preferred transform. Since the A26 change,
rotation travels as a single file-level transform written once at `recorder.start` from
`captureUprightOrientation()` — so a clip whose orientation changed partway through literally cannot be
expressed. Supporting mid-clip rotation would mean baking orientation into every frame again (giving back
the frame-rate win that change bought) or splitting the recording into segments. Rotating mid-clip never
actually worked; what the chrome did was *promise* it worked. Letting the glyphs turn while the recording
could not follow was a promise the clip never kept, so the honest move is to hold the chrome and say why.
A control that quietly stops responding is a silent fallback, which this project forbids.

**What actually holds it — and what does not.** The hold is `OrientationGate.mask`, narrowed to the single
interface orientation the clip started in. iOS pulls that mask per frame through
`AppDelegate.application(_:supportedInterfaceOrientationsFor:)`, so a narrowed mask means the scene is
never offered another orientation to rotate into.

This is worth stating explicitly because build 2358 got it wrong in a way that was **worse than a no-op**.
That build froze `ViewfinderModel.physicalOrientation` — which is the landscape *shutter-anchor* signal,
not the rotation gate — and never touched the mask. The chrome kept rotating exactly as before, and the
shutter cluster stayed pinned to the portrait edge inside a landscape layout. The two signals do different
jobs and the separation is now stated in `OrientationGate.swift`'s own header:

- **the mask** gates which interface orientations the app will rotate its chrome *into* at all;
- **`physicalOrientation`** reacts to the device *within* what the mask allows, and feeds only the shutter
  cluster's physical-bottom anchor.

**One writer, and no stored mask to restore.** The narrowing lives inside the gate's existing single writer,
`RingNavShell.applyOrientationGate(for:)`, composed with the surface narrowing (camera = landscape allowed,
Stream and Light Table = portrait-locked; that surface lock is how [section 4](#4-consequences)'s open
follow-up — "lock the non-camera screens to portrait later" — was eventually settled). This matters for how
a recording *ends*: there is no saved previous mask. The surface's mask is **derived** from the shell's own
`surface` state, so releasing the hold is not "restore `.allButUpsideDown`" — it is "re-run the composition
against the live surface". End a recording after walking to the Light Table and the interface correctly
stays portrait. That is also why the write cannot move into the view model: the shell is the only thing that
knows the surface. Leaving the camera mid-recording therefore hands orientation straight back to the
surface, by construction.

**The preview freezes with the chrome.** `CameraSession.uprightOrientation()` resolves through
`liveInterfaceOrientation()`, which reads `UIDevice.current.orientation` **directly** — and the live preview
is a plain SwiftUI `Image` off a published frame, not an `AVCaptureVideoPreviewLayer`. So a mask-only fix
would leave chrome that will not turn sitting over a picture that does, which is the same broken promise the
notice exists to prevent. The preview lane is therefore pinned too, for the duration of the clip.

This is **display-only and confined to the preview lane**. `captureUprightOrientation()` is untouched and
still resolves live; the recorder reads it once at `recorder.start` exactly as before, and playback is
unchanged — a clip begun in portrait still plays back portrait, from a single file-level transform.

**The notice's trigger has to be the raw device.** Under a pinned interface, any interface-derived reading
equals the held value by construction, so a notice keyed off one can never fire — build 2358's could not.
The comparison is now `UIDevice.current.orientation`, mapped through the existing interface-true device map,
against the orientation the clip started in. Laying the phone flat or inverting it (faceUp / faceDown /
upside-down / unknown) resolves to nil and deliberately raises nothing: that is not "the user turned it and
we refused".

**Known device-only checks.** Two things the simulator cannot settle:

1. **Whether the interface un-pins and snaps when the recording stops while the phone is still held
   sideways.** `setNeedsUpdateOfSupportedInterfaceOrientations()` alone only takes effect on the next
   rotation, and today the widening path issues only that — `requestGeometryUpdate` is fired on the
   narrowing path only. If the widening misses on device, the fix is to also issue
   `scene.requestGeometryUpdate(.iOS(interfaceOrientations: .allButUpsideDown))` on the widening path in
   `RingNavShell.applyOrientationGate(for:)`.
2. **Whether the notice fires in the real camera posture.** The raw accelerometer reports
   faceUp/faceDown/unknown when the phone is held at a downward or upward tilt, which is the normal camera
   posture, and those resolve to nil. The counter-evidence is that `liveInterfaceOrientation()` reads the
   same property per frame and landscape capture demonstrably works on device. If the notice misses, promote
   `AVCaptureDevice.RotationCoordinator.videoRotationAngleForHorizonLevelPreview` — already stood up and
   KVO-observed in `CameraSession`'s dev-gated orientation-diagnostic harness — out of that harness and feed
   it to the comparison. It is horizon-level, which is exactly the posture problem.

**The guards.** `MyClickTests/OrientationHoldDuringRecordingTests.swift` pins both halves as pure functions:
`OrientationGate.mask(for:)` (a single-bit, interface-true map with no inversion), the full composition
`OrientationGate.mask(isCameraSurface:heldRecordingOrientation:)`, and
`ViewfinderModel.rotationHeldNoticeShouldFire(rawDevice:held:)`. The headline assertion is that a rolling
clip on the camera surface produces a mask **strictly narrower** than `.allButUpsideDown` — the assertion
build 2358 would have failed.
