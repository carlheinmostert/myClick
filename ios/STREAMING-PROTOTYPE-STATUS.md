# myClick Streaming — UI prototype status

## TL;DR

It builds, launches on the iPhone 17 Pro simulator, and **both** surfaces render and respond to their
core gestures. This is a **throwaway, dev-gated, mock-data SwiftUI prototype** so you can feel the design
on the phone before any of the protocol-gated crypto/relay work begins. No crypto, no relay, no Supabase,
no networking — nothing here touches the real Light Table, camera, or capture pipeline.

## Table of contents

1. [How to launch it](#how-to-launch-it)
2. [What works](#what-works)
3. [What is stubbed or rough](#what-is-stubbed-or-rough)
4. [Files added](#files-added)
5. [Screenshots](#screenshots)
6. [Commit](#commit)

## How to launch it

Scheme **MyClick**, Debug config, iPhone 17 Pro simulator. The prototype is reached the same way every
other dev rig is — a `#if DEBUG` + launch-argument gate in `MyClickApp.rootView` that swaps in the
prototype root instead of the camera scene (the camera scene fatal-errors on a camera-less sim).

From `ios/`:

```
xcodegen generate          # the .xcodeproj is generated + git-ignored; new files need this first
# build to the iPhone 17 Pro simulator (XcodeBuildMCP build_sim, or xcodebuild), then:
xcrun simctl launch <booted-sim-id> camera.myclick.ios.dev -StreamingPrototype
```

Launch arguments:

- `-StreamingPrototype` — lands on a **chooser** with two buttons (Publish / Stream).
- `-StreamingPublish` — jumps straight into the Publish (Light Table) surface.
- `-StreamingStream` — jumps straight into the Stream (receive) surface.

The bundle id on a Debug build is `camera.myclick.ios.dev` (the `.dev` flavour). Tap a chooser card to
open a surface; the back chevron (top-left) returns to the chooser.

## What works

### Publish — Light Table (`PublishPrototypeView`)

- **One large photo, page sideways.** Horizontal drag pages through the mock captures (pager dots show
  position). Verified.
- **Destination bands along the bottom = the photo's contributing Clicks + a My Photos band.** The bands
  are **contextual** — only this photo's contributing Clicks appear, plus My Photos. Verified across a
  single-Click photo, a multi-Click photo, and a zero-Click photo.
- **Arming lives on the bands.** The strictly-highest-coverage contributing Click is **pre-armed** (white
  border + filled dot); an exact top-coverage tie arms nothing; My Photos is off by default. Tap a band to
  arm/disarm. The armed set is per-photo and re-derived on every page (never inherited). Verified.
- **One downward flick publishes to every armed band at once** — a glyph (the photo thumbnail) drops into
  each armed band, and the photo **persists** on the table. Verified (screenshot 03).
- **Up-flick = Shred** (removes the capture from the table). Wired; haptic fires.
- **Retract** = tap a deposited glyph in a band to pull it back out. Wired.
- **Fail-loud:** a downward flick with nothing armed does **not** publish — the photo springs back (a short
  bounce), a single rejection haptic fires, and a "Pick a stream to publish to" caption flashes. Verified
  the no-op (nothing published); the caption is a 1.9s toast that fades faster than the screenshot
  round-trip can reliably catch, so it does not appear frozen in a still.
- **Zero-Click photo** shows only the My Photos band + an inert dashed **"No Click to publish into"**
  placeholder. Verified (screenshot 05).

### Stream — receive (`StreamPrototypeView`)

- **Vertical scrolling feed, newest at top, scroll down = older**, with day dividers. Verified.
- **Left-edge timeline spine as a coverage heatmap** — one band per photo, **bright = unseen, dim = seen**
  (brightness, not colour). As photos dwell in the viewport (~400 ms) they are marked seen and the spine
  cools. Day ticks (T / Y). A **draggable scrubber** handle. Verified rendering + cooling; the scrubber is
  draggable.
- **Pinch zoom-out ladder** (feed → ~5-min → ~30-min → day): photos in the same time bucket sit side by
  side (earliest-left), each cluster labelled with its time-range + count, with a "+N" overflow. The
  by-day level is tiny thumbnails, a day at a glance. Verified all four levels (screenshots 07/09/10).
  **The pinch gesture itself is real `MagnificationGesture` code**, but the simulator driver can't
  synthesize a two-finger pinch, so I verified the levels via the on-screen zoom-readout pills (which I
  added as a tap fallback that drives the exact same state). On a real device the pinch will work.
- **Floating Action toolbar** (the FloatingToolPill analogue): on-screen, tools visible, draggable by its
  grip (clamped on-screen). A single tap selects a photo and binds the toolbar. Offers **Download** and,
  on the **Outbound** side only, **Retract** (dimmed/disabled on Inbound). Both use a **two-tap
  arm-confirm** (first tap → "confirm?" + lit border + 2.6s timeout; second tap commits). Verified
  selection, the Inbound (Retract dimmed) and Outbound (Retract enabled) states, and the arm tap.
- **Outbound | Inbound toggle** + per-Click **filter pills**. Verified both directions; the Outbound spine
  is uniformly dim (it measures time-to-expiry, not seen — per spec).
- **New arrivals appear at the top** via the "+" button without a scroll jump. Verified a fresh photo lands
  at the top of the feed.

## What is stubbed or rough

- **Mock data only** — no crypto, group keys, relay, networking, or Supabase. All in-memory.
- **Pinch is real code but un-driveable by the sim** — see above; verify on a device. The zoom-readout
  pills drive the same state so the four levels are all reachable on the sim.
- **The status toast** on both surfaces is a 1.9s fade; it fires correctly but is timing-sensitive to
  catch in a still screenshot.
- **Retract-from-band on the Publish side** is a tap on the deposited glyph (kept simple); the spec frames
  it as "drag the glyph back out of the band." A tap is the prototype's stand-in for that inverse gesture.
- **Drag-to-publish-into-a-specific-band** (Variant B in the old HTML) is intentionally not built — the
  locked verdict is Variant A (arm-the-bands + one flick), which is what this implements.
- **Scroll-fraction → spine handle coupling** is approximate (the feed's content height isn't threaded
  precisely), so the scrubber position is a feel-right estimate rather than pixel-exact. Good enough for
  the prototype; not load-bearing.
- **Selection persists across an Inbound/Outbound switch** (a minor artifact) — the toolbar can briefly
  show a context from the other side until you tap a new photo. Harmless.
- **The Publish-side photo doesn't visually animate the glyph "dropping" into the band** — the glyph
  appears with a scale/opacity transition, but there's no flight path from photo to band. Animation
  finesse was explicitly secondary.

## Files added

All additive, all `#if DEBUG`-gated, all under one new group. The existing app is unchanged except for a
single new `else if` branch at the top of `MyClickApp.rootView`'s `#if DEBUG` rig chain.

- `ios/MyClick/StreamingPrototype/StreamingPrototypeRig.swift` — the launch-arg gate + chooser root.
- `ios/MyClick/StreamingPrototype/StreamingPrototypeModel.swift` — palette, mock scene/face views, and the
  two in-memory models (`PublishModel`, `StreamModel`).
- `ios/MyClick/StreamingPrototype/PublishPrototypeView.swift` — the Publish (Light Table) surface.
- `ios/MyClick/StreamingPrototype/StreamPrototypeView.swift` — the Stream (receive) surface.
- `ios/MyClick/MyClickApp.swift` — one added `else if StreamingPrototypeRig.isActive { … }` branch.

## Screenshots

In `ios/StreamingPrototype-shots/`:

- `01-chooser.png` — the two-surface chooser.
- `02-publish-bands.png` — Publish: one large photo, Family band pre-armed, My Photos off.
- `03-publish-flick-result.png` — after a downward flick: a glyph dropped into the Family band ("1 shared").
- `04-publish-multiclick.png` — a multi-Click photo (Family + Class 3B), Family pre-armed as highest coverage.
- `05-publish-zeroclick.png` — a solo photo: only My Photos + the inert "No Click to publish into" placeholder.
- `06-publish-failloud.png` — the no-op flick (nothing published; photo sprang back).
- `07-stream-feed.png` — Stream feed: heatmap spine, big photos, toolbar, filter pills, zoom readout.
- `08-stream-toolbar-selected.png` — a selected photo + the bound Action toolbar (Download on, Retract dimmed).
- `09-stream-5min-clusters.png` — the 5-min cluster level (the pool burst as one labelled row).
- `10-stream-day-level.png` — the by-day level (tiny thumbs, "+N" overflow).
- `11-stream-outbound-retract.png` — Outbound side, "YOURS" tags, Retract now enabled.
- `12-stream-retract-armed.png` — Retract two-tap arm-confirm.
- `13-stream-new-arrival.png` — a fresh photo added at the top of the feed.
- `stream-demo.mp4` — a short screen recording of the Stream surface (scroll + zoom ladder).

## Commit

Branch `feat/streaming-ui-prototype` (based on `origin/staging`). Pushed to origin for off-machine backup.
**Not merged. No PR.** See the commit SHA in the session report.
