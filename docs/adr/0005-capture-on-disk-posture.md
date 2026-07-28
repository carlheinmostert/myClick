# ADR 0005 — Capture on-disk posture: "no recoverable cleartext original" replaces "originals never touch disk"

*Status: Accepted (2026-06-06). **Amended 2026-07-21 — retention corrected: every media type, Flow A and Flow B alike, seals an encrypted original into the pocket and keeps it for the Light-Table dwell. See the Flow A bullet in [section 2](#2-decision).** **Amended 2026-07-28 — the sealed video original is now wider than the composed shot. See [section 5](#5-amendment-2026-07-28--the-sealed-video-original-is-the-full-sensor-frame).** Refines the Mode A "originals never touch disk" principle in CLAUDE.md. Normative mechanism: myclick-protocol repo, `PROTOCOL.md` §8 (Capture and import: source-original lifecycle).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)
5. [Amendment 2026-07-28 — the sealed video original is the full sensor frame](#5-amendment-2026-07-28--the-sealed-video-original-is-the-full-sensor-frame)

## 1. Context

The camera-parity backlog (#26–#36) stalled against a single architecture principle: "Mode A — originals never touch disk." Several parity features — and especially the OS-owned capture modes (Cinematic, ProRes, some slow-motion, a Live Photo's paired movie) — cannot honour that rule literally, because iOS runs those pipelines end to end in hardware and hands us a *finished file, already written to disk, with faces unobscured.* The rule was treated as load-bearing privacy, so the features were parked.

On inspection the absolutist rule defends the wrong threat. The scenario it most obviously guards against — another process reading our on-disk file — is not reachable on a non-jailbroken iPhone (the app sandbox prevents it), and where the device *is* compromised, no on-device measure helps (already conceded in PROTOCOL.md §1.2). Meanwhile the rule blocks features for a threat the platform already handles. What actually protects a child is narrower and achievable: that no *readable* original survives.

## 2. Decision

Replace the invariant **"originals never touch disk"** with **"no recoverable cleartext source original ever persists."**

- "Source original" = the captured or imported photo or video before myClick obscures it. (Distinct from enrolment frames, stranger embeddings, and the decrypted roster, which remain memory-only and unchanged — PROTOCOL.md §4, §7.2, §7.3.)
- **Flow A (frame-accessible capture)** — normal photo, normal video, Mode B import: iOS hands us the frames, so we obscure before anything reaches a caching system service. **Flow A and Flow B differ in *ingest*, not in *retention*.** Whichever way an original arrives, it is sealed into the encrypted pocket and kept there — ciphertext under a per-item key, never developed, never handed to Photos — for as long as its photo sits on the Light Table, so a missed face can be re-rendered against the true source. It is crypto-shredded when the photo is published or thrown away. *(Amended 2026-07-21: the earlier wording said "the original is never a file." That was true of no shipped media type — stills, video and imports all seal an encrypted original. Retention is uniform; the ingest distinction stands.)*
- **Flow B (OS-owned capture)** — the original briefly exists on disk. It is made safe by three mechanisms, built once: (1) **encrypted scratch** — written only to the app container with `NSFileProtectionComplete` + a per-file key, excluded from backup; (2) a **durable review-set journal** — a persisted list of on-disk originals not yet obscured-and-destroyed, reconciled to empty on every launch (idempotent), so a crash or dead battery defers cleanup rather than orphaning the file; (3) **crypto-shred** on completion — discard the per-file key, not a plain unlink. Plus the procedural rule that the original is never handed to a caching system service (Photos, QuickLook, share sheet).
- **Un-obscurable modes** (e.g. RAW/ProRAW, where the format *is* the unprocessed sensor data) are scoped, not scratched: offered only in **Normal Mode** (solo shots, nothing to obscure) or not at all.

The normative specification of all of this is myclick-protocol `PROTOCOL.md` §8.

## 3. Alternatives considered

- **Keep "originals never touch disk" verbatim.** Rejected: it is not literally achievable for OS-owned capture modes, and it spends the whole camera-parity backlog defending against a threat (another process reading our file) that the iOS sandbox already prevents.
- **Allow cleartext originals on disk, and rely on deleting them after obscuring.** Rejected: a crash, an out-of-memory kill, or a dead battery between write and delete orphans a cleartext original; a wrong storage location is copied off-device by ordinary backup/sync; and a plain delete leaves bytes recoverable. "We control the lifecycle" is true only on the uninterrupted path.
- **Drop every OS-owned capture mode.** Rejected as unnecessary: encrypted scratch + the review-set journal bring Flow B down to the same residual exposure Flow A already has, so most modes can ship safely; only genuinely un-obscurable formats are dropped or Normal-Mode-scoped.

## 4. Consequences

- The Flow A camera-parity features (#26–#34) were never actually gated by the disk rule; they come off hold and proceed on their own merits.
- Flow B features (#36 Live Photo; the Cinematic/ProRes/slow-mo parts of #35 video) are gated on a new **encrypted-scratch + review-set-journal foundation**, tracked as its own issue (#105). Nothing OS-owned that requires obscuring ships before that foundation exists.
- #36's "defer/drop DECISION" is resolved for RAW: Normal-Mode-only, not a general Click capture mode.
- The residual exposure, stated honestly: while the app is running on an unlocked device, a sealed original is decryptable in-process for as long as its photo sits on the Light Table — the dwell, not a few seconds. That is the price of letting a photographer fix a face we missed. It is bounded by crypto-shred on publish or discard, and it sits inside the compromised-device concession we already make.
- CLAUDE.md's "Two postures, both honest" Mode A clause and the "Mode A capture" domain-model bullet are reworded to this invariant, pointing here.
- This ADR is private (myClick repo); the public, normative form is PROTOCOL.md §8 in myclick-protocol.

## 5. Amendment 2026-07-28 — the sealed video original is the full sensor frame

*Status: accepted. Scope: Mode A video and Live capture only; stills and Mode B import are unaffected. Triggered by workline AN4 item A24. Reasoning and measurements: [Video capture geometry deferral](../design/video-capture-geometry-deferral.md). Normative form: `PROTOCOL.md` §8.13 and §8.19.*

### What changed

The video recorder used to orient each frame upright, centre-crop it to the photographer's chosen aspect, and scale it to the quality ceiling **in real time, before the frame reached the file**. That work has moved to the background render pass, which already decodes and re-encodes every frame to obscure faces and can perform the same three operations inside a decode it was paying for anyway.

The consequence for this ADR is a change in *what the encrypted original contains*. It is no longer the composed shot. It is the camera's full field of view — **wider than the frame the photographer composed, and therefore capable of holding faces they deliberately framed out.** A bystander who stepped out of shot before the shutter, or who was cropped away by a 4:3 or 16:9 choice, may be present in the retained original despite never appearing in the picture as composed.

### Why the previous wording no longer covers it

Neither this ADR nor `PROTOCOL.md` §8 ever asserted, in words, that the sealed original matched the composed frame — the question had not come up, because it had always been true incidentally. Nothing here was therefore *false*; it was **silent on a fact that has since become load-bearing**, and silence on a widened exposure is not good enough for a document whose whole job is stating the exposure. This amendment says it explicitly rather than leaving it to be inferred from the code.

### What did not change

- **The delivered render.** What reaches Apple Photos, a Click, or any other surface is cropped and oriented exactly as before, at the same dimensions. The widened field of view exists only in the sealed original and is never developed.
- **Every custody term in [section 2](#2-decision).** Same `NSFileProtectionComplete`, same fresh per-item key, same backup exclusion, same wrapping under the device-only store key, same journalled reconciliation, same crypto-shred on publish or discard. The invariant this ADR exists to state — no recoverable cleartext source original ever persists — is untouched.
- **Retention duration.** The original is a pocket item, kept for the item's whole Light-Table dwell, exactly as [section 4](#4-consequences) already described. It is worth being precise here, because the change is easy to mis-state as render-scoped: the widened original is **not** discarded when the render finishes. It survives launches and persists until the photographer develops or discards, so the wider field of view is retained for the dwell, not for the render.

### The accepted trade

Carl accepted this explicitly. The residual — a sealed, encrypted, never-developed original that is wider than the shot — is bought with the frame rate of every clip the product records. The real-time pass did not fit a 33 ms frame budget: the hardware delivered about 30 fps and about 22 fps reached the file, every loss stamped `FrameWasLate`. Keeping the crop on the capture path to narrow the scratch means shipping video that drops roughly a quarter of its frames.

The residual sits inside the compromised-device concession this ADR already makes in [section 4](#4-consequences): a sealed original is decryptable in-process on an unlocked device for the dwell. What is new is that the decryptable thing is larger, not that it is newly decryptable. The video bitrate pin is also unchanged at 10 Mbps, so the same bit budget now covers a larger frame and the sealed original is slightly softer — accepted on the same grounds, since it is never the movie anyone receives.

### How the geometry reaches the render

Recorded here because it is the mechanism the amendment depends on. The orientation, aspect and quality ceiling travel as **one sealed record in the item's encrypted pocket sidecar**, and that record is authoritative. The scratch movie additionally carries a rotation transform on its writer input, but that is self-description for any player that opens the file and is explicitly **not** an input to the render: a display transform expresses rotation only, never the crop and never the downscale, and splitting one geometry across two carriers invites a 90-degree bug.

Clips captured before this change already have all three operations in their pixels. A missing geometry record is therefore treated as a **loud refusal** rather than an assumed legacy clip, and a **one-time migration stamps every pre-existing video record** as already-baked so that the refusal is a true assertion about a record written wrong, not collateral damage on the back catalogue.
