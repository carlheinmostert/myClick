# Bean handle placement: draggable, edge-locked, per-surface

Design spec, agreed with Carl 2026-07-16. The bean edge handles (`PeanutHandle`) currently sit at the vertical centre of each screen edge, where they are frequently in the way — most acutely on the Stream. This spec repositions them and makes their position user-controllable and remembered per surface.

## Table of Contents

1. [Problem](#problem)
2. [Behaviour](#behaviour)
3. [Interaction with existing state](#interaction-with-existing-state)
4. [Implementation notes](#implementation-notes)
5. [Decisions](#decisions)
6. [Status](#status)

## Problem

The bean handles are the pill/peanut-shaped edge affordances that expose the depth-based navigation routes (the ring, bean handles, and floating tool pill are one system — see `help-contract.yaml`). Today each `PeanutHandle` is pinned to its screen edge at the vertical centre (via `alignment` in `RingNavShell`), so it floats halfway up the screen. Halfway is exactly where content and gestures are busiest, so the handles nag — especially on the Stream grid.

## Behaviour

1. **Default position: 30% up from the bottom**, on every surface (Stream, Light Table, Camera). This drops the handles into the lower third, clear of the working area.
2. **Draggable.** The user can grab a handle and move it.
3. **Locked to the edge.** Horizontal position is fixed to the screen edge; only the vertical position changes. A handle can never be pulled inward off its edge.
4. **Position persists.** Wherever a handle is dragged, it stays across sessions.
5. **Per-surface and per-edge, independent.** Every handle has its own remembered height — Stream-left, Stream-right, Light-Table-left, Light-Table-right, Camera-left, Camera-right are all independent. Dragging one never moves another.
6. **Free vertical slide** (any height along the edge), not snapping to fixed stops. The 30% position is the reset baseline.
7. **Reset to default.** Double-tapping a handle snaps it back to 30% — a cheap recovery if one is dragged somewhere awkward.

## Interaction with existing state

No left-edge collision with the spine. The beans already hide whenever the spine is operated: `streamBeansHidden` is `true` when `peekedID != nil`, `streamFocusActive`, or the spine is visible AND expanded (`syncStreamBeansHidden`, `StreamViewModel` ~905-908). The "cutter slider" is that expanded spine — the moment it opens, the beans are gone, so a left-edge handle and the spine never occupy the edge at once.

## Implementation notes

- The handles are `PeanutHandle` views composed in `RingNavShell` (leading/trailing per destination). The vertical anchor moves from centre to a 30%-from-bottom default.
- Add a vertical `DragGesture` that translates the handle along the edge only (clamp X to the edge, clamp Y to the on-screen range), updating a per-handle offset.
- Persist each handle's normalised vertical position keyed by `surface + edge` (e.g. via the settings store / `AppStorage`), so the six positions are independent and durable.
- Double-tap gesture resets the handle's stored position to the 0.30 baseline.
- Respect the existing hide path (`streamBeansHidden` and its peers) unchanged — a dragged handle still hides when the cutter/spine, peek, or Focus is active.

## Decisions

- 30% is measured **from the bottom** (lower third). Confirmed with Carl.
- Left and right handles are **independent**. Confirmed with Carl.
- **Free slide** (no snap stops) with 30% as the reset baseline; **double-tap** resets. Proposed defaults, accepted.

## Status

Design locked 2026-07-16 (mockup approved). Build pending Carl's go. Code will touch `RingNavShell` / `PeanutHandle` and the settings/persistence store; lands on the active Stream-chrome branch or its own feature line per the workline decision at build time.
