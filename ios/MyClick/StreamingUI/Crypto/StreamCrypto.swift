import Foundation
import CryptoKit

// MARK: - StreamCrypto — the device-side seal/open for the Streaming byte plane (PROTOCOL.md §11.3)
//
// This is the small, pure, testable type that replaces the placeholder bytes the live relay client used
// to send/receive. It invents NO new crypto: every operation composes the app's existing primitives —
// `BlobCrypto` (AES-256-GCM seal/open + key-wrap) and `CryptoCore`'s held group-key recovery (the Slice-4
// ratchet, identity-key ECDH on the Secure Enclave). It does NO networking; the relay client owns the
// upload/download and hands StreamCrypto only bytes + ids.
//
// THE TWO HALVES (PROTOCOL.md §11.3):
//
//   PUBLISH (seal):  mint a fresh per-blob CONTENT key → seal the obscured JPEG under it (the ciphertext
//                    uploaded to the `stream-blobs` bucket) → WRAP the content key under the Click's
//                    CURRENT group key (so any member can open it) → seal the face-region sidecar under the
//                    GROUP key directly (so any member can re-blur a withdrawn child without the per-blob
//                    key). Returns the base64 wraps the publish RPC carries + the ciphertext to upload + the
//                    group-key version id the wrap was made under (the publish gate's `expected_*`).
//
//   RECEIVE (open):  recover the Click group key for the version the blob names (carried back by the deliver
//                    response) → UNWRAP the per-blob content key with it → OPEN the downloaded ciphertext.
//                    Selecting the group key BY THE BLOB'S VERSION (not the newest one) is correctness: after
//                    a rotation the current key is different, but the blob's key is still the one it was
//                    sealed under, which a still-current member continues to hold.
//
// FAIL-LOUD / FAIL-CLOSED (CLAUDE.md "no silent fallbacks"; PROTOCOL.md §5.6):
//   - seal throws `notAMemberOrNoGroupKey` when the account holds no group key for the Click (it can't wrap
//     under a key it doesn't have) — the publish then aborts rather than uploading wrong-keyed bytes.
//   - open throws `cannotDecrypt` when the account holds no group key for the blob's version, or the wrap /
//     ciphertext won't open (AES-GCM is authenticated, so a wrong key or a tampered byte THROWS rather than
//     yielding junk). The receive path surfaces an explicit error tile, never a blank-but-fine one.
//   - open throws `malformedWrappedBlobKey` when the base64 the relay handed back can't be decoded — a wire
//     corruption surfaced loudly, never silently treated as empty.
struct StreamCrypto {

    /// The sealed output of `seal(...)`, ready for `publish_stream_blob` + the bucket upload.
    struct SealedBlob {
        /// AES-256-GCM(perBlobContentKey) under the Click's group key, base64 — the RPC's
        /// `p_wrapped_blob_key_b64`.
        let wrappedBlobKeyB64: String
        /// AES-256-GCM(faceRegions JSON) under the Click's GROUP key, base64 — the RPC's
        /// `p_face_regions_ciphertext_b64`. Group-key-sealed (not per-blob-key-sealed) so any member can
        /// re-blur a withdrawn child without the per-blob key (PROTOCOL.md §11.3).
        let faceRegionsCiphertextB64: String
        /// AES-256-GCM(jpeg) under the fresh per-blob content key — the bytes the relay uploads to the
        /// `stream-blobs` bucket. Never the plaintext JPEG.
        let ciphertext: Data
        /// The group-key version id the wraps were made under — the publish gate's
        /// `p_expected_group_key_version_id`, and the value the receiver reads back to pick the right key.
        let groupKeyVersionID: UUID
    }

    enum StreamCryptoError: Error, Equatable, CustomStringConvertible {
        /// The account holds no group key for the target Click — it is not a current member, so it cannot
        /// wrap a per-blob key under the Click's group key. The publish aborts loudly.
        case notAMemberOrNoGroupKey(clickID: UUID)
        /// The receive path could not decrypt: the account holds no group key for the blob's version, or the
        /// wrap/ciphertext failed to open (wrong key / tampered — AES-GCM is authenticated). Fail-closed.
        case cannotDecrypt(blobClickID: UUID, groupKeyVersionID: UUID)
        /// The relay handed back a `wrapped_blob_key_b64` that is not valid base64. Wire corruption — loud.
        case malformedWrappedBlobKey

        var description: String {
            switch self {
            case let .notAMemberOrNoGroupKey(clickID):
                return "StreamCrypto.seal: no held group key for Click \(clickID) — not a current member"
            case let .cannotDecrypt(blobClickID, groupKeyVersionID):
                return "StreamCrypto.open: cannot decrypt blob in Click \(blobClickID) at group-key version \(groupKeyVersionID) — no held key, or wrong/tampered ciphertext"
            case .malformedWrappedBlobKey:
                return "StreamCrypto.open: wrapped_blob_key_b64 is not valid base64"
            }
        }
    }

