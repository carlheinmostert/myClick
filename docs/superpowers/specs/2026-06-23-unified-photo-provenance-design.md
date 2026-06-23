# Unified photo provenance — design (Mode B Plan 2)

> An identity-free provenance stamp written into every developed photo — captured or imported — with an on-demand report computed by reading the stamps back. No ledger, no server, no infrastructure. The photos themselves are the record.

## Table of contents

1. [What this is and why](#what-this-is-and-why)
2. [Settled decisions](#settled-decisions)
3. [The stamp](#the-stamp)
4. [Where it is written](#where-it-is-written)
5. [The on-demand report](#the-on-demand-report)
6. [Survival and honest limits](#survival-and-honest-limits)
7. [Privacy posture — no new server data-flow](#privacy-posture--no-new-server-data-flow)
8. [Protocol and brand deliverables this feature ships](#protocol-and-brand-deliverables-this-feature-ships)
9. [Components](#components)
10. [Testing](#testing)
11. [Out of scope and future](#out-of-scope-and-future)

---

## What this is and why

Today nothing is written onto a developed photo — neither a captured one (Mode A) nor an imported one (Mode B). `PhotoLibrarySaver` produces a clean JPEG with no metadata. This plan adds a small, **identity-free provenance stamp** to the metadata of every photo myClick develops to Apple Photos, plus an **on-demand report** that reads those stamps back.

The stamp is the POPIA-defensible audit trail the school workflow leans on ("processed via myClick, under this Click, N kept / M obscured, on this date"), but unified across both capture and import so the rigor is identical either way. It is a **presence marker, not a court-proof certificate**: it asserts "this photo passed through myClick's obscuring under a named consent context", and it is gracefully absent — never reported as tampered — wherever a downstream pipeline strips metadata.

This replaces the founding brief's narrower "EXIF `Processed via myClick` stamp as a Mode B / school feature": provenance is now a property of *every* developed photo in both modes, and the brief/CLAUDE.md are corrected to say so (see [§8](#protocol-and-brand-deliverables-this-feature-ships)).

## Settled decisions

Locked during design (do not relitigate):

- **Identity-free.** No names. Counts + opaque Click ids + mode + timestamp + app version only — because the file travels out of our hands.
- **Both modes, one rigor.** The same stamp, written at the one shared develop seam, for capture and import alike.
- **No infrastructure.** No ledger, no hash-chain, no key management, no stored database, no network. The photos are the record; the report is computed on demand.
- **Marker, not court-proof.** An optional per-photo cryptographic signature can be added later with no migration.
- **No new server data-flow.** In-file metadata + on-device read only.

Resolved forks (Carl, 2026-06-23):

- **Click refs: the full set.** When recognition was a union of several contributing Clicks, the stamp records every contributing Click's opaque id, not just one.
- **Counts: recomputed at develop.** Kept/obscured counts are derived from the final face set at develop time (not frozen at decision time) — so nothing extra is persisted for counts, and the stamp reflects the photo as actually developed.
- **Fail-closed coverage: stamp every write.** Both the healthy Light Table develop and the degraded in-memory fallback write are stamped, so no developed photo can leave unstamped.

## The stamp

A compact token (tens of bytes), encoded once and written into two metadata containers (see [§4](#where-it-is-written)). Fields:

| Field | Value | Source |
|---|---|---|
| `v` | schema version (integer) | constant; lets the future signature and any field growth drop in with no migration |
| `mode` | `c` (capture) or `i` (import) | persisted on the pocket record by each writer |
| `clicks` | set of opaque Click UUIDs (no names) | the contributing union, persisted on the pocket record |
| `kept` | count of recognised-and-kept faces | derived at develop from the final face set |
| `obscured` | count of obscured faces | derived at develop from the final face set |
| `ts` | develop time, ISO-8601 | available at the develop seam |
| `app` | build number + environment | `BuildInfo` + environment name |

Encoding is a compact, self-contained token (e.g. compact JSON or base64url) with the schema version first so a reader can always tell how to parse it. The token carries no biometric, no name, no location.

## Where it is written

**One shared seam.** Both modes converge on `PhotoSaving.save` (the `PhotoLibrarySaver` JPEG writer). The healthy route is Light Table develop → `EncryptedPocketStore.commit` → `save`; capture and import both go through it. The stamp is **assembled at the commit loop** (where the full pocket record — timestamp, faces, and the new mode/clicks fields — is in scope) and handed into a widened `save(_:stamp:)`.

**Both write paths are covered (fail-closed).** The degraded fallback (`ReviewQueue.save`, used only when the encrypted pocket can't open) is also stamped. There the data is best-effort: mode is capture, counts come from the in-memory review item's faces, and the Click set comes from the live recognition context at save time (it never went through the pocket, so there is no persisted Click ref to read).

**Threading (minimal).** Only **mode** and the **Click ref set** are new persisted fields on the pocket record, added as optional + defaulted (the established additive-field pattern, so legacy on-device sidecars decode cleanly), set by each writer when the photo is sealed. Counts are derived at develop, so no count fields are persisted.

**The one hard rule.** The stamp must be baked into the JPEG bytes with ImageIO **before** the bytes are handed to Apple Photos. `PHAssetCreationRequest` does **not** embed custom fields into the file — it only writes the local Photos database, which is lost on export. Concretely: render the obscured JPEG, open it with `CGImageSource`, write a `CGImageDestination` of type JPEG that (a) sets the EXIF `UserComment`, and (b) attaches the XMP property via `CGImageMetadata` under the myClick namespace, preserving the image's own properties (orientation, etc.) and avoiding a re-encode where possible, then hand the resulting bytes to `addResource`.

**Containers — redundant EXIF + XMP:**

- **Primary: EXIF `UserComment`** (tag 0x9286). The best-surviving universal in-file string on iOS; survives the iPhone → Safari/WebKit → web-CMS upload (EXIF retained since iOS 16.4.1, only GPS stripped). Deliberately *not* `ImageDescription`/Caption — Photos surfaces that as the user-editable caption and a user (or WordPress) can clobber it.
- **Fallback: custom XMP namespace** (`https://myclickapp.com/ns/provenance/1.0`). The layer modern pipelines (Lightroom, ImageMagick-based resizers, DAM) preserve, self-describing and extensible — the no-migration home for the optional future signature.

The same token goes into both; the reader tries XMP first, then EXIF.

## The on-demand report

Lives first in the **developer-only Settings section** (`#if MYCLICK_DEVELOPER`, already compiled out of the public build per ADR-0004), as a small `ProvenanceReportView` reachable like the existing dev tools. Flow:

1. Pick photos (reuse the existing multi-select Photos / Files pickers — both already allow unlimited selection).
2. For each, load the raw bytes (not the decode-and-drop path), open a `CGImageSource`, read the metadata dict, parse the token (XMP first, then EXIF). A photo with no myClick stamp reads as "no stamp found" — never an error.
3. Show a **per-photo** report (mode, Click(s), kept/obscured, timestamp, app version) and a **batch aggregate** folded on-device: how many of N carried a stamp (honest about absence), summed kept/obscured, the set of distinct Clicks seen, count by mode, and the earliest–latest span.

The report resolves each opaque Click id to its **name locally** for readability; the file stamp itself stays name-free. The read path is mode-agnostic and promotes to a per-Click, parent/school-facing surface later with no change.

## Survival and honest limits

Stated plainly in the report UX (founder voice — honest about limits):

- **Survives:** iPhone → web-CMS upload (EXIF); modern DAM / Lightroom / ImageMagick pipelines (XMP); "Export Unmodified Original", Save to Files, email, Dropbox; AirDrop **only** when the sender keeps "All Photos Data" on.
- **Does not survive:** server-side resizers built on PHP-GD (strip all metadata); social platforms (strip by design). In these cases the stamp is **absent, not corrupted** — the report says "no stamp found / unknown provenance", never "tampered".
- **Format:** developed output stays **JPEG** (it already is) — most reliable for downstream EXIF/XMP tooling, and avoids a known iOS-simulator HEIC-finalize quirk (verify writes on a real device, not the sim).

## Privacy posture — no new server data-flow

Confirmed against the code. The new `mode` + Click-ref-set fields live only on the on-device encrypted pocket record (per-item AES-GCM sidecar under the device store key, `NSFileProtectionComplete`, excluded from backup) — the same on-device-only sidecar that already carries privacy-inert review-UX fields. The Click ref is an opaque UUID already known on-device at recognition time; no name, roster, or biometric travels. The stamp bytes only ever materialise inside the JPEG the user has chosen to develop. The report reads metadata back with ImageIO on-device. No ledger, no key management, no network, no new RPC or edge function. Nothing crosses a server boundary.

## Protocol and brand deliverables this feature ships

Per "the triggering feature ships its own protocol/brand updates" and "protocol-spec-first":

- **ADR** — a dedicated decision record for unified photo provenance (the Mode B spec reserved **ADR-0013**; confirm the next free number at authoring). Captures: identity-free in-file stamp, both modes, no infrastructure, marker-not-court-proof, the EXIF+XMP redundancy and its survival profile.
- **PROTOCOL.md** — a provenance section in the public `myclick-protocol` repo defining the stamp schema, the two containers, and the read/verify procedure (the optional signature as a forward extension).
- **Founding brief + CLAUDE.md** — replace the narrower "Mode B EXIF audit stamp (school feature)" framing with unified provenance across both modes; update the "what we store" posture copy to mention the in-file, identity-free, on-device-only stamp and its honest survival limits.

These land with the feature, not in a later sprint.

## Components

Designed as small, independently testable units:

- **`ProvenanceStamp`** — the value type (the fields above) + a pure codec (encode to / decode from the token string). No I/O. Fully unit-testable.
- **`ProvenanceWriter`** — given a `ProvenanceStamp` and JPEG bytes (or a `CGImage`), returns JPEG bytes with the stamp embedded in EXIF `UserComment` + XMP. Pure ImageIO; testable by round-tripping through `ProvenanceReader`.
- **`ProvenanceReader`** — given image bytes, returns a `ProvenanceStamp?` (XMP first, then EXIF; nil when absent). The inverse of the writer; the round-trip test is the core guarantee.
- **Stamp assembly** — at `EncryptedPocketStore.commit` (healthy path, full record in scope) and at `ReviewQueue.save` (fallback, best-effort context); both build a `ProvenanceStamp` and call the widened `PhotoSaving.save(_:stamp:)`.
- **Pocket record fields** — optional + defaulted `mode` and `clickRefs` set, written by both seal callers.
- **`ProvenanceReportView`** — the dev-settings report surface (per-photo + batch aggregate), reusing the existing pickers, resolving Click ids to names locally.

## Testing

- Codec: encode → decode round-trip for every field; schema-version tolerance; malformed/absent token reads as nil.
- Writer → reader round-trip on real JPEG bytes: a stamped JPEG reads back the exact stamp from both EXIF and XMP independently; an unstamped JPEG reads back nil.
- Properties merge: the image's own EXIF/orientation is preserved after stamping (no rotation/strip).
- Stamp assembly: counts derived at commit match the final face set; mode + Click set come through from both writers; the fallback path stamps with best-effort context.
- Device verification (not sim): a developed photo, exported "unmodified original", still carries the stamp.

## Out of scope and future

- **Optional per-photo cryptographic signature** — the XMP namespace + schema version make this a no-migration add later; not built now.
- **Per-Click, parent/school-facing report surface** — the read path is ready for it; the first surface is dev-only.
- **IPTC-IIM as a third container** — skipped; EXIF + XMP cover legacy and modern readers, IPTC adds maintenance for marginal gain.
- **Reading stamps from a photographer's pre-myClick originals** — out of scope; provenance covers what myClick develops.
