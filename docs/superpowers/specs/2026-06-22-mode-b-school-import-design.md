# Mode B — school import (provenance-stamped) — design spec

*Status: design resolved (2026-06-22). Mode B is not a second pipeline — it is a **second ingress into the Light Table**. Imported photos enter the same encrypted pocket that captures do, are recognised against the **same context the camera uses** (the importer's `can_capture` Clicks scoped by active premises — no manual Click picker, no "explicit exception"), are reviewed on the same Light Table, and develop through the same leak boundary. The one substantive new idea is **unified, light-touch provenance**: every photo myClick develops — captured or imported — carries an identity-free provenance stamp written into the file itself. There is no audit journal, no hash-chain, no key infrastructure to manage; the photos **are** the record, and a report is computed on demand by reading their stamps back. This feature ships its own protocol and brand updates ([ADR-0013](../../adr/0013-unified-photo-provenance.md), a `PROTOCOL.md` provenance section, and corrections to the founding brief's "Mode B is the explicit exception" / "audit is a school feature" framing). Grounds in [ADR-0005](../../adr/0005-capture-on-disk-posture.md) (capture-on-disk posture), [ADR-0008](../../adr/0008-pocket-metadata-per-item-sidecars.md) (pocket sidecars), and the recognition-union design ([2026-06-20](2026-06-20-recognition-union-premises-design.md)).*

## Table of contents

