# ADR 0005 — Capture on-disk posture: "no recoverable cleartext original" replaces "originals never touch disk"

*Status: Accepted (2026-06-06). **Amended 2026-07-21 — retention corrected: every media type, Flow A and Flow B alike, seals an encrypted original into the pocket and keeps it for the Light-Table dwell. See the Flow A bullet in [section 2](#2-decision).** Refines the Mode A "originals never touch disk" principle in CLAUDE.md. Normative mechanism: myclick-protocol repo, `PROTOCOL.md` §8 (Capture and import: source-original lifecycle).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)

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
