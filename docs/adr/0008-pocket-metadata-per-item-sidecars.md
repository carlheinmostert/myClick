# ADR-0008: Pocket metadata as per-item sealed sidecars (retire the monolithic journal)

## Table of Contents

1. [Status](#status)
2. [Context](#context)
3. [Decision](#decision)
4. [Atomicity and ordering](#atomicity-and-ordering)
5. [Reconcile on launch](#reconcile-on-launch)
6. [Migration](#migration)
7. [Consequences](#consequences)
8. [Alternatives considered](#alternatives-considered)
9. [Relationship to other records](#relationship-to-other-records)

## Status

Accepted — 2026-06-14. Amends the journal portion of [ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md) and PROTOCOL §8.8/§8.9. Resolves the design half of issue #247.

## Context

The on-device encrypted store ([ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md); PROTOCOL §8.8) records every store item — scratch, pocket, stream — in a single encrypted **journal** file (`journal.enc`), whole-file AES-256-GCM under the device store key. Every write is a read-modify-write of that one shared file: load all records, splice one in, re-seal, rewrite.

Because two concurrent read-modify-writes of one file lose a record (a dropped capture), all pocket writes must **serialize**. The rapid-fire burst-memory investigation (builds 435→443) showed the cost of that serial write path: the per-capture pocket write does a second full-resolution segmentation + encode + encrypt + blob writes, so it is slower than capture, and — before build 443 — each queued write pinned its ~48 MB decoded original while it waited its turn, stacking unbounded across a burst until Jetsam killed the process. Build 443 bounds the memory by holding the capture permit across the write, but the serial write path remains a throughput bottleneck that the memory bound has to fight (issue #247).

Crucially, the **blobs are already per-item, independent, sealed files** (`<id>.orig.enc`, `<id>.render.enc`, `<id>.thumb.enc`). Only the *metadata index* is monolithic.

## Decision

Replace the single `journal.enc` with one **sealed metadata sidecar per item**: `<id>.meta.enc`, AES-256-GCM under the device store key — the same key and the same sealing the journal used, so **no new key material and no change to the key hierarchy**. The sidecar holds exactly what a journal record held: a schema version, the id, the retention lane, the state, the created/decided timestamps, the saved-to-Photos flag, the wrapped per-item content key, the blob references, the review face-set, and the strip-order key.

Each item is then **fully self-describing and independent**. There is no shared index file, so writes for different items never contend and the store's write path is concurrency-safe by construction — gated, if at all, only by a memory cap on how many decoded originals are live at once, never by file contention.

The lane / content-key / crypto-shred model of ADR-0006 is unchanged. Crypto-shred becomes: delete the item's sidecar (discarding its wrapped content key) and its blobs — the same guarantee, now co-located per item. This is the same per-item sealed-sidecar pattern already adopted for face crops in [ADR-0007](0007-encrypted-face-crop-sidecar.md), extended to the metadata index.

## Atomicity and ordering

- The **sidecar is the commit marker.** Blobs are written first; the sidecar is written last, by temp-write + atomic rename. An item is "present" iff its sidecar exists and references existing blobs. A torn write (blobs without a sidecar) leaves orphan blobs that reconcile deletes; a sidecar referencing a missing blob is dropped on reconcile. This gives per-item crash atomicity with no global lock.
- Single-item state changes (keep / un-keep / reorder / face-fix) rewrite only that item's sidecar — no write amplification across the table (reordering one frame no longer rewrites all 800 records).
- The switch-off commit / Develop stays idempotent per item: set the saved-to-Photos flag in the item's sidecar (rewrite it) **before** crypto-shredding the original, so an interrupted commit that re-runs on the next launch neither writes a photo twice nor loses one — the same per-item journaling PROTOCOL §8.9 already specifies, now per file.

## Reconcile on launch

Enumerate `*.meta.enc` and apply each item's lane policy: the scratch lane is emptied (leftover originals finished or destroyed, idempotently); overdue stream items are expired; pocket items are verified present and consistent and otherwise kept. Drop a sidecar whose blobs are missing (a torn write); delete a blob with no sidecar (an orphan). Same reconcile, sidecar-driven instead of journal-driven.

## Migration

On first launch after the upgrade, if `journal.enc` exists: read it, write one `<id>.meta.enc` sidecar per record (idempotent — skip ids whose sidecar already exists), then delete `journal.enc`. One-time and crash-safe: a re-run continues where it left off, and the journal is removed only after every sidecar is written. At the current pre-v1 development stage a clean store wipe is also acceptable, but the migration is specified so the path is correct for any device that already holds undecided frames.

## Consequences

- **(+)** Pocket writes can run concurrently — removes the serial bottleneck (issue #247) and lets the write path keep pace with capture, so the memory bound (build 443) has generous headroom instead of fighting a slow serial drain.
- **(+)** Crash-isolation: a torn write loses one item's metadata, never the index for the whole table (the monolithic journal was a single corruption point for all items).
- **(+)** No write amplification: a reorder or keep rewrites one small file, not the whole journal.
- **(−)** More files (≈ 1 sidecar + 3 blobs per item; ~3,200 files for 800 photos). Acceptable on flash; shard into subdirectories if directory enumeration ever bites.
- **(−)** Loading a lane is N small decrypts instead of one — parallelizable and lazy (the heavy pixels are already lazy-loaded per [ADR-0006]); roughly the same total bytes read.
- **(−)** Multi-item operations (Develop) become N file operations; the per-item saved-to-Photos flag plus the launch reconcile keep them idempotent and self-healing — no new guarantee required.
- **Security posture is identical:** same device store key, same per-item content keys, same crypto-shred, same `NSFileProtectionComplete` + excluded-from-backup. Only the physical form of the metadata index changes.

## Alternatives considered

1. **Keep the journal, bound memory only (build 443).** Done — it stops the crash, but leaves the serial bottleneck and the slow drain. Necessary now; not the end state.
2. **In-memory journal with a batched, append-only on-disk log.** Removes the read-modify-write cost but reintroduces a shared file (append contention, periodic compaction, and a single corruption point). More moving parts than per-item sidecars for no extra benefit.
3. **Per-item sealed sidecars (chosen).** The simplest model that removes the shared file entirely; matches the already-per-item blobs and the ADR-0007 sidecar pattern.

## Relationship to other records

Amends the journal portion of [ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md) and PROTOCOL §8.8/§8.9; the lanes, keys, retention rules, and shred model of ADR-0006 are otherwise unchanged. Reuses the sealed-sidecar pattern of [ADR-0007](0007-encrypted-face-crop-sidecar.md). Two adjacent, independent persist-cost improvements are deliberately **out of scope** here and tracked separately: (a) reusing the obscured render from the live pipeline so the pocket write does not re-obscure; (b) storing the original's camera-compressed bytes instead of re-encoding it as PNG. Both are blob-encoding changes, orthogonal to this metadata-index change.
