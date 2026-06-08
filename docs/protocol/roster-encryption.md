# Roster Encryption at Rest

## Table of Contents

1. [Status](#status)
2. [Why this exists](#why-this-exists)
3. [Threat model](#threat-model)
4. [What gets encrypted](#what-gets-encrypted)
5. [Scheme](#scheme)
   - [Key material](#key-material)
   - [Sealing and opening the blob](#sealing-and-opening-the-blob)
   - [On-disk format](#on-disk-format)
6. [Secure Enclave hardening (device-only)](#secure-enclave-hardening-device-only)
7. [One-time plaintext migration](#one-time-plaintext-migration)
8. [iCloud Keychain escrow (deferred follow-up)](#icloud-keychain-escrow-deferred-follow-up)
9. [What is verified where](#what-is-verified-where)
10. [Open decisions](#open-decisions)

---

## Status

Active. First implementation lands with issue #48 (`fix/roster-encryption-at-rest`).
This document is the cryptographic source of truth for the local roster; per the
project rule "protocol spec first, code second," any change to how the roster is
protected updates this doc before the code lands.

## Why this exists

myClick's core promise is **"Embeddings only, never raw — 2048-byte face vectors
are E2EE with Secure Enclave keys"** (`CLAUDE.md`, Architecture principles). The
local roster (`ios/MyClick/Store/RosterStore.swift`) persists each enrolled
person's **name** and their **face-embedding templates** (one or more 512-float
L2-normalised vectors — the biometric). Until #48 this landed on disk as plaintext
`roster.json`, which directly contradicts that promise: anyone with file-level
access (a device backup, a forensic image, a jailbreak) could read the names and
the raw face templates of enrolled people, including children.

This scheme encrypts that blob at rest so the plaintext only ever exists in memory.

## Threat model

In scope:

- **Offline disk access.** An attacker who obtains the app's Application Support
  directory (backup, forensic image, stolen-and-unlocked-later device) must not be
  able to read names or embeddings.
- **Over-broad backup surfaces.** The encrypted blob and its key are marked
  device-only and non-syncing, so they do not ride out in an iCloud/iTunes backup
  to a place we do not control.

Out of scope (for this slice):

- A live attacker with code execution inside the running, unlocked app — the
  plaintext is necessarily in memory while the app uses it. We zero enrolment
  frames after embedding extraction elsewhere in the pipeline; the in-memory
  roster array is a separate concern.
- Server-side protection / transport — the roster is local-only today; there is no
  server copy.

## What gets encrypted

The entire `[EnrolledPerson]` array, JSON-encoded, sealed as one blob. Both the
`name` strings and the `templates` (`Embedding.values`, the biometric) are inside
that blob. `EnrolledPerson` and `Embedding` are unchanged — they are simply what
gets sealed.

## Scheme

### Key material

- A single symmetric **roster key** — a CryptoKit `SymmetricKey` (256-bit) — seals
  and opens the roster blob with `AES.GCM`.
- The raw key bytes are stored in the **Keychain** as a generic-password item,
  accessible **`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`**:
  - *When-unlocked*: the roster can only be decrypted while the device is unlocked.
  - *ThisDeviceOnly*: the key never leaves this device via backup or iCloud
    Keychain sync. A device restore does not carry it (see escrow, below).
- On first run the key is generated with `SymmetricKey(size: .bits256)` and written
  to the Keychain. On every subsequent run it is read back. The raw symmetric key
  is never written to disk in the clear — only the Keychain holds it.

### Sealing and opening the blob

- `save()` JSON-encodes `people`, then `AES.GCM.seal(plaintext, using: key)` and
  writes `sealedBox.combined` (nonce ‖ ciphertext ‖ tag) to disk atomically.
- `load()` reads the file, `AES.GCM.open(sealedBox, using: key)`, then JSON-decodes
  the recovered plaintext **in memory only**. The decrypted bytes are never written
  back unencrypted.
- AES-GCM is authenticated: a tampered or truncated blob fails `open` with an
  authentication error rather than yielding attacker-chosen plaintext.

### On-disk format

`AES.GCM.SealedBox.combined` is `[12-byte nonce][ciphertext][16-byte tag]`. The
file path is unchanged (`applicationSupportDirectory/roster.json`); only its
contents change from JSON to the sealed binary. A plaintext-vs-sealed probe (a
failed `JSONDecoder` of the sealed bytes, or a failed `AES.GCM.open` of plaintext)
drives the one-time migration below — no separate version marker file is required.

## Secure Enclave hardening (device-only)

Where the hardware supports it (`SecureEnclave.isAvailable`, i.e. A-series with the
Secure Enclave — **not** the iOS simulator), the roster key is **wrapped** rather
than stored bare:

- Generate a non-extractable `SecureEnclave.P256.KeyAgreement` private key. Its key
  material physically cannot leave the enclave.
- Derive a wrapping key by ECDH against the enclave key's own public key, run
  through HKDF, and use it to `AES.GCM.seal` the roster key. Only the wrapped roster
  key plus the enclave key reference are persisted; the bare roster key is never at
  rest on disk or in the Keychain.
- This degrades cleanly: if `SecureEnclave.isAvailable` is false (simulator, older
  hardware), the implementation falls back to the keychain-stored bare key path
  described above, behind the same device-only accessibility. The fallback is loud
  in code (an explicit branch), not a silent downgrade.

**This SE-wrapping path is device-only and is NOT exercised by simulator tests.**
It must be validated on a physical device (A14+). Until then it is flagged
unverified.

## One-time plaintext migration

Existing installs already have a plaintext `roster.json`. On first launch with the
encrypting build:

1. `load()` attempts `AES.GCM.open`. If that succeeds, the file is already sealed —
   done.
2. If `open` fails, attempt a plain `JSONDecoder` of the raw bytes. If *that*
   succeeds, the file is the legacy plaintext format: decode it, immediately
   re-`save()` through the encrypting path (which overwrites the file with the
   sealed form), and return the decoded roster.
3. If both fail, treat as an empty/corrupt roster (return `[]`), consistent with the
   prior fail-soft load behaviour.

After step 2 the file is only ever the sealed form. Existing enrolments survive the
upgrade with no re-enrollment. The migration is idempotent: a second launch takes
the step-1 path.

## iCloud Keychain escrow (deferred follow-up)

The planned design escrows the key via iCloud Keychain so the roster survives a
device migration (otherwise a new phone cannot read a roster restored from backup
and the user silently loses every enrolment). Because the device-only key here is
deliberately **non-syncing**, escrow is a distinct concern: it would store *recovery
material* (e.g. a wrapped data key) in the synchronizable keychain, separate from
the device-only operational key.

This is **deferred to its own slice** so we do not conflate "encrypt at rest" with
"survive a phone swap," and because the escrow surface needs its own review against
this spec. Until it lands, a device restored from backup starts with an empty
roster and the user re-enrolls — acceptable for the current build stage, called out
here so it is not an implicit surprise.

## What is verified where

- **Simulator / CI (keychain bare-key path):** round-trip (encrypt → write → read →
  decrypt yields the same roster), the rename/delete/replaceTemplates API over the
  encrypted store, and the plaintext → encrypted migration. The on-disk file is
  asserted to be non-JSON (sealed) after a write.
- **Physical device only (unverified in CI):** the Secure Enclave wrapping path and
  any future iCloud Keychain escrow. These require real Secure Enclave hardware.

## Open decisions

- Final escrow design (wrapped data key in synchronizable keychain vs. a separate
  recovery flow) — its own slice, its own spec update.
- Whether to add an explicit on-disk version byte if/when the format gains a second
  variant; today the open-then-decode probe is sufficient.
