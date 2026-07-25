# ADR-0026: Mode B Import Is An Attended Filling Grid

## Table of Contents

1. [Status](#status)
2. [Context](#context)
3. [Decision](#decision)
4. [Required behaviour](#required-behaviour)
5. [Out of scope](#out-of-scope)
6. [Provenance](#provenance)

## Status

Accepted, 2026-07-01. Carl chose F17 option B: implement the Mode B bulk-import flow as proposed here.

Amended 2026-07-09: pre-import warm-up panel (roster / face model / Vision pipeline) may show a traditional progress bar *before* the attended grid appears. That panel is the door into attended import, not a replacement for per-photo cell progress.

## Context

Mode B is the import path for externally-taken school or family photo batches: DSLR shoots, AirDrop deliveries, WeTransfer folders, and similar sources. A realistic school batch can be hundreds of photos, so the import cannot decode the whole selection up front, cannot leave the user guessing, and cannot pretend the work is an instant background task.

The older unblocking idea made the import feel like it had disappeared into the app, while a separate modal or blank progress scrim would hide the very surface the user needs to trust: the Light Table filling with sealed, obscured photos.

The first photo of a batch also used to absorb one-time cold starts (Click roster resolve, MobileFaceNet load, Vision / Core Image compile) into a silent stall on cell 1. That cold work is batch setup, not per-photo progress, and belongs in a short pre-progress surface before the grid.

## Decision

Mode B bulk import is a foreground, attended operation. The user remains in the Light Table import surface until the batch completes or they cancel it.

**Before the grid:** a short warm-up panel may run with stage text and a traditional determinate progress bar while the app loads the Click roster, prepares the on-device face model, and warms Vision / obscuring. Cancel during warm-up stops with nothing sealed.

**During the batch:** the Light Table grid itself is the progress surface. Each photo is decoded, recognised, obscured, sealed into the encrypted pocket, and appended to the open Light Table as soon as that photo finishes. The batch should visibly fill cell-by-cell; it must not wait until the end and dump the whole batch at once. As pictures appear, their appearance implies actual progress.

Do not show a top/global progress bar *during* the per-photo import, and do not show top text such as `4 of 24 processed`. Progress belongs to each picture cell, shown around the edge of that picture while it is being processed. The only persistent chrome alongside the grid is a Cancel control and failure reporting when relevant. Do not add a separate blocking scrim, blank modal progress sheet, or hidden background queue as the primary progress UI for the batch itself.

The attended import screen is optimized for this one job. During the import, the stream section is not visible.

## Required behaviour

- Import source pickers return lightweight handles and decode lazily; at most one full-resolution original is resident at a time.
- After the picker returns, warm-up stages (roster, face model, pipeline) may run with honest stage copy and a determinate bar before the filling grid appears.
- The importer processes one image at a time and appends each sealed result to the open Light Table immediately.
- Each picture/cell shows progress around the edge of the picture while it is active. Finished pictures remain visible in the grid.
- The grid is scrollable. For long batches, it should keep the active work area visible instead of leaving the user at the top of an old section.
- The stream section is hidden while attended import is in flight (including warm-up).
- Progress advances per attempted image, including fail-closed skips, without relying on a global `N of N` header during the grid phase.
- Failures are visible in cell-level or adjacent error reporting and are never silent. A failed image must not write an unobscured original.
- Cancel during warm-up stops with nothing sealed. Cancel during the batch is finish-current-then-stop. Already-sealed photos stay on the table.
- The app keeps the import attended: the user should not navigate away from the Light Table import surface while the batch is in flight.
- Long batches keep the screen awake and have defined short-background behaviour, with a best-effort checkpoint so sealed photos are not re-imported after an interruption.

## Out of scope

This ADR does not change the Mode B privacy posture: myClick does not keep a copy of the imported original after processing, and unrecognised-face embeddings remain in memory only. It also does not change the protocol spec or the public "what we store" promise.

## Provenance

Imported from the Light Table layout wave transcript, F17 / Mode B import posture. Carl asked for the options on 2026-07-01 and then chose option B: keep the spec posture where the import is foreground/attended and the Light Table grid fills cell-by-cell as photos are processed.

Amended 2026-07-09 from the light-board import-speed workline: surface cold-start warm-up as a pre-progress panel before the attended grid.
