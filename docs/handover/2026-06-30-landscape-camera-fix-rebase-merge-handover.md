# Handover — Landscape camera fix: rebase off staging + merge

## Table of contents

1. [Task for the next session](#task-for-the-next-session)
2. [Branch facts](#branch-facts)
3. [What this branch delivers](#what-this-branch-delivers)
4. [Commits](#commits)
5. [Rebase steps](#rebase-steps)
6. [Conflict zones and the resolution rule](#conflict-zones-and-the-resolution-rule)
7. [Device verification (required before merge)](#device-verification-required-before-merge)
8. [Merge](#merge)
9. [Owed and related](#owed-and-related)

---

## Task for the next session

Rebase `fix/landscape-preview-fill-orientation` onto the latest `origin/staging`, resolve conflicts (the "Model B" architecture below must survive), device-verify on Carl's iPhone, then merge to `staging`.

## Branch facts

- **Branch:** `fix/landscape-preview-fill-orientation` (pushed to origin).
- **HEAD:** `eb92c9c9`.
- **Created off:** `origin/staging` @ `583f1c1c` — rebase onto the *current* `origin/staging` (it has moved).
- **Verification:** simulator green — full `MyClickTests` = **1674 tests, 0 failures** (independently re-run on iPhone 17 Pro). **NOT device-tested yet.** Camera orientation and chrome feel are device-truth; a device pass is required before merge.
- The last build actually installed on Carl's phone was **build 1019**, which predates the Model B refactor (commits `471a405a`, `ae850a10`, `eb92c9c9`). The Model B work has only been built on the simulator, never on a device.

## What this branch delivers

The landscape camera was broken: preview pillarboxed to a portrait column, then (after partial fixes) chrome glyphs read sideways, the selfie was upside-down, and the shutter was mislaid. The root cause was architectural: the app's UI **auto-rotates** (plain SwiftUI `WindowGroup`, `UISupportedInterfaceOrientations` = Portrait + LandscapeLeft + LandscapeRight in `project.yml`, no orientation lock anywhere) but the camera code still assumed a portrait-locked UI and manually counter-rotated the chrome — double-rotating it.

This branch commits fully to **Model B**:

- iOS auto-rotates the UI and keeps every chrome glyph upright on its own, so there is **no manual glyph counter-rotation** — every `.rotationEffect(glyphRotation)` (~40 sites) was removed.
- Only **two** things are oriented by hand, both off one published enum `physicalOrientation { portrait, landscapeLeft, landscapeRight }` (resolved from `UIWindowScene.interfaceOrientation`, with a device-orientation fallback): the **camera buffer** orientation and the **shutter** physical-bottom anchor.
- Net result: landscape rear preview fills upright; selfie preview and photo upright; shutter anchored to the device home-indicator edge with a scrim behind it; portrait unchanged.

The only `.rotationEffect` calls that remain are non-orientation (three countdown/processing rings at `.degrees(-90)` and one sway animation in `ToolIcons.swift`) — leave them.

## Commits

Eight commits, off staging (squash to taste on a clean rebase, but keep the camera-buffer vs glyph distinction legible):

- `f918fb7d` preview — landscape-adaptive live preview (rear fills + upright)
- `5bf4dc8a` capture — selfie landscape photos save upright (front `captureOrientation` 180-flip)
- `385c2c85` shutter — anchor to the physical-bottom edge
- `30a0fece` test — orientation-keyed pill rest persistence
- `ca75eb9f` signal — `glyphRotation` from `UIWindowScene.interfaceOrientation` (not the accelerometer)
- `471a405a` refactor — Model B: split signal (`physicalOrientation` enum), remove ALL glyph counter-rotation
- `ae850a10` camera — front-landscape PREVIEW values (selfie preview upright)
- `eb92c9c9` viewfinder — landscape control scrim behind the shutter cluster

## Rebase steps

```
git fetch origin
git worktree add ../lc-rebase fix/landscape-preview-fill-orientation   # isolated worktree
cd ../lc-rebase
git rebase origin/staging
# resolve conflicts (see below), then build + test:
cd ios && xcodegen generate        # .xcodeproj is git-ignored / XcodeGen-managed; regenerate or the build is stale
xcodebuild -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
# baseline: 1674 tests, 0 failures.
# 1-3 CoreML/crypto tests (CaptureProcessorTests / EnrolmentModelTests / MemberNameCryptoTests) can flake
# under parallel-sim load; re-run those solo with -only-testing to confirm they pass in isolation.
```

## Conflict zones and the resolution rule

Other camera / pill / stream work landing on staging will most likely collide in:

- `ios/MyClick/Viewfinder/ViewfinderView.swift` — heavily edited: the shutter anchor (`physicalBottomEdge`) switches on `physicalOrientation`, the landscape scrim (`landscapeControlScrim`), and every glyph `.rotationEffect` removed.
- `ios/MyClick/Viewfinder/ViewfinderModel.swift` — the `physicalOrientation` enum + `refreshPhysicalOrientation()` (replaced `glyphRotation` / `refreshGlyphRotation`); the refresh is wired to the root `proxy.size` onChange in `ViewfinderView`.
- `ios/MyClick/Camera/CameraSession.swift` — `orientation(for:position:)` front-landscape values (`landscapeLeft → .upMirrored`, `landscapeRight → .downMirrored`); `captureOrientation` front-landscape 180-flip.
- Pill subsystem: `FloatingToolPill.swift`, `StreamToolPillContent.swift`, `ActionTile.swift`, `ToolCard.swift`; plus `CameraStatusStrip.swift`, `RingNavShell.swift`, `LightTableView.swift` — all had `glyphRotation` params / `.rotationEffect` removed.
- Tests: `CameraOrientationTests.swift`, `CameraOrientationPipelineTests.swift`, `ViewfinderModelTests.swift`, `PillPersistenceTests.swift`.

**Resolution rule — do not regress Model B:**

- After the rebase there must be **zero** `.rotationEffect(...glyphRotation...)` on chrome, and no `glyphRotation` Angle property. If staging reintroduced glyph counter-rotation, remove it and route the shutter anchor through `physicalOrientation`.
- Keep rear and portrait camera values, and the front **portrait** value (`.leftMirrored`), untouched — front portrait is a separate, pre-existing issue (see #544), explicitly out of scope here.

## Device verification (required before merge)

Build to Carl's iPhone — dev flavor `camera.myclick.ios.dev` (icon "myClick dev"), which installs alongside production and does not clobber it. Recipe: source `~/.config/myclick/asc.env`; `xcodebuild ... -allowProvisioningUpdates -authenticationKeyPath ~/.config/myclick/AuthKey_X7ZN3LQPWK.p8 -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID" build`; then `xcrun devicectl device install app --device 6674E9EC-4824-575C-B891-6366AA311FB7 <app>` and `... process launch ... camera.myclick.ios.dev`. **Ask Carl before installing to his phone.**

On device, check:

1. All chrome glyphs upright in **both** landscapes (clicks pill, flip, gear / nav chips, owed badge, FloatingToolPill, Light Table HUD, CameraStatusStrip).
2. Selfie **preview** upright in both landscapes.
3. Selfie **photo** upright (capture lane untouched).
4. Shutter on the device home-indicator edge with a legible scrim.
5. Portrait completely unchanged (both cameras).

**Two device-truth binaries — each a one-line flip if wrong, both flagged in-code:**

1. **Shutter edge side** — `ViewfinderView.swift` `physicalBottomEdge` (`landscapeLeft → .leading`, `landscapeRight → .trailing`, ~lines 150-151). If the cluster lands on the wrong landscape edge, swap the two cases.
2. **Selfie-preview up/down** — `CameraSession.swift` `orientation(for:position:)` front (`landscapeLeft → .upMirrored`, `landscapeRight → .downMirrored`, ~lines 980-988). If exactly one landscape selfie preview is upside-down, swap the pair.

To resolve either without trial-and-error, use the in-app probe: Settings → Developer → **Camera orientation diagnosis** → **Cycle preview orientation** (pins the live preview to each candidate; the front mirror is auto-applied, so cycle on the front camera directly).

## Merge

- Code merges to `staging` (the feature-branch → staging flow). Standard merge once device-verified.
- The CI gate on `staging` is hard (branch protection; CI runs on the self-hosted `chm-mac-mini`, ~1 min) — keep the Mac awake.
- This branch carries **no** cryptographic / biometric / protocol change (camera orientation + chrome only), so no privacy-review gate is needed at the staging merge; the usual privacy review still applies at the later staging → main promotion.

## Owed and related

- **ADR for the orientation model** ("auto-rotate UI + two manual exceptions fed by one interface-orientation enum") — owed on `main`, not yet written. Worth landing so a future session does not re-derive camera orientation on the silently-changed auto-rotate foundation (the old in-code comments said "the app's UI is locked to portrait", which is no longer true).
- **Issue #544** — front portrait selfie preview appears 180° rotated; pre-existing (byte-identical on staging), NOT fixed here; confirm-vs-conflate on device.
