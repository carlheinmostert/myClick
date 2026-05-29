# Review Screen — design spec (Slice 1.5, step B)

*Status: approved by Carl 2026-05-29 via a visual-companion design workshop (mockups persisted under `.superpowers/brainstorm/`, gitignored). This is the human-backstop review surface for the rigorous capture pipeline. Builds on [2026-05-29-rigorous-capture-pipeline-design.md](2026-05-29-rigorous-capture-pipeline-design.md). The review screen is the make-or-break UX of the product, so it is designed to production quality.*

## Table of contents

1. [Purpose](#1-purpose)
2. [Flow: shoot fast, review the batch](#2-flow-shoot-fast-review-the-batch)
3. [The review card](#3-the-review-card)
4. [Gestures](#4-gestures)
5. [Fixing the machine: tap a face](#5-fixing-the-machine-tap-a-face)
6. [Animations](#6-animations)
7. [Next-card advance: two styles behind a toggle](#7-next-card-advance-two-styles-behind-a-toggle)
8. [Architecture](#8-architecture)
9. [Privacy](#9-privacy)
10. [Out of scope / open for the build](#10-out-of-scope--open-for-the-build)

## 1. Purpose

After the rigorous capture pipeline processes a photo (detect → embed → match → obscure non-matched faces), the result must pass a **human check** before it reaches the Photos library. The review screen is that check, and it is the emotional core of the app: a parent decides here whether the app "gets it." It must feel fast, delightful, and trustworthy — gesture-driven triage, not a chore.

## 2. Flow: shoot fast, review the batch

Chosen over "review every shot" (interrupts shooting) and "auto-save, review optional" (photo reaches the library before any human check). The flow:

1. Shutter fires; the camera stays responsive (the async pipeline from step A). The user keeps shooting.
2. Each shot is processed and lands in a **private in-app review tray** — it does **not** touch the Photos library yet.
3. A badge ("N to review") surfaces the tray from the viewfinder.
4. The user opens the tray and reviews the batch as a swipeable card stack.
5. Only photos the user **saves** are written to Photos. Nothing reaches the library unreviewed.

This is the load-bearing privacy promise as a flow: **nothing unchecked reaches your library.** It changes the step-A behaviour (which auto-saved): the pipeline's output now goes to the tray, not straight to Photos.

## 3. The review card

A full-bleed photo, one at a time, with:
- **Detected faces marked:** non-matched faces shown obscured (frosted); enrolled/kept faces given a subtle positive indicator (e.g. a soft green ring).
- **A trust chip** (top-left): "N hidden · M of yours kept" — the at-a-glance "this is safe" cue.
- **A batch counter:** "Photo X of N".
- **Exit** affordance: leave review anytime; un-swiped shots stay in the tray.

## 4. Gestures

Direction, motion, and target all point the same way — the gesture, the card's exit, and the on-screen destination agree.

- **Swipe left → Save to Photos.** The photo folds/collapses with a green "kept" tint and files **left into a folder**. The obscured photo is written to the library.
- **Swipe down → Discard.** The photo pixelates in place, then the blocks **pour down into a trash can at the bottom** and dissolve. Destroyed; nothing is ever written. (Bin = down, the conventional direction.)
- **Swipe up → Skip for later.** Tucked up and to the back of the tray; no commitment. (Direction set; motion/target polished in a later step.)
- **Swipe right → Undo.** Snaps the last dispatched card back (recover a too-fast swipe).
- The card tilts toward the gesture and commits on release past a threshold; the next card peeks underneath throughout. (The earlier big SAVE/DISCARD/SKIP/UNDO drag-cue labels were **removed** — redundant once the directional controls show the map, and the large text read like debug output.)
- **The committed card visibly leaves in the gesture direction** (the queue mutation is deferred until the exit animation completes), then the next card takes centre — the card never snaps back to centre. See §6.
- **Directional controls = the targets:** four subtle controls sit around the card in their swipe directions and are the **visible destination glyphs** — **up = Skip**, **left = Save (folder)**, **down = Discard (trash)**, **right = Undo** — on a black capsule, so the layout teaches the gesture map *and* shows where each action sends the card. They are **all one accent colour** (not per-action colours — that read as immature; placeholder is system orange until the brand key colour is chosen); direction is read from position + glyph + label. They double as **tap targets** (accessibility) and trigger the same actions/animations. They start visible (~0.7 opacity) and **fade to quiet (~0.25) once the user is fluent** (after a handful of cards).

## 5. Fixing the machine: tap a face

The human override. **Tap a face in the photo to toggle its blur** before swiping:
- Reveal yourself (or another enrolled person) if the machine over-hid you.
- Hide a stranger the machine missed.

Tapping directly on the face is the primary interaction; a thumbnail strip of faces is a fallback if faces are too small to hit reliably (decide on-device). The card's obscured rendering updates live as faces are toggled; the trust chip count updates with it.

## 6. Animations

Fast, and **colour-free** — meaning is carried by motion, shape, and position, never by a colour tint/flash (Carl: no colour-coding on the animations). Never block the next card.

- **Discard (down — pour into the bin):** two beats, ~0.46s total (snappy). **Beat 1 (~0.18s):** the sharp photo cross-fades **in place at its current size** into chunky pixel blocks (block size relative to image width, ≈24 across, so the mosaic clearly reads at any resolution). **Beat 2 (~0.28s):** the blocks **pour downward into the trash can at the bottom edge**, converging and dissolving as they land exactly on the trash glyph. Destroyed; nothing written. *Performance:* pre-pixelated **once** (single shared `CIContext`); tiles animate transforms on that one image — never re-pixelating per frame. (Device history: an earlier version floated *up* and dematerialised; reworked to pour *down* so gesture + motion + the bottom trash all agree.)
- **Save (left — fold and file):** the photo **folds/collapses (a fold-down squash) and is filed into the folder glyph** — its centre travels to the actual folder icon and tucks in as it shrinks; the folder bumps to receive it. **No colour.** The reward beat — "your people are safe, and kept." (Device history: an envelope was rejected — it reads as *sending*, the opposite of the keep-it-private promise; and an early 3D rotation read as a door-swivel rather than a fold, so it was replaced by a collapse-and-file that targets the folder.)
- **Skip (up):** the card tucks **up** toward the back of the tray — quiet, no colour fanfare. Direction is set so it matches the up-swipe; the exact motion/target is polished in a later step.

Feasibility: the pixel-shatter is buildable in SwiftUI — a CoreImage `CIPixellate` for the mosaic, then a tile/particle scatter (SpriteKit or a Canvas/TimelineView) for the burst.

## 7. Next-card advance: two styles behind a toggle

How the next photo arrives, built **both ways** behind one clean seam (a `CardAdvanceStyle` the screen reads from a setting):

- **Deck advance (default):** the decided card flies off; the next **rises and brightens into focus** as the single hit target; a receding stack behind shows "more coming." Keeps one calm focal point; fast to sustain.
- **Exposé scroll:** the focus card lifts away, a **strip of upcoming photos scrolls past**, and the next slides up into a focus frame. More cinematic and spatial; more motion per swipe.

This is an **evaluation toggle now** (default Deck), not a committed permanent setting. After device testing it **graduates to a real user setting only if both are genuinely loved**; otherwise the weaker one is cut and the app stays opinionated. The build must keep the advance transition behind a clean interface so either can be slotted in and the toggle is trivial.

## 8. Architecture

New app-target pieces; the live viewfinder, recognition seam, and capture pipeline are reused.

- **`ReviewQueue`** — the private tray. Holds pending review items in memory (FIFO/stack). Each item carries the **in-memory original** plus the per-face decisions (rect, matched/stranger, and any user override). The obscured image is rendered from these on demand (for display and at save), so tap-to-toggle can both add and remove blur. Save → render final obscured → `PhotoLibrarySaver` → drop the item (and its original). Discard/skip handled here.
- **`ReviewView` (SwiftUI)** — the gesture-driven card stack: drag handling + thresholds, the trust chip, tap-to-fix, the discard/save/skip animations, and the next-card advance (via the `CardAdvanceStyle` seam). Reads `AppSettings.cardAdvanceStyle`.
- **`CardAdvanceStyle`** — `enum { deck, expose }`, selected by a lightweight setting (a single toggle for now; no full settings screen needed yet).
- **CaptureProcessor change** — instead of producing a pre-obscured image for immediate save, it produces a review item (original + face decisions) routed to `ReviewQueue`; obscuring becomes a render step from item + overrides. The "Preparing N" indicator and async queue from step A feed the tray.
- **Tray entry point** — a badge/button on the viewfinder ("N to review") opening `ReviewView`.

## 9. Privacy

- **Nothing reaches the Photos library until the user saves it.** The review tray is the human gate.
- **Tap-to-reveal requires the original pixels**, so the tray holds the **unobscured original in memory** through review. It is **never written to disk**, and is **zeroed when the item leaves the tray** (saved or discarded). This is a deliberate, documented extension of the in-memory window (vs. step A, which zeroed the original right after processing) — the "originals never touch disk" guarantee is preserved; only the in-memory lifetime lengthens through review.
- **Discard** destroys the item (original + obscured render) immediately; nothing is written.
- Stranger embeddings remain in-memory-only and discarded after the match decision, as before.

## 10. Out of scope / open for the build

- **Tray persistence across app termination:** v1 keeps the tray **in memory only** — if the app is killed, un-reviewed shots are lost. Acceptable for the spike; revisit (encrypted persistence) later. State this in copy if needed.
- **Bulk actions** (e.g. "save all clean"): not in v1; one-by-one triage is the chosen value. Revisit if a big batch proves tedious.
- **Settings screen:** only the one advance-style toggle for now; no general settings surface yet.
- **Exact tray/grid presentation, the tap-to-fix hit-target (face vs thumbnail strip), drag thresholds, and final animation timings**: captured as intent here; **tuned on device** (these are feel decisions the phone must make, not the mockup).
- The match threshold (~0.30), the live viewfinder, enrolment, backend/crypto/Clicks: all unchanged / separate.
