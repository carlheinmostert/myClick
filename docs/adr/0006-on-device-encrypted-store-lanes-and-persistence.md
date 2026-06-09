# ADR 0006 — The on-device encrypted store: one lane-based primitive for on-disk originals (capture scratch, the Light Table pocket, Guardian's gallery)

*Status: Accepted (2026-06-08). Extends [ADR-0005](0005-capture-on-disk-posture.md) (capture on-disk posture). Normative mechanism: myclick-protocol repo, `PROTOCOL.md` §8.8–§8.9. Subsumes the foundation tracked as issue #105. Unblocks the Light Table review surface (issue #153).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)

## 1. Context

[ADR-0005](0005-capture-on-disk-posture.md) replaced "originals never touch disk" with "no recoverable cleartext source original ever persists," and specified the machinery that makes a disk-backed original safe for OS-owned capture (Flow B): **encrypted scratch** (`NSFileProtectionComplete` + a per-file key, excluded from backup), a **durable review-set journal** reconciled to empty on every launch, and **crypto-shred** (discard the key, not a plain unlink). That foundation is specified in `PROTOCOL.md` §8.4 but is **not yet built** (issue #105).

Three features now need to hold an encrypted blob — an unobscured original, or an already-obscured render — on disk:

- **Flow B capture scratch** (#105): an unobscured original held only long enough to obscure it, then destroyed. **Ephemeral.**
- **The Light Table review surface** (#153): the post-shutter / Mode B review screen becomes a persistent "table" of frames awaiting a keep/discard decision. Frames the user has not yet decided on must **survive across launches** so they are exactly where they were left. **Persistent until decided.**
- **Guardian Photo Streaming's in-app gallery** (post-v1.0): obscured photos received from a Click, held encrypted at rest on the guardian's device until saved or expired. **Persistent until a TTL.**

The Light Table's "untouched frames stay on the table" requirement is the **direct inverse** of ADR-0005's "reconcile the journal to empty on every launch": one demands persistence, the other demands eviction. And building three near-identical encrypted stores would triplicate the most security-sensitive code in the product, inviting drift between copies. These are the same machine — encrypted blob on disk, per-item key, crypto-shred — differing in exactly one dial: **how long an item is allowed to live.**

A separate but related decision was already taken and is recorded here for completeness: an earlier proposal persisted only the *obscured render* of an undecided frame (never the original), which would have blocked manual face-fix on persisted frames. That was superseded in the #153 design — we persist the **encrypted original**, which satisfies ADR-0005's invariant anyway and removes the limitation. This ADR builds on that resolution.

## 2. Decision

Define a **single on-device encrypted store**. Every item is an encrypted blob on disk sealed by its own per-item content key; destruction is always **crypto-shred** (discard the content key). Each item carries one **retention lane**:

- **scratch** — destroyed the moment it is obscured. This lane reconciles to empty on every launch. It is ADR-0005's Flow B behaviour, now one lane of the store, and it **subsumes #105**.
- **pocket** — kept until the user decides (keep/stamp, discard/shred, or switch-off the table). Persists across launches. This is the **Light Table**.
- **stream** — kept until a per-item time-to-live expires, then crypto-shredded. This is **Guardian's local gallery** (a forward hook; the server relay that fills it is Guardian's own later spec, out of scope here).

**Keys (device-bound by design).** Per-item content keys are wrapped by a single **device store key** — an AES-256 key generated on the device and held in the Keychain as **device-only / non-synced, never escrowed to iCloud Keychain** — protected by a Secure-Enclave-resident device key (Keychain items in this protection class are). Wrapping it under the account identity key is an equivalent option once that subsystem exists; either form is device-bound, SE-rooted, and never escrowed. It is the device-local analogue of the escrowed vault key. Blobs are written `NSFileProtectionComplete` and excluded from backup, exactly as in ADR-0005. The store key is regenerated fresh per device and is not part of account recovery.

The deliberate consequence: **undecided originals are recoverable only on the device that captured them.** A restored or replaced phone starts with an empty pocket — escrowed biometric data (embeddings, vault key) returns through normal recovery, but undecided review frames do not. This is intentional. Undecided frames are local working state, and keeping the *unobscured-original decryption capability off every escrow and backup path* is the stronger privacy posture. "Untouched frames stay on the table" means across launches **on this phone**, not across a phone swap.

**What the Light Table stores.** The encrypted **original** of each undecided frame — not an obscured-only render — so a persisted frame can be fully re-reviewed later, including manual face-fix (decrypt in memory → re-detect → re-obscure → zero), identical to the live path. The in-memory original is **still zeroed at capture**, unchanged from the Mode A guarantee. Alongside each original, the store caches the **obscured render** (the safe-to-share output, the same artifact that would go to Apple Photos) so the filmstrip paints without re-running the obscure pass on every open.

**Switch-off is the commit point**, and it is journaled and idempotent. For each item: `stamped` → decrypt in memory → write the obscured render to Apple Photos → crypto-shred the original; `undecided` → stays in the pocket; `shredded` → already gone. An interrupted commit re-runs on the next launch without double-saving (the Photos write is marked done per item, and skipped on replay) and without losing a frame.

**Retention is bounded-with-a-nudge.** Undecided frames past a threshold (an age, and/or a count) surface a gentle "these have been waiting — decide on them" prompt. The store **never silently deletes** an undecided frame; the user always chooses. The threshold reuses the same TTL machinery the stream lane needs.

**The journal generalises.** It tracks every item, its lane, and its state. On launch it reconciles the **scratch** lane to empty (ADR-0005's behaviour, unchanged), expires overdue **stream** items, and verifies **pocket** items are present and consistent — three policies over one journal.

The normative specification of all of this is myclick-protocol `PROTOCOL.md` §8.8 (the store, lanes, keys, journal) and §8.9 (the Light Table lifecycle and switch-off commit).

## 3. Alternatives considered

- **Three separate stores, one per feature.** Rejected: triplicates the encryption / journal / crypto-shred machinery — the most security-sensitive code in the product — and invites the three copies to drift apart over time. One primitive with a retention dial is the structurally correct factoring.
- **Persist only the obscured render of undecided frames (not the original).** Rejected (this was the earlier #153 proposal, already superseded): it would block manual face-fix on a persisted frame, degrading re-review to second-class. Persisting the encrypted original satisfies ADR-0005's "no recoverable cleartext" invariant just as well, so dropping the original buys no posture benefit and costs a feature.
- **Escrow the pocket keys and back up the blobs, so the table survives a phone swap.** Rejected: it widens the footprint of *unobscured-original* plaintext into the iCloud-Keychain / backup path — for working state the user has not even decided to keep. Per-device is the cleaner data-minimisation story, and the loss (a new phone starts with an empty table) is acceptable for undecided review frames.
- **Unbounded pocket retention.** Rejected: the count of unobscured originals at rest would grow without limit, weakening data-minimisation and the DPIA — the opposite of the "a service that forgets on a clock is easier to defend" logic the Guardian retention posture already commits to. Bounded-with-a-nudge keeps the footprint in check without ever silently destroying a frame.
- **Keep ADR-0005's "reconcile to empty on every launch" as the universal rule.** Rejected: it is correct for the scratch lane and wrong for the pocket and stream lanes by construction. The journal is generalised to carry a per-lane policy instead.

## 4. Consequences

- **#105 (encrypted-scratch + review-set-journal foundation) is subsumed** by the store's scratch lane. It should be closed into this work; the Light Table is then built on the shared store rather than on a bespoke foundation.
- **The Light Table build (#153) is unblocked** once this ADR and `PROTOCOL.md` §8.8–§8.9 land and are approved. No Light Table persistence code is written before then (protocol-spec-first).
- **Built (foundation, pocket lane).** The pocket lane is implemented test-first (PR #170 → `staging`, 27 tests green): `EncryptedPocketStore` over a Keychain device store key, AES-GCM blobs, the encrypted journal, crypto-shred, the idempotent switch-off commit, and launch reconciliation. It is a headless module — not yet wired into capture or any UI. The account identity key (PROTOCOL §3) is not yet built, so the store ships the Keychain-direct store-key form above — the device-bound, never-escrowed, CI-testable equivalent. The scratch and stream lanes remain future (their features: #105 and Guardian). One honest limit on the commit: it persists `savedToPhotos` before crypto-shredding the original (favouring never-lose-a-keeper); a sub-millisecond crash window between the Photos write completing and that flag persisting could double-save (Photos is not transactional) — worst case a duplicate photo, never a lost or leaked frame.
- **Guardian Photo Streaming reuses the stream lane** for its local gallery; only its server relay remains to be specified, in Guardian's own protocol section. The two features share one local store, as the #153 design intended.
- **The Mode A guarantee is unchanged in substance:** no recoverable cleartext source original ever persists. The pocket holds encrypted originals (no recoverable cleartext) under ADR-0005's invariant; the in-memory zero-after-use discipline is untouched. What changes is that some encrypted, device-bound originals now persist *between sessions* until the user decides.
- **Residual exposure is unchanged from ADR-0005 §8.5** in kind: while myClick runs on an unlocked device, an item is decryptable in-process for the moment it is used. Persistence lengthens the span over which an undecided item *could* be opened, but not the moment-of-use floor; bounded-with-a-nudge retention is the mitigation, and the at-rest blobs are ciphertext whenever the device is locked or off.
- **User-facing copy is owned by #153, not deferred.** The persistent pocket adds a line, in time, to the "what we store" page (encrypted, device-bound, undecided review frames held until you decide) and refines the "in-memory only" framing the same way ADR-0005 did. There is no live public claim to correct today (pre-launch), so this records the obligation inside the triggering feature (#153) rather than splitting it into a later sprint — consistent with "the triggering feature ships its own brand and protocol updates."
- **This ADR is private** (myClick working repo); the public, normative form is `PROTOCOL.md` §8.8–§8.9 in myclick-protocol.
