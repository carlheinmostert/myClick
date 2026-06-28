# ADR 0020 — Re-enrolment reuses the person's content key; it never re-mints

*Status: ACCEPTED (2026-06-28). A person keeps **one content key for life**. Re-enrolment — including the silent re-enrolment a reinstall / sign-out / new-device restore triggers when the restored roster is re-pushed through the enrolment write path — MUST recover that existing content key **vault-first** and re-seal the new templates under it; it MUST NOT mint a fresh key. Only the **first** enrolment of a never-enrolled person mints. Recovery fails loud (case-split present-and-opens / genuinely-absent / present-but-unreadable), and a write-time self-check proves the content key opens an existing embedding before any wrap is stored. This fixes [#496](https://github.com/carlheinmostert/myClick/issues/496): a re-mint re-distributed the new key only to the home/family Click + the vault wrap, never to the other Clicks the person was already opted into, so peer/school Clicks kept a wrap sealed to the dead key and the person read as undecryptable there ([#457](https://github.com/carlheinmostert/myClick/issues/457)) while the guardian's own family Click still opened them and **masked** it. The rejected alternative — re-propagate a freshly-minted key to all Clicks — is rejected because there is no opt-in-enumeration RPC to drive it, it is non-atomic, and minting at all is unnecessary once the key is recoverable. Owns the `PROTOCOL.md` §4.5 (R-RE1–R-RE4) + §7.3 (the fail-loud per-Click signal) delta, landing spec-first in the public myclick-protocol repo before the crypto code (protocol spec first, code second). Relates to [ADR-0019](0019-identity-key-durability-reinstall-signout.md) (identity-key durability — the group-key half of the same reinstall failure), [ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md), and [ADR-0010](0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md) (the idempotent/resumable enrolment write whose resume path is exactly where the re-mint fired). Tracks [#495](https://github.com/carlheinmostert/myClick/issues/495).*

## Table of contents

1. [Context](#1-context)
   - [1.1 What broke](#11-what-broke)
   - [1.2 How it was found](#12-how-it-was-found)
   - [1.3 Why the guardian doesn't see it but a school photographer is the one harmed](#13-why-the-guardian-doesnt-see-it-but-a-school-photographer-is-the-one-harmed)
   - [1.4 Scope](#14-scope)
2. [Decision](#2-decision)
   - [2.1 One content key for life — recover vault-first, never re-mint (R-RE1)](#21-one-content-key-for-life--recover-vault-first-never-re-mint-r-re1)
   - [2.2 The four rules](#22-the-four-rules)
   - [2.3 The fail-loud per-Click signal](#23-the-fail-loud-per-click-signal)
   - [2.4 Data-repair for existing corruption](#24-data-repair-for-existing-corruption)
3. [Alternatives considered and rejected](#3-alternatives-considered-and-rejected)
4. [Honest limits](#4-honest-limits)
5. [Consequences](#5-consequences)
6. [References](#6-references)

## 1. Context

### 1.1 What broke

A full re-enrolment mints a **new** per-person content key and re-distributes it to **only** the home/family Click's group wrap and the owner's vault wrap. It never re-wraps the new key into the **other** Clicks the person is already opted into (a school Click, a class Click). Those peer Clicks keep a `content_key_wrap` sealed to the *old* content key — which the re-enrolment just abandoned — so a member of a peer Click holds the group key, unwraps the content-key wrap successfully, and then cannot open the embedding: the content key it recovered is dead. The roster decrypt for that Click fails, the Click is dropped from the recognition union fail-closed, and the consented child falls to obscured **in that Click only**.

The trigger of record is **reinstall / sign-out / new-device restore**. `LocalRosterImporter` re-pushes the restored roster back through the enrolment write path; `create_person` is idempotent on the client-owned person id, so it **resumes the same person** rather than creating a duplicate ([ADR-0010](0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md)) — but `sealEnrolment` (`ios/MyClick/Crypto/CryptoCore.swift`) unconditionally calls `newPersonContentKey()` and mints a **fresh** key for that resumed person. So a routine reinstall silently re-keys every restored person and orphans every peer-Click wrap they had.

The deeper reason this is wrong is the "one embedding, many locks" invariant (PROTOCOL §6.3): the embedding is sealed **once** under a content key, and that one content key is wrapped per audience (vault + each Click group key). The invariant only holds if the content key never changes. A re-mint breaks it for every audience the re-mint forgets — which is all of them except the home Click.

### 1.2 How it was found

Diagnosed, not guessed, on three independent lines of evidence:

- **Device log (#457).** The symptom signature was "held the group key but the content-key / embedding would not open" — a Click whose group-key version the device *did* hold, yet whose roster rows refused to decrypt. That rules out the identity-key-loss class ([ADR-0019](0019-identity-key-durability-reinstall-signout.md), where the group-key *wrap* itself can't be unwrapped) and points squarely at a content-key mismatch beneath an openable group wrap.
- **Postgres `xmin` forensics.** Comparing the system `xmin` (row-version) of the content-key-wrap rows showed the home-Click wrap and the vault wrap had been **rewritten** (a newer transaction) while the peer-Click wrap rows were **untouched** — the literal fingerprint of "the re-key updated home + vault and left the peers stale."
- **Two-device confirmation.** Reproduced across two devices / accounts: device A re-enrols a child after a reinstall; device B (a peer-Click member) stops recognising that child while device A's own family view still shows them — the masking effect of §1.3.

### 1.3 Why the guardian doesn't see it but a school photographer is the one harmed

The guardian's **own** family Click still opens the child (its wrap was one of the two the re-mint *did* refresh), so on the guardian's device the child looks fine — the corruption is **masked**. A non-family member — a school photographer capturing under the school Click — is **not** masked: they only ever held the peer-Click wrap, which is now dead, so the consented child is **silently blurred** for them with no symptom on the guardian's side to explain it. Worse, the #457 remediation advice ("re-enrol them") is *impossible* for the harmed party: the photographer is not the child's guardian and cannot re-enrol. The harm lands on exactly the person who cannot fix it, and is invisible to the only person who can.

### 1.4 Scope

Production, not dev-only. Any guardian who reinstalls, signs out and back in, or moves to a new device silently re-keys every restored person and orphans their peer/school-Click recognition. The home/family path keeps working, which is precisely what hides the bug. Note the relationship to [ADR-0019](0019-identity-key-durability-reinstall-signout.md): that ADR fixes the **group-key** half of the reinstall story (the device can't unwrap a peer Click's group key at all); this ADR fixes the **content-key** half (the device unwraps the group key fine but the content key underneath is the wrong one). Both surface on reinstall; they are distinct failures with distinct fixes.

## 2. Decision

### 2.1 One content key for life — recover vault-first, never re-mint (R-RE1)

**A person keeps one content key for its entire life.** First enrolment of a never-enrolled person mints it. Every subsequent enrolment write for that person — re-enrolment, re-sync, the silent re-push a reinstall triggers — **recovers** the existing content key and re-seals the new templates (and name, and age band) under it. It never mints.

Recovery is **vault-first**. The owner's `vault_key` `content_key_wrap` is per-account, escrowed in iCloud Keychain ([ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md); PROTOCOL §3.1 / §10), home-Click-independent, and survives reinstall — it is the authoritative recovery source. The home-Click **group-key** recovery is retained only as a fallback for legacy rows that predate the vault wrap, and is explicitly forbidden as a rescue path for an already-enrolled person on the write path, because a stale or duplicate home Click can return a *different* content key (the #337 leftover-family-Click vector that produced the #472 rename failure). This is the same `recoverOwnedContentKeyVaultFirst` discipline the rename / age-band / backfill paths already adopted in the #472 fix; #496 extends it to the **first-enrolment write path** (`sealEnrolment`), which is the one place it had not yet reached.

### 2.2 The four rules

The decision is normative as PROTOCOL §4.5 rules **R-RE1–R-RE4** (landing spec-first in the public repo):

- **R-RE1 — re-enrolment is a re-seal, not a re-mint.** An already-enrolled owned person (vault wrap exists) is re-sealed under the recovered key; only a never-enrolled person mints. This is the rule that delivers the #496 structural guarantee: a key that never changes cannot orphan a wrap.
- **R-RE2 — a minted key that is ever shared MUST reach every opted-in Click.** Covers a future deliberate re-key (e.g. a model upgrade that rotates rather than re-seals): re-wrap to vault **and every** opted-in Click's current group-key version. Subset distribution is the #496 defect by definition.
- **R-RE3 — recovery fails loud; never silently mints.** Three cases only: vault wrap present-and-opens → reuse; vault wrap genuinely absent (and no embeddings) → first enrolment, mint; vault wrap present-but-unreadable or a transport error → **abort**. The home-Click group-key fallback may not rescue an already-enrolled person on the write path (#337 / #472 stale-Click vector).
- **R-RE4 — write-time self-check.** Before storing any wrap for an already-enrolled person, the content key in hand MUST open at least one of the person's existing server embeddings, else abort. A no-embeddings person is exempt. R-RE4 guards **recovery-correctness** (the #337 / #472 contamination vector); the #496 structural guarantee itself comes from R-RE1 never re-minting.

### 2.3 The fail-loud per-Click signal

Borrowing [ADR-0019](0019-identity-key-durability-reinstall-signout.md)'s Option D and binding it to the content-key case: when a Click's roster portion is genuinely undecryptable on this device (the #457 / #496 signature — group-key held, content key dead), the device surfaces an explicit per-Click banner — "this Click's enrolment can't be read on this device" — to the affected guardian **even when the same person is still recognised through their family Click**, so masked corruption becomes visible. The signal is **gated behind the bounded cold-start retry** (the warm-up that heals a not-yet-warmed key on first launch) so an unwarmed key never raises a false alarm — it fires only on a confirmed-unreadable key, not a merely-late one. This lands as a short note in PROTOCOL §7.3.

### 2.4 Data-repair for existing corruption

The forward fix (R-RE1) stops *new* orphaning, but it does not retroactively repair people already re-keyed before the fix shipped. A one-time, guardian-initiated repair re-runs the (now-correct, recover-vault-first) write for an affected person, which re-seals under the recovered authoritative content key and re-distributes the **correct** content-key wrap to the Clicks the guardian can currently enumerate and is a keyed member of. Where a peer Click cannot be enumerated (see honest limits), repair for that Click is driven by the guardian re-opting the child into it, which writes a fresh, correct `.group` wrap.

## 3. Alternatives considered and rejected

- **Re-propagate the freshly-minted key to all Clicks (keep minting on re-enrolment, but fan the new key out everywhere the person is opted in).** Rejected on three grounds. (1) **No opt-in-enumeration RPC.** There is no server call that returns "every Click this person is opted into" from the guardian's side — the same metadata-minimisation that keeps the social graph small (PROTOCOL §5) means the client cannot reliably enumerate the fan-out set, so a re-propagate would be working from an incomplete list and would re-create the partial-distribution bug it was meant to fix. (2) **Non-atomic.** Re-keying then re-wrapping across N Clicks is a multi-call sequence with no transaction spanning them; a failure partway leaves *some* Clicks on the new key and some on the old — strictly worse than today, because now even the home Click might disagree. (3) **Minting at all is unnecessary.** The content key is recoverable vault-first; there is no reason to mint a new one, and "one embedding, many locks" is cheaper and safer when the key is stable. Re-propagate solves a problem we should not have.
- **Status quo (keep minting on the resume path).** Rejected: it is the #496 bug.
- **Identity-key escrow ([ADR-0019](0019-identity-key-durability-reinstall-signout.md) Option A) as a fix for this.** Rejected as out of scope and orthogonal: escrowing the identity key would help the *group-key*-unwrap failure, not the *content-key*-mismatch failure this ADR addresses. The two reinstall failures are independent.

## 4. Honest limits

- **Forward-looking for the structural fix; existing corruption is not auto-healed.** R-RE1 prevents new orphaning from the moment it ships. People already re-keyed before it shipped stay broken in their peer Clicks until the §2.4 repair (or a re-opt-in) runs for them. We do not pretend the fix is retroactive.
- **Finding *which* Clicks are corrupt is limited by the missing opt-in-enumeration RPC.** The same reason re-propagate was rejected limits repair: the client cannot enumerate all of a person's opt-ins, so the repair tool can confidently fix the Clicks the guardian is a current keyed member of and can list, but cannot guarantee it has found every corrupt Click. The fail-loud signal (§2.3) is the backstop — a corrupt Click the guardian opens will announce itself rather than silently blurring.
- **R-RE4 depends on at least one existing server embedding to check against.** A person mid-enrolment with templates not yet stored has nothing to self-check; that is the first-enrolment exemption, and is correct (there is no prior key to contaminate).

## 5. Consequences

- **The enrolment write path becomes recover-first for already-enrolled people.** `sealEnrolment` (and the reinstall re-push through `LocalRosterImporter`) recovers the content key vault-first instead of minting; only a genuinely new person mints. This aligns the first-enrolment path with the rename / age-band / re-sync paths that already recover.
- **A normative PROTOCOL delta lands spec-first.** PROTOCOL §4.5 gains R-RE1–R-RE4 and §7.3 gains the fail-loud per-Click signal, both before the crypto code, per "protocol spec first, code second."
- **A write-time self-check (R-RE4) is added.** It refuses to store a wrap unless the content key opens an existing embedding — a cheap assertion that turns the #337 / #472 contamination class into a loud abort instead of silent corruption.
- **A guardian-facing repair (§2.4) and a per-Click fail-loud banner (§2.3) are added.** The banner closes the invisibility that cost a long live debug to attribute.
- **No new key material, no new wrapping scheme.** This is a flow-and-ordering correction layered on the existing content-key indirection and vault escrow; nothing in the key hierarchy changes.

## 6. References

- Issue [#496](https://github.com/carlheinmostert/myClick/issues/496) — re-enrolment re-mints and orphans peer-Click content-key wraps (the bug this ADR resolves).
- Issue [#457](https://github.com/carlheinmostert/myClick/issues/457) — the "held the group key but content-key / embedding would not open" symptom and its (guardian-only, impossible-for-a-photographer) remediation advice.
- Issue [#495](https://github.com/carlheinmostert/myClick/issues/495) — the reinstall / sign-out durability tracking issue.
- Issue [#472](https://github.com/carlheinmostert/myClick/issues/472) — the cross-Click opt-in / rename failure fixed by vault-first recovery (`recoverOwnedContentKeyVaultFirst`); #496 extends that discipline to the first-enrolment write path.
- Issue [#337](https://github.com/carlheinmostert/myClick/issues/337) — the leftover duplicate family Click that holds no `.group` wrap, the stale-Click vector R-RE3 / R-RE4 guard against.
- [ADR-0019 — Identity-key durability across reinstall / sign-out](0019-identity-key-durability-reinstall-signout.md) — the group-key half of the same reinstall failure; this ADR borrows its Option D fail-loud signal.
- [ADR-0013 — Roster key wrapping via Secure-Enclave self-ECDH](0013-roster-key-wrapping-secure-enclave-self-ecdh.md) — the identity / vault / content-key posture this builds on.
- [ADR-0010 — Enrolment-write idempotency and resumable, partial-failure-safe writes](0010-enrolment-write-idempotency-resumable-partial-failure-safe-writes.md) — the idempotent resume path on which the re-mint fired.
- `PROTOCOL.md` §4.5 (R-RE1–R-RE4), §6.3 ("one embedding, many locks"), §7.3 (the fail-loud signal) — the normative crypto sections this ADR updates (public myclick-protocol repo, spec-first).
- `ios/MyClick/Crypto/CryptoCore.swift` (`sealEnrolment`, `recoverOwnedContentKeyVaultFirst`, `resyncOwnedPerson`), `ios/MyClick/Crypto/VaultCryptoService.swift` (`sealTemplateSet` vs `resealTemplateSet`), `ios/MyClick/Backend/LocalRosterImporter.swift` — the code sites the fix lands in.
