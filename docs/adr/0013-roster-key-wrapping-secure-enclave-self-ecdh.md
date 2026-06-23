# ADR 0013 — Roster key-wrapping via Secure-Enclave self-ECDH

*Status: Accepted (2026-06-22). Decided by Carl on [#311](https://github.com/carlheinmostert/myClick/issues/311). A code-review finding flagged the way the on-disk roster key is wrapped under the Secure Enclave — the key does an Elliptic-Curve Diffie-Hellman key-agreement with its own public key ("self-ECDH") — as unusual, and asked whether it is sound. It is. This ADR records that we KEEP the scheme and close the gap with documentation (this ADR, a code comment, `PROTOCOL.md` §7.4, and a Library diagram) rather than re-architect. Relates to [ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md) (the on-device encrypted store the roster lives in), `PROTOCOL.md` §7.4, `ios/MyClick/Store/RosterCryptoKey.swift`, and [PR #370](https://github.com/carlheinmostert/myClick/pull/370).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Why self-ECDH is sound](#3-why-self-ecdh-is-sound)
4. [Alternatives considered and rejected](#4-alternatives-considered-and-rejected)
5. [Consequences](#5-consequences)
6. [References](#6-references)

## 1. Context

The on-disk roster is the recognition set: the face embeddings that ARE the biometric. It is sealed at rest with AES-256-GCM under a random 256-bit symmetric **roster key**. The plaintext roster exists in memory only; what touches disk is ciphertext under that roster key.

That roster key must itself be protected — a roster key sitting in the clear would defeat the seal. On Secure-Enclave-capable hardware (real A14+ devices) we wrap the roster key under a **non-extractable Secure Enclave P-256 key** before it is stored, so the bare roster key is never at rest. The wrapped blob — and, on hardware without an Enclave, the bare key — lives in the Keychain as a generic-password item with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, so it can only be read while the device is unlocked and never rides out in an iCloud/iTunes backup.

The wrinkle is a CryptoKit API shape. Apple's Secure Enclave surface (`SecureEnclave.P256`) exposes only **KeyAgreement** and **Signing** — there is no "encrypt directly with the Secure Enclave key" primitive, because the private scalar never leaves the chip and so can never be handed to a symmetric-encrypt call. To get a symmetric wrapping key out of a non-extractable Enclave key, the code therefore performs **self-ECDH**: the Enclave private key does an Elliptic-Curve Diffie-Hellman key-agreement with its OWN public key, and the resulting shared secret is run through HKDF-SHA256 to produce the AES-GCM wrapping key.

A code-review finding ([#311](https://github.com/carlheinmostert/myClick/issues/311)) flagged this pattern as unusual — a key shaking hands with itself looks wrong at a glance — and asked whether it is cryptographically sound. The substance of the finding was a documentation gap, not a flaw in the construction: the code did the right thing, but nothing on the page explained *why* the self-handshake is the correct workaround rather than a mistake. This ADR is that explanation.

The exact construction in `ios/MyClick/Store/RosterCryptoKey.swift`:

```swift
let shared = try enclaveKey.sharedSecretFromKeyAgreement(with: enclaveKey.publicKey)
return shared.hkdfDerivedSymmetricKey(
    using: SHA256.self,
    salt: Data("camera.myclick.roster-key-wrap".utf8),
    sharedInfo: Data(),
    outputByteCount: 32)
```

## 2. Decision

**KEEP the current scheme.** Derive the AES-GCM wrapping key by **self-ECDH then HKDF-SHA256**:

1. The non-extractable Secure Enclave P-256 private key does ECDH key-agreement with its own public key, producing a shared secret on the chip.
2. That shared secret is run through HKDF-SHA256 with a domain-separated salt (`camera.myclick.roster-key-wrap`) to a 32-byte output — the wrapping key.
3. The roster key is sealed with AES-256-GCM under that wrapping key, and the stored Keychain blob is `[Enclave key dataRepresentation][AES-GCM-wrapped roster key]` (a 4-byte little-endian length prefix delimits the two).

The gap the code review found was **documentation, not crypto**. So the response is to document — a code comment at the derivation site, a normative section in `PROTOCOL.md` (§7.4), this ADR, and an auditor-facing Library diagram — not to re-architect a sound construction. self-ECDH + HKDF is the accepted, idiomatic workaround for deriving a symmetric key from a non-extractable Secure-Enclave key when the platform offers KeyAgreement but no direct encrypt.

There is **no behaviour change** and no migration: this ADR ratifies what already ships.

## 3. Why self-ECDH is sound

The construction is secure because of two properties working together:

- **The private scalar is non-extractable.** The Secure Enclave P-256 private key never leaves the chip — there is no API that yields its bytes, by hardware design. The ECDH agreement runs inside the Enclave. Therefore the shared secret, and the wrapping key derived from it, can only be reproduced by **this specific device's Enclave**. An attacker with the stored Keychain blob (the wrapped roster key and the Enclave key's public `dataRepresentation`) cannot redo the agreement off-device: they have the public key, not the private scalar, and ECDH needs the private scalar. This is the hardware binding that makes the wrap worth more than a bare key in the Keychain.
- **HKDF with a domain-separated salt yields a proper pseudorandom key.** The raw ECDH shared secret is an elliptic-curve point coordinate, not a uniformly random symmetric key — it must not be used directly as AES key material. Running it through HKDF-SHA256 (extract-then-expand) with the fixed salt `camera.myclick.roster-key-wrap` produces a uniformly pseudorandom 256-bit key suitable for AES-256-GCM, and the salt domain-separates this use from any other key the same Enclave key might agree into.

"A key doing ECDH with itself" looks unusual, but it is mathematically well-defined and standard: ECDH is `scalar × point`, and here both operands come from the same keypair, so the agreement is deterministic and reproducible on the same device — exactly the property we want for a device-bound wrapping key that must be re-derived on every unlock. It introduces no new secret and weakens nothing: the security rests entirely on the non-extractability of the Enclave private scalar, which is unchanged by the fact that the matching public key is the other ECDH operand. The pattern is the documented community workaround for the gap in CryptoKit's Secure Enclave API (KeyAgreement + Signing, no direct encrypt).

## 4. Alternatives considered and rejected

- **(a) HPKE (Hybrid Public Key Encryption, iOS 17+).** CryptoKit gained `HPKE` on our minimum target, and "seal to the Enclave key's public key, open with the Enclave private key" would be the more idiomatic spelling of the same idea. Rejected for now: it is heavier (a full HPKE context per wrap/unwrap) for **no security gain** over self-ECDH + HKDF — both rest on the same non-extractable scalar. Switching is a pure refactor we can do at any time; we would revisit it only if a future external audit objects to the self-ECDH idiom on style grounds.
- **(b) Signing-based derivation (ECDSA over the salt).** The Enclave also offers signing, so one could sign a fixed input and derive a key from the signature. Rejected: it is not clearly better, and ECDSA signatures are **not guaranteed deterministic** across implementations (the nonce), so using a signature as stable key material invites a "can't re-derive the same key" failure — a determinism caveat self-ECDH does not have (the agreement is deterministic on a fixed keypair).
- **(c) Bare roster key in the Keychain (no Enclave wrap).** Simply store the roster key behind `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and stop. Rejected as the default: it is strictly **weaker** — it loses the hardware binding, so a Keychain compromise yields the roster key directly, whereas the wrapped scheme still requires the device's Enclave to unwrap. (This bare-key path is retained, behind an explicit branch, only as the no-Enclave fallback for the simulator and pre-A14 hardware — see Consequences.)

## 5. Consequences

- **No behaviour change.** This ADR ratifies the shipping construction; there is no migration and no key rotation.
- **An auditor-facing rationale now exists across code, spec, and diagram.** The previously-undocumented "why" is recorded at the derivation site (code comment), in `PROTOCOL.md` §7.4 (normative), in this ADR (decision record), and in a Library diagram (the visual explainer). A future reviewer who hits the self-ECDH line has the explanation one click away, so the same finding does not have to be re-litigated.
- **Persistence is unchanged.** The (wrapped or bare) roster key stays in the Keychain under `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, excluded from iCloud/iTunes backup; the write is idempotent (delete-then-add, no exception-driven control flow).
- **The no-Enclave fallback is explicit and loud.** On the simulator and pre-A14 hardware (`SecureEnclave.isAvailable == false`) the code takes an **explicit branch** that stores the bare roster key behind the same device-only accessibility. It is a named fallback, not a silent degradation, consistent with the "no silent fallbacks" ground rule; the Secure-Enclave wrapping path is device-only and is not exercised by simulator tests.
- **HPKE remains a clean future option.** Should an audit prefer the idiomatic spelling, alternative (a) is a localized refactor with no data-format change beyond the wrapped blob — re-keying is unnecessary because the Enclave key (and thus the device binding) is the same.

## 6. References

- **[#311](https://github.com/carlheinmostert/myClick/issues/311)** — the code-review finding that flagged self-ECDH as unusual and asked whether it is sound.
- **`PROTOCOL.md` §7.4** (in the public [myclick-protocol](https://github.com/carlheinmostert/myclick-protocol) repo, issue #7) — the normative roster-key-wrapping section this ADR records the decision behind.
- **`ios/MyClick/Store/RosterCryptoKey.swift`** — the implementation: `deriveWrappingKey(from:)` (self-ECDH + HKDF), `wrapWithSecureEnclave` / `unwrapWithSecureEnclave`, and the Keychain persistence with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
- **[ADR-0006](0006-on-device-encrypted-store-lanes-and-persistence.md)** — the on-device encrypted store the roster is sealed into; this ADR documents how that store's roster key is itself protected.
- **[PR #370](https://github.com/carlheinmostert/myClick/pull/370)** — the change that lands this ADR, the code comment, the protocol section, and the diagram.