1. [Overview and motivation](#1-overview-and-motivation)
2. [The core reframe: a second ingress, not a second pipeline](#2-the-core-reframe-a-second-ingress-not-a-second-pipeline)
3. [Recognition context: the same rule as the camera](#3-recognition-context-the-same-rule-as-the-camera)
4. [Presence gating and the no-context cases](#4-presence-gating-and-the-no-context-cases)
5. [Import sources and the ingress surface](#5-import-sources-and-the-ingress-surface)
6. [The batch processing pass](#6-the-batch-processing-pass)
7. [Review and develop](#7-review-and-develop)
8. [Unified provenance — the heart of the change](#8-unified-provenance--the-heart-of-the-change)
9. [Privacy posture and the asymmetry](#9-privacy-posture-and-the-asymmetry)
10. [Reuse map and what is new](#10-reuse-map-and-what-is-new)
11. [Protocol and brand updates this feature ships](#11-protocol-and-brand-updates-this-feature-ships)
12. [Scale and performance](#12-scale-and-performance)
13. [Out of scope and deferred](#13-out-of-scope-and-deferred)

## 1. Overview and motivation

Mode B is the school workflow and the schools-as-v1.0 hook. A professional photographer shoots a school event on a DSLR; the photos are delivered to the school by AirDrop, WeTransfer, or SD card; today a marketing officer opens each one, cross-references children against a consent spreadsheet, manually blurs the unconsented, and publishes the survivors. Two to four hours per event, and one slip is a POPIA / GDPR-K complaint. Mode B replaces the error-prone step — the manual cross-reference and blur — with the recognition-and-obscure pipeline myClick already runs for the camera.

The design insight that shapes this entire spec, reached by argument with Carl on 2026-06-22, is that **almost none of this is new**. The recognition engine, the obscuring, the encrypted pocket, the Light Table review, and the develop/export step already exist and are production-proven. Mode B does not rebuild any of them. It adds one ingress (import) and one cross-cutting capability (provenance), and inherits everything else.

The second insight, also Carl's, corrected an over-engineering instinct: provenance/audit should not be a heavyweight, school-only subsystem. A published photo of children needs to prove how it was made whether it was *imported* or *snapped in the app* — the obligation is symmetric. So provenance becomes a light-touch property of every myClick photo, carried in the file's own metadata, with no separate ledger to maintain.

## 2. The core reframe: a second ingress, not a second pipeline

The mental model is exactly: **open the Light Table; if it is empty, offer Import.** Photos brought in by import land in the same encrypted pocket that camera captures land in, and from that point on the flow is identical to Mode A. The only thing the camera gives "for free" that an import cannot is the recognition context, and §3 shows that even that is resolved by the same rule.

```
Camera ─┐
        ├─→  same pipeline  ─→  Develop  ─→  Photos / Files
Import ─┘   (detect·match·obscure)  (stamp)   (carries provenance)
              ↑ encrypted pocket · Light Table review · per-face loupe
```

Consequences of treating Mode B as an ingress rather than a pipeline:

- **No new review UI.** Imported photos populate the existing Light Table; per-photo and per-face correction is the existing loupe ([LightTableInspectEditor](../../../ios/MyClick/Review/LightTable/LightTableInspectEditor.swift)).
- **No new obscure/match code.** The kernel ([`RecognitionEngine.recognizeStill`](../../../ios/MyClick/Camera/CaptureProcessor.swift), the `ImageObscuring` implementations) already takes an arbitrary `CGImage` and a roster — it has no camera dependency.
- **The imported original is pocket scratch.** To support the loupe (which re-obscures from the original on every edit), the imported original is held in the encrypted pocket for the review session and **crypto-shredded on develop**, exactly like an OS-owned capture under [ADR-0005](../../adr/0005-capture-on-disk-posture.md). This is consistent with "never retained" — it is shredded, not kept — and the posture line is stated plainly (§9, §11).

## 3. Recognition context: the same rule as the camera

In Mode A the recognition set is computed automatically from the photographer's identity: the union of their `can_capture` Click rosters, scoped to the premises currently active around them ([recognition-union design](2026-06-20-recognition-union-premises-design.md)). **Mode B uses the identical resolver, evaluated at import time for the importer.** There is no manual "pick a Click" step.

This was the central design argument and it resolved decisively:

- Recognition is **face-against-roster**. The matcher contains no geofence; the premises logic only decides *which roster is handed to it*. A Greenfield child's face matches the Greenfield roster **wherever the photo was taken** — so an officer back on Greenfield's grounds, processing an away-match batch, correctly keeps Greenfield children visible and obscures the host school's children, with the photo's own location never entering the decision.
- The off-site "away match" case is therefore **not a Mode B problem**. The event-premises machinery exists for (a) making a Click *live at an off-site location for the camera*, and (b) the parent notification / opt-out consent record — neither is a Mode B ingest concern. (Whether parents could opt out of an off-site shoot is a consent-layer question, identical for Mode A and Mode B, and does not shape this feature.)
- This **retires the "Mode B is the explicit exception" framing** in `CLAUDE.md` and the founding brief. Mode B is the same rule as the camera; the brief's "Mode B import scope" section (which keyed recognition off the photo's capture timestamp against a pre-defined event premises) is superseded for the recognition path — see §11.

Pro DSLRs usually have no GPS, so "scope by where the photo was taken" could not work anyway; "scope by the importer's identity and live location" is both simpler and the only reliable signal.

## 4. Presence gating and the no-context cases

Context is computed at import time from "which of my Clicks are active right now." Three cases:

| Case | Active context | Behaviour |
| --- | --- | --- |
| School officer, on the grounds | School Clicks active → rosters loaded | Recognises school children, obscures everyone else. **Works.** |
| Parent at home, importing old camera-roll photos | Unrestricted-scope family Click active anywhere | Keeps family, obscures strangers. **Works.** |
| School officer, at home | No premises-bound Click active → no roster | **Decide (resolved below).** |

The off-premises case resolves as a **combined A + B policy**:

- **B — fail-closed is the universal floor.** Any face or photo that cannot be positively resolved is obscured. This also holds *in time*: while a photo is still being analysed it shows **fully obscured**, never the raw original.
- **A — block-with-reason on top.** When the *reason* nothing resolves is specifically "the importer holds a premises-bound Click but is not within its premises," the import is refused with a plain explanation ("You can process Greenfield's photos on Greenfield's premises") rather than silently returning an all-blurred batch. The refusal is itself a provenance/audit-relevant event.

"Import-and-hold off-premises, develop-gated until on-premises" (a convenience option C) is **deferred** — filed as [#367](https://github.com/carlheinmostert/myClick/issues/367) — because it lets unprocessed school photos accumulate on a device that has left the grounds.

## 5. Import sources and the ingress surface

The entry point is the **empty-state Light Table**: when the Light Table is opened with nothing in it, it offers "Import photos." (This requires the Light Table to be openable without a preceding capture — a small navigation addition to the existing pill hub.)

Sources for v1 (the chosen full-flexibility set):

1. **Photos picker** (`PHPickerViewController`) — camera roll and albums. Covers parents and staff-iPhone shots.
2. **Files picker** (`UIDocumentPicker`, security-scoped URLs) — where a professional's AirDrop / WeTransfer / SD-card delivery actually lands. This is the path the school thesis depends on.
3. **"Open in myClick" share target** — a **share-extension build target** so other apps (Mail, Files, AirDrop) can send photos straight into myClick. This pulls a new extension target into scope; it shares the pocket and processing code with the host app.

Formats: **HEIC and JPEG** for v1 (what schools actually deliver). RAW (DNG/NEF/CR3/ARW) and video import are deferred to v1.2 per the brief.

## 6. The batch processing pass

For each imported image, in order, holding **one original in memory at a time** (never the whole batch):

1. Decode the imported image to a `CGImage`.
2. Seal it into the encrypted pocket (file-protection + per-file key, excluded from backup, journalled per [ADR-0008](../../adr/0008-pocket-metadata-per-item-sidecars.md)).
3. Run the existing still pipeline (`CaptureProcessor` / `RecognitionEngine.recognizeStill`) against the importer's active-context roster (§3), producing a `ReviewItem` (per-face decisions). Unrecognised faces' embeddings are computed in memory and **zeroed immediately** after the keep-or-obscure decision.
4. Surface the item in the Light Table, **obscured until resolved** (fail-closed in time, §4).

Scale default (blessed): process **incrementally**, **no hard cap**, with a gentle warning before a very large batch. True background/parallel processing for full 500–2000-photo school events is a named later perf slice (§12).

## 7. Review and develop

Review is the existing Light Table: the batch appears as items; per-photo inspection and per-face correction (add / move / resize / re-identify, keep ↔ obscure) use the existing loupe. No new review surface is built.

Develop is the existing export to Apple Photos via [`PhotoLibrarySaver`](../../../ios/MyClick/Review/PhotoLibrarySaver.swift), extended with the provenance stamp (§8) written at this step. Because a batch develops many photos at once, develop carries a **bulk "Develop all" confirmation gate** — develop is the irreversible leak boundary (writing to Apple Photos → iCloud), and is treated as more dangerous than delete. The imported original is crypto-shredded as each item develops or is discarded.

## 8. Unified provenance — the heart of the change

### 8.1 Provenance is a property of every myClick photo

Provenance is **not** a Mode B / school subsystem. Every photo myClick develops — captured **or** imported — carries the same provenance stamp, written at develop. The obligation ("prove how a published photo of children was made") is symmetric across modes, so the mechanism is too.

### 8.2 The stamp — identity-free

The stamp is written **into the file's own metadata** (a custom XMP namespace plus standard EXIF `Software` / `UserComment`, so it survives into HEIC/JPEG and is portable into a CMS). Fields:

```
myClick 1.0
mode:       capture | import
click:      <click reference / id>        (not children's names)
premises:   <premises ref>  (active)
operator:   <account id>
processed:  <ISO-8601 timestamp>
faces:      <N kept> · <M obscured>
```

**No identities.** Because the file travels — into the CMS, the website, possibly social media — writing children's names into it would *leak* them. The stamp carries counts and a Click reference only. Identities remain in the E2EE roster; an admin **with roster access** can resolve counts to names for an internal review, but the file itself never carries them. This is *more* private than a named ledger and preserves the asymmetry of §9.

### 8.3 Where it is written, where it lives

Written at **develop** (the leak boundary), embedded **in the developed file**. There is no separate store. The photo is the record; the record travels with the photo.

### 8.4 The report — read-side, on demand

A report is computed on demand by pointing an analyzer at a set of photos (a folder, album, or selection); it reads each stamp and assembles a human (PDF) and/or machine (JSON/CSV) report, shared via the share sheet. Nothing is stored or maintained to produce it. An admin with roster access can enrich counts to named members for an internal review; the on-file stamp stays nameless.

### 8.5 The honest tradeoff

Plain file metadata is **editable, and some platforms strip it on upload**. So the stamp is a provenance **marker on the master files**, not tamper-proof court evidence. This is an accepted, deliberate v1 tradeoff (light-touch, no infrastructure). A signature inside the stamp would make it tamper-*evident*, but independent third-party verification needs a key-publishing story — the very "infrastructure" we are choosing not to manage. Because the stamp is self-contained per photo, a signature can be added later, per-photo, **with no migration**, if a privacy review ever requires it.

### 8.6 What this design deletes

Relative to the heavyweight audit subsystem first sketched and rejected: **no separate audit journal, no hash-chain ledger, no managed signing-key/enclave infrastructure, no server storage.** The earlier "what earns an audit entry (every imported / developed-only / session + developed)" question **dissolves** — only developed photos exist to carry a stamp, so the granularity is settled by construction.

## 9. Privacy posture and the asymmetry

- **No persistent biometric for unconsented faces.** Unrecognised faces' embeddings are computed in memory and zeroed after the keep-or-obscure decision, in both modes. We never build a database of the children we obscure. (POPIA s.11 / GDPR legitimate-interest hook.)
- **The asymmetry.** Kept faces are consented Click members; obscured faces are recorded only as a **count** in the stamp — never an identity, never an embedding, never stored. With the nameless-stamp decision (§8.2), kept members are not named in the file either; the defense rests on the Click reference + the fact that kept faces matched a consented roster, not on naming individuals.
- **Original handling.** Mode A Flow-A frames stay memory-only. Mode B imported originals are encrypted pocket scratch, shredded on develop (§2) — stated plainly, not hidden.
- **Server-blind.** Provenance lives in the file and on the device; no provenance data is uploaded. myClick the company cannot read it.

## 10. Reuse map and what is new

**Reused unchanged:**

- `RecognitionEngine.recognizeStill` / `CaptureProcessor` — detect → embed → match, camera-independent, takes an arbitrary `CGImage` + roster.
- `ImageObscuring` (`FaceObscurer`, `SegmentationObscurer`) — blur/icon on any `CGImage` + rects.
- The encrypted pocket ([ADR-0005](../../adr/0005-capture-on-disk-posture.md), [ADR-0008](../../adr/0008-pocket-metadata-per-item-sidecars.md)).
- Light Table review + loupe (`LightTableInspectEditor`, `LightTableSession`, `ReviewQueue`, `ReviewItem`/`ReviewFace`).
- `PhotoLibrarySaver` for export.
- The active-context roster resolver (the premises-scoped union of `can_capture` Clicks) from the recognition-union design — including its `GroupKeyService.decryptRoster` / `fetchRosterCiphertext` decrypt path.

**New:**

- The import ingress: empty-state Light Table entry, Photos picker, Files picker, and the "Open in myClick" share-extension target.
- A presence-gate check at import (block-with-reason / fail-closed-otherwise, §4).
- The provenance stamp writer (metadata into developed files) — wired into the develop step for **both** modes.
- The on-demand provenance analyzer/report (read-side, §8.4).
- The bulk "Develop all" gate for batches (§7).

## 11. Protocol and brand updates this feature ships

Per the "triggering feature ships its own protocol/brand updates" rule, the following land **with** this feature, not later:

- **[ADR-0013] Unified photo provenance** — provenance as an identity-free, in-file, marker-grade property of every developed photo (capture and import); no ledger/chain/key-infra; signature deferred and migration-free. (Note: an existing numbering collision at 0012 should be left as-is; this is 0013.)
- **`PROTOCOL.md`** — a provenance section in the public protocol repo: the stamp schema, the nameless/asymmetry rule, the marker-not-proof posture, and the imported-original-as-shredded-pocket-scratch line.
- **Founding brief corrections** — (a) retire "Mode B is the explicit exception"; Mode B uses the camera's context rule (§3). (b) Reframe "audit is a school feature with a per-photo log + EXIF" to "every myClick photo proves its provenance via an in-file stamp; reports are computed on demand." (c) Supersede the "Mode B import scope keys off the photo's capture timestamp against a pre-defined event premises" recognition mechanism.
- **`CLAUDE.md`** — update the Mode B domain note and the "Recognition set is computed from photographer identity ... Mode B is the explicit exception" architecture line.

## 12. Scale and performance

v1: incremental processing, one original in memory at a time, no hard cap, gentle warning before a very large batch. The dominant per-photo cost is segmentation obscuring (~100–150 ms full-res), not embedding. Full background/parallel batch processing tuned for 500–2000-photo events (with backpressure) is a **named later perf slice**, not v1.

## 13. Out of scope and deferred

- **Import-and-hold off-premises**, develop-gated until on-premises — [#367](https://github.com/carlheinmostert/myClick/issues/367).
- **Tamper-evident signature** on the provenance stamp — addable later, per-photo, no migration (§8.5).
- **Per-purpose consent** (internal vs newsletter vs public socials) — v1.1, data-model-ready.
- **RAW formats and video import** — v1.2 per the brief.
- **Folder export for institutional accounts** (vs Apple Photos) — later.
- **Full 500–2000-photo background/parallel perf hardening** — later perf slice (§12).
