# ADR 0024 — Recognition crypto: fix the content-key model in place; do not redesign it

*Status: ACCEPTED (2026-06-29). The recognition E2EE crypto stays on the existing two-layer "one embedding, many locks" model ([ADR-0020](0020-re-enrolment-reuses-the-content-key-never-re-mints.md); PROTOCOL §6.3): a person's face embedding is sealed **once** under a per-person content key (CK), and that one CK is wrapped per audience — the owner's vault, and each opted-in Click's group key. The proven recognition bug ([#496](https://github.com/carlheinmostert/myClick/issues/496) / [#507](https://github.com/carlheinmostert/myClick/issues/507)) — a re-enrol / re-import / reinstall re-minting a **new** CK and stranding peer/school wraps on the dead key — is fixed **in place** by six conditions, not by relocating the seal. We considered and **rejected** the proposed structural redesign (seal the face directly under each Click's group key, and its per-Click-data-key hybrid variant): under five-angle adversarial peer review (verdict: adopt-with-conditions) followed by a code-grounded verification against the build-997 source (verdict: fix-in-place, high confidence), the redesign was shown to **relocate** the divergence one layer up (Click-A face copy vs Click-B copy), turn today's LOUD failure into a SILENT one, make rotation ~350× heavier at school scale, and weaken owner recovery — to solve a problem the cheap fix already solves. This ADR records the decision, the six conditions, when a content key may genuinely change (essentially never), the honesty boundary on revocation, and the documented escape hatch for when the hybrid would become necessary. Fix branch: `fix/recognition-key-reuse`. Builds directly on [ADR-0020](0020-re-enrolment-reuses-the-content-key-never-re-mints.md) (the re-seal-not-re-mint rules this fix implements), [ADR-0011](0011-click-membership-key-distribution-rides-on-admin-admission.md) (membership key distribution), and [ADR-0007](0007-encrypted-face-crop-sidecar.md) (the local re-capture source recovery can lean on). The side-by-side comparison is drawn in the [recognition key models diagram](../library/index.html#docs-diagrams-recognition-key-models-html). Tracks [#496](https://github.com/carlheinmostert/myClick/issues/496), [#507](https://github.com/carlheinmostert/myClick/issues/507).*

## Table of contents

