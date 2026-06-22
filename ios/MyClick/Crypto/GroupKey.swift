import Foundation
import CryptoKit

/// The per-Click group key (PROTOCOL.md §6.1, §2 "Group key and GroupKeyVersion").
///
/// An AES-256 symmetric key shared by a Click's current members. There is exactly **one
/// group key per Click** (§6.1); the embeddings opted into the Click are made decryptable
/// under it *indirectly* — the group key wraps each opted-in person's content key (§6.3),
/// never the embedding itself.
///
/// A thin value type so the raw key never leaks into general code — the same discipline as
/// `VaultKey`. It introduces **no new cryptography**: it is an AES-256 `SymmetricKey`, and
/// every wrap/unwrap that touches it reuses `KeyWrap` (ECIES under an identity key, §6.2)
/// and `BlobCrypto`/`VaultCryptoService` (AES-256-GCM symmetric wrap, §6.3).
struct GroupKey: Equatable {
    let symmetricKey: SymmetricKey

    init(_ key: SymmetricKey) { self.symmetricKey = key }

    /// Mint a fresh AES-256 group key (§6.1 "a single AES-256 group key").
    static func generate() -> GroupKey { GroupKey(SymmetricKey(size: .bits256)) }

    static func == (lhs: GroupKey, rhs: GroupKey) -> Bool {
        lhs.symmetricKey.rawBytes == rhs.symmetricKey.rawBytes
    }
}

/// One generation of a Click's group key (PROTOCOL.md §2, §6.4).
///
/// "There is one group key per Click; it rotates on every membership change, and each
/// rotation mints a new GroupKeyVersion that supersedes and kills the prior one" (§2). The
/// integer `version` is the monotonic generation stamp that (a) tells a member which
/// roster wraps a given key opens, and (b) serialises concurrent admin rotations via
/// optimistic concurrency on the server (§6.5) — the server compares version numbers only;
/// it never sees the key material.
///
/// Versions are 1-based: the first distribution of a Click's key is `version == 1`, and
/// each rotation increments by one (the server enforces `new_version > expected_version`,
/// migration 0009 `rotate_group_key`).
struct GroupKeyVersion: Equatable {
    /// The monotonic generation stamp. 1-based; rotation increments by one.
    let version: Int
    /// The key material for this generation.
    let key: GroupKey

    init(version: Int, key: GroupKey) {
        self.version = version
        self.key = key
    }

    /// The version a brand-new Click's key starts at, before any rotation (§6.2 distribution
    /// on first admit). The first installed version is 1.
    static let initialVersion = 1
}
