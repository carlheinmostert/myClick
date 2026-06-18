# Crypto core (Slices 3 + 4 — owner / vault-key path AND the per-Click group-key ratchet)

The most safety-critical code in myClick. Built spec-driven against the normative
cryptographic protocol in the sibling **`myclick-protocol/PROTOCOL.md`** (referenced by
section throughout). **Slice 3** implemented the **per-account / owner** path (identity +
vault keys, the owner-private content-key wrap). **Slice 4** adds the **per-Click group-key
ratchet** (§6, §9): distribution, the `.group` content-key indirection, member roster
decrypt, and rotation/revocation with optimistic concurrency. No new cryptography — Slice 4
reuses the Slice-3 primitives (`KeyWrap`, `BlobCrypto`, `VaultCryptoService`) at the seams
Slice 3 marked.

## What this module is

| File | PROTOCOL.md | Job |
|------|-------------|-----|
| `IdentityKey.swift` | §2, §3.1 | The account identity keypair handle — ECC P-256, Secure Enclave on hardware (non-exportable), software fallback only where no Enclave exists (simulator / pre-A14). Exposes the public key (publish + wrap target) and the private-half key agreement (unwrap). |
| `IdentityKeyStore.swift` | §3.1, §10.2 | Generates/loads the identity key and persists its representation device-only, **never escrowed** (§10.2: the identity key never leaves the chip; a new device mints a fresh one). |
| `VaultKey.swift` | §2, §3.1 | The AES-256 account vault key value type. |
| `VaultKeyStore.swift` | §3.2, §10 | Mints/loads the vault key and **escrows it to iCloud Keychain** (synchronisable item), the recovery channel (§3.2: escrow, not a recovery phrase). Recoverable round-trip. |
| `KeyWrap.swift` | §3, §6.2 | Asymmetric wrap **under a P-256 public key** (ECIES: ephemeral ECDH → HKDF-SHA256 → AES-GCM). The "identity key wraps the vault key / a group key" primitive; Slice 4 uses it for the `GroupKeyWrap` (§6.2). |
| `VaultCryptoService.swift` | §4.1, §6.3 | The vault side of the wrap chain: encrypt a person's templates under one per-person content key; wrap that content key under the vault key — or, via `wrapContentKey(_:under:)`, under an arbitrary outer key (a group key). |
| `GroupKey.swift` | §6.1, §2 | **(Slice 4)** The per-Click group key (AES-256) value type and its versioned generation stamp (`GroupKeyVersion`). |
| `GroupKeyService.swift` | §6, §9 | **(Slice 4)** The group-key ratchet composition root: admin (create/rotate/distribute), guardian (opt-in → `.group` wrap), member (fetch + decrypt roster). |
| `StoragePort.swift` | data-model §2, §5, §6 | The abstract Storage Port + the `ApiClientStoragePort` adapter. Opaque ciphertext + ids only — never plaintext, never an app-domain concept. Calls the family-6 RPCs. Slice 4 adds the group operations (distribute / rotate / opt-in group wrap / member fetch). |
| `KeyDistributionApi.swift` | data-model §7.7 | The narrow family-6 protocol the adapter depends on (so it is unit-testable with a mock). `ApiClient` conforms. |
| `CryptoCore.swift` | §3, §4, §6, §10 | The composition root: bootstrap identity + vault keys, seal an owned template set, push opaque bytes across the port. Slice 4 adds `groupKeyService()` and the guardian `optInOwnedPerson` seam. |

## The wrap chain implemented

```
embedding  --AES-256-GCM-->  ciphertext        (under the per-person CONTENT KEY)
content key  --wrap-->  ContentKeyWrap(vault)   (under the account VAULT KEY)      [implemented · Slice 3]
vault key   --escrow-->  iCloud Keychain        (recovery)                          [implemented · Slice 3]
vault key   --wrap-->  (under IDENTITY KEY)      on-device at rest, via KeyWrap      [primitive ready · Slice 3]
content key  --wrap-->  ContentKeyWrap(group)   (under each Click GROUP KEY)         [implemented · Slice 4]
group key   --wrap-->  GroupKeyWrap             (under each member IDENTITY pubkey)  [implemented · Slice 4]
group key   --rotate-->  v+1, re-wrap content keys, re-distribute (revocation §9)   [implemented · Slice 4]
```

## Primitives — reused, not invented

Every construct here reuses primitives **already shipped on-device** so this slice
introduces no new cryptography:

- **AES-256-GCM** seal/open and symmetric key-wrap via `BlobCrypto` (the pocket store /
  sidecar discipline, §4.8 / §8.8).
- **ECDH (P-256) → HKDF-SHA256 → AES-GCM** for the asymmetric wrap, matching the exact
  Secure-Enclave wrapping construction already in `RosterCryptoKey`.
- **Keychain** generic-password items with the established accessibility classes; device
  store keys are `...ThisDeviceOnly` + non-synchronisable, the vault-key **escrow** flips
  to synchronisable (iCloud Keychain) per §10.

## PROTOCOL.md gaps stopped on (NOT improvised)

These are points where the spec is silent or under-specified on a detail this code needed.
Per the "protocol-spec-first / do not improvise cryptography" rule, they are recorded here
rather than guessed, and a consistent, minimal, in-house-consistent choice was made where
one was unavoidable:

As of 2026-06-18 §3.3 **pins the concrete primitives** — AES-256-GCM for the whole biometric
hierarchy, ECIES over P-256 for the asymmetric wrap, iCloud Keychain escrow as the canonical
recovery artifact — so gaps 1–3 are now resolved at the spec level and the Slice-4 group
wraps inherit those locked choices (the group key is AES-256-GCM-wrapped under content keys
per §3.3; the `GroupKeyWrap` is ECIES-P256 under a member's identity public key per §3.3).
The notes below remain as the record of what was inferred before §3.3 locked, and the
narrow item still open:

1. **AEAD mode — now locked (§3.3).** AES-256-GCM for the §3 hierarchy is now a spec literal,
   matching what Slice 3 already used and what the Slice-4 `.group` content-key wrap uses.

2. **Asymmetric wrap scheme — locked, wire format still implementation-internal (§3.3).**
   §3.3 pins **ECIES over P-256** (ephemeral ECDH → HKDF-SHA256 → AES-256-GCM) and states the
   wrapped form "crosses the Storage Port only as an opaque blob; if cross-implementation
   interop of the wire format is ever required, that format is pinned at that time." The
   byte-level framing in `KeyWrap` (`[u8 ephLen][ephPubX963][GCM combined]`) is therefore the
   single place to change if a canonical wire format is ever pinned. **This is the one
   remaining (deliberately deferred) gap — not a blocker.**

3. **Vault key on-device-at-rest vs escrow relationship is implied, not stated.** §3.1's
   table says the vault key is *both* "wrapped by the account identity key" *and* "escrowed
   under iCloud Keychain". §10.2 makes clear the escrow is the recovery channel (the identity
   key is device-bound and dies with the phone). We treat the **iCloud Keychain escrow as the
   authoritative recovery artifact** (implemented here) and expose `KeyWrap` as the ready
   primitive for the separate on-device identity-key wrap. No contradiction, but the spec
   could state which artifact is canonical for recovery to remove all doubt.

## The group-key ratchet (Slice 4 — implemented at the seams Slice 3 marked)

The ratchet (§6, §9) attached exactly where Slice 3 said it would, with no change to the
owner path or the RPC layer:

- `VaultCryptoService.wrapContentKey(_:under:)` / `BlobCrypto.wrap` — wrap a person's
  existing content key under a **group key** to add the `.group` content-key wrap (§6.3). The
  content key is unchanged; only the outer wrap is added.
- `KeyWrap.wrap(_:under:)` — wrap a group key under each member's identity public key (the
  `GroupKeyWrap`, §6.2 / §2). `KeyWrap.unwrap(_:with:)` recovers it member-side.
- `StoragePort` — extended with the group operations, translating to the family-6 RPCs on
  `KeyDistributionApi`: `distributeGroupKey`, `rotateGroupKey` (optimistic concurrency on
  `expectedVersion`, §6.5), `storeGroupContentKeyWrap`, `fetchMyGroupKeyWraps`,
  `fetchRosterCiphertext`. All payloads stay opaque bytes + ids.
- `GroupKeyService` — the ratchet composition root for the three roles:
  **admin** `createAndDistribute` (§6.2) + `rotate` (§6.4/§6.5/§9 — forward-immediate +
  forward-only revocation); **guardian** `optInPerson` (§6.3); **member** `fetchHeldGroupKeys`
  + `decryptRoster` (§7.3, dedups a post-rotation roster to one template set per person, newest
  version held).
- `CryptoCore.optInOwnedPerson(...)` + `groupKeyService()` — the trailing-NOTE seam is wired:
  a guardian opts an owned person in by recovering the content key from its vault wrap (never
  re-minted) and re-wrapping it under the group key.

### Revocation, stated honestly (§9)

Rotation is the revocation engine: a new group-key version is minted, wrapped for the
**remaining** members only, and the roster content keys are re-wrapped under it. A removed
member is locked out two ways at once — the `is_member` access gate stops them fetching fresh
roster ciphertext, and they hold only the dead old key. It is **forward-only**: photos already
taken and saved, or already published, cannot be retroactively obscured — there is no reach
into anyone else's photo library or feed. This limit is stated in `GroupKeyService.rotate`'s
doc comment and is the §9.3 promise.

## Test / verification notes

- Slice-4 unit tests under `MyClickTests/Crypto/` (`GroupKeyTests`, `StoragePortGroupTests`,
  `GroupKeyServiceTests`, plus the opt-in case in `CryptoCoreTests`) cover: group-key
  generation + versioning; the distribution round-trip (a member unwraps the group key with
  its identity key); the `.group` wrap (a member decrypts an opted-in child's embedding, a
  **non-member cannot**); **rotation/revocation** (a removed member's old key cannot decrypt
  the new roster; remaining members are re-keyed); the **optimistic-concurrency guard** (a
  stale `expectedVersion` is rejected); and the **server-can't-decrypt invariant** (nothing
  crossing the port equals the plaintext embedding nor the raw group key).
- Slice-4 round-trips use `StatefulKeyDistributionApi`, a stateful family-6 double modelling
  migration 0009's server state — per-(version, account) group-key wraps, per-(person,
  version) content-key group wraps, the `is_member` fetch gate, and the `expected_version`
  rejection (errcode 40001). The owner-path tests keep the record-only `MockKeyDistributionApi`.
- A **live end-to-end test against the real RPCs needs a magic-link auth session, which is not
  wired yet** — noted, not blocked on (unchanged from Slice 3).
- The **Secure Enclave path is not exercised on the simulator** (`SecureEnclave.isAvailable`
  is false there), exactly as for `RosterCryptoKey`. The tests run the software-key fallback;
  the SE path is device-only and verified on hardware.
