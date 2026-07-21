# ADR 0026 — Mode B import is a foreground, attended, cancellable batch on constrained devices

*Status: Proposed (2026-06-30). Mode B import today is a synchronous in-app loop with no cancel, no time estimate, no keep-awake, and no defined backgrounding behaviour — which bites on a real 200-photo school batch on an iPhone 12 (A14), the stated device floor. This ADR makes import an explicitly **attended, foreground** operation (not a background or async job): the Light Table filling grid is the canonical progress surface; it shows progress and a **rolling** time estimate (a moving mean of per-image durations times the photos remaining); **cancel** is finish-current-then-stop and non-destructive (each photo is independently sealed to the encrypted pocket as it completes, so a cancelled batch leaves a clean partial result); the screen is kept awake via `UIApplication.isIdleTimerDisabled` set-and-restore in a `defer`; backgrounding is handled with a `beginBackgroundTask` grace window plus resume-from-pocket-journal, with the assertion always ended; failed photos show as error cells rather than aborting the batch. No new persistence model and no protocol or data-flow change (recorded here explicitly as a no-op). Tracks feedback item #19.*

*Correction, 2026-07-21: this ADR's "no-op on the crypto and data-flow contract" finding was wrong at authoring time. Mode B has sealed an encrypted copy of every imported original into the pocket since the importer first shipped (2026-06-22, commit 2cf621d1), eight days before this ADR was written. The operational decisions here stand; the persistence claim does not. Retention is governed by ADR-0005 section 2 as amended.*

