# ADR 0023 — Deleting a person purges the server; a durable tombstone stops the reinstall-heal from resurrecting them

*Status: Accepted (2026-06-29). Deleting a person on-device removed only the local encrypted `roster.json` row and sent no server RPC, so the person's server footprint (content-key wraps, embedding ciphertext, opt-ins, guardianships) survived. The #473 reinstall-heal then saw a person the server still owned but the local roster had lost, could not tell a deliberate delete from a reinstall gap, and rebuilt them on the next launch — a deleted child reappeared. This ADR adds the missing server purge (`delete_person`, migration `0056`), routes every delete call site through `RosterAuthority.delete`, and introduces a durable on-device deletion tombstone so the heal can never resurrect a deliberately-deleted person before the purge confirms. Closes [#504] and the resurrection bug. Relates to [ADR-0007](0007-encrypted-face-crop-sidecar.md), `data-model.md` §7.3, `PROTOCOL.md` §6/§8, and migration `0056_delete_person.sql`.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [The tombstone, and why it is needed](#3-the-tombstone-and-why-it-is-needed)
4. [The heal interaction](#4-the-heal-interaction)
5. [Why forward-only, and no group-key rotation](#5-why-forward-only-and-no-group-key-rotation)
6. [Consequences](#6-consequences)
7. [Reversibility](#7-reversibility)
8. [Relates to](#8-relates-to)

## 1. Context

A person (the holder, or an enrolled child) lives in two places: the device's local encrypted `roster.json` (the recognition templates the camera reads) and the server (E2EE ciphertext — embeddings, content-key wraps — plus opt-ins and guardianships, the rows that survive a reinstall so #473 can heal the roster back).

Deletion only ever touched the first. `RosterStore.delete` hard-deleted the local roster row and crypto-shredded the person's capture sidecars (ADR-0007), but sent **no** server RPC. Every server row for the person remained.

That alone would be a quiet privacy problem (a deleted child's biometric ciphertext lingering on the server). It became a visible bug because of #473. `RosterAuthority.rehydrateFromServerIfNeeded` runs on every launch / sign-in: for any person the server still owns but the local roster has lost, it rebuilds their captures from the server and re-persists them — the reinstall heal. It **cannot tell a deliberate delete apart from a reinstall gap**: both look like "the server has this person, the local roster does not." So after a delete, the very next heal rebuilt the deleted person and wrote them back to `roster.json`. The deleted child reappeared.

A second, related defect (#504): the swipe-delete call site in `RosterListView` called `store.delete` directly rather than through `RosterAuthority`, so the published `people` list did not refresh immediately — the row could linger visually until a manual reload.

## 2. Decision

**An owner-initiated delete purges the server too, through one delete path, guarded by a durable tombstone.**

Three parts, landing together (the triggering feature ships its own protocol + data-model updates):

1. **Server purge — `delete_person(p_person_id)` (migration `0056`).** A `SECURITY DEFINER` RPC that deletes, in FK-safe order (children first, then the person row), **every** server row referencing the person. There are **nine** such tables (verified against staging): `content_key_wrap`, `embedding`, `optin`, `event_exclusion`, `distribution_revocation`, `stream_blob_subject`, `guardian_proposal`, `guardianship_request`, `guardianship` — then `person`, all-or-nothing in one transaction. Eight of those FKs are `ON DELETE CASCADE`; **`stream_blob_subject` is `ON DELETE NO ACTION`**, so it must be deleted explicitly **before** the person row, or `delete from person` would raise an FK violation and abort the purge. The other eight are deleted explicitly too — so the purge stays correct if a cascade is later dropped, and the audit reflects exactly what was removed. It is **guardian-gated** (only a guardian of the person may purge them; a non-guardian fails loud), **idempotent** (an already-gone person is a no-op success, never an error), and **audited** (an `audit_log` row via `_audit_append`, action `person.deleted`). It follows the house RPC conventions: pinned empty `search_path`, schema-qualified identifiers, `revoke … from public, anon` + `grant … to authenticated`.

2. **One delete path — `RosterAuthority.delete`.** Every delete call site (the `RosterListView` swipe-delete and the `PersonDetailView` "Remove from roster" button) now routes through `RosterAuthority.delete` rather than calling `RosterStore.delete` directly. The authority is the single writer; routing through it (a) purges the server, (b) records the tombstone, and (c) refreshes the published `people` so the live list updates at once (the #504 fix). The order inside `delete` is deliberate: **record the tombstone first** (before anything that can throw), then remove locally + re-publish, then call the server purge **fail-soft** — a transport failure rethrows so the caller can surface a retry, but the tombstone and local removal have already landed.

3. **Durable deletion tombstone — `DeletionTombstone`.** A small persisted set of deliberately-deleted person UUIDs (a JSON file in Application Support, excluded from iCloud backup). It is the marker that tells the heal a person was deliberately removed, so the heal skips them until the server purge confirms.

## 3. The tombstone, and why it is needed

The server purge alone does not fully close the bug, because the purge can fail or race a relaunch. Consider: the user deletes a person, the local row is removed, but the `delete_person` RPC fails (offline, transport blip) — or the app is killed before the RPC completes. On the next launch the server still owns the person, the local roster does not, and the heal resurrects them. The window is small but real, and a resurrected deleted child is exactly the failure we cannot ship.

The tombstone closes that window. Recorded **before** the server call, it persists across launches, and the heal consults it: a tombstoned id is never published and never written back to disk, no matter what the server returns. So even a failed/abandoned purge keeps the person gone locally — the user re-deletes nothing; a later successful purge (a retry) confirms it server-side.

The tombstone is **not** biometric data: it is a set of opaque person UUIDs the owner chose to delete — no face vectors, no names, no captures. A leaked tombstone reveals only "this device deleted some person with id X", meaningless without the separately-encrypted, separately-purged roster. So it is stored as plain JSON (not encrypted), but excluded from backup to match the roster's on-device-only posture. Its `save` is best-effort fail-soft: aborting a delete because a tiny metadata file could not be written would be worse than the marker being momentarily absent (the worst case is a re-deletable resurrection, not data loss).

## 4. The heal interaction

`rehydrateFromServerIfNeeded` (#473) changes in exactly two small ways:

- **Skip tombstoned ids.** The merge loop that rebuilds server-sourced people now also filters `!tombstone.contains(row.personID)`. A non-tombstoned reinstall-gap person heals exactly as before (so #473 is fully intact); a tombstoned person is neither published nor persisted.
- **Prune confirmed tombstones.** When a successful refresh returns a non-empty row set that **no longer includes** a tombstoned id, the purge has confirmed server-side and the tombstone entry is pruned (it has done its job). We deliberately prune only against a non-empty row set: an empty/failed refresh is indistinguishable from a transport blip in the name-source contract, and pruning on empty could drop a tombstone before the purge truly landed, re-opening the resurrection window for the next heal.

The unreadable-roster guard, the idempotency latch, the not-signed-in no-op, and the cloud-only-vs-rebuilt persistence rule are all untouched.

## 5. Why forward-only, and no group-key rotation

Purging a person's server rows stops **future** recognition and removes the stored biometric, but it cannot reach copies already distributed into other members' Photos. This is the same forward-only honesty the product states everywhere about revocation (`PROTOCOL.md` §6; "we can't reach into anyone else's photos"). Deletion is content removal, not a promise to un-distribute.

We deliberately do **not** rotate the Click group key on a person delete. Group-key rotation is the mechanism for **member** revocation — when an account loses access to a Click, the key advances so they cannot read future content. Deleting a **person** (one child's templates + the wraps that open them) removes content; it does not change who the Click's members are or what they may read. The other members and the Click's group key are untouched, so the cheaper "delete the rows" is the correct and complete operation, and a rotation here would be meaningless work.

## 6. Consequences

- A deleted person is gone locally, gone server-side, and stays gone across reinstalls — the resurrection bug is closed.
- A deleted person's biometric ciphertext no longer lingers on the server (a real privacy improvement, independent of the visible bug).
- Delete is now `async` (it makes a network call). UI call sites run it in a `Task`; a server-purge failure surfaces the existing "couldn't remove them" affordance, and the tombstone + local removal mean the person is already gone meanwhile.
- `delete_person` is idempotent, so a client retry after a failed purge is safe and is the intended recovery path.

## 7. Reversibility

The purge is **not** reversible — by design, deletion removes the biometric. Within a session, a just-deleted person can be re-enrolled from scratch (a fresh capture), which mints a new person id; it does not recover the old templates. The tombstone is keyed by the old id, so a re-enrolment (new id) is unaffected by it.

The server RPC is additive (`create or replace function`) and idempotent DDL; it can be superseded by a later migration without a data migration. The tombstone file is local and self-pruning.

## 8. Relates to

- [#504] — delete did not refresh the published roster; rolled into this change.
- [ADR-0007](0007-encrypted-face-crop-sidecar.md) — the sidecar crypto-shred a local delete already performed; the server purge is its server-side counterpart.
- `data-model.md` §7.3 — the person + guardianship lifecycle RPCs (`delete_person` joins them).
- `PROTOCOL.md` §6 (forward-only revocation) / §8 (on-disk + deletion posture) — the deletion-semantics paragraph this ADR adds.
- Migration `0056_delete_person.sql`.
