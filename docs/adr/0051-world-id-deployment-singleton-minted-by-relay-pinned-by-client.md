# ADR 0051 — `world_id` is a deployment singleton: minted by the relay, pinned by the client, never guessed

*Status: **Accepted** (2026-07-21; accepted 2026-07-24). The foundation slice built on `feat/world-id-foundation`, and the AN6 break slice that repointed the Stream world off the hardcoded constant (`feat/world-id-resolver-rebootstrap`, PR #944), have both **merged to the light-table integration wave and applied to staging** — staging's world is now the migration-minted, resolver-pinned value. **Production remains untouched:** its migration is deliberately unapplied there, so on Release the repoint is a no-op and nothing on the live backend is yet irreversible. Implements [PROTOCOL.md §2 / §2.1](https://github.com/carlheinmostert/myclick-protocol/blob/protocol/group-key-recipient-wrap-v1/PROTOCOL.md), which this work also authored — `world_id` was referenced by seven context bindings and defined in one paragraph of §11.2.1, and the spec change promoting it to the canonical model landed first, per the protocol-spec-first rule. **Names a third pre-production bridge that [ADR-0038](0038-stream-envelope-preproduction-bridges.md) did not name.** Nothing here weakens [ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md) or [ADR-0048](0048-one-account-many-devices.md).*

## Table of contents

1. [Context](#1-context)
2. [What is actually true today](#2-what-is-actually-true-today)
3. [The decision](#3-the-decision)
4. [Why not the alternatives](#4-why-not-the-alternatives)
5. [The honest limit: this is separation, not authentication](#5-the-honest-limit-this-is-separation-not-authentication)
6. [What this slice builds, and what it deliberately does not](#6-what-this-slice-builds-and-what-it-deliberately-does-not)
7. [Consequences and what is owed](#7-consequences-and-what-is-owed)
8. [Relates to](#8-relates-to)

## 1. Context

Every cryptographic context binding in the protocol opens with the same field. The device-key proof and the sealed ledger envelope of §6.2; the Stream-epoch recipient wrap of §6.2.2; the biometric group-key recipient wrap of §6.2.3; all three symmetric wrap records of §6.9 — the group-key vault escrow, the content-key vault wrap, the content-key group wrap; and the payload, sidecar and wrap salts plus `AAD_base` of §11.2 and §11.2.1. Seven context tuples and the Stream envelope, and `world_id` is the outermost field of all of them.

Its job is stated in one line of §11.2.1: keys, rows, publications and wraps must not cross worlds **even when other UUIDs collide**. That clause is the whole point. Every other identifier in the protocol is a UUID minted by a client or a server, and the protocol cannot assume those are unique across independent databases. Clone a database, restore a dump into staging, bootstrap a fork from the same seed, and colliding ids stop being an unlucky coincidence and become the expected outcome. In that world — literally — the only thing standing between a staging ciphertext and a production slot is a field that says which installation minted it.

So it is load-bearing under everything. And until this work it was defined in a single paragraph inside §11.2.1, a Stream section, while being consumed by six bindings that have nothing to do with Stream. Section 2 of the protocol calls itself "the shared vocabulary every other section uses precisely" and defines every other cryptographic construct — account identity key, content key, vault key, Click, group key, every wrap. The one construct that gates all of them was missing from it.

That is not a documentation tidiness complaint. A spec that defines `world_id` only where Stream needs it never has to answer the questions an implementer must answer to write a line of code: who mints it, when, how a client learns it, what a client does when it does not know it, and whether one deployment can host several. None of those had answers. The spec change that accompanies this ADR supplies them; this ADR records the decisions behind them and the shape they force on the implementation.

## 2. What is actually true today

The premise this work started from was that `world_id` has zero implementation. **That is half right, and the wrong half is the interesting half.**

Server-side it is exactly true. `grep -rni world supabase/` returns nothing. There is no table, no column, no RPC, no migration. `information_schema.columns where column_name ilike '%world%'` on staging returns empty.

Client-side it is false. `ios/MyClick/StreamingUI/Crypto/StreamEnvelopeCrypto.swift:24` carries this:

```swift
/// Deployment world id (public, immutable). Pre-production constant until multi-world exists.
static let worldID = UUID(uuidString: "a1b2c3d4-e5f6-4789-a012-3456789abcde")!
```

It is already threaded through the live Stream path — `AAD_base` and every derived AAD, the payload, sidecar and wrap salts, the epoch bootstrap, and the CBOR binding maps at record keys 1 and 2, where a recipient byte-compares it before opening. It is doing real work in shipped code.

It is also a hand-typed keyboard walk. Structurally it is a valid v4 UUID — the version nibble and RFC variant bits are correct — but it carries essentially none of the 122 CSPRNG bits §11.2.1 requires. That is the smaller problem.

**The larger problem is that it is a compile-time constant, so it is identical in every build of every deployment.** `SupabaseConfig` distinguishes staging from production properly, deriving `isStagingBranch` from `url.host` so it cannot drift. The *deployment* is therefore correctly distinguished. The *world* is not. Staging and production are, cryptographically, one world today. The separation that seven bindings are built to provide does not currently exist, because the field they all bind is the same value on both sides of the fence.

Worth stating precisely what that does and does not mean, because it would be easy to inflate. No live breach follows from it: the two deployments hold different key material and different ids in practice, so there is no known path by which a staging artifact reaches a production slot. What is absent is the *guarantee*. The world binding exists so that nobody has to reason about whether ids collide across deployments — and right now that reasoning is exactly what is holding the property up, which is the situation the field was introduced to end. It is a defence-in-depth failure of the same shape as [migration 0089](../../supabase/migrations/0089_revoke_public_anon_execute.sql)'s: the thing behind the missing guard happens to be fine, and there is nothing behind the guard.

One more thing is worth recording, because it sharpens what went wrong. [ADR-0038](0038-stream-envelope-preproduction-bridges.md) named two pre-production bridges in `StreamEnvelopeCrypto` — the epoch bootstrap and the transport binding — and closed with: *"Auditors must treat bootstrap and transport binding as temporary, named non-conformances — not as silent legacy parsers."* The world constant is a third non-conformance in the same file, and ADR-0038 does not name it. It is precisely the silent kind that ADR-0038's own principle forbids. Its doc comment says "pre-production constant until multi-world exists", which reads as a deferral to a feature that is never coming: multi-world is not a thing the protocol has, so the comment defers to a condition that can never be met. This ADR names it.

## 3. The decision

Four decisions, one per question the spec had to answer.

### 3.1 A world is an installation, not a tenant

Two deployments are the same world only if they share one authoritative id space **and** one body of key material — the same database, or a faithful replica of it serving the same clients. The operational test is a single question: **may a ciphertext minted there authenticate here?** If no, different worlds.

Production, staging, each developer's local stack, and any independent fork of the open-source server are each their own world. The case that matters most is staging restored from a production dump, because there every id collides by construction and the world field is the only thing separating them.

A world is explicitly **not** a tenancy boundary. Two schools on one deployment are two Clicks, not two worlds. This is called out because "security domain" invites the opposite reading, and getting it wrong would push `world_id` into being a per-customer partition key — which is the shape §3.4 rules out.

### 3.2 The relay mints it once; the client pins it

The relay mints `world_id` once at deployment bootstrap, before the first account, Click, person or key exists, as a CSPRNG UUIDv4. A client cannot mint it: there are many clients per deployment, they would disagree, and disagreement means every derived wrapping key differs and nothing opens for anyone.

The value is public. It needs integrity and consistency, not confidentiality — it is bound into AAD in the clear, sits in relay rows, and is already in the §11.18 metadata inventory. The client reads it over the authenticated channel and **pins it locally on first successful bootstrap**, then treats it as immutable local state rather than re-reading and re-adopting it per call.

Because a migration mints it with `gen_random_uuid()`, applying the same migration to staging and to production produces two different worlds automatically. That is not a side effect to be worked around; it is the semantics, expressed exactly.

### 3.3 A client that cannot determine its world does nothing at all

`world_id` is the first field of every context, so a client without one can encode no context, derive no wrapping key, and perform no protocol cryptography whatsoever. Not a reduced subset — none.

So there is no default, no fallback constant, no nil UUID, no zero sentinel. A client that cannot resolve its world **fails loud and blocks**, per the standing no-silent-fallbacks rule. Guessing is strictly worse than stopping, because a guessed world yields artifacts that are individually well-formed and permanently unopenable — the failure surfaces later, somewhere else, as corruption rather than as an error.

A *stale* pin — a value that no longer matches the deployment — has three causes the client cannot tell apart: a destructive rebootstrap into a fresh world, the client being pointed at a different deployment than it bootstrapped against, or the relay lying. They share one response, which is why the ambiguity is tolerable. Stop; treat every locally held world-bound artifact as unreadable; recover only by destructive local reset and fresh bootstrap.

**Never silently re-pin.** Re-pinning on a changed answer is exactly the relay-driven world migration the pin exists to prevent, and it converts a loud failure into the silent adoption of someone else's world.

### 3.4 One world per deployment, stored as a singleton

One deployment hosts exactly one world. The protocol offers no construction for a second — no world hierarchy, no world parameter on any RPC, no operation moving an artifact between worlds. §11.2.1 already requires that choosing a fresh world destroys **all** world-bound rows, keys, wraps and caches before any subsystem reopens, and that requirement only parses if a deployment has one world to replace rather than a set to add to. Rotation in place does not exist for the same reason: every wrapping key in the deployment derives under the old world, so "rotate the world" and "destroy and rebootstrap the deployment" are one event described two ways.

The storage shape is therefore a **deployment-level singleton**: one row, single-row-ness enforced by a database constraint rather than by convention, immutable after assignment, read through one enumerated `SECURITY DEFINER` RPC like everything else.

One distinction must not be lost, because it is the easiest thing here to get wrong. The singleton is the **client's derivation source** — the value it reconstructs context from. The `world_id` field carried *inside* a stored wrap record (§6.2.3 and §6.9 both require the full context tuple to be explicit) is the **relay's routing copy** — a locator the holder byte-compares against its own pinned value, and never a trust root. A holder that derived its context from the record's own copy of the world would be authenticating a record against itself, which is no check at all. Both exist; they are not redundant.

## 4. Why not the alternatives

**A build-time constant in the app.** This is what exists today (§2), so it deserves a real answer rather than dismissal. Its genuine advantage: the relay cannot influence it at all, which removes the trust question of §5 entirely. Two things defeat it. First, it does not actually remove that trust question, it relocates it — the client still has to trust that the URL compiled into the same build points at the world the constant names, so the binding between build and world is an assumption either way. Second, and decisively, it makes drift silent and unrecoverable: a build whose constant disagrees with the database it points at produces well-formed, permanently unopenable artifacts with no error at the point of failure. The server-minted value cannot drift, because the client is by construction consistent with the deployment it bootstrapped against. A destructive rebootstrap also needs no app release under the server-minted shape, which matters for a pre-production system that will be wiped more than once.

**A `world_id` column on every table.** Rejected. It models a database whose rows may belong to different worlds, which §3.4 forbids, and it manufactures a wrong-world-row failure mode that simply cannot exist if the value has nowhere to vary. It would also invite `where world_id = $1` filtering, which reads as a security control while being a no-op — every row would match.

**An environment variable or deployment setting.** Rejected. The value must be durable, auditable, and provably assigned exactly once. An environment variable is silently changeable by anyone who can restart a process, and a silent change to this value destroys the readability of every key in the deployment. A value with that blast radius must not live somewhere silent change is routine.

**A Postgres GUC or `current_setting()`.** Same objection as the environment variable, plus it is not durable across a restart unless written into config anyway, at which point it is an environment variable with extra steps.

## 5. The honest limit: this is separation, not authentication

The relay serves `world_id`, and the relay is precisely the party every one of these bindings exists to distrust. That has to be stated rather than glossed.

The world binding is a **separation** mechanism, not an **authentication** one. It guarantees that artifacts belonging to different worlds cannot be interchanged. It does not, on its own, prove to a client which world it is in.

Pinning on first contact is what bounds the residual. A relay that lies at bootstrap hands the client a world in which nothing it subsequently receives will authenticate — a denial of service, loud and immediate. A relay that changes its answer afterwards is refused rather than followed (§3.3). So the relay can stop a client working; it cannot silently migrate one from one world into another. The migration case is the one that matters, because a silent migration is what would let a foreign ciphertext land in a slot the client believes is its own.

Turning this into genuine authentication is available and is deliberately not done here: binding `world_id` into the out-of-band invite or device-link secret of §6.2 would let a joining device learn its world from a human-carried channel (a QR code, an external E2EE message) rather than from the relay. That is a sound extension. It is recorded as available work rather than specified or built, for two reasons — the pin already closes the migration case, and the §6.2 invite construction has its own review to pass and should not acquire a passenger before it does.

## 6. What this slice builds, and what it deliberately does not

**Builds:** the value exists server-side as a constrained singleton, the client can obtain it through one enumerated RPC, it is resolved once and pinned, a mismatch fails loud, and it is available to the crypto layer that will consume it. Tests on both sides.

**Does not build, deliberately:** any wiring into the seven bindings. Those records live in §6.2.2, §6.2.3 and §6.9 on an unmerged, unreviewed protocol branch, and wiring them is a later slice that should follow their review rather than pre-empt it.

**Does not change in *this* slice, deliberately — but AN6 subsequently did, on staging only.** As of this ADR the foundation slice left `StreamEnvelopeCrypto.worldID` alone, because repointing that constant at the resolved value changes `AAD_base` for every Stream publication and therefore makes every publication sealed under the old constant permanently unopenable — the destructive pre-production break §11.2.1 prescribes, which belongs in a slice that performs the whole break deliberately (server-side wipe + client migration marker), not smuggled in under a plumbing change.

**Update (2026-07-24, AN6 / PR #944 — the deliberate break slice landed for staging):** the seal and open paths no longer default to the constant. `SupabaseStreamRelayApiClient.streamWorldID()` now resolves the world explicitly, gated by `#if DEBUG || MYCLICK_STAGING`:

- **Staging (Debug / `MYCLICK_STAGING`)** binds the `WorldResolver`-pinned deployment world (migration 0091's `get_world_id`). The `PublicationContext` and `bootstrapStreamEpochKey` world *defaults* that used to substitute the constant are gone, so a client that has not resolved a world fails loud (`WorldError.notResolved`) rather than binding a hand-typed value.
- **Production (Release)** still binds the constant, now renamed `StreamEnvelopeCrypto.productionFallbackWorldID`. Production has no `world` row yet (migration 0091 unapplied there), so `get_world_id` raises and resolution cannot succeed; binding the constant keeps a Release build byte-identical to every prior production build and cannot break the live backend. The `#if` — not a runtime `SupabaseConfig.isStagingBranch` check — is deliberate: the fallback is compiled *out* of staging so a staging build can never silently bind the dead constant.

The comment is corrected to name the constant as the production-only fallback and point at the resolver, rather than describing itself as waiting for a multi-world feature that does not exist. Production's own deliberate break (apply 0091 to prod, wipe Stream, set the version floor, retire the constant) remains owed — see §7.

## 7. Consequences and what is owed

- **The migration is unapplied.** Ordinal `0090`, additive and idempotent. Applying it to staging mints staging's world; applying it to production mints a different one. Per house rule, database writes are authorised per-migration by Carl — this ADR does not authorise it.
- **ADR-0038 gained its row (done, AN6).** Its bridge table now carries the `world_id` constant as a fourth named non-conformance, marked partially addressed by AN6, per the break slice landing on staging.
- **The break slice landed for staging; production's break is still owed.** AN6 (PR #944) repointed `StreamEnvelopeCrypto.worldID` (now `productionFallbackWorldID`) at the resolver on Debug / `MYCLICK_STAGING`, so staging binds its migration-minted world. Production's destructive half — apply migration 0091 to prod, wipe Stream objects and wraps, set the `minimum_stream_wire_version` floor, retire the constant — remains owed; §11.2.1 already specifies the sequence.
- **The seven bindings are owed after their review.** Each will take its world from the resolver, not from a constant.
- **`world_id` must not acquire a second minting path.** If a future need appears to mint a world anywhere but deployment bootstrap, that is a signal the tenancy misreading of §3.1 has crept back in, and it should be challenged on that basis.
- **Client-side pin storage has a sign-out question.** The pinned value is public and non-secret, so it lives in the non-sensitive store per house convention — but it must survive account switching, and the cross-account-leak lesson recorded in `PendingInviteStore.swift` means "what happens on sign-out" needs an explicit answer rather than a default. It is pinned per deployment, not per account, and therefore deliberately survives sign-out; a device that signs into a different account on the same deployment is in the same world.

## 8. Relates to

- [ADR-0038](0038-stream-envelope-preproduction-bridges.md) — the two named `StreamEnvelopeCrypto` bridges; the world constant is the unnamed third
- [ADR-0048](0048-one-account-many-devices.md) — the device-key ledger convergence; its per-device wrap tuples all carry `world_id` as the outermost field
- [ADR-0013](0013-roster-key-wrapping-secure-enclave-self-ecdh.md) — the Enclave-bound identity posture, unaffected
- [ADR-0050](0050-canonical-function-files-one-file-per-function.md) — the canonical-function-file rule the new RPC follows
- PROTOCOL.md §2 (canonical model), §2.1 (the world in practice), §6.2 / §6.2.2 / §6.2.3 (device-key ledger, Stream-epoch and group-key recipient wraps), §6.9 (symmetric wrap records), §11.2 / §11.2.1 (Stream envelope, salts and AAD)