*Amended 2026-07-10: the attended/cancellable batch decision is unchanged. The historical phrase "chosen Click's roster" below is superseded for recognition context: Mode B now automatically resolves the signed-in photographer's accepted, premises-scoped `can_capture` union (including unrestricted Clicks) and freezes it at batch start. There is no manual Click picker. Normative mechanism: `myclick-protocol` §7.9, [PR #11](https://github.com/carlheinmostert/myclick-protocol/pull/11).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 Attended and foreground, by design](#21-attended-and-foreground-by-design)
   - [2.2 The Light Table grid is the progress surface](#22-the-light-table-grid-is-the-progress-surface)
   - [2.3 A rolling time estimate](#23-a-rolling-time-estimate)
   - [2.4 Cancel is finish-current-then-stop and non-destructive](#24-cancel-is-finish-current-then-stop-and-non-destructive)
   - [2.5 Keep-awake, set-and-restore](#25-keep-awake-set-and-restore)
   - [2.6 Defined backgrounding behaviour](#26-defined-backgrounding-behaviour)
   - [2.7 Failed photos are error cells, not a batch abort](#27-failed-photos-are-error-cells-not-a-batch-abort)
3. [What does not change](#3-what-does-not-change)
4. [Consequences](#4-consequences)
5. [Affected artifacts](#5-affected-artifacts)
6. [Relates to](#6-relates-to)

## 1. Context

Mode B is the school import path: a batch of externally-taken photos (a DSLR shoot, a WeTransfer delivery) is brought into myClick, processed in-memory against its recognition context, and the obscured output exported — replacing the manual spreadsheet-and-Photoshop workflow schools do today (CLAUDE.md, Mode B import; founding brief). The realistic batch size is large: a school photography session is hundreds of frames, and the device floor is the **iPhone 12 (A14)** — the slowest hardware we promise to support.

Today's importer is a **synchronous in-app loop**: it iterates the picked photos, runs detection / embedding / obscure / seal on each, and returns when done. That is fine for a handful of photos on fast hardware, and it is wrong for the real case:

- **No cancel.** Once a 200-photo batch starts, the user is committed; there is no way to stop a run they started by mistake or that is taking longer than they have time for.
- **No time estimate.** The user sees no indication of how long the batch will take, on a job that can run for minutes on an A14.
- **No keep-awake.** The display can dim and the device can auto-lock mid-batch, which at minimum interrupts the visible progress and risks the run being suspended.
- **No defined backgrounding.** If the user switches apps or the phone locks, there is no grace window and no defined resume — the loop's fate is left to the OS, which is exactly the unattended-job fragility we should not have.

These are not crypto or data-flow problems; the in-memory-process-then-seal pipeline is correct. They are **operational robustness** problems on the device floor. This ADR fixes the operational posture and changes nothing about the privacy pipeline.

## 2. Decision

### 2.1 Attended and foreground, by design

**Mode B import is an attended, foreground operation. It is not a background job and not an async fire-and-forget.** A human starts it, stays with it (the Light Table grid is on screen), and a human can stop it. This is the deliberate posture, not a limitation we plan to lift: import is the moment the school operator reviews a batch, and it should be a thing they watch, not a thing that runs out of sight. Everything below follows from that choice.

### 2.2 The Light Table grid is the progress surface

The **Light Table filling grid is the canonical progress surface.** As each photo finishes processing, its cell fills in the grid. There is no separate spinner or modal progress sheet that competes with it — the grid filling up **is** the progress indicator, which is also the surface the operator will review on. Progress (N of M done) and the rolling time estimate (§2.3) are shown alongside the grid.

### 2.3 A rolling time estimate

The batch shows a **rolling time estimate**: a moving mean of the per-image processing durations measured so far, multiplied by the number of photos remaining. It is rolling rather than a one-shot estimate because per-image cost varies (face count, image size) and the device may thermally throttle over a long batch — a moving mean tracks the real recent rate and self-corrects as the batch proceeds. The estimate is presented as an approximation ("about N minutes left"), honestly, never as a precise countdown.

### 2.4 Cancel is finish-current-then-stop and non-destructive

**Cancel finishes the current photo, then stops. It is non-destructive.** Because each photo is **independently sealed to the encrypted pocket** the moment it finishes, a cancelled batch leaves a clean, coherent partial result: every photo processed before the cancel is sealed and reviewable; the photos not yet reached are simply not there. Cancel does not roll back, does not corrupt the pocket, and does not leave a half-written item — it draws a clean line at the current photo. The user can review what was done, and re-run the remainder later if they choose. Finish-current (rather than hard-kill) guarantees there is never a partially-processed item mid-seal.

### 2.5 Keep-awake, set-and-restore

During an active batch the screen is kept awake by setting **`UIApplication.isIdleTimerDisabled = true`**, and it is **restored in a `defer`** so the idle timer is re-enabled whatever path the batch exits through — normal completion, cancel, or error. Set-and-restore (rather than set-and-hope) is the rule so the app never leaves the user's device unable to auto-lock after an import. The keep-awake is scoped to the batch only.

### 2.6 Defined backgrounding behaviour

Backgrounding is **defined, not left to chance.** When the app is about to be suspended mid-batch (the user switches away, or the phone locks despite keep-awake), the importer takes a **`beginBackgroundTask`** assertion to claim the OS grace window, lets the current photo finish and seal within it, and ends the assertion cleanly. The assertion is **always ended** — in the expiration handler and on normal completion — so we never leak a background-task assertion (which the OS would eventually kill the app for). If the grace window is not enough to finish the whole batch, the import **resumes from the pocket journal**: the per-item sealed-sidecar journal ([ADR-0008](0008-pocket-metadata-per-item-sidecars.md)) already records which photos are sealed, so on return-to-foreground the importer reconciles against the journal and continues from the first unsealed photo. No work is redone, nothing is lost, and the assertion is never left dangling.

### 2.7 Failed photos are error cells, not a batch abort

A photo that fails to process (a corrupt file, an unreadable format) is shown as an **error cell** in the grid and the batch **continues**. One bad photo does not abort a 200-photo run — the operator sees exactly which photos failed, deals with them individually, and keeps the rest. This is the fail-loud-per-item posture (surface the failure visibly) without the fail-the-whole-batch fragility.

## 3. What does not change

**No new persistence model was introduced by this ADR — it changes the batch's operational posture, not the pipeline.** *(The original wording recorded this as "a no-op on the crypto and data-flow contract". That framing was wrong at authoring time — see the correction note at the top of this file.)* Mode B obscures in memory, creates no persistent biometric for unconsented faces, and seals the obscured output to the existing encrypted pocket via the existing per-item sidecar journal ([ADR-0008](0008-pocket-metadata-per-item-sidecars.md)). It also seals an encrypted copy of each imported original into that same pocket — as it has since the importer first shipped, on the identical seal path the camera uses — held for the Light-Table dwell and crypto-shredded on publish or discard ([ADR-0005](0005-capture-on-disk-posture.md) §2, as amended). The provenance stamp ([ADR-0014](0014-unified-photo-provenance.md)) is written exactly as before. The later 2026-07-10 recognition-context amendment is normative in `myclick-protocol` §7.9 and does not alter this ADR's persistence or lifecycle decision.

## 4. Consequences

- **A 200-photo batch on an iPhone 12 is now usable.** The operator sees how long it will take, watches the grid fill, can stop it without losing the work already done, and won't have the screen dim out from under them.
- **The screen stays awake during the batch and auto-lock is restored after** — no lingering keep-awake.
- **Backgrounding is survivable.** A mid-batch app switch or lock no longer risks an indeterminate outcome; the grace window plus journal-resume makes it deterministic, and the background-task assertion is never leaked.
- **A cancelled or interrupted batch leaves a clean partial result** that is reviewable and resumable, because each photo is independently sealed.
- **One bad photo no longer kills the batch** — it becomes a visible error cell.
- **No privacy-posture change from this ADR.** Nothing about the in-memory pipeline, seal, or data-flow changes. The later protocol update changes recognition-context selection only.

## 5. Affected artifacts

- **`ModeBImporter.swift`** — the batch lifecycle: per-image duration timing and the rolling-mean estimate; the finish-current-then-stop cancel; the `isIdleTimerDisabled` set-and-`defer`-restore; the `beginBackgroundTask` grace window with always-ended assertion and journal-driven resume; per-photo error capture.
- **`ViewfinderModel.swift`** — the import-session state the UI binds to (progress, rolling estimate, cancel intent, per-photo status).
- **`LightTableView.swift`** — the filling grid as the canonical progress surface, the progress + estimate readout, the cancel control, and error cells.
- **`RingNavShell.swift`** — hosting/lifecycle of the import surface so the attended foreground posture holds (the import surface stays presented for the duration).

No migration or `data-model.md` change. This ADR itself required no protocol change; the later Mode B recognition-context decision is tracked separately in `myclick-protocol` §7.9.

## 6. Relates to

- **[ADR-0008](0008-pocket-metadata-per-item-sidecars.md)** — the per-item sealed-sidecar journal that makes each photo independently sealed; this ADR leans on it for non-destructive cancel and journal-resume after backgrounding.
- **[ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md)** — the on-device encrypted store lanes the obscured output is sealed into; unchanged by this ADR.
- **[ADR-0014](0014-unified-photo-provenance.md)** — the identity-free provenance stamp written on every developed photo, Mode A and Mode B alike; written unchanged here.
- **[ADR-0005](0005-capture-on-disk-posture.md)** — the capture-on-disk posture, as amended 2026-07-21. Mode B obscures in memory and seals an encrypted original into the pocket exactly as a capture does; the guarantee it keeps is **no recoverable cleartext original ever persists**, untouched by this operational change.
- **CLAUDE.md** — the Mode B import domain model (obscured in memory; the original sealed into the encrypted pocket and crypto-shredded on publish or discard; no persistent biometric for unconsented faces; review-by-grid), the iPhone 12+ device floor, and the "no silent fallbacks / fail-closed" ground rule the per-photo error cells honour.
