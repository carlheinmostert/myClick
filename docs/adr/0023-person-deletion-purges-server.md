# ADR 0023 — Deleting a person purges the server; a durable tombstone stops the reinstall-heal from resurrecting them

*Status: Accepted (2026-06-29). Deleting a person on-device removed only the local encrypted `roster.json` row and sent no server RPC, so the person's server footprint (content-key wraps, embedding ciphertext, opt-ins, guardianships) survived. The #473 reinstall-heal then saw a person the server still owned but the local roster had lost, could not tell a deliberate delete from a reinstall gap, and rebuilt them on the next launch — a deleted child reappeared. This ADR adds the missing server purge (`delete_person`, migration `0056`), routes every delete call site through `RosterAuthority.delete`, and introduces a durable on-device deletion tombstone so the heal can never resurrect a deliberately-deleted person before the purge confirms. Closes [#504] and the resurrection bug. **Amended 2026-07-20** ([section 6](#6-the-retry-the-tombstone-always-implied)): the retry this ADR leaned on in three places was never implemented, so a delete whose server purge failed left the person gone from the device but fully live on the server — biometric intact, still recognised by name by the camera, with no way for the user to retry. That is a **fail-open**, and it was hit for real on device build 2003. The tombstone becomes a purge-**state** intent record, and `reconcilePendingPurges` re-drives unconfirmed purges at launch, on foreground and on reconnect; the tombstone-first ordering and the server-purge model are unchanged. The fix is on branch `fix/roster-purge-reconciler` (`9510bb66`) and is **not yet merged**. Relates to [ADR-0007](0007-encrypted-face-crop-sidecar.md), `data-model.md` §7.3, `PROTOCOL.md` §6/§8, and migration `0056_delete_person.sql`.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [The tombstone, and why it is needed](#3-the-tombstone-and-why-it-is-needed)
4. [The heal interaction](#4-the-heal-interaction)
5. [Why forward-only, and no group-key rotation](#5-why-forward-only-and-no-group-key-rotation)
6. [The retry the tombstone always implied](#6-the-retry-the-tombstone-always-implied) *(added 2026-07-20)*
7. [Consequences](#7-consequences)
8. [Reversibility](#8-reversibility)
9. [Relates to](#9-relates-to)

## 1. Context

A person (the holder, or an enrolled child) lives in two places: the device's local encrypted `roster.json` (the recognition templates the camera reads) and the server (E2EE ciphertext — embeddings, content-key wraps — plus opt-ins and guardianships, the rows that survive a reinstall so #473 can heal the roster back).

Deletion only ever touched the first. `RosterStore.delete` hard-deleted the local roster row and crypto-shredded the person's capture sidecars (ADR-0007), but sent **no** server RPC. Every server row for the person remained.

That alone would be a quiet privacy problem (a deleted child's biometric ciphertext lingering on the server). It became a visible bug because of #473. `RosterAuthority.rehydrateFromServerIfNeeded` runs on every launch / sign-in: for any person the server still owns but the local roster has lost, it rebuilds their captures from the server and re-persists them — the reinstall heal. It **cannot tell a deliberate delete apart from a reinstall gap**: both look like "the server has this person, the local roster does not." So after a delete, the very next heal rebuilt the deleted person and wrote them back to `roster.json`. The deleted child reappeared.

A second, related defect (#504): the swipe-delete call site in `RosterListView` called `store.delete` directly rather than through `RosterAuthority`, so the published `people` list did not refresh immediately — the row could linger visually until a manual reload.

## 2. Decision

**An owner-initiated delete purges the server too, through one delete path, guarded by a durable tombstone.**

Three parts, landing together (the triggering feature ships its own protocol + data-model updates):

1. **Server purge — `delete_person(p_person_id)` (migration `0056`).** A `SECURITY DEFINER` RPC that deletes, in FK-safe order (children first, then the person row), **every** server row referencing the person. There are **nine** such tables (verified against staging): `content_key_wrap`, `embedding`, `optin`, `event_exclusion`, `distribution_revocation`, `stream_blob_subject`, `guardian_proposal`, `guardianship_request`, `guardianship` — then `person`, all-or-nothing in one transaction. Eight of those FKs are `ON DELETE CASCADE`; **`stream_blob_subject` is `ON DELETE NO ACTION`**, so it must be deleted explicitly **before** the person row, or `delete from person` would raise an FK violation and abort the purge. The other eight are deleted explicitly too — so the purge stays correct if a cascade is later dropped, and the audit reflects exactly what was removed. It is **guardian-gated** (only a guardian of the person may purge them; a non-guardian fails loud), **idempotent** (an already-gone person is a no-op success, never an error), and **audited** (an `audit_log` row via `_audit_append`, action `person.deleted`). It follows the house RPC conventions: pinned empty `search_path`, schema-qualified identifiers, `revoke … from public, anon` + `grant … to authenticated`.

2. **One delete path — `RosterAuthority.delete`.** Every delete call site (the `RosterListView` swipe-delete and the `PersonDetailView` "Remove from roster" button) now routes through `RosterAuthority.delete` rather than calling `RosterStore.delete` directly. The authority is the single writer; routing through it (a) purges the server, (b) records the tombstone, and (c) refreshes the published `people` so the live list updates at once (the #504 fix). The order inside `delete` is deliberate: **record the tombstone first** (before anything that can throw), then remove locally + re-publish, then call the server purge **fail-soft** — a transport failure rethrows so the caller can tell the user, but the tombstone and local removal have already landed. *(This originally read "so the caller can surface a retry". No retry existed until 2026-07-20 — the rethrow reached the UI, but nothing anywhere re-called the purge, and the roster row a user might have retried from was already gone. See [section 6](#6-the-retry-the-tombstone-always-implied).)*

3. **Durable deletion tombstone — `DeletionTombstone`.** A small persisted set of deliberately-deleted person UUIDs (a JSON file in Application Support, excluded from iCloud backup). It is the marker that tells the heal a person was deliberately removed, so the heal skips them until the server purge confirms. *(As of the [section 6](#6-the-retry-the-tombstone-always-implied) amendment this is a map of id to purge state rather than a bare set — the marker's meaning is unchanged, but it now also records whether the purge it stands for has actually landed.)*

## 3. The tombstone, and why it is needed

The server purge alone does not fully close the bug, because the purge can fail or race a relaunch. Consider: the user deletes a person, the local row is removed, but the `delete_person` RPC fails (offline, transport blip) — or the app is killed before the RPC completes. On the next launch the server still owns the person, the local roster does not, and the heal resurrects them. The window is small but real, and a resurrected deleted child is exactly the failure we cannot ship.

The tombstone closes that window. Recorded **before** the server call, it persists across launches, and the heal consults it: a tombstoned id is never published and never written back to disk, no matter what the server returns. So even a failed/abandoned purge keeps the person gone locally — the user re-deletes nothing; a later successful purge confirms it server-side.

*That later purge is the half this ADR described but did not build.* Until 2026-07-20 nothing re-drove a failed purge, so "gone locally" could persist indefinitely alongside a person who was still entirely live on the server — the fail-open recorded in [section 6](#6-the-retry-the-tombstone-always-implied). The tombstone's own reasoning was sound; what was missing was anything that acted on it.

The tombstone is **not** biometric data: it is a set of opaque person UUIDs the owner chose to delete — no face vectors, no names, no captures. A leaked tombstone reveals only "this device deleted some person with id X", meaningless without the separately-encrypted, separately-purged roster. So it is stored as plain JSON (not encrypted), but excluded from backup to match the roster's on-device-only posture. Its `save` is best-effort fail-soft: aborting a delete because a tiny metadata file could not be written would be worse than the marker being momentarily absent (the worst case is a re-deletable resurrection, not data loss).

## 4. The heal interaction

`rehydrateFromServerIfNeeded` (#473) changes in exactly two small ways:

- **Skip tombstoned ids.** The merge loop that rebuilds server-sourced people now also filters `!tombstone.contains(row.personID)`. A non-tombstoned reinstall-gap person heals exactly as before (so #473 is fully intact); a tombstoned person is neither published nor persisted.
- **Prune confirmed tombstones.** When a successful refresh returns a non-empty row set that **no longer includes** a tombstoned id, the purge has confirmed server-side and the tombstone entry is pruned (it has done its job). We deliberately prune only against a non-empty row set: an empty/failed refresh is indistinguishable from a transport blip in the name-source contract, and pruning on empty could drop a tombstone before the purge truly landed, re-opening the resurrection window for the next heal.

The unreadable-roster guard, the idempotency latch, the not-signed-in no-op, and the cloud-only-vs-rebuilt persistence rule are all untouched.

## 5. Why forward-only, and no group-key rotation

Purging a person's server rows stops **future** recognition and removes the stored biometric, but it cannot reach copies already distributed into other members' Photos. This is the same forward-only honesty the product states everywhere about revocation (`PROTOCOL.md` §6; "we can't reach into anyone else's photos"). Deletion is content removal, not a promise to un-distribute.

We deliberately do **not** rotate the Click group key on a person delete. Group-key rotation is the mechanism for **member** revocation — when an account loses access to a Click, the key advances so they cannot read future content. Deleting a **person** (one child's templates + the wraps that open them) removes content; it does not change who the Click's members are or what they may read. The other members and the Click's group key are untouched, so the cheaper "delete the rows" is the correct and complete operation, and a rotation here would be meaningless work.

## 6. The retry the tombstone always implied

*Added 2026-07-20. This **amends** the ADR; it does not supersede it. The tombstone-first ordering ([section 2](#2-decision)), the nine-table server purge, and the heal interaction ([section 4](#4-the-heal-interaction)) are unchanged — they were correct. What changed is that the retry this document leaned on in three places, and that the code's own comments promised, did not exist. It does now. The fix is on branch `fix/roster-purge-reconciler` (`9510bb66`) and is **not yet merged**.*

### 6.1 The defect: a purge nothing ever re-drove

`RosterAuthority.delete` does three things in order — record the durable tombstone, remove the local roster row, call `delete_person`. That ordering is deliberate and stands exactly as [section 2](#2-decision) sets it out: the tombstone must land first, or a heal running between the local removal and the purge could resurrect a person whose delete had already succeeded locally.

But the RPC can fail, and **nothing ever called it again**. `deleteApi.deletePerson` had exactly one call site in the entire app — `delete` itself. No queue, no reconciler, no driver, no scheduled work of any kind. The retry described in this ADR, and promised in the doc comments on `RosterAuthority.delete`, `PersonDeletionApi.deletePerson` and `RosterRemoval.purge`, was a mechanism that had never been built.

It was hit for real on 2026-07-20, on device build 2003. A person was deleted, the purge RPC failed, and:

- the person vanished from My Family **permanently**;
- every server row for them stayed intact — embedding ciphertext, opt-in, content-key wrap;
- the camera went on **recognising them by name, at a strong score**;
- an app restart did not help, and could not: the tombstone is durable and correctly kept the heal from re-adding them, while the server rows were untouched, so every launch reproduced the same state exactly;
- no roster row was left in the UI to retry from, so the state was **terminal** — the user had no move at all.

**This is a fail-open**, which is why it is recorded here rather than filed away as an ordinary defect. The product's guarantee is that a face the pipeline cannot confidently recognise gets obscured; this delivered the opposite — a person their owner had deliberately deleted stayed recognisable, with their biometric live on the server. It was confirmed server-side and the stuck row purged out of band to clear it.

Worth being precise about where the fault lay: the tombstone was doing its job. It is the reason the person stayed gone locally, exactly as [section 3](#3-the-tombstone-and-why-it-is-needed) intends. The defect was that **"gone locally" was quietly treated as "gone"**.

### 6.2 The tombstone becomes an intent record, not a completion receipt

The tombstone stored a bare set of ids, so membership meant "deliberately deleted" and nothing more. That is enough to block a resurrection, but not enough to finish a purge: an id in the set carried no answer to "does this person still exist on the server?", so nothing could tell which entries still owed work. The record now carries state.

- **Storage.** `[UUID]` becomes `[UUID: PurgeState]` — `.pendingPurge` or `.purgeConfirmed` — in a versioned envelope (`{"version": 2, "entries": [...]}`).
- **The resurrection guard is unchanged.** `contains(_:)` — the check every heal path calls — is true in **both** states. State selects who gets retried; it never selects who gets published. A confirmed entry is still a tombstone, and is still skipped by the heal until the server itself stops listing the id.
- **Legacy files migrate forward as unconfirmed.** Installs predating the fix hold the original bare array. `load` accepts that shape and reads every id in it as `.pendingPurge`. That is the only safe reading — a legacy entry carries no evidence its purge ever landed, and a redundant idempotent RPC costs one cheap no-op, where a wrongly-confirmed entry re-opens the fail-open. The alternative was worse than merely untidy: a decode that threw on the legacy shape would have emptied the tombstone on every install in the field, switching off the very guard this ADR exists to provide.
- **Pruning is untouched in principle.** [Section 4](#4-the-heal-interaction) still describes it exactly — entries are pruned only when a non-empty server row set no longer contains the id, the server's own word, and never on a local write. It now also clears an entry still marked unconfirmed, because the server not listing the person is *stronger* evidence than our own RPC's return value: it covers a purge that landed from another device, or one whose response was lost in transit.

### 6.3 What drives the retry, and why re-calling is safe

`RosterAuthority.reconcilePendingPurges()` re-calls the purge for every unconfirmed entry, marking each confirmed as it succeeds and leaving the rest owed. It is driven from the three signals the app already has: at launch once provisioning completes, on foreground (`scenePhase == .active`), and inside the existing `performReconnect` — the one connectivity-restored routine, shared by the manual reconnect tap and the offline foreground path. No reachability monitor was invented for it; the app has none, and a fabricated one would have been new failure surface for no gain.

An unconditional retry is safe because **`delete_person` is idempotent by construction** — verified by reading the deployed function on staging, which returns silently when the person no longer exists. [Section 2](#2-decision) already asserted that idempotency, and [section 7](#7-consequences) already called a retry the intended recovery path; the amendment is simply that something now depends on it.

Two shape decisions are worth recording. The reconciler **never throws** — every caller is a lifecycle hook where an error would take out unrelated launch or foreground work — so it publishes its outcome rather than propagating it. And a persistent failure is **visible**: `RosterAuthority` publishes `unconfirmedPurgeCount` and `lastPurgeFailure`, rendered as a readout in Settings › Developer beside the sidecar line. A purge stuck failing is exactly the load-bearing failure the house rule says must be loud rather than silent — and part of why the original bug survived as long as it did is that nothing anywhere counted it.

### 6.4 The sentences that were aspirational

This ADR asserted the retry three times before it existed. They are recorded verbatim, because a documented guarantee going unbuilt is precisely what these records are for.

| Where | What it said | What was true until 2026-07-20 |
|---|---|---|
| [Section 2](#2-decision), part 2 | "a transport failure rethrows so the caller can surface a retry" | The rethrow was real, and the UI did show a failure. But no code path anywhere re-called the purge, and the roster row a user might have retried from was already gone from the list. |
| [Section 3](#3-the-tombstone-and-why-it-is-needed) | "a later successful purge (a retry) confirms it server-side" | There was no later purge. Nothing scheduled, queued or triggered one. |
| [Section 7](#7-consequences) | "a client retry after a failed purge is safe and is the intended recovery path" | The idempotency was real and verified. "The intended recovery path" described an intention; no implementation existed. |

Each is corrected in place, and each correction points back here.

## 7. Consequences

- A deleted person is gone locally, gone server-side, and stays gone across reinstalls — the resurrection bug is closed. **When the purge succeeds.** Where it failed, only "gone locally" held, and until the [section 6](#6-the-retry-the-tombstone-always-implied) amendment there was nothing to complete the other half.
- A deleted person's biometric ciphertext no longer lingers on the server (a real privacy improvement, independent of the visible bug).
- Delete is now `async` (it makes a network call). UI call sites run it in a `Task`; a server-purge failure surfaces the existing "couldn't remove them" affordance, and the tombstone + local removal mean the person is already gone **from this device** meanwhile — they remain live on the server until a purge lands, which is why the retry in [section 6](#6-the-retry-the-tombstone-always-implied) is load-bearing rather than a nicety.
- `delete_person` is idempotent, so a client retry after a failed purge is safe and is the intended recovery path. *(It was the intended path from the start, but nothing implemented it until 2026-07-20; `reconcilePendingPurges` is now the thing that relies on it.)*
- An outstanding purge is now countable and visible — `unconfirmedPurgeCount` and `lastPurgeFailure`, with a Settings › Developer readout — so a delete that has not finished can be seen rather than inferred.

## 8. Reversibility

The purge is **not** reversible — by design, deletion removes the biometric. Within a session, a just-deleted person can be re-enrolled from scratch (a fresh capture), which mints a new person id; it does not recover the old templates. The tombstone is keyed by the old id, so a re-enrolment (new id) is unaffected by it.

The server RPC is additive (`create or replace function`) and idempotent DDL; it can be superseded by a later migration without a data migration. The tombstone file is local and self-pruning.

The tombstone's on-disk format is versioned as of the [section 6](#6-the-retry-the-tombstone-always-implied) amendment, and its reader accepts the original bare-array shape, so upgrading needs no migration step. Downgrading does not have the same property, and it is worth stating plainly: a pre-amendment build reading a v2 envelope cannot decode it and treats the tombstone as empty, which switches the resurrection guard off for any pending entry. That only bites a device rolled back to an older build while a tombstone exists — a TestFlight-only path, not a user-facing one — but it is a real edge, and the honest mitigation is not to roll back past this change rather than to claim the format is bidirectional.

## 9. Relates to

- [#504] — delete did not refresh the published roster; rolled into this change.
- [ADR-0007](0007-encrypted-face-crop-sidecar.md) — the sidecar crypto-shred a local delete already performed; the server purge is its server-side counterpart.
- `data-model.md` §7.3 — the person + guardianship lifecycle RPCs (`delete_person` joins them).
- `PROTOCOL.md` §6 (forward-only revocation) / §8 (on-disk + deletion posture) — the deletion-semantics paragraph this ADR adds.
- Migration `0056_delete_person.sql`.
- Branch `fix/roster-purge-reconciler` (`9510bb66`), **unmerged** — the [section 6](#6-the-retry-the-tombstone-always-implied) amendment: `DeletionTombstone` purge state + legacy migration, `RosterAuthority.reconcilePendingPurges`, the launch / foreground / `performReconnect` drivers, and the Settings › Developer readout.
