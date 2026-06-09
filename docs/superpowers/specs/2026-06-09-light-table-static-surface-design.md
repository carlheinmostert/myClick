# Light Table — Slice 1: the static surface (design)

> Design spec for the first slice of the visible Light Table (issue #153), agreed with Carl on 2026-06-09. Builds on the encrypted pocket store ([ADR-0006](../../adr/0006-on-device-encrypted-store-lanes-and-persistence.md), `myclick-protocol` PROTOCOL.md §8.8–§8.9) and the interactive mockup (`docs/mockups/light-table-mockup.html`). The next step after this spec is an implementation plan (writing-plans).

## Table of contents

1. [Goal and scope](#1-goal-and-scope)
2. [The metaphor and the model](#2-the-metaphor-and-the-model)
3. [Architecture and components](#3-architecture-and-components)
4. [Data flow and state](#4-data-flow-and-state)
5. [Gestures, zoom, and face-fix](#5-gestures-zoom-and-face-fix)
6. [The frosted live-viewfinder backdrop](#6-the-frosted-live-viewfinder-backdrop)
7. [Theme and copy](#7-theme-and-copy)
8. [Out of scope (slices 2 and 3)](#8-out-of-scope-slices-2-and-3)
9. [Testing](#9-testing)
10. [Decisions recorded here](#10-decisions-recorded-here)

## 1. Goal and scope

Replace the Mode A post-shutter review screen with the **Light Table**: a persistent, pocket-backed table of film frames over a frosted live viewfinder, driven by 2-axis gestures, where keeping a photo *marks* it and **Develop** turns the marked keepers into prints in Apple Photos.

**Slice 1 is the static surface.** It is a real, usable Light Table — correct behaviour and the full film-frame look — but **without the motion**: no power-on activation sequence, no cut-and-shred physics, no grease-pencil draw-on, no develop flourish. Those are slice 2. Slice 1 reuses the existing pinch-zoom and manual face-fix untouched.

**In scope:** the persistent session model on the pocket store; 2-axis gestures (keep / cut+shred / page); the negative-trim film frame; the frosted live-viewfinder backdrop; the light switch (persist) and **Develop** (commit to Photos); the shred undo window; reuse of zoom + face-fix wired to the store; launch reconciliation.

**Out of scope:** all animation/choreography (slice 2); the film-number scrubber styling, the stale-frame nudge, Reduce Motion, and Mode B parity (slice 3). Mode A only — Mode B import has no flow in the app yet.

## 2. The metaphor and the model

The Light Table is the backlit glass photographers lay negatives on to review them. The model has exactly two committing-or-persisting verbs, and they are kept metaphor-true:

- **The light (power on / off)** is just the backlight. Turning the table off **develops nothing and files nothing** — every frame stays on the table exactly as left (marked keepers and undecided alike), lit again next time. This is the persistence, and it reads true: lights off is not pictures gone.
- **Keep (grease pencil)** marks a negative as a keeper — a reversible chinagraph mark. It does **not** write to Photos.
- **Cut + shred** discards a negative — crypto-shred (unrecoverable), behind a brief undo window.
- **Develop** is the only act that produces photos: it sends the grease-penciled keepers to Apple Photos (negatives become prints), then those frames leave the table; undecided frames stay.

This supersedes #153's earlier "switch-off = commit" wording. Switch-off (the light) now only powers down; **Develop** is the commit. One honest divergence from a real darkroom, recorded as a deliberate privacy choice: **once a frame is developed we do not keep its negative** — the obscured print is in Photos and the encrypted original is crypto-shredded (data-minimisation; we do not hoard originals we no longer need). Real darkrooms keep the negative; we do not. This is a good line for the privacy story.

**Develop maps exactly onto the store's existing `commit(using:)`** — no crypto or store-contract change; only the name and the UI control are new.

## 3. Architecture and components

The Light Table replaces the in-memory, empties-on-save `ReviewQueue` (superseded for this path) with a persistent session over the pocket store, while reusing the existing card-rendering, zoom, and marker-editing views.

**New:**

- **`LightTableSession`** (`@MainActor`, `ObservableObject`) — the table's model, backed by `EncryptedPocketStore`. Owns `[LightTableFrame]` (id, render `CGImage`, state `undecided | stamped`, faces) and a current index. Operations: `load()`, `keep(id)` / `unkeep(id)`, `requestShred(id)` (starts the undo window) / `confirmShred(id)` / `cancelShred(id)`, `develop()`, plus the read side for the view. It translates the store's `PocketItem` to `LightTableFrame` and back. It does **not** itself power the table on/off — that is view presentation.
- **`LightTableView`** — the surface (reworked from `ReviewView`): the frosted backdrop, the floating plate, the negative trim, paging, the 2-axis gesture layer, the light-switch control, the **Develop (N)** control, and the shred-undo affordance. Hosts the existing `ZoomableImageView` + `MarkerAnnotationView` for inspect/face-fix.
- **`NegativeTrimFrame`** — a SwiftUI view: black filmstrip rebate top and bottom with clear sprocket holes and a frame-number strip. Static (the rebate is the same north/south region as the frosted bands). Drops away when zoomed past fit.
- **`FrostedViewfinderBackdrop`** — composites the live frame the app already publishes (`ViewfinderModel.displayImage`) behind the plate, blurred, with the soft backlit-glass edge glow top and bottom. (See §6.)

**Two small store additions (foundation extension, test-first like the rest):**

- Promote `decryptOriginalForTesting(_:)` to a real `decryptOriginal(_ id:) throws -> CGImage` — face-fix needs the original on demand.
- Add `update(_ id:, render:, faces:) throws` — after a face-fix, re-encrypt and persist the corrected render + faces for that frame.

**Reused unchanged:** `ZoomableImageView` (native pinch/pan), `MarkerAnnotationView` + `ManualFaceCapture` (manual face-fix), `ReviewGeometry` / `ScrollTransform` (coordinate maths), `PhotoLibrarySaver` (the `PhotoSaving` the store's `commit`/Develop calls).

**Type bridging:** the store's `FaceRecord` (rect, isMatch, isHidden, source `String`, shape `String`) maps to/from the UI's `ReviewFace` (enum `source`/`shape`). A single bridging helper owns that mapping.

## 4. Data flow and state

- **Capture** (Mode A shutter) → obscure in memory (unchanged) → `store.putUndecided(original:, render:, faces:)` → the frame lands on the table as `undecided`. (Replaces the old `ReviewQueue.enqueue`; the in-memory tray is gone.)
- **Open the table** → `LightTableSession.load()` → `store.loadAll()` → the frames, **surviving app restarts**. The render is the cached obscured image (fast — this is also the data-side of the #166 slow-open fix).
- **Swipe down = keep** → `store.stamp(id)` → state `stamped`, shown as a static chinagraph mark. Reversible: swipe down again / tap the mark → `store.unstamp(id)`.
- **Swipe up = cut + shred** → the frame leaves the strip immediately and a **"shredded — undo"** affordance appears for a few seconds. If untouched, `store.shred(id)` (crypto-shred) fires; if undone, the frame returns. The session holds the pending-shred timer; the store call is only made when the window elapses.
- **Page left / right** → move the current index along the strip (static transition in slice 1).
- **The light switch (power off)** → dismiss the Light Table. No store call — every state is already persisted (stamps/shreds are journal mutations as they happen). Reopening shows the table exactly as left.
- **Develop (N)** → `store.commit(using: PhotoLibrarySaver())` → each stamped frame's render is written to Apple Photos, its original crypto-shredded; undecided frames stay; developed frames leave the table. `N` is the current keeper count; the control is disabled at zero.
- **Launch** → `store.reconcile()` wired into app start, before the table can open.
- **Face-fix** (see §5) → `store.decryptOriginal(id)` → edit via existing markers → re-obscure → `store.update(id, render:, faces:)`.

State that is purely the view's (not persisted): the current index, the zoom state, and the pending-shred timer.

## 5. Gestures, zoom, and face-fix

**At fit (the 2-axis model):** vertical swipe = keep (down) / cut+shred (up); horizontal swipe = page. This replaces the current 4-direction triage (up=skip, down=discard, left=save, right=undo). The retired directions map cleanly into the new model: **skip** is just leaving a frame undecided (it persists); **save** becomes keep; **undo** becomes un-keep (for stamps) and the shred undo window (for discards). Threshold and simultaneous-gesture handling reuse the existing pan recogniser tuning.

**Zoom (reused unchanged):** pinch / double-tap enters inspect; the **negative trim drops away** at any zoom past fit (full-bleed inspect), and returns on zoom-out. Triage swipes stay gated off while zoomed (as today). Manual face-fix — adding/moving/removing a blur via the existing markers — works on a persisted frame: the session decrypts the original on demand, the existing editing runs, the frame is re-obscured, and `store.update(...)` persists the corrected render + faces. No degradation from the live path, because the store kept the original.

## 6. The frosted live-viewfinder backdrop

The app already samples and publishes the live frame as `ViewfinderModel.displayImage: CGImage?`. The Light Table composites that image behind the plate and frosts it (blur + slight brightness/desaturation), with the backlit-glass edge glow at top and bottom — the frosted region is simply the live feed showing past the plate edges. For Mode A the feed keeps updating live behind the plate. This avoids any presentation surgery: rather than an opaque full-screen cover with nothing behind it, the Light Table renders over the viewfinder scene (the live frame is drawn behind the plate within the surface). Mode B (no camera) would bring the session up purely for this backdrop — deferred to slice 3.

Performance note: the backdrop is a single blurred image layer, cheap; it must not compound with the obscure-render cost (#166), which the cached-render display already removes from the open path.

## 7. Theme and copy

**Theme.** Introduce a single **chinagraph** token (`#E11D2A` red — explicitly **not** coral `#FF6B35`) for the keep mark. It is the only accent on the Light Table. The legacy coral `brandAccent` is removed from the review surface here, carrying #135's "drop coral" forward for this screen — per the rule that the triggering feature ships its own brand update. The chinagraph red is a single *marking* colour for "keep" only (discard is a motion, not a competing colour), so it is not red-bad/green-good colour-coding — the carve-out Carl approved in #153.

**Copy** (feature-owned, plain and honest):

- The keep-doesn't-save-now reality: e.g. *"Kept photos go to your library when you develop the table."*
- The develop-and-forget line: e.g. *"Develop sends your keepers to Photos, then forgets the originals."*
- The shred warning is carried by the undo affordance, not a dialog.

These are recorded here as the feature's copy; final wording is a brand-voice pass, but the claims are fixed.

## 8. Out of scope (slices 2 and 3)

**Slice 2 — the motion:** the 3-beat power-on activation (backlight on → film lays down → plate lifts); cut + 16-strip shred terminating **at the table (plate) edge** — the real build-291 bug, which the mockup gets right; the grease-pencil draw-on for keep; a develop flourish (negative → print); the close/reverse animations. Built on the static surface this slice delivers.

**Slice 3 — polish and parity:** the film-number rebate as the triage position indicator (replacing the plain scrubber); the bounded-with-a-nudge "these have been waiting" prompt (`store.staleItems`); Reduce Motion fallbacks; Mode B parity (bring the capture session up for the backdrop on import).

## 9. Testing

- **`LightTableSession`** is pure model logic over the store and is unit-tested with the in-memory store fake (as the store suite is): keep/un-keep, shred-with-undo (confirm vs cancel), develop (keepers to the fake saver + leave the table; undecided stay), load/persistence across instances, and the face-fix update round-trip.
- The two new store methods (`decryptOriginal`, `update`) get their own tests (round-trip; update changes what `loadAll` returns).
- The view, gestures, backdrop, and zoom/face-fix integration get device QA (numbered test list on install), since they are UIKit/SwiftUI and camera-bound.

## 10. Decisions recorded here

- **Two metaphor-true actions:** the light switch persists (no commit); **Develop** is the only commit (keepers → Photos, originals shredded, developed frames leave the table). Supersedes #153's "switch-off = commit."
- **Cut + shred has a brief undo window**; the actual crypto-shred is deferred until it elapses.
- **Keep no longer writes to Photos immediately** — keepers reach the library only on Develop.
- **The store gains `decryptOriginal` and `update`**; `commit` is reused as Develop unchanged.
- **One chinagraph token; coral leaves the review surface** (carries #135 forward here).
- **Slice 1 is static**; motion and polish are slices 2 and 3. Mode A only.
- No protocol/crypto change: persistence and crypto-shred are already specified in ADR-0006 / PROTOCOL §8.8–§8.9; the undo window only defers *when* the existing `shred` is called.
