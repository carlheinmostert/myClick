# ADR-0014: Unified, identity-free photo provenance (in-file stamp, both modes)

## Table of Contents

1. [Status](#status)
2. [Context](#context)
3. [Decision](#decision)
4. [The stamp](#the-stamp)
5. [Where it is written — EXIF + XMP, baked before Apple Photos](#where-it-is-written--exif--xmp-baked-before-apple-photos)
6. [Survival profile and honest limits](#survival-profile-and-honest-limits)
7. [Marker, not court-proof — the optional signature is a no-migration extension](#marker-not-court-proof--the-optional-signature-is-a-no-migration-extension)
8. [No infrastructure, no new server data-flow](#no-infrastructure-no-new-server-data-flow)
9. [Consequences](#consequences)
10. [Alternatives considered](#alternatives-considered)
11. [Relationship to other records](#relationship-to-other-records)

## Status

Accepted — 2026-06-23. Establishes the provenance contract for every developed photo and adds a new provenance section to the public `myclick-protocol` `PROTOCOL.md`. Triggered by Mode B Plan 2 (unified photo provenance); the normative design is [docs/superpowers/specs/2026-06-23-unified-photo-provenance-design.md](../superpowers/specs/2026-06-23-unified-photo-provenance-design.md). Relates to [ADR-0005](0005-capture-on-disk-posture.md) (capture-on-disk posture) and [ADR-0008](0008-pocket-metadata-per-item-sidecars.md) (per-item sealed sidecars).

## Context

Today myClick writes a clean JPEG to Apple Photos with no metadata of its own — neither a captured photo (Mode A) nor an imported one (Mode B). `PhotoLibrarySaver` produces bytes and `PHAssetCreationRequest` files them in the Photos library; nothing on the file itself records that myClick obscured it.

Schools need an audit trail. The founding brief and the original Mode B framing promised an EXIF stamp — `Processed via myClick · Click: <click-id> · v1.0` — as a Mode-B-only, school-facing feature, with the Click id written inline as a human-readable string. Two problems with that framing surfaced during design:

1. **Identity in the file.** A photo travels out of our hands the moment it reaches Apple Photos and the school's CMS. A human-readable Click id inline on the file is identity that we can no longer control once it leaves. The audit trail must be **identity-free**: counts, opaque ids, mode, time, version — nothing that names a person, a child, or a Click in plaintext.
2. **Split rigor.** Provenance was framed as a school / Mode B feature. But a captured photo (Mode A) is obscured under exactly the same consent context as an imported one, and there is no honest reason the rigor should differ by mode. Provenance is a property of *every* photo myClick develops.

The work is positioned as an *upgrade* to the audit trail, not a new data-flow: it writes to the file myClick already produces and is read back on-device. It must not add a ledger, a server table, a key, or a network call.

## Decision

**Every photo myClick develops carries a small, identity-free provenance stamp written into the file's own metadata — captured (Mode A) and imported (Mode B) alike — and the stamps are read back by an on-device, on-demand report. The photos are the record; there is no ledger.**

Concretely:

- **Identity-free.** The stamp carries the obscuring mode, the full set of opaque Click UUIDs that contributed the recognition context, the kept / obscured face counts, the develop timestamp, and the app version. No names, no roster, no biometric, no location.
- **Both modes, one rigor.** The same stamp is written at the one shared develop seam, so a captured photo and an imported photo are stamped identically. The Mode-B-only framing is retired.
- **Counts recomputed at develop.** Kept and obscured counts are derived from the final face set at develop time, not frozen at decision time — so nothing extra is persisted to carry a count, and the stamp reflects the photo as actually developed.
- **Fail-closed coverage.** Both the healthy Light Table develop and the degraded in-memory fallback write are stamped, so no developed photo can leave unstamped.
- **No infrastructure.** No ledger, no hash-chain, no key management, no stored database, no network. The report is computed on demand by reading the stamps back.
- **Marker, not court-proof.** The stamp asserts "this photo passed through myClick's obscuring under a named consent context." It is gracefully **absent** where a downstream pipeline strips metadata — never reported as tampered. An optional per-photo cryptographic signature can be added later under the same XMP namespace with no migration.

## The stamp

A compact, self-contained token (tens of bytes), schema-version-first so any reader can tell how to parse it and so future fields — including the optional signature — drop in with no migration:

| Field | Value |
|---|---|
| `v` | schema version (integer), first |
| `mode` | `c` (capture) or `i` (import) |
| `clicks` | the full set of opaque Click UUIDs that contributed the recognition context (no names) |
| `kept` | count of recognised-and-kept faces, derived at develop |
| `obscured` | count of obscured faces, derived at develop |
| `ts` | develop time, ISO-8601 |
| `app` | build number + environment |

The token carries no biometric, no name, no location. The report resolves opaque Click ids to names **locally** for readability; the file stamp itself stays name-free.

## Where it is written — EXIF + XMP, baked before Apple Photos

**One shared seam.** Both modes converge on the JPEG writer (`PhotoSaving.save`). The stamp is assembled where the full record is in scope and written into the JPEG bytes with ImageIO **before** the bytes are handed to `PHAssetCreationRequest`. This is the one hard rule: `PHAssetCreationRequest` does not embed custom fields into the file — it only writes the local Photos database, which is lost on export — so the stamp must live in the file's own bytes.

**Two redundant containers, one token in both:**

- **Primary — EXIF `UserComment` (tag 0x9286).** The best-surviving universal in-file string on iOS; it survives the iPhone → Safari/WebKit → web-CMS upload path (EXIF retained since iOS 16.4.1; only GPS stripped). Deliberately *not* `ImageDescription` / Caption, which Photos surfaces as a user-editable caption that a user or a CMS can clobber.
- **Fallback — custom XMP namespace (`https://myclickapp.com/ns/provenance/1.0/`).** The layer modern pipelines (Lightroom, ImageMagick-based resizers, DAM) preserve; self-describing and extensible, and the no-migration home for the optional future signature.

The write is **metadata-only**: open the obscured JPEG with `CGImageSource`, write a `CGImageDestination` that sets the EXIF `UserComment` and attaches the XMP property under the myClick namespace, preserving the image's own properties (orientation, etc.) and **avoiding a re-encode**, then hand the resulting bytes to `addResource`. Developed output stays JPEG (it already is) — most reliable for downstream EXIF/XMP tooling, and it avoids a known iOS-simulator HEIC-finalize quirk (writes are verified on a real device, not the simulator). The reader tries XMP first, then EXIF.

## Survival profile and honest limits

The stamp is a presence marker. Its survival is stated plainly in the report UX (founder voice — honest about limits):

- **Survives:** iPhone → web-CMS upload (via EXIF); modern DAM / Lightroom / ImageMagick pipelines (via XMP); "Export Unmodified Original", Save to Files, email, Dropbox; AirDrop **only** when the sender keeps "All Photos Data" on.
- **Does not survive:** server-side resizers built on PHP-GD (strip all metadata) and social platforms (strip by design). In these cases the stamp is **absent, not corrupted** — the report says "no stamp found / unknown provenance", never "tampered".

Because the file can be stripped downstream, the stamp is never oversold as proof. A photo with no myClick stamp reads as "no stamp found", which is the truthful statement: we cannot assert it was *not* processed by myClick, only that this file does not carry the marker.

## Marker, not court-proof — the optional signature is a no-migration extension

The v1 stamp is unsigned: anyone who can write EXIF/XMP could fabricate a token. That is acceptable for a presence marker whose purpose is to record "myClick obscured this under consent context X", not to defend against a forger. The schema-version-first token and the self-describing XMP namespace are chosen precisely so that an **optional per-photo cryptographic signature** can be added later — a new field under the same namespace, a bumped schema version — with **no migration** of already-stamped photos. It is deliberately not built now: the marker earns the audit-trail value immediately, and the signature is a forward extension when (and if) the threat model calls for it.

## No infrastructure, no new server data-flow

Confirmed against the code and the privacy posture:

- The only new persisted fields are `mode` and the Click-ref set, written to the **on-device** encrypted pocket record — the same per-item AES-GCM sidecar under the device store key, `NSFileProtectionComplete`, excluded from backup, that ADR-0008 established and that already carries privacy-inert review-UX fields. They are added optional + defaulted (the established additive-field pattern) so legacy sidecars decode cleanly. Counts are derived at develop, so no count field is persisted.
- The Click ref is an opaque UUID already known on-device at recognition time. No name, roster, or biometric travels.
- The stamp bytes only ever materialise inside the JPEG the user has chosen to develop. The report reads metadata back with ImageIO on-device.
- **No ledger, no key management, no network, no new RPC or edge function. Nothing crosses a server boundary.**

This keeps the in-file provenance stamp inside the same on-device-only posture as ADR-0005's capture-on-disk handling and ADR-0008's sidecars: the file the user develops is the only place a stamp exists, and reading it never leaves the device.

## Consequences

- **(+)** One rigor across both modes: a captured photo and an imported photo carry the same audit trail; the "what we store" posture can state it plainly and unified.
- **(+)** No infrastructure to operate, secure, or audit — the report is derived from the photos themselves, so there is no ledger to leak or key to manage.
- **(+)** Identity-free by construction: even a fully recovered, off-device file names no person, child, or Click in plaintext.
- **(+)** Future-proof: the optional signature is a no-migration add under the existing namespace.
- **(−)** The unsigned marker is forgeable and is stripped by some downstream pipelines; it is a presence marker, not proof. Stated honestly in the report UX, never oversold.
- **(−)** The metadata-only write adds a small per-develop ImageIO step on the develop seam; bounded and verified not to re-encode or rotate.

## Alternatives considered

1. **Mode-B-only EXIF stamp with an inline human-readable Click id (the original framing).** Rejected: splits rigor by mode for no honest reason and writes identity into a file we can no longer control once it leaves the device.
2. **A server-side ledger / hash-chain of developed photos.** Rejected: introduces exactly the server data-flow, key management, and stored database the privacy posture refuses; the photos themselves are a sufficient record for a presence marker.
3. **Caption / `ImageDescription` as the container.** Rejected: Photos surfaces it as a user-editable caption that a user or CMS clobbers; EXIF `UserComment` + XMP survive better and are not user-facing.
4. **A signed certificate in v1.** Deferred, not rejected: the schema-version-first token + XMP namespace make the signature a no-migration extension, so we ship the marker now and add the signature when the threat model warrants it.
5. **IPTC-IIM as a third container.** Rejected: EXIF + XMP already cover legacy and modern readers; IPTC adds maintenance for marginal gain.

## Relationship to other records

- **[ADR-0005](0005-capture-on-disk-posture.md)** — the capture-on-disk posture (no recoverable cleartext source original ever persists). Provenance writes only to the *obscured* output, after the source-original lifecycle of ADR-0005 has run; it touches no source original.
- **[ADR-0008](0008-pocket-metadata-per-item-sidecars.md)** — per-item sealed sidecars. The new `mode` and Click-ref fields ride on the same on-device sidecar, additive + defaulted, with the same key, sealing, and crypto-shred guarantees; no new key material.
- **`PROTOCOL.md` (public `myclick-protocol`)** — this ADR is paired with a new provenance section in the public protocol spec defining the stamp schema, the two containers, the bake-before-Photos write rule, and the read/verify procedure (with the optional signature as a forward extension). Protocol-spec-first: the section is authored with this decision.
- **Founding brief + CLAUDE.md** — the narrower "Mode B EXIF audit stamp (school feature)" framing is replaced by unified, identity-free provenance across both modes, with the honest survival limits added to the "what we store" posture.