    /// Seal an obscured (shared-copy) JPEG + its face-region sidecar for publish into `clickID`
    /// (PROTOCOL.md §11.3). Mints a fresh per-blob content key, seals the JPEG under it, wraps the content
    /// key under the Click's CURRENT group key, and seals the sidecar under the group key directly. Throws
    /// `notAMemberOrNoGroupKey` if the account holds no group key for the Click (fail-loud — never an
    /// upload under a key the member doesn't hold).
    ///
    /// - Parameters:
    ///   - jpeg: the already-obscured shared-copy JPEG bytes (sharing-off children blurred upstream).
    ///   - faceRegions: the serialised subject face set (the `FaceRegionSidecar` JSON), the re-blur input.
    ///   - clickID: the target Click.
    ///   - crypto: the app's bootstrapped `CryptoCore` (`Backend.crypto`) — the held group-key source.
    func seal(jpeg: Data, faceRegions: Data, clickID: UUID, crypto: CryptoCore) async throws -> SealedBlob {
        // Recover the Click's CURRENT group key. This is the ONLY step that may touch the Secure Enclave /
        // keychain (CryptoCore owns that), so it stays on the caller's normal async path — NOT inside any
        // offloaded background closure (build 897). It is cheap (a small key recovery), not the multi-MB
        // bulk crypto.
        guard let gkv = try await crypto.heldGroupKeyVersion(forClick: clickID) else {
            throw StreamCryptoError.notAMemberOrNoGroupKey(clickID: clickID)
        }
        // The heavy, purely-SYMMETRIC seal (bulk AES-GCM on the multi-MB JPEG + the two small wraps). No
        // Enclave, no actor state — safe to run on any thread. The caller offloads it (build 897).
        return try Self.sealWithGroupKey(jpeg: jpeg, faceRegions: faceRegions,
                                         groupKey: gkv.key.symmetricKey, groupKeyVersionID: gkv.versionID)
    }

    /// The pure-symmetric half of `seal` (build 897): given an ALREADY-RECOVERED group key, do only the
    /// CryptoKit AES-GCM bulk seal + the two small wraps. `nonisolated static` and Enclave-free, so the
    /// caller can run it off the main actor in a detached task — the output is byte-identical to the inline
    /// path (same fresh per-blob key, same `BlobCrypto` calls in the same order). Still `throws` (fail-loud,
    /// unchanged): a `BlobCrypto` failure surfaces exactly as before. Group-key recovery — the Enclave step —
    /// stays in `seal`, above, never inside an offloaded closure.
    nonisolated static func sealWithGroupKey(jpeg: Data, faceRegions: Data,
                                             groupKey: SymmetricKey, groupKeyVersionID: UUID) throws -> SealedBlob {
        // Fresh per-blob content key — one lock per published copy (PROTOCOL.md §11.3). Never reused.
        let contentKey = SymmetricKey(size: .bits256)
        let ciphertext = try BlobCrypto.seal(jpeg, with: contentKey)
        let wrapped = try BlobCrypto.wrap(contentKey, under: groupKey)
        // The sidecar is sealed under the GROUP key, not the per-blob key, so any member can re-blur a
        // withdrawn child without first obtaining the per-blob key (PROTOCOL.md §11.3 monotone-region rule).
        let faceRegionsCT = try BlobCrypto.seal(faceRegions, with: groupKey)
        return SealedBlob(
            wrappedBlobKeyB64: wrapped.base64EncodedString(),
            faceRegionsCiphertextB64: faceRegionsCT.base64EncodedString(),
            ciphertext: ciphertext,
            groupKeyVersionID: groupKeyVersionID)
    }

    /// Open a received blob's ciphertext into the plaintext JPEG (PROTOCOL.md §11.3). Recovers the Click
    /// group key for the version the blob names (`groupKeyVersionID`, from the deliver response), unwraps the
    /// per-blob content key with it, and opens the ciphertext. Throws `cannotDecrypt` (fail-closed) when the
    /// account holds no key for that version or the bytes won't open, and `malformedWrappedBlobKey` when the
    /// base64 is bad — never a silent blank.
    ///
    /// - Parameters:
    ///   - ciphertext: the bytes downloaded from the blob's signed URL.
    ///   - wrappedBlobKeyB64: the base64 `wrapped_blob_key_b64` from the deliver response.
    ///   - clickID: the blob's Click (its key domain).
    ///   - groupKeyVersionID: the group-key version the blob was sealed under (deliver response).
    ///   - crypto: the app's bootstrapped `CryptoCore` (`Backend.crypto`).
    func open(ciphertext: Data, wrappedBlobKeyB64: String, clickID: UUID,
              groupKeyVersionID: UUID, crypto: CryptoCore) async throws -> Data {
        // Prefer the EXACT version the blob names; for this MVP the live blob is always wrapped under the
        // current version, but selecting by id is correct across a rotation (the MAX version would be a
        // different key after a rotate). Fall back to MAX only when the exact version isn't separately held
        // but the newest one is (a held-key bookkeeping edge); both nil → fail-closed.
        let groupKey: SymmetricKey
        if let exact = try await crypto.heldGroupKey(forClick: clickID, versionID: groupKeyVersionID) {
            groupKey = exact
        } else if let newest = try await crypto.heldGroupKeyVersion(forClick: clickID)?.key.symmetricKey {
            groupKey = newest
        } else {
            throw StreamCryptoError.cannotDecrypt(blobClickID: clickID, groupKeyVersionID: groupKeyVersionID)
        }
        guard let wrapped = Data(base64Encoded: wrappedBlobKeyB64, options: .ignoreUnknownCharacters) else {
            throw StreamCryptoError.malformedWrappedBlobKey
        }
        // AES-GCM is authenticated: a wrong group key, a tampered wrap, or tampered ciphertext THROWS — we
        // surface that as the loud fail-closed `cannotDecrypt`, never as junk pixels.
        do {
            let contentKey = try BlobCrypto.unwrap(wrapped, under: groupKey)
            return try BlobCrypto.open(ciphertext, with: contentKey)
        } catch {
            throw StreamCryptoError.cannotDecrypt(blobClickID: clickID, groupKeyVersionID: groupKeyVersionID)
        }
    }
}