1. [Context](#1-context)
   - [1.1 The proven bug, restated precisely](#11-the-proven-bug-restated-precisely)
   - [1.2 The proposed redesign](#12-the-proposed-redesign)
   - [1.3 How the decision was reached](#13-how-the-decision-was-reached)
2. [Decision](#2-decision)
   - [2.1 Fix in place, on the existing model](#21-fix-in-place-on-the-existing-model)
   - [2.2 The six conditions](#22-the-six-conditions)
   - [2.3 When a content key may genuinely change — essentially never](#23-when-a-content-key-may-genuinely-change--essentially-never)
   - [2.4 The honesty boundary on revocation](#24-the-honesty-boundary-on-revocation)
3. [Why the redesign was rejected](#3-why-the-redesign-was-rejected)
4. [When the hybrid becomes necessary](#4-when-the-hybrid-becomes-necessary)
5. [Honest limits](#5-honest-limits)
6. [Consequences](#6-consequences)
7. [References](#7-references)

## 1. Context

### 1.1 The proven bug, restated precisely

The per-person content key (CK) seals only **static enrolment data** — the face embedding, the person's name, and their age band. It is meant to be minted **once per person and reused forever**; the embedding is sealed once under it, and the small CK is then wrapped per audience (the owner's vault, plus each opted-in Click's current group-key version). This is the "one embedding, many locks" invariant (PROTOCOL §6.3): it holds only if the key never changes under the locks.

The bug ([#496](https://github.com/carlheinmostert/myClick/issues/496) / [#507](https://github.com/carlheinmostert/myClick/issues/507)) is the code violating [ADR-0020](0020-re-enrolment-reuses-the-content-key-never-re-mints.md): a re-enrol, a re-import, or a reinstall-driven roster re-push re-mints a **new** content key (CK′), re-seals the embedding under CK′, and re-writes **only** the family group wrap and the owner's vault wrap. Every peer or school Click is left holding a wrap sealed to the old, now-dead CK. A peer member unwraps that wrap fine (they hold the group key) but the CK it yields no longer opens the embedding — so the consented child reads as undecryptable and is **silently blurred in that Click only**, while the guardian's own family Click still opens them and **masks** the breakage. The code-grounded verification confirmed the literal re-mint site (the enrolment `write` path's `sealEnrolment → newPersonContentKey`), and confirmed its fire-once guard is **in-process only** — empty after a relaunch — so the re-mint fires on every reinstall of an already-opted-in person.

### 1.2 The proposed redesign

A structural alternative was proposed: delete the content-key middle layer entirely and **seal the face directly under each Click's group key** — one sealed embedding copy per Click, read in a single group-key unwrap, with the invariant that any face update must ripple to every Click that holds a copy. A softer variant kept a thin **per-Click data key** that seals the face and is itself re-wrapped under the group key on rotation. Both were positioned as eliminating the divergence bug class by removing the second artifact (the per-audience CK wrap) that can fall out of sync.

### 1.3 How the decision was reached

Two adversarial passes, both grounded in the real code:

- **Five-angle peer review of the redesign** (correctness/cryptography, key-lifecycle/operations, scale/performance/cost, migration-protocol, and a synthesis). Verdict: **adopt-with-conditions** — every angle found the redesign survives only behind three or more heavy new conditions (an atomic all-Clicks reseal RPC that does not exist today, a per-Click face-copy version stamp to restore detectability, keeping rotation cheap, a dual-write migration with a long uncontrollable tail).
- **Code-grounded verification favouring fix-in-place**, read against the build-997 integration source (including the asymmetric 800-parent school re-enrol case). Verdict: **fix-in-place, high confidence.** The verification disproved the redesign's motivating premises against the actual code (forward secrecy is enforced server-side at the `is_member` gate, not by the CK choice; the atomic all-Clicks re-wrap primitive `put_content_key_wraps(wraps[])` already exists; the opt-in enumeration RPC `list_my_people_click_exposure` already exists, making [ADR-0020](0020-re-enrolment-reuses-the-content-key-never-re-mints.md)'s old "no enumeration RPC" objection stale) and showed the cheap fix is sufficient and strictly lower risk.

The founder (Carl) reviewed both and approved **fix-in-place**.

## 2. Decision

### 2.1 Fix in place, on the existing model

The recognition crypto stays on the two-layer content-key model. The single shared embedding row per person, with cheap per-Click CK-wraps, is **kept** — it is precisely the design that structurally avoids the multi-copy ripple the redesign would have to engineer around. The bug is closed by the six conditions below, which make the code obey [ADR-0020](0020-re-enrolment-reuses-the-content-key-never-re-mints.md)'s "one content key for life" rule on the one path (`write` / `LocalRosterImporter`) where it had not yet reached, and which make repair reach the non-admin school case it currently misses.

### 2.2 The six conditions

These are the normative shape of the fix; the fix branch `fix/recognition-key-reuse` implements them.

- **C1 — Never re-mint for an existing person.** The enrolment `write` path must become recover-first for an already-enrolled person: gate it on the **server's** truth (the person already exists / has a vault wrap), **not** the in-process `writtenPersonIDs` flag (which is empty after relaunch and is the literal cause of the re-mint firing on reinstall). Route an existing person through the CK-reuse resync path (`resyncOwnedPerson`), which already does the right thing on the look-change path. **This is the load-bearing condition** — without it, fix-in-place does not fix the bug at all; the heal alone only cleans up after the fact.

- **C2 — If a CK ever must change, re-wrap atomically across all audiences.** On any genuine content-key change, re-wrap the new CK under the owner's vault wrap **and** every opted-in Click's current group-key version — family **and** school **and** every peer — in **one** atomic `put_content_key_wraps(wraps[])` transaction. Enumerate the person's Clicks from **server truth** (`list_my_people_click_exposure`), never from possibly-stale client state, and fail loud if any listed Click cannot be re-wrapped. A subset re-wrap **is** the [#496](https://github.com/carlheinmostert/myClick/issues/496) defect by definition.

- **C3 — Widen the heal beyond admin-only Clicks.** The existing [#507](https://github.com/carlheinmostert/myClick/issues/507) heal call site is filtered to Clicks the account **administers**, so a non-admin parent's child stranded in a school Click (the exact harmed party) never heals. Widen the filter to Clicks the account is an active **member + guardian** of (holds the group key for). The server already permits this — the wrap write is `is_guardian`-gated, not `is_admin`-gated — so only the self-imposed client filter blocks it; the heal crypto is unchanged.

- **C4 — Make the heal eager, not only launch-gated.** Run the heal right after any re-key or cross-Click opt-in, not only on the launch / sign-in reconcile. A stranded peer wrap should be corrected within seconds, not on the owner's next cold launch (the launch-gated, best-effort heal is exactly what left [#507](https://github.com/carlheinmostert/myClick/issues/507) eventually-consistent).

- **C5 — Write-time validation before persisting any wrap.** Before storing any wrap for an already-enrolled person, prove the content key in hand opens an existing server embedding (the [ADR-0020](0020-re-enrolment-reuses-the-content-key-never-re-mints.md) R-RE4 self-check). It already guards the cross-Click opt-in; it must also guard the first-enrolment / re-import write site that `LocalRosterImporter` drives.

- **C6 — Keep the per-Click undecryptable signal fail-loud.** The per-Click "this Click's enrolment can't be read on this device" banner (PROTOCOL §7.3; [ADR-0019](0019-identity-key-durability-reinstall-signout.md) Option D) stays wired, so any residual masked corruption surfaces loudly rather than silently blurring a consented child.

### 2.3 When a content key may genuinely change — essentially never

C2 is conditional ("**if** a CK ever must change") because in normal operation it essentially never does. This is the crux of why fix-in-place is sufficient:

- **A re-take, a look change, glasses, a model upgrade** all re-seal the templates under the **same** content key. None of them mints.
- **A member leaving a Click** rotates that Click's **group key** (which re-wraps the small CK under the new group-key version) — it never touches the content key.

So the only genuine triggers for a content-key change are rare or edge cases, and all three are weakly motivated or one-off:

1. **A real key compromise.** Weakly motivated: the content key only lives where the face is already legitimately readable, so re-keying buys little over what the holder already has.
2. **A deliberate revocation of a former guardian's durable recovery access** — pulling a departed co-guardian's vault-recoverable copy.
3. **A one-time repair of already-stranded legacy wraps** from before the fix shipped.

In all three, C2's atomic all-audience re-wrap is the rule; nothing else mints.

### 2.4 The honesty boundary on revocation

Changing the content key **cannot retract a face an active member has already downloaded.** Revocation is **forward-only** — true under both the fix and the redesign (PROTOCOL §9; [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)). We must **never** sell "rotate the key" as "revoke their access to the face." A member who held the key while active keeps the plaintext copy they pulled; the key change only governs what they can read **next**. The copy is described honestly in user-facing copy as forward-only, never as retroactive recall.

## 3. Why the redesign was rejected

The redesign was rejected because it pays a large price to solve a problem the cheap fix already solves, and it makes one property strictly worse:

- **It relocates the divergence, it does not eliminate it.** Today's per-audience artifact is a 32-byte CK wrap, re-written inside one Postgres transaction per Click operation. The redesign makes the per-audience artifact the **embedding itself** — one sealed copy per Click — and there is no primitive that makes a face update atomic across N Clicks (the server holds no group key, so it cannot re-seal; the device must ship N ciphertexts). A crash between re-sealing Click A and Click B reproduces the exact stale-copy failure, now as "Click-A-face-copy vs Click-B-copy."
- **It turns a LOUD failure into a SILENT one.** Under the content-key model, a diverged wrap **won't open** — the fail-loud `undecryptablePersonIDs` signal fires. Under the redesign, a stale-but-valid per-Click copy **opens cleanly** under the correct group key (authenticated AES-GCM succeeds on valid old-face bytes), and the device silently recognises against **stale biometrics** with no signal at all. For a privacy product, silently matching against a stale face is a fail-open regression — it violates fail-closed.
- **It makes rotation ~350× heavier at school scale.** The current rotation re-wraps small content keys ("the cheap content-key re-wrap, NEVER the kilobyte embeddings"). The redesign forces rotation to re-seal every roster person's full template set: an 800-parent school Click goes from re-wrapping ~23 KB of small keys to re-sealing ~8–14 MB of embeddings, computed and uploaded by a single admin phone, in one atomic transaction, on every staff departure — and it forces the rotating **admin** to materialise every member's plaintext biometric in memory on every membership change.
- **It weakens owner recovery.** Today the owner's durable recovery is a single vault-escrowed content key; the redesign deletes it, leaving the owner's face sealed only under each Click's group key — including peer Clicks the owner does not administer and cannot self-escrow.

The **single-shared-embedding design** (one face per person, cheap per-Click key wraps) structurally avoids the multi-copy ripple that the redesign must engineer around. The bug is a re-wrap-consistency defect, fixable atomically; trading it for a 350× rotation-cost regression and a silent-failure mode, at exactly the scale the product targets, is not a good trade.

## 4. When the hybrid becomes necessary

Fix-in-place is the right call **now**, against today's code and today's promises. The per-Click-data-key hybrid becomes the honest model if any of these future triggers materialises (this is the documented escape hatch, recorded so a later decision is grounded rather than re-litigated):

- **A genuine need for per-Click forward secrecy of the enrolment embedding itself** — a product promise that a removed member's previously-downloaded embedding becomes unreadable. Impossible today under both models (forward-only revocation), because the CK seals only static data. If the roadmap ever requires re-sealing the embedding on every membership change so cached copies expire, the per-Click data key becomes the right tier.
- **If the enrolment embedding ever stops being static** and starts carrying per-Click-divergent content (Click-specific crops, per-Click consent-scoped fields, or live/rotating biometric material), the single-shared-CK "one embedding, many locks" invariant breaks and a per-Click data key is the honest model.
- **If the atomic all-Clicks re-wrap (C2) proves operationally unworkable at extreme scale** — a person legitimately opted into hundreds of Clicks where one client transaction to re-wrap every version becomes too large or too racy against concurrent group-key rotations — pushing the ripple server-side as a per-Click versioned data key with an atomic ripple RPC would be the escape hatch.
- **If audit/compliance ever requires a per-Click cryptographic version stamp** proving which key sealed which Click's copy, rather than the current single-CK-with-many-wraps shape, which has no per-Click seal lineage.
- **If a future model-upgrade re-embedding campaign forces a real CK rotation across the whole fleet AND the eager-heal + atomic-rewrap path measurably fails to converge** (stranded wraps persist across many launches in telemetry), that **empirical** failure — not a theoretical one — would justify migrating to the redesign.

## 5. Honest limits

- **Forward-looking for new corruption; existing strands are not auto-healed by C1 alone.** C1 stops the re-mint from the moment it ships, but people already re-keyed before it shipped stay broken in their peer Clicks until the widened, eager heal (C3 + C4) or a guardian-initiated re-opt-in runs for them.
- **Heal completeness is bounded by enumeration and key-holding.** A guardian can only heal a Click they can list **and** currently hold the group key for. A Click they have been removed from (and whose key has rotated) cannot be self-healed — but in that case the child is correctly out of that roster, so this is acceptable, not a gap.
- **Revocation stays forward-only under the fix** (see §2.4). Neither the fix nor the redesign can retract a face an active member already downloaded; the copy must not be oversold as revocable.
- **The fix is correct only if C1 actually ships at the `write` / `LocalRosterImporter` site.** If the change touches only the already-safe `resyncOwnedPerson` path and leaves `write` re-minting on relaunch, the school case still strands. C1 and C3 must be device-verified, not assumed.

## 6. Consequences

- **No schema rewrite, no protocol restructure, no fleet migration.** The single shared embedding row, the per-Click CK-wrap shape, the vault escrow, and the group-key rotation rules are all kept. This is a flow-and-ordering correction on the existing model.
- **The enrolment `write` path becomes recover-first** (C1), gated on server truth rather than an in-process flag — aligning the first-enrolment / re-import path with the rename / age-band / re-sync paths that already recover.
- **The heal is widened and made eager** (C3, C4): it now reaches the non-admin guardian's school Click and runs within seconds of a re-key, not only on the next cold launch.
- **A write-time self-check guards the re-import site** (C5), turning the contamination class into a loud abort rather than silent corruption.
- **The fail-loud per-Click banner stays wired** (C6), so masked corruption surfaces.
- **PROTOCOL.md gains a clarifying note, not a contract change.** Track-1 honours the existing content-key model, so the public spec gets only a clarification (§6.3): the content key is minted once and reused across all re-enrols and look-changes; revocation is group-key rotation/re-wrap, never a content-key change; and an actual content-key change MUST atomically re-wrap every opted-in Click plus the vault in one transaction. This lands spec-side in the public myclick-protocol repo, per "protocol spec first, code second."
- **The escape hatch is documented** (§4), so a future move to the hybrid is a grounded decision keyed to concrete triggers, not a re-opened debate.

## 7. References

- Issue [#496](https://github.com/carlheinmostert/myClick/issues/496) — re-enrolment re-mints and orphans peer-Click content-key wraps (the structural bug).
- Issue [#507](https://github.com/carlheinmostert/myClick/issues/507) — the content-key / embedding divergence the validators police; the cross-Click opt-in abort-on-divergence guard.
- [ADR-0020 — Re-enrolment reuses the content key; never re-mints](0020-re-enrolment-reuses-the-content-key-never-re-mints.md) — the "one content key for life" rules (R-RE1–R-RE4) this fix implements; ADR-0024 closes the one write path (`write` / `LocalRosterImporter`) and the one heal call site (admin-only → member+guardian) those rules had not yet reached.
- [ADR-0011 — Click membership key distribution rides on admin admission](0011-click-membership-key-distribution-rides-on-admin-admission.md) — why a keyed member (not an admin) is the actor on the cross-Click opt-in / wrap-write path the fix depends on.
- [ADR-0007 — Encrypted face-crop sidecar](0007-encrypted-face-crop-sidecar.md) — the owner's local re-capture source that recovery can re-seal from; the vault-recoverable content key the sidecar's per-file key now rides on.
- [ADR-0019 — Identity-key durability across reinstall / sign-out](0019-identity-key-durability-reinstall-signout.md) — the group-key half of the reinstall failure; source of the Option D fail-loud per-Click signal kept by C6.
- [ADR-0016 — Streaming relay, distribution consent & the Light Table publish model](0016-streaming-relay-distribution-and-light-table-publish.md) — the forward-only revocation posture §2.4 is honest about.
- [Recognition key models — current vs proposed](../library/index.html#docs-diagrams-recognition-key-models-html) — the side-by-side diagram of the two models behind this decision.
- `PROTOCOL.md` §6.3 (content-key indirection, "one embedding, many locks"), §6.4 (rotation on membership change), §4.5 (R-RE1–R-RE4), §7.3 (the fail-loud per-Click signal) — the normative crypto sections this ADR honours; the §6.3 clarifying note lands in the public myclick-protocol repo, spec-first.
- Fix branch: `fix/recognition-key-reuse`.
