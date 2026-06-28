# ADR 0021 — Smart pocket: a persistent local replica of shared Stream photos with server-authoritative revocation

*Status: ACCEPTED as direction (founder decision 2026-06-28); the open questions of [§4](#4-honest-limits-and-open-questions) are now **RESOLVED** (founder decisions 2026-06-28), so implementation proceeds **by slices**: **Slice 1** = the persistence flip (keep the warmed feed by default instead of treating it as throwaway); **Slice 2** = the authenticated `fetch_revocations` pull feed plus the server-side withdrawal resolution that expands a per-`(person_id, click_id)` marker to blob ids at read time; **Slice 3** = the content-free APNs background wake that prompts the pull. The Stream receive cache ([PROTOCOL.md §8.10](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md)) evolves from an ephemeral "cache what you scrolled past" into a **persistent local replica** — a "smart pocket" — that keeps shared photos on-device for the duration of their relay retention window (a cached copy never outlives the window the relay would itself have served, capped at a **90-day** local ceiling) **and** enforces the revocation promise by **obeying** the relay's delete/version signals, not by re-fetching to check. The reframe is that persistence and revocation are not in tension: revocation is obeying a delete, not re-downloading. The revocation path has two halves — a **pull-reconcile backstop** (mandatory, already shipped this session) and an **authenticated push-delete** (the new immediacy upgrade, now **on by default**: a content-free APNs background wake plus the authenticated `fetch_revocations` pull feed). This is a privacy-posture change (more decrypted shared photos at rest, longer — bounded to the relay retention window) and so it owns its own brand + protocol updates: a forward-looking PROTOCOL.md delta near §8.10 / §9 / §11 and a "what we store" line, landing spec-first with the feature. Relates to [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) (the streaming relay + Light Table publish model), [ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md) (the on-device encrypted store and its lanes), and [ADR-0008](0008-pocket-metadata-per-item-sidecars.md) (per-item sealed sidecars — the primitive the metadata DB generalises).*

## Table of contents

1. [Context](#1-context)
   - [1.1 The reframe: cache versus store](#11-the-reframe-cache-versus-store)
   - [1.2 Why persistence does not break revocation](#12-why-persistence-does-not-break-revocation)
   - [1.3 The foundation already built this session](#13-the-foundation-already-built-this-session)
2. [Decision](#2-decision)
   - [2.1 Relay as consent authority, pocket as agent](#21-relay-as-consent-authority-pocket-as-agent)
   - [2.2 The two-halves delete path](#22-the-two-halves-delete-path)
   - [2.3 The local metadata DB](#23-the-local-metadata-db)
   - [2.4 Bounds and eviction — store and cache](#24-bounds-and-eviction--store-and-cache)
   - [2.5 The precise guarantee](#25-the-precise-guarantee)
3. [Alternatives considered and rejected](#3-alternatives-considered-and-rejected)
4. [Honest limits and open questions](#4-honest-limits-and-open-questions)
   - [4.1 The agreed "what we store" line (verbatim)](#41-the-agreed-what-we-store-line-verbatim)
5. [Consequences](#5-consequences)
6. [References](#6-references)

## 1. Context

### 1.1 The reframe: cache versus store

The Stream's receive feed already keeps an encrypted on-disk display copy of each received photo so a relaunch renders the feed from local ciphertext with no network and no key recovery ([PROTOCOL.md §8.10](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md), the encrypted on-disk display cache). It was framed as a **cache**: a performance copy of what you scrolled past, droppable at will, re-fetched on a miss. The earlier instinct — *"a cache, not a store"* — was a privacy reflex: keep less, keep it briefly, so a withdrawal has less to chase.

That framing **conflated the requirement with one implementation.** The requirement is *obey a withdrawal*. One way to obey it is to keep nothing for long and re-fetch to check — an ephemeral cache that, by re-asking the relay, never serves a photo the relay would now deny. But re-fetching is not what makes a withdrawal land; **obeying a delete signal is.** A persistent store that honours delete/version signals enforces withdrawal exactly as well as a re-fetching cache, because both ultimately depend on the device syncing with the relay, and neither can reach a device that is powered off. The re-fetch cache's apparent safety is an illusion of frequency, not a different guarantee.

So the receive cache should become what it always wanted to be: a **persistent local replica** — a "smart pocket" — that keeps shared photos on-device indefinitely (bounded only by storage), while enforcing the revocation promise by obeying the relay's delete and version signals. Persistence and revocation are not in tension. This ADR records that reframe and the design it unlocks.

### 1.2 Why persistence does not break revocation

The clean way to see it is to split the system into two roles:

- The **relay is the consent authority.** It is the single source of truth for *liveness and consent*: who is still allowed to hold a blob, what has been withdrawn, the current per-blob version, and the per-Click consent epoch ([PROTOCOL.md §11.3](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) / [§11.4](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md)). The relay never holds a key, never decrypts, never sees a face — it reasons over metadata only.
- The **smart pocket is the relay's agent.** It mirrors the *content* (the encrypted blobs the device was already authorised to decrypt) and enforces the relay's consent state on-device: when the relay says a blob is gone, version-stale, or expired, the pocket crypto-shreds its copy.

Truth lives in one place (the relay); bytes and local enforcement live in the other (the pocket). A persistent replica that obeys its authority is the standard offline-first pattern, not a novelty: Signal and WhatsApp keep your messages locally and **honour delete-for-everyone and disappearing-message timers**; a CDN keeps edge copies and **obeys a purge**. None of those re-downloads every message on every open to check it is still allowed — they keep the bytes and act on an invalidation. The smart pocket is that pattern applied to shared photos.

The whole worry that motivated "cache, not store" — *a withdrawn child lingering on someone's phone* — is therefore not solved by ephemerality and not introduced by persistence. It is solved by a **solid delete path**, which both models need and which a persistent store can have in full.

### 1.3 The foundation already built this session

This is not a green-field design. The persistence-and-reconcile spine shipped this session on `feat/stream-speed-cache-prefetch` and is on the device in **build 975** (the integration build). Two pieces are already live:

- **Receive-side reconcile** — the self-healing backstop. On every feed refresh the device enumerates its cached entries and crypto-shreds any blob that is **absent from the relay's live listing**, **past its stored expiry**, or **version-stale** (a CAS `version` mismatch, the [PROTOCOL.md §8.10](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) "re-blur / version invalidation" rule). This reconciles against **both** sides — cache-vs-live and the per-entry expiry — so a never-listed-this-session blob is still caught.
- **Full-feed warming** — on open, the whole feed is cached, not only what the user scrolls past.

Those two are exactly the substrate the smart pocket builds on. The smart pocket = **persistence-by-default** (keep the warmed feed instead of treating it as throwaway) + **authenticated push-deletes** (the immediacy upgrade) + a **richer per-blob metadata DB** layered over the existing per-item sidecars ([ADR-0008](0008-pocket-metadata-per-item-sidecars.md)). The reconcile that shipped is not throwaway work; it becomes the mandatory backstop of the two-halves path below.

## 2. Decision

### 2.1 Relay as consent authority, pocket as agent

Adopt the role split of [§1.2](#12-why-persistence-does-not-break-revocation) as the governing model. The relay is authoritative for liveness and consent; the pocket is its on-device agent for content and enforcement. The pocket **never** decides on its own that a blob is still allowed by re-deriving consent — it holds bytes it was authorised to hold and obeys the relay's signals to drop them. This keeps the privacy reasoning in one place and makes the pocket's job narrow and auditable: mirror, obey, shred.

### 2.2 The two-halves delete path

Revocation enforcement on the device has two complementary halves. The first is mandatory and exists; the second is the new immediacy upgrade.

**Half 1 — pull-reconcile (the self-healing backstop, mandatory).** On every sync, reconcile the local pocket against the relay's authoritative live set, exactly as the shipped reconcile ([§1.3](#13-the-foundation-already-built-this-session)) does: any entry that is **absent-from-live**, **version-stale**, or **expired** is crypto-shredded. This half **must remain**, non-negotiably, because it is the **only** mechanism that catches a *missed* signal. A missed delete means a withdrawn child lingering, which is the one failure the whole feature must never produce. The backstop is what makes the push half (which can be dropped) safe to rely on.

**Half 2 — push-deletes (the immediacy upgrade, the new part).** The relay sends an **authenticated** "shred blob X" signal — over APNs and/or a pull-on-wake revocation feed — so the device drops the blob within seconds, even in the background, instead of only on the next open. This turns *"revoked on next sync"* into *"revoked promptly."* The push is an optimisation on top of the backstop, never a replacement for it: a dropped or delayed push falls back to the pull-reconcile, which will catch it on the next sync. The push payload is **metadata-only and server-blind** — opaque blob id(s) plus the monotone revoked epoch — consistent with the metadata-only posture of [PROTOCOL.md §11.3](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md); it never carries a key, a face, or a name.

The division of labour mirrors the streaming withdrawal split already in the protocol ([PROTOCOL.md §11.7](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md)): the *server-side* stop is immediate and unconditional; the *device-side* enforcement is eventual and best-effort but always fails **safe** (a missed signal keeps the photo cached until the next reconcile drops it — it never re-opens access).

### 2.3 The local metadata DB

The pocket is indexed by a **local metadata database** — one row per cached blob — with the encrypted blobs stored as content references. The current per-item sidecar journal ([PROTOCOL.md §8.10](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md); [ADR-0008](0008-pocket-metadata-per-item-sidecars.md)) is the primitive version of this; the smart pocket generalises it into a queryable index that can drive reconcile, eviction, and push-delete lookups efficiently at feed scale. Each row carries, at least:

- `blobID` — the opaque relay blob id (the push-delete and reconcile key).
- `version` / CAS — the per-blob version fingerprint, compared against the relay's listing to catch a same-id mutation ([PROTOCOL.md §11.9](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md)).
- `consent-epoch` — the monotone per-Click epoch the blob was sealed at ([PROTOCOL.md §11.3](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md)).
- `click_id` — the Click the blob belongs to.
- the **subject set** (or a reference to it) — the recognised persons in the blob, for local filtering and for resolving a per-`(person_id, click_id)` withdrawal to the affected entries.
- `cachedAt`, `lastSeenLive` — when the entry was stored and when it was last confirmed present in the live listing.
- `expiry` — `min(relay expires_at, cachedAt + a local ceiling)`, the same TTL rule as [PROTOCOL.md §8.10](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md).

The wrapped per-blob content key stays in the entry's sealed sidecar (the only wrapped-key copy), so crypto-shred is unchanged: dropping the key first makes the bytes unrecoverable immediately, with the metadata-DB row and the blob removed alongside. The metadata DB itself holds **no plaintext** beyond opaque ids and integers — no key, no face, no name.

### 2.4 Bounds and eviction — store and cache

"Keep forever" is the **default intent**, not an absolute. A persistent replica still needs bounds, so the pocket is a **store and a cache**, with a long/indefinite default rather than a short leash:

- **Keep as long as feasible** — the default is to retain a received photo indefinitely, subject to its relay TTL ([PROTOCOL.md §8.10](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) / [§11.5](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md)) and any local ceiling.
- **Obey deletes** — the two-halves path of [§2.2](#22-the-two-halves-delete-path) shreds revoked/expired/stale entries regardless of storage pressure.
- **Evict on disk pressure** — when the pocket approaches its byte/count cap, it evicts the least-recently-used entries through the same crypto-shred path (never a bare delete), exactly as the §8.10 cache already does. An evicted entry is a normal, non-fatal **cache miss**: the feed re-fetches it from the relay if it is still live.

So it is genuinely a store (indefinite default, survives relaunch) **and** a cache (a miss is fine, evictable under pressure) — not truly infinite, and honest about it.

### 2.5 The precise guarantee

State the guarantee plainly, and in the **same words** whether the receive surface is implemented as a cache or as a store:

> A device honours a withdrawal **on its next sync** or **on receipt of a push** — whichever comes first. It cannot reach a powered-off or offline device. Persistence does not weaken revocation, given a solid delete path.

The push shrinks the lingering window from "next open" toward "seconds"; the backstop guarantees the window closes on the next sync even if every push was missed. Neither half — and no amount of ephemerality — can reach a device that is off. That residual is the same one the pull-only model has today; the smart pocket does not enlarge it.

## 3. Alternatives considered and rejected

- **Ephemeral re-fetch cache (the status quo as the default).** Keep little, keep it briefly, re-fetch to check on every open. **Rejected as the default.** It buys no extra revocation guarantee — obeying a delete, not re-downloading, is what enforces withdrawal ([§1.2](#12-why-persistence-does-not-break-revocation)) — while costing repeated ciphertext downloads and group-key recoveries on every cold start, and offering a worse offline experience. Its "safety" is frequency dressed as a guarantee. (It remains the correct *fallback* behaviour for an evicted or never-cached entry — a cache miss is normal; what is rejected is making ephemerality the whole design.)
- **Truly permanent, no delete path.** Keep everything forever and never honour a withdrawal. **Rejected outright.** It breaks the revocation promise — the one thing the product cannot get wrong — and would leave a withdrawn child cached indefinitely. Persistence is only defensible *because* it is paired with a solid two-halves delete path; persistence without obedience is not the smart pocket, it is a leak.
- **Push-deletes alone, no pull-reconcile backstop.** Rely solely on the authenticated push to drop revoked blobs. **Rejected.** A single dropped, delayed, or spoofed-then-rejected push would let a revoked blob linger with no self-healing mechanism — precisely the unacceptable failure. The backstop is what makes the push safe to depend on, so the push is the upgrade and the backstop is the floor, never the reverse.

## 4. Honest limits and open questions

The four open questions this ADR opened — the delete-channel authentication model, the push payload shape, the bounds on "keep forever," and the privacy-posture framing — are now **RESOLVED** by the founder decisions of 2026-06-28 (recorded inline below as **Decision (2026-06-28)** notes). Two genuine honest limits remain — the powered-off residual and the at-rest footprint trade (now bounded to ≤ the relay retention window) — and stay stated plainly.

- **The delete channel must be authenticated. — RESOLVED.** Only the relay (or an authorised owner/admin acting through it) may issue a "shred blob X" signal. A forged shred would be a denial-of-service — an attacker who could spoof shreds could wipe a victim's pocket.
  - **Decision (2026-06-28) — the revocation channel is a hybrid, and the forged-shred DoS is closed by construction, not merely mitigated.** The channel has two parts with deliberately uneven authority. (1) The **content-free silent APNs push is a doorbell with zero authority**: `{"aps":{"content-available":1}}` and nothing else — no id, no name, no key, no epoch — carrying an opaque, rotating collapse-id so a burst of revocations coalesces to a single background wake. (2) The **sole authority is the authenticated `fetch_revocations(since_cursor)` pull**, fetched under the device's **own** Supabase JWT; the device shreds only the blob ids that feed names this feed reports as revoked. Because the push carries no authority and the pull is authenticated under the device's own credential, **a forged or replayed push is a harmless no-op** — it can at most cause an extra authenticated pull that returns nothing to shred. The forged-shred DoS is therefore **closed by construction** (the spoofable channel has no power to shred), not mitigated after the fact. **Idempotency** falls out of the existing crypto-shred's idempotence on an absent entry (a second shred of an already-gone blob is a no-op). The **ACK is a device-held per-Click cursor**, advanced **only after a confirmed shred** — there is deliberately **no server-side per-device receipt**, because a server record of "device D processed revocation R" would be a read-receipt / surveillance surface the design forbids ([PROTOCOL.md §11.17](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md)). **Retry** is automatic re-listing: a failed shred does not advance the cursor, so the next `fetch_revocations` re-reports the same entry until it lands. A dropped, throttled, or spoofed push falls back to the [§2.2](#22-the-two-halves-delete-path) pull-reconcile backstop (the correctness floor). A long-offline device whose cursor predates the relay's compaction floor receives a `resync_required` sentinel and performs a full §8.10-style reconcile instead.
- **Push payload shape is an open question. — RESOLVED.** The payload must be metadata-only / server-blind, never plaintext, never a key, face, or name.
  - **Decision (2026-06-28) — nothing crosses Apple's wire; the authenticated feed carries only a read-projection of metadata the gate already holds.** Over Apple's APNs wire the payload carries **nothing** beyond the content-available flag and the opaque rotating collapse-id ([above](#4-honest-limits-and-open-questions)). The authenticated `fetch_revocations` feed (relay↔device only) carries `blob_id` + `click_id` + `revoked_epoch` — a **read-projection of metadata the delivery gate already holds** ([PROTOCOL.md §11.4](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md)), so it introduces **no new server-visible data class**. The only genuinely new third-party items are the **per-device APNs token** and the **content-free wake event**, both declared for the DPIA alongside the existing streaming metadata ([PROTOCOL.md §11.18](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md)). Fan-out is a **compact per-`(person_id, click_id)` marker** that `fetch_revocations` **expands to blob ids at read time** — no per-blob tombstone is materialised server-side.
- **"Keep forever" still needs bounds. — RESOLVED.** Eviction on disk pressure means the pocket is a store **and** a cache ([§2.4](#24-bounds-and-eviction--store-and-cache)) — long/indefinite default, LRU eviction on space — not truly infinite.
  - **Decision (2026-06-28) — a cached copy never outlives the retention period it was published under; the relay's `expires_at` is always the binding constraint.** The local TTL ceiling is the relay's **MAX TTL = 90 days**, so the effective expiry is `min(relay expires_at, cachedAt + 90d)` and the relay's own `expires_at` is always the binding bound. This is the conservative choice — "we never keep a copy longer than the relay itself could have served it" — and it replaces the earlier 180-day option. The byte/count caps for LRU eviction under disk pressure remain ordinary engineering tunables, not a privacy bound.
- **Privacy-posture change — more decrypted shared photos at rest, longer (now bounded). — RESOLVED, and a remaining honest trade.** The pocket means a larger at-rest footprint of received photos than an ephemeral cache: they persist between sessions. They remain **device-only, encrypted, `NSFileProtectionComplete`, excluded from backup, and crypto-shreddable** — ciphertext whenever the device is locked or off.
  - **Decision (2026-06-28) — bounded to the relay window, and the "what we store" page says so.** The footprint is **bounded to ≤ the relay retention window** by the retention decision above (a cached copy never outlives the window the relay would itself have served, capped at 90 days), so "indefinitely by default" becomes "for the life of the Click's retention window." This is still a real claim change, and per the triggering-feature-owns-its-brand-and-protocol-updates rule the **"what we store" public page** and PROTOCOL say it plainly. The agreed public copy is recorded verbatim in [§4.1](#41-the-agreed-what-we-store-line-verbatim). That copy change lands **with** the feature, not in a later sprint. The remaining honest trade is simply that the at-rest footprint is larger than an ephemeral cache's — bounded, encrypted, revocable, but real, and not papered over.
- **The Download leak boundary is unchanged — do not blur it.** The pocket sits **inside** the privacy boundary: it is encrypted, server-revocable, and crypto-shreddable. **Download** (to Apple Photos) is the explicit, permanent, **out-of-boundary** keep — the irretrievable Apple Photos / iCloud leak the product gates deliberately ([PROTOCOL.md §9.3](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md), forward-only). The smart pocket must not let a longer-lived in-boundary cache read as "I already have it forever" and erode the meaning of Download. The two stay visibly distinct: the pocket is revocable; Download is the user's deliberate, permanent exit from revocation.
- **The offline-device lingering window remains (genuine residual).** A powered-off or long-offline device cannot be reached by either half of the delete path — the same residual the pull-only model has today. The push **shrinks** it (seconds instead of next-open for a device that is merely backgrounded); nothing eliminates the powered-off case. Stated plainly, not papered over.

### 4.1 The agreed "what we store" line (verbatim)

The agreed public copy for the "what we store" page, recorded verbatim:

> Shared photos you receive. Your phone keeps its own encrypted copy of the photos shared with you in your Clicks, so your Stream opens instantly and works with no signal. That copy lives only on your device — encrypted, never on our servers, kept out of your backups, and unreadable by us — and we never keep it longer than the relay would have served it (its Click's retention window, up to 90 days). If someone withdraws a child or pulls a photo back, your phone deletes its copy: within seconds when your phone is awake, and always by the next time it syncs. We can't reach a phone that's switched off — that's the one copy revocation can't touch until it comes back online. And we never reach a photo you chose to Download into your Photos — that's your deliberate step outside the Click, and the only copy revocation can't undo.

## 5. Consequences

- **The receive cache becomes a persistent replica by default.** The shipped full-feed warming + receive-side reconcile ([§1.3](#13-the-foundation-already-built-this-session)) stop being a throwaway cache and become the foundation of a kept-by-default store, with the reconcile re-cast as the mandatory pull-reconcile backstop ([§2.2](#22-the-two-halves-delete-path)).
- **An authenticated push-delete channel is added.** A new relay→device signal (APNs and/or a revocation feed), metadata-only and server-blind, authenticated, idempotent, and ACK/retried, drops revoked blobs promptly. It is an upgrade on top of the backstop, never a replacement.
- **A per-blob metadata DB generalises the sidecar journal.** The per-item sealed sidecars ([ADR-0008](0008-pocket-metadata-per-item-sidecars.md)) gain a queryable index ([§2.3](#23-the-local-metadata-db)) that drives reconcile, eviction, and push-delete lookups at feed scale. No new key material and no new wrapping scheme — crypto-shred and the key hierarchy are unchanged.
- **A normative PROTOCOL delta lands spec-first.** A forward-looking subsection near [§8.10](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) (the cache it evolves), cross-referencing [§9](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) (revocation) and [§11](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md) (streaming), captures the persistent-replica + two-halves-delete contract, the relay-as-authority / pocket-as-agent split, the guarantee statement, the metadata-DB shape, and the at-rest posture change — marked clearly as the **proposed evolution, not yet implemented**, before any code lands ("protocol spec first, code second").
- **A brand-copy change lands with the feature.** The "what we store" page gains the plain statement that the device keeps an encrypted, server-revocable local copy of shared photos — owned by this feature, not deferred.
- **The privacy posture is honestly larger, and honestly bounded.** More decrypted shared photos at rest, longer, all still encrypted / device-only / backup-excluded / crypto-shreddable, with the Download boundary kept distinct. The trade is stated, not hidden.

## 6. References

- `PROTOCOL.md` §8.10 (the encrypted on-disk display cache — the Stream receive cache this evolves), §8.8 (the on-device encrypted store: lanes, keys, journal, and crypto-shred), §9 (revocation — key rotation, forward-immediate / forward-only, best-effort device wipe), §11.3 / §11.4 / §11.5 / §11.7 / §11.9 / §11.18 (the blind relay metadata row, the delivery gate, TTL crypto-shred, the server-immediate / device-eventual withdrawal split, per-blob CAS versioning, and the declared streaming metadata) — public myclick-protocol repo; the proposed persistent-replica delta lands there, spec-first.
- [ADR-0016 — Streaming relay, distribution consent & the Light Table publish model](0016-streaming-relay-distribution-and-light-table-publish.md) — the streaming feature whose receive surface this evolves; the server-immediate / device-eventual withdrawal split this mirrors.
- [ADR-0006 — On-device encrypted store: lanes and persistence](0006-on-device-encrypted-store-lanes-and-persistence.md) — the lane-based encrypted store (scratch / pocket / stream) and crypto-shred machinery the smart pocket reuses.
- [ADR-0008 — Pocket metadata as per-item sealed sidecars](0008-pocket-metadata-per-item-sidecars.md) — the per-item sealed sidecar index the metadata DB generalises.
- [ADR-0005 — Capture on-disk posture](0005-capture-on-disk-posture.md) — the `NSFileProtectionComplete` + per-file-key + backup-excluded + crypto-shred at-rest posture this inherits.
- `feat/stream-speed-cache-prefetch` and integration **build 975** (on the device, 2026-06-28) — the receive-side reconcile (absent / expired / version-stale ⇒ shred, reconciled against both sides) and full-feed warming that are the foundation this layers persistence-by-default, push-deletes, and the richer metadata DB on top of.
