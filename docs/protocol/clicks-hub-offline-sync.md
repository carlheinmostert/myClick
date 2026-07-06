# Clicks Hub Offline Sync

## Table of Contents

1. [Status](#status)
2. [Problem](#problem)
3. [Local snapshot contract](#local-snapshot-contract)
4. [Server revision RPC](#server-revision-rpc)
5. [Client sync algorithm](#client-sync-algorithm)
6. [TTL and stale posture](#ttl-and-stale-posture)
7. [Hard expiry and family-only emergency capture](#hard-expiry-and-family-only-emergency-capture)
8. [Admin actions require fresh sync](#admin-actions-require-fresh-sync)
9. [Honest limits](#honest-limits)

---

## Status

Active. Lands with the Clicks Hub offline resilience wave (2026-07-05 investigation handover).
Companion to `docs/data-model.md` §7.10 (RPC surface) and the iOS `ClicksHubSnapshotStore`.

Cross-reference: the separate public **`myclick-protocol`** repo (`PROTOCOL.md`) defines
cryptography; this document defines the **client-side hub bundle cache and sync cursor** —
what may be stored locally, how long it may drive recognition, and when admin actions must
wait for a fresh server read.

## Problem

Parents and school photographers open myClick without connectivity. A cold launch must still
paint the My Clicks hub and must **not** block Mode A capture while the network is slow.
The company cannot hold cleartext biometrics on the server, so the hub bundle is composed
from existing encrypted RPC reads and cached on-device under the same encrypted-file posture
as `RosterStore` and `NotifCache`.

## Local snapshot contract

Per signed-in account, the client persists one encrypted JSON blob (`ClicksHubSnapshot`) containing:

- `list_my_clicks` rows + on-device resolved display names
- `list_my_premises` rows
- `my_actionable_counts` totals
- Per capture-eligible Click: opaque `fetch_my_group_key_wraps` + `fetch_roster_ciphertext` payloads
- `serverRevision` — opaque stamp from `get_my_clicks_hub_revision`
- `fetchedAt` / `validUntil` — `fetchedAt + 24h` after each successful sync

Ciphertext is stored as received; decrypted display strings match what the app already held in memory.

## Server revision RPC

```sql
get_my_clicks_hub_revision() → { revision: text, changed_at: timestamptz }
```

- **revision** — SHA-256 hex digest of a deterministic aggregate over every Click the caller
  belongs to (membership flags, streaming settings, max group-key version, premises count,
  approved/pending opt-in counts). Changes when any hot-path hub or capture RPC would change.
- **changed_at** — latest membership/Click creation timestamp in that aggregate (UI hint only).

The RPC is membership-scoped via `auth.uid()`; it returns no ciphertext and no names.

## Client sync algorithm

On cold launch and foreground:

1. Load the persisted snapshot synchronously — hydrate hub list + cached capture artefacts.
2. Start background sync (never gates the shutter).
3. Call `get_my_clicks_hub_revision()`.
4. If `revision` equals the snapshot's `serverRevision` → extend `validUntil` by 24h, clear stale flags, done.
5. If changed → batch-refetch the hot-path RPCs, replace the snapshot atomically, reset the 24h window.

On transport failure: keep the last snapshot, set stale, show honest copy. Never silently drop to an empty hub when a snapshot exists.

## TTL and stale posture

| State | Hub | Capture |
| --- | --- | --- |
| Fresh (<24h, sync OK) | Normal | Full cached union |
| Stale (24h+, snapshot present) | Full list + stale banner | Last-known union; forward-only revocation applies on next sync |
| Sync in progress | Show cached | Never block shutter |
| Empty cache + offline | "Connect to load your Clicks" | Family-only emergency (below) or fail-closed |

Stale recognition is an availability trade-off stated plainly in UI copy — not a silent guarantee.

## Hard expiry and family-only emergency capture

When **no persisted snapshot exists** and live RPCs fail (first install offline, cache cleared,
or JWT unusable before first sync):

- The hub shows **Connect to load your Clicks** — not a blank list with no explanation.
- Capture falls back to **family-only emergency**: if the device holds a home (family) Click id
  in `HomeClickStore` **and** the local `RosterStore` has enrolled people, recognition uses
  those local templates for the family Click only. No school/peer Clicks, no server roster
  ciphertext — fail-closed for everyone else.

This path exists only when the hub bundle is empty; it does not override a stale-but-present snapshot.

## Admin actions require fresh sync

Governance RPCs (admit/remove member, group-key rotation, bulk approve/reject) require a **fresh**
hub sync (snapshot present and within the 24h window). The client blocks these actions with plain
copy when stale — the server remains authoritative, but the admin must not act on membership state
that may be days old.

## Honest limits

- Forward-only revocation: offline capture may still recognise someone removed until sync.
- Key rotation while offline: new opt-ins invisible; removed members may still match until sync.
- JWT expiry: long offline may block sync while cached crypto still works within tolerance.
- Detail screens (members list, recognised people) are not cached in v1 — hub list + capture only.
