# Crypto core (Slice 3 — owner / vault-key path)

The most safety-critical code in myClick. Built spec-driven against the normative
cryptographic protocol in the sibling **`myclick-protocol/PROTOCOL.md`** (referenced by
section throughout). This module implements the **per-account / owner** crypto path only.
The per-Click **group-key ratchet is Slice 4** and is deliberately out of scope here; the
seams where it attaches are marked in the code and listed below.

## What this module is

| File | PROTOCOL.md | Job |
|------|-------------|-----|
| `IdentityKey.swift` | §2, §3.1 | The account identity keypair handle — ECC P-256, Secure Enclave on hardware (non-exportable), software fallback only where no Enclave exists (simulator / pre-A14). Exposes the public key (publish + wrap target) and the private-half key agreement (unwrap). |
| `IdentityKeyStore.swift` | §3.1, §10.2 | Generates/loads the identity key and persists its representation device-only, **never escrowed** (§10.2: the identity key never leaves the chip; a new device mints a fresh one). |
| `VaultKey.swift` | §2, §3.1 | The AES-256 account vault key value type. |
| `VaultKeyStore.swift` | §3.2, §10 | Mints/loads the vault key and **escrows it to iCloud Keychain** (synchronisable item), the recovery channel (§3.2: escrow, not a recovery phrase). Recoverable round-trip. |
| `KeyWrap.swift` | §3 | Asymmetric wrap **under a P-256 public key** (ECIES: ephemeral ECDH → HKDF-SHA256 → AES-GCM). This is "the identity key wraps the vault key / a group key" primitive. |
| `VaultCryptoService.swift` | §4.1, §6.3 | The vault side of the wrap chain: encrypt a person's templates under one per-person content key; wrap that content key under the vault key. |
| `StoragePort.swift` | data-model §2, §5 | The abstract Storage Port + the `ApiClientStoragePort` adapter. Opaque ciphertext + ids only — never plaintext, never an app-domain concept. Calls the family-6 RPCs. |
| `KeyDistributionApi.swift` | data-model §7.7 | The narrow family-6 protocol the adapter depends on (so it is unit-testable with a mock). `ApiClient` conforms. |
| `CryptoCore.swift` | §3, §4, §10 | The owner-path composition root: bootstrap identity + vault keys, seal an owned template set, push opaque bytes across the port. |

## The wrap chain implemented (owner side)

```
embedding  --AES-256-GCM-->  ciphertext        (under the per-person CONTENT KEY)
content key  --wrap-->  ContentKeyWrap(vault)   (under the account VAULT KEY)      [implemented]
vault key   --escrow-->  iCloud Keychain        (recovery)                          [implemented]
vault key   --wrap-->  (under IDENTITY KEY)      on-device at rest, via KeyWrap      [primitive ready]
content key  --wrap-->  ContentKeyWrap(group)   (under each Click GROUP KEY)         [SLICE 4]
group key   --wrap-->  GroupKeyWrap             (under each member IDENTITY pubkey)  [SLICE 4]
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

1. **AEAD mode for the biometric hierarchy is never named.** §3.1 fixes AES-256 for the
   vault key, content keys, and group keys, and §6.3 says content keys encrypt templates —
   but the *mode* (GCM vs other AEAD) is named **only** for the device store and the
   enrolment sidecars (§4.8 / §8.8: "AES-256-GCM"), which §3.1 explicitly places **outside**
   the escrowed biometric hierarchy. We use **AES-256-GCM** for the biometric wraps too,
   because it is the single AEAD the rest of the app already uses and the obvious reading of
   "AES-256". *This is an inference, not a spec literal.* **Recommended PROTOCOL.md touch-up:
   state the AEAD mode for the §3 hierarchy explicitly.**

2. **The asymmetric wrap format under the identity key is unspecified.** §3 requires that an
   identity *public* key can wrap a symmetric key (vault key in this slice; group keys in
   Slice 4) such that only the private half unwraps — but the spec names no scheme (ECIES vs
   HPKE/RFC 9180) and no wire format. We implement standard **ECIES over P-256** (ephemeral
   ECDH → HKDF-SHA256 → AES-GCM), matching `RosterCryptoKey`'s construction, with a
   self-describing on-device framing (`[u8 ephLen][ephPubX963][GCM combined]`). The framing
   never crosses the Storage Port as anything but an opaque blob. **Recommended touch-up: pin
   the wrap scheme (ECIES parameters or HPKE) and, if cross-device interop ever matters, the
   wire format.** This is the single place to change.

3. **Vault key on-device-at-rest vs escrow relationship is implied, not stated.** §3.1's
   table says the vault key is *both* "wrapped by the account identity key" *and* "escrowed
   under iCloud Keychain". §10.2 makes clear the escrow is the recovery channel (the identity
   key is device-bound and dies with the phone). We treat the **iCloud Keychain escrow as the
   authoritative recovery artifact** (implemented here) and expose `KeyWrap` as the ready
   primitive for the separate on-device identity-key wrap. No contradiction, but the spec
   could state which artifact is canonical for recovery to remove all doubt.

## Slice-4 seams (group-key ratchet — attaches here)

- `VaultCryptoService.wrapContentKey(_:under:)` — already takes an arbitrary outer
  `SymmetricKey`; Slice 4 calls it with a **group key** to add the `.group` content-key wrap
  (§6.3). The content key is unchanged; only the outer wrap is added.
- `KeyWrap.wrap(_:under:)` — wraps a group key under each member's identity public key
  (the `GroupKeyWrap`, §6.2 / §2). Already implemented and tested; Slice 4 calls it.
- `StoragePort` — extend the protocol with the group operations and translate to the
  family-6 RPCs already present on `KeyDistributionApi`: `distributeGroupKey`,
  `rotateGroupKey` (optimistic concurrency, §6.5), `fetchMyGroupKeyWraps`,
  `fetchRosterCiphertext`. The owner path and the RPC layer do not change.
- `CryptoCore.enrolOwnedPerson(...)` — see its trailing NOTE: when a person is opted into a
  Click, also write the `.group` wrap of the same content key.

## Test / verification notes

- 30 unit tests under `MyClickTests/Crypto/`. They cover identity-key generation +
  persistence, vault-key escrow → recovery round-trip, content-key encrypt→wrap→(mock
  store)→fetch→unwrap→decrypt, and the **server-can't-decrypt invariant** (a foreign vault
  key cannot unwrap; nothing handed to the port equals the plaintext embedding).
- The Storage Port is unit-tested with `MockKeyDistributionApi`. A **live end-to-end test
  against the real RPCs needs a magic-link auth session, which is not wired yet** — noted,
  not blocked on.
- The **Secure Enclave path is not exercised on the simulator** (`SecureEnclave.isAvailable`
  is false there), exactly as for `RosterCryptoKey`. The tests run the software-key fallback;
  the SE path is device-only and verified on hardware.
