# ADR 0034 — Video & Live Photo via async pocket-render

*Status: Accepted (2026-07-08). Refines [ADR-0005](0005-capture-on-disk-posture.md) (capture on-disk posture) for the moving-image cases it opened but did not spell out. Normative mechanism: myclick-protocol repo, `PROTOCOL.md` §8 (Capture and import: source-original lifecycle). Resolves the parked video / Live Photo backlog (#35 video, #36 Live Photo, #105 encrypted-scratch + review-set-journal foundation).*

*Terminology note: **render** = the on-device background step that detects, tracks, and hides faces to produce the safe **obscured render**. **Develop** = committing a safe image into Apple Photos (the iCloud-leak boundary), on either end — the photographer off the Light Table, or a Click member saving a received Stream photo into their Photos. **Publish** (used elsewhere in the project) = sharing to a Click's Stream over end-to-end encryption, which is not a leak; this ADR is about render and develop, not Stream publish.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)
5. [Relates to](#5-relates-to)

## 1. Context

[ADR-0005](0005-capture-on-disk-posture.md) replaced the absolutist "originals never touch disk" rule with "no recoverable cleartext source original ever persists," and named the mechanism that makes an OS-owned original safe: encrypted scratch (`NSFileProtectionComplete` + a per-file key, excluded from backup), a durable review-set journal reconciled to empty on every launch, and crypto-shred on completion. It parked three concrete features behind a not-yet-built foundation (#105):

- **#35 — video capture** (the Cinematic / ProRes / slow-motion parts especially, where iOS owns the pipeline end to end).
- **#36 — Live Photo capture** (a Live Photo is a full-res still plus a ~3-second paired movie; the movie is an OS-owned file).
- **#105 — the encrypted-scratch + review-set-journal foundation** ADR-0005 said must exist before anything OS-owned that requires obscuring can ship.

ADR-0005 settled the *disk posture* for a single OS-owned file. It did not settle the *processing model* for a moving clip: when the faces get hidden, what state the clip is in while that happens, when the safe version reaches Apple Photos, and how consent that changes between capture and develop is honoured. Those are the questions this ADR closes.

### Why in-flight (live) obscuring was rejected

The obvious design is to hide unrecognised faces *as the clip records*, frame by frame, so no unobscured original is ever a whole file. We rejected it on three grounds, each independently disqualifying:

- **Thermal.** Running detection + embedding + segmentation + obscuring on every frame of a 30 or 60 fps stream, concurrently with the hardware encode, saturates the Neural Engine and GPU for the entire duration of the recording. The phone throttles within seconds and gets hot in the hand. A parent filming a two-minute school concert would cook the device.
- **Quality.** To keep up with a live encode we would have to drop to a lower capture resolution, a lower frame rate, or a cheaper obscuring pass — degrading the very video the parent came to take. myClick's promise is that your clip records *exactly like your normal camera*; live obscuring breaks that promise.
- **Contention.** The recording pipeline (AVFoundation capture + encode) and the recognition pipeline compete for the same Neural Engine and memory bandwidth. Doing both at once means neither gets done well: recognition starves the encoder (dropped frames) or the encoder starves recognition (missed faces — a fail-open leak, the one outcome we never accept).

The resolution is to **decouple recording from obscuring in time**: record at full quality now, obscure carefully later, when the device is idle and cool. That is only safe if the full-quality original is held somewhere unreadable in the interim — which is exactly what the ADR-0005 encrypted pocket already provides.

## 2. Decision

Video and Live Photo obscuring happens **asynchronously, after recording, over the whole clip, out of the ADR-0005 encrypted pocket.** The concrete data-flow decisions:

### 2.1 All video goes through the encrypted pocket

Every moving-image capture — frame-accessible or OS-owned, normal video or Cinematic/ProRes/slow-mo, and the paired movie of a Live Photo — is sealed into the ADR-0005 encrypted pocket on ingest. There is no "Flow A skips the pocket" fast path for video the way there is for a single still: a clip is too large and too long to hold obscured-in-memory during recording, so the untouched clip lands in the pocket first and is rendered from there. For **native OS-owned recordings** (Cinematic, ProRes, some slow-mo, the Live Photo movie), iOS hands us a finished file already written to its own scratch location; on ingest we move it into the pocket under `NSFileProtectionComplete` + per-file key and register it in the review-set journal, then remove the OS scratch copy. The clip is never handed to a caching system service (Photos, QuickLook, share sheet) before it is rendered.

### 2.2 Async whole-clip render; a `rendering` state

Obscuring runs as a background **render** pass over the *entire* clip, not per-frame-as-you-go. Between ingest and a finished render the item sits in an explicit **`rendering`** state on the Light Table: visible to the photographer, clearly not-yet-ready, its untouched bytes only in the encrypted pocket. The render pass reads the clip out of the pocket, obscures every track, and writes the obscured render back into the pocket.

### 2.3 Render is not develop

A finished render produces an *obscured version on the Light Table* — it does **not** put anything into Apple Photos. Nothing reaches the user's real photo library until the photographer **develops** it themselves, deliberately, on the Light Table. Render is the automatic, safe-by-default step; develop (the commit into Apple Photos) is the human gate. (This is the same render-then-develop separation the Light Table already applies to stills — see [ADR-0028](0028-light-table-publish-consolidated-streaming-line.md) / [ADR-0033](0033-light-table-publish-destinations-streaming-on.md).)

### 2.4 Retain the original for Light-Table dwell; shred on develop

The untouched original clip is **kept (encrypted, in the pocket) for as long as the item dwells on the Light Table** — so the photographer can catch a missed face and re-render against the true source. On **develop**, once the obscured version is confirmed written into Apple Photos, the original is **crypto-shredded**: the per-file key is discarded, the bytes are gone. There is no vault of raw footage accumulating on the phone — an original exists only while its clip is still on the Light Table awaiting the develop decision.

### 2.5 Undo is pre-develop only

The photographer can re-render, adjust, or discard an item **before** develop, because the original is still in the pocket. **After** develop there is no undo: the original has been shredded and the obscured version has left for Apple Photos (and, from there, iCloud). Develop is the one-way leak boundary; the copy above it says so plainly.

### 2.6 Per-track, whole-clip, fail-closed-provisional-then-backtrack obscuring

Obscuring is applied **per track, across the whole clip**, so a face never flickers into view for even a frame:

- Each visual track is obscured over its full length. A face that is unrecognised (or consent-excluded) anywhere in the clip is covered everywhere it appears in that clip.
- The pass is **fail-closed-provisional-then-backtrack**: when the recogniser cannot yet decide whether a face is recognised or a stranger, it obscures provisionally (fail-closed — coverage never drops below the safe default), and as later frames resolve the identity it can **backtrack** to lift obscuring on a now-confirmed recognised face, or extend it. It never lifts coverage on an unresolved face. A track that finishes with any unresolved face stays obscured on that face — the safe direction.
- Coverage follows the context-aware obscure-region policy (whole-body when the render is already softened, face-focused in a sharp scene) already defined for stills.

### 2.7 Native recording sealed into the pocket on ingest

Restating the ingest rule for the OS-owned case, because it is the crux of ADR-0005 for video: a native recording (Cinematic, ProRes, slow-mo, the Live Photo movie) is a finished file iOS writes to disk before we ever see it. On ingest we **seal it into the pocket immediately** — move under `NSFileProtectionComplete` + per-file key, journal it, delete the OS scratch — so the window in which an unencrypted original exists on disk is the few moments between the OS finishing the write and our ingest completing, identical to the residual exposure ADR-0005 already accepts.

### 2.8 Consent re-evaluated at render and at develop; a hard develop gate

Consent is not frozen at the shutter. The recognition/exclusion set is **re-evaluated at render** (so a membership or consent change between recording and render is reflected in who gets obscured) and **again at develop** (so a change while the clip dwells on the Light Table is caught). Develop is a **hard gate**: if an item carries an unacknowledged consent change (see the design note's attention badge), it **cannot be developed** until the photographer taps through and acknowledges it. Reveals (a face becoming recognised) may be manually re-hidden; revocations (a face that must now be obscured) cannot be overridden.

### 2.9 Real Live Photo output; audio is not obscured

The developed Live Photo is a **real Live Photo**, not a still or a plain movie — the still + paired-movie pair Apple Photos recognises. The obscured render is produced at the appropriate resolution: **full-resolution for the shutter-moment key frame** (the still a Live Photo shows at rest, which must match a normal photo's quality) and **movie-resolution for the rest of the paired movie**. **Audio is not obscured** — we hide faces, not voices; a few seconds of sound may catch a name and we do not strip it. This is stated plainly in the public copy.

### 2.10 Render-worker governance

The render pass is expensive and must never fight the live camera or overheat the phone. The worker is governed by:

- **Single-flight.** One render runs at a time; clips queue. No concurrent renders competing for the Neural Engine.
- **Hard-suspend while the camera is live.** If the capture session is running (the user is still filming or lining up a shot), render is **suspended** outright — recording always wins the hardware. Render resumes only when the camera is idle.
- **Then thermal / charging / memory gating.** With the camera idle, the worker still defers when the device is thermally stressed, and prefers to run when the phone is cool, on charge, and has memory headroom — "in the background, when your phone is cool and you're not still filming," exactly as the public copy promises.

The normative specification of the pocket lifecycle, sealing, journal, and crypto-shred is myclick-protocol `PROTOCOL.md` §8.

## 3. Alternatives considered

- **Obscure in-flight, as the clip records.** Rejected — thermal, quality, and contention, each disqualifying (see [§1](#1-context)). This is the alternative the whole ADR exists to reject.
- **Render straight into Apple Photos (skip the Light-Table dwell / merge render with develop).** Rejected: it removes the human review step where a missed face gets caught, and it crosses the iCloud-leak boundary automatically. Render must be safe-but-not-final; develop must be the deliberate human act.
- **Shred the original the instant render finishes.** Rejected: if the photographer later spots a face the recogniser missed, re-rendering needs the true source. Retaining the encrypted original for the Light-Table dwell (and only then shredding, on develop) is the right trade — bounded footage, recoverable review.
- **Freeze consent at the shutter.** Rejected: a clip can dwell on the Light Table for a long time; a revocation during that window must be honoured. Re-evaluating at render and at develop, with a hard develop gate on unacknowledged changes, is what makes the delay safe.
- **Output a plain movie or a still instead of a real Live Photo.** Rejected: it silently downgrades what the user captured. We reconstruct a genuine Live Photo (full-res key frame + movie-res paired movie) so the developed item is what they took, minus the strangers.
- **Obscure audio too (strip or mask voices).** Rejected for v1: it is a different, harder problem (voice is not a face), and over-claiming here would be dishonest. We are straight in the copy that we hide faces, not voices.

## 4. Consequences

- The parked backlog moves: #105 (encrypted-scratch + review-set-journal foundation) is the ADR-0005 mechanism this ADR consumes; #35 (video) and #36 (Live Photo) build on it with the async-render model above.
- A new **`rendering`** item state exists on the Light Table, with its own UI (see the design note) — an item that is captured, safe, but not yet reviewable.
- Video and Live Photo items retain an encrypted original for their Light-Table dwell — a bounded, self-cleaning cost (shredded on develop or discard), not an accumulating vault.
- The render worker is a new governed background subsystem (single-flight, camera-suspends-it, then thermal/charging/memory) — the app must expose capture-session-live state to it and observe thermal state.
- Develop becomes a **hard consent gate** for items carrying unacknowledged changes; the attention-badge acknowledgement (design note) is load-bearing, not decorative.
- The public promise for video / Live Photo is owed *with this feature* (per the house rule that a feature ships its own brand + protocol updates) — landed in the copy guide alongside this ADR.
- Residual exposure, stated honestly: the untouched clip is decryptable in-process while the app is running on an unlocked device (during ingest and during render), for as long as the item dwells on the Light Table — the same compromised-device concession ADR-0005 already makes, now spanning the render and the Light-Table dwell rather than a few seconds. Bounded by crypto-shred on develop/discard.
- This ADR is private (myClick repo); the public, normative form of the pocket lifecycle is `PROTOCOL.md` §8 in myclick-protocol.

## 5. Relates to

- [ADR-0005](0005-capture-on-disk-posture.md) — the capture on-disk posture this refines (encrypted scratch, review-set journal, crypto-shred).
- [ADR-0028](0028-light-table-publish-consolidated-streaming-line.md) / [ADR-0033](0033-light-table-publish-destinations-streaming-on.md) — the Light Table render-then-develop model this extends to moving images.
- [ADR-0014](0014-unified-photo-provenance.md) — the identity-free provenance stamp every developed photo carries, video included.
- The design note *"Video and Live Photo — capture and Light Table UI"* (`docs/design/video-live-photo/video-live-photo-capture-and-light-table.md`) — the product/UI decisions (mode selector, self-expanding pill, key-photo loupe, attention badge).
- myclick-protocol `PROTOCOL.md` §8 — the normative source-original lifecycle.
