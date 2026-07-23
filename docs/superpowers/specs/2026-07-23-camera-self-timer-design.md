# Camera self-timer — design spec

*Status: approved by Carl 2026-07-23 via design workshop on workline AQ (`feat/minor-camera-features`). Interactive mockup: [camera-self-timer-ft-mockup.html](../../mockups/camera-self-timer-ft-mockup.html). Icon approach locked: **D · Clock hand**.*

## Table of contents

1. [Purpose](#1-purpose)
2. [Locked decisions](#2-locked-decisions)
3. [Floating toolbar](#3-floating-toolbar)
4. [L1 icon (approach D)](#4-l1-icon-approach-d)
5. [L2 menu](#5-l2-menu)
6. [Shutter and countdown](#6-shutter-and-countdown)
7. [Per-mode behaviour](#7-per-mode-behaviour)
8. [Cancel and reset rules](#8-cancel-and-reset-rules)
9. [Architecture sketch](#9-architecture-sketch)
10. [Out of scope](#10-out-of-scope)
11. [Device test checklist](#11-device-test-checklist)

## 1. Purpose

Parents and school photographers often need a short delay before the shutter fires — selfies with kids, group shots where the photographer joins the frame, or a beat to settle. myClick has no self-timer today. This feature adds a **viewfinder floating-toolbar (FT) Timer** with 0 / 3 / 5 / 10 second delays, a glanceable L1 reminder when armed, and a large countdown over the shutter before capture.

Privacy posture is unchanged: the timer only delays *when* the existing shutter path runs. Recognition, obscuring, and on-disk rules are untouched.

## 2. Locked decisions

| Topic | Decision |
| --- | --- |
| L1 placement | Always on L1, **immediately left of Capture mode** |
| L2 options | **0s** (off/reset), **3s**, **5s**, **10s** |
| L2 dismiss | Tapping **any** L2 option sets the value and **closes L2** |
| L1 icon | Approach **D · Clock hand** — hand angle encodes delay; yellow badge shows `3` / `5` / `10` when armed |
| Modes | **Photo, Video, and Live** |
| Countdown chrome | **Number only** — large digit above the shutter, light viewfinder dim; no ring, no tick sound |
| Cancel | **Tap anywhere on the viewfinder** cancels; no capture |
| After successful fire | Delay **resets to 0s** |
| After cancel | Delay **stays armed** |
| Video stop | While recording, shutter **stops immediately** (timer ignored) |

## 3. Floating toolbar

Add a **Timer** branch to the viewfinder FT composition (`PillChromeBuilders.viewfinder`):

- **L1 order (relevant):** … Misc · **Timer** · Capture mode …
- Timer is **always** an L1 chip (not Misc-only, not promote-when-armed).
- Opening Timer shows the L2 row; opening another branch closes Timer L2 (existing exclusive-L2 behaviour).

## 4. L1 icon (approach D)

Custom timer glyph (not a stock SF Symbol alone), drawn in the same spirit as `ShutterModeIcon`:

- **Face:** classic timer / stopwatch outline (body + top button).
- **Hand:** angle encodes armed delay:
  - **0s (off):** hand at rest (≈12 o'clock), reduced opacity; **hollow** chip well; **no badge**.
  - **3s:** hand ~45° from 12.
  - **5s:** hand ~120° from 12.
  - **10s:** hand ~240° from 12.
- **Badge (armed only):** small yellow corner badge with the digit `3`, `5`, or `10` — glanceable reminder without reading the hand.
- **Well state:** armed → filled well (same language as other “on” L1 chips); branch open → accent open well (existing FT open-branch chrome).

Reference frames for all four states live in the mockup approach strip (**D · Hand**).

## 5. L2 menu

Four `PillL2Tile`-style tiles:

| Tile | Caption | Status | Effect |
| --- | --- | --- | --- |
| Off | `Off` | `reset` | Sets delay to **0s**, closes L2 |
| 3s | `3s` | `delay` | Sets **3**, closes L2 |
| 5s | `5s` | `delay` | Sets **5**, closes L2 |
| 10s | `10s` | `delay` | Sets **10**, closes L2 |

Each tile shows the matching D-hand glyph (Off = rest hand; armed tiles show hand + badge). The currently selected delay is the selected L2 tile.

## 6. Shutter and countdown

### Idle (delay = 0)

Shutter behaves exactly as today — immediate Photo / Live capture or Video start/stop.

### Armed (delay ∈ {3, 5, 10})

1. User taps shutter.
2. L2 (if open) closes.
3. Countdown overlay appears:
   - Large digit **above the shutter** (not enrolment-style dead centre).
   - Light dim over the viewfinder.
   - Digit starts at the armed value and steps down once per second: `N … N-1 … 1`.
4. At **0**, the overlay dismisses and the **normal shutter action for the current mode** runs.
5. On success, delay **resets to 0s** and L1 returns to the off glyph.

No progress ring. No audible ticks in v1. Soft per-second haptic is optional polish later — not required to ship.

## 7. Per-mode behaviour

| Mode | Armed shutter | At countdown 0 |
| --- | --- | --- |
| **Photo** | Starts countdown | `takeStill` / existing still path |
| **Live** | Starts countdown | Existing Live Photo capture path |
| **Video (not recording)** | Starts countdown | **Start** recording |
| **Video (recording)** | Timer ignored | **Stop** recording immediately |

Live’s own short paired-movie length is unchanged; the self-timer only delays the *start* of that capture.

## 8. Cancel and reset rules

| Event | Capture? | Armed delay after |
| --- | --- | --- |
| Countdown reaches 0 → fire succeeds | Yes | **0s** (reset) |
| Tap viewfinder during countdown | No | **Unchanged** (stays 3/5/10) |
| User picks **0s** in L2 | n/a | **0s** |
| App backgrounds / leaves viewfinder mid-countdown | No | Cancel countdown; **keep** armed delay (same as cancel) |
| Flip camera mid-countdown | No | Cancel countdown; **keep** armed delay |

Shutter taps during an active countdown do **not** re-fire or re-arm; only viewfinder tap cancels. (If product later wants “shutter cancels,” that is a deliberate change — not this spec.)

## 9. Architecture sketch

Build-facing seams (names indicative; match existing FT / viewfinder patterns):

- **`SelfTimerDelay`** — `enum` / value type: `off`, `three`, `five`, `ten` (raw seconds 0/3/5/10).
- **Session state** on the viewfinder model (or adjacent `@Observable`): current delay, whether countdown is active, remaining seconds. **Not** persisted across app launches in v1 — cold start = off.
- **FT wiring** in `PillChromeBuilders.viewfinder`: Timer L1 + L2 tiles; L1 glyph reads current delay.
- **Countdown overlay** in `ViewfinderView` (or a small dedicated view): digit + dim; hit-testing so viewfinder taps cancel while chrome (FT, shutter) keeps its own targets — shutter during countdown is inert; FT remains usable to change delay only when not counting (or closes / ignores — prefer: countdown blocks FT interaction until cancel/fire).
- **Shutter gate** in `ViewfinderModel.shutterPressed()` (or immediately inside): if armed and not recording-stop, begin countdown instead of calling `CaptureModeRouting` action; on completion call the same action path as an immediate press.
- **Tests:** pure delay/countdown state machine (arm, tick, fire-reset, cancel-keep); FT composition visibility; Video-recording bypass.

## 10. Out of scope

- Custom delays other than 0/3/5/10.
- Tick sounds, voice countdown, or LED/flash blink during countdown.
- Persisting the armed delay across app launches.
- Intervalometer / burst-every-N-seconds.
- Front-camera-only defaults or auto-arm on flip.
- Changes to enrolment get-ready countdown or video distribution-cap HUD (unrelated timers).

## 11. Device test checklist

1. L1 Timer sits left of Capture mode; off glyph has no badge.
2. Open L2 → pick 5s → L2 closes; L1 shows hand + `5` badge.
3. Pick 0s → L1 returns to off.
4. Photo + 3s → shutter → `3…2…1` above shutter → still captures → L1 resets to off.
5. Mid-countdown, tap viewfinder → no capture; L1 still shows armed delay.
6. Live + 5s → countdown then Live capture; resets to off.
7. Video + 10s → countdown then recording **starts**; stop is immediate with no countdown.
8. Switch Capture mode while armed → delay remains until fire or manual 0s.
9. Background during countdown → no capture; delay still armed on return.
