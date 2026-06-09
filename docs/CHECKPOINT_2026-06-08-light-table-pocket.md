# Checkpoint — Light Table encrypted pocket: spec, plan, and foundation built (2026-06-08)

> Autonomous overnight session. Carl approved the spec, then said "drive this out autonomously — make decisions and record it for review when I wake up." This is that record. Read top to bottom; the **Needs your eye** section is the short list of things to check.

## Table of contents

1. [What happened, in one breath](#1-what-happened-in-one-breath)
2. [Needs your eye (the short list)](#2-needs-your-eye-the-short-list)
3. [What landed, where](#3-what-landed-where)
4. [Decisions I made autonomously, and why](#4-decisions-i-made-autonomously-and-why)
5. [Honest limitations](#5-honest-limitations)
6. [Test results](#6-test-results)
7. [What's next](#7-whats-next)

---

## 1. What happened, in one breath

We took the Light Table's one engineering gate — the encrypted "pocket" that persists undecided review frames — from nothing to a built, tested foundation. In order: brainstormed the design, wrote the protocol spec (ADR-0006 + PROTOCOL.md §8.8–§8.9), wrote a test-first implementation plan, then built it sub-agent-driven on `staging`. The pocket store is **headless and fully tested (27/27 green); it is not wired into any screen yet** — that's the next plan (the visible Light Table). The whole thing changes no existing app behaviour.

## 2. Needs your eye (the short list)

- **PR [#170](https://github.com/carlheinmostert/myClick/pull/170) → `staging`.** Net-new crypto. I merged it to `staging` per our "merge means merge; privacy review at the staging→main gate" rule — so **the crypto review you owe is at the staging→main promotion, not now.** If you'd rather it had stayed an open PR, it's easy to revert. *(If CI was still red when you read this, see the PR — I would have left it unmerged and said so in the final message.)*
- **One honest commit limitation** (§5): the switch-off favours never-losing-a-keeper over never-duplicating; a sub-millisecond crash window could double-save a photo. Worst case a duplicate in your library — never a lost or leaked frame. Confirm you're OK with that tradeoff.
- **#105 should be closed into this** — its encrypted-scratch foundation is now the store's `scratch` lane. I left it open and flagged it on #153; close it when you agree.
- **The triage bugs #166–#169 are untouched** — they were option (c), not chosen. Still open for a later pass.
- **Next is a UI-heavy plan** (the visible Light Table). It needs your design eye before it's built — see §7.

## 3. What landed, where

**Documents (on `main`):**
- `docs/adr/0006-on-device-encrypted-store-lanes-and-persistence.md` — the decision record (one store, three lanes; device-bound keys; persistent pocket; switch-off; bounded-with-a-nudge). Updated tonight to note the built Keychain-direct key form.
- `myclick-protocol` `PROTOCOL.md` §8.8–§8.9 (+ §3 key-hierarchy row) — the normative crypto/data-flow, reconciled to the built form.
- `docs/superpowers/plans/2026-06-08-encrypted-pocket-store-foundation.md` — the test-first plan (10 tasks).
- This checkpoint. All four are in the Library.

**Code (on `staging` via PR #170, branch `feat/encrypted-pocket-store`):** a new headless module `ios/MyClick/Store/Pocket/` (7 source files) + `ios/MyClickTests/Pocket/` (9 test files):
- `StoreError`, `ImageCodec`, `StoreKey` (device-bound Keychain key), `BlobCrypto` (AES-GCM + key-wrap), `EncryptedBlobStore` (file-protected blobs), `PocketJournal` (encrypted journal + face metadata), `EncryptedPocketStore` (the facade).

## 4. Decisions I made autonomously, and why

| Decision | Why |
| --- | --- |
| **Keychain-direct store key**, not Secure-Enclave-P256-wrapped | The account identity key the spec narrated isn't built yet. A device-only / non-synced Keychain key gives the same guarantee (device-bound, never escrowed, SE-rooted) **and** runs in CI (SE keys can't). I updated the spec to match, rather than claim something unbuilt. |
| **Lossless PNG originals, JPEG renders** | Re-review / face-fix on a persisted frame must re-detect as faithfully as the live path; the cached render is display-only so JPEG is fine and cheap. |
| **Commit ordering: save → flag → shred** | Favours never-losing-a-keeper over never-duplicating (a lost keeper is worse than a duplicate photo). See §5. |
| **Built sub-agent-driven in 3 batches** (not one-per-task) | The tasks are tightly sequential and each build is slow; batching amortised the cost. I re-ran every batch's suite myself rather than trusting sub-agent reports. |
| **Merged PR #170 to `staging`** | Per the documented norm; the code is inert (no app wiring) so staging risk is ~zero, and the privacy gate is staging→main. |
| **Sim = iPhone 17 Pro** | Only one available on this Xcode 26.5 box. CI still targets iPhone 15 Pro / 17.5. |

## 5. Honest limitations

- **Switch-off double-save window.** The commit writes a kept frame to Photos, persists `savedToPhotos`, then crypto-shreds the original. If the app dies in the sub-millisecond gap *between the Photos write completing and the flag persisting*, a re-run re-saves (Apple Photos isn't transactional). Worst case: a duplicate photo in your library. It can never lose or leak a frame. A future hardening could de-dupe via a stored asset identifier. The opposite ordering (flag before save) was rejected because a crash there would mark a frame "saved" that never got written — i.e. silently lose a keeper.
- **Per-device, not per-account.** Undecided frames don't survive a phone swap (by design — the decryption key never escrows). Restored phones start with an empty table. This is the agreed posture, restated so it isn't a surprise later.
- **The store is inert.** Nothing calls it yet. It can't affect the running app until the Light Table UI wires it in.

## 6. Test results

**27/27 passing** on the simulator (independently re-run by me, not just reported by sub-agents), across nine test classes — including the two that matter most:
- `test_commit_isIdempotent_afterInterruption` — a kept frame isn't re-saved after an interrupted switch-off.
- `test_shred_removesItem_andOriginalIsUnrecoverable` — after discard, the original cannot be decrypted (the key is gone).
Baseline app build is green on Xcode 26.5. CI runs on PR #170.

## 7. What's next

The foundation is done; the **visible Light Table** is the second plan (track b, part 2). It's UI-heavy and wants your design eye before any code:
- Wire the store into capture/review and app launch (reconcile-on-launch).
- The frosted live viewfinder, floating plate, negative-trim filmstrip, power-on activation animation.
- Gestures: swipe-up cut-and-shred **terminating at the table edge** (the real build-291 bug), swipe-down grease-pencil keep (chinagraph, not coral).
- The "switch off the light table" control + the bounded-with-a-nudge prompt.

When you're ready, the move is a brainstorming pass on the UX, then a second implementation plan. I did **not** start it — it's the right place for your input.
