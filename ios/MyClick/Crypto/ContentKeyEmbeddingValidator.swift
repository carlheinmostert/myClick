import Foundation
import CryptoKit
import os

/// Prove a candidate CONTENT KEY actually OPENS a person's EMBEDDING before that content key is wrapped
/// under a Click's group key and persisted (issue #507). This is the sibling of `GroupKeyContentValidator`,
/// one cryptographic layer DEEPER:
///
///   * `GroupKeyContentValidator.keyOpensContent` proves the **group-key → content-WRAP** relationship —
///     that a candidate group key unwraps a roster content wrap (the #502/#503 divergence class).
///   * `ContentKeyEmbeddingValidator.keyOpensEmbedding` proves the **content-key → EMBEDDING** relationship
///     — that a candidate content key opens the person's actual face ciphertext.
///
/// ## Why this matters at the cross-Click opt-in wrap-write site
///
/// A cross-Click opt-in recovers the owned person's content key (vault-first, `recoverOwnedContentKey`) and
/// wraps it under the TARGET Click's group key. If the recovered content key has DIVERGED from the one the
/// person's embedding was sealed under — the #472/#337 class, where a stale/duplicate source Click or a
/// dev-rig key reset left the VAULT wrap holding key K1 while the EMBEDDING is sealed under K2 — the opt-in
/// would persist a wrap of K1. On a peer member's read the group key OPENS the wrap (`contentProbe=open`)
/// and yields K1, yet `BlobCrypto.open(embedding, K1)` THROWS, so the person silently lands in
/// `undecryptablePersonIDs` (`decryptRoster.undecryptablePerson`) — recognition silently breaks for that
/// face on every other member's device. `GroupKeyContentValidator` cannot catch this: the freshly-written
/// content wrap trivially opens under the group key; the unchecked relationship is content-key → embedding.
///
/// ## The witness
///
/// The person's embedding ciphertext (`RosterCiphertextEntry.embeddingCiphertext`) is the witness. AES-256-GCM
/// is authenticated, so a content key whose bytes DIVERGE from the one the embedding was sealed under makes
/// `BlobCrypto.open` THROW. That throw is exactly the field-proven failure — a content key the wrap "carries"
/// yet which decrypts nothing.
///
/// ## The no-witness carve-out (deliberate, mirrors `GroupKeyContentValidator`)
///
/// A person with NO embedding ciphertext to test against (an unconverted/edge row, or a roster read that
/// returned no slot for them) is treated as VALIDATED: there is no embedding the wrap could silently fail to
/// open, and refusing it would block the legitimate cases. The caller still fails loud where a NON-EMPTY
/// witness set exists but NONE opens — that is the genuine divergence.
enum ContentKeyEmbeddingValidator {

    private static let log = Logger(subsystem: "camera.myclick", category: "ContentKeyEmbeddingValidator")

    /// Whether `candidateContentKey` opens at least one of `personID`'s embedding ciphertexts in
    /// `rosterRows` — or there is no embedding for that person to witness (the no-witness carve-out,
    /// treated as validated).
    ///
    /// - Parameters:
    ///   - candidateContentKey: the per-person content key whose bytes are being proven against the embedding.
    ///   - personID: the owned person whose embedding the content key must open.
    ///   - rosterRows: a roster ciphertext read (typically the SOURCE/home Click roster, where the owned
    ///     person already lives) — carries the person's `embeddingCiphertext` per slot.
    ///   - clickID: for the privacy-safe log line only.
    /// - Returns:
    ///   * `true`  — at least one embedding ciphertext for this person opened cleanly under the content key
    ///               (the content key is correct), OR there is NO embedding for this person to test against
    ///               (no-witness = validated).
    ///   * `false` — this person HAS embedding ciphertext(s) but NONE opened under the content key (a
    ///               DIVERGENT content key — issue #507).
    static func keyOpensEmbedding(
        _ candidateContentKey: SymmetricKey,
        forPerson personID: UUID,
        against rosterRows: [RosterCiphertextEntry],
        clickID: UUID
    ) -> Bool {
        // De-dup the embedding ciphertexts for this person (a person has one ciphertext per slot, and the
        // same slot may be joined under several group-key versions in the roster read — distinct bytes
        // suffice as witnesses).
        var embeddingsForPerson: [Data] = []
        var seen = Set<Int>()
        for row in rosterRows where row.personID == personID && !row.embeddingCiphertext.isEmpty {
            if seen.insert(row.embeddingCiphertext.hashValue).inserted {
                embeddingsForPerson.append(row.embeddingCiphertext)
            }
        }
        if embeddingsForPerson.isEmpty {
            // No witness for this person — nothing the wrap could silently fail to open. Treat as validated
            // (an unconverted/edge row, or a roster read with no slot for them).
            return true
        }
        for embeddingCiphertext in embeddingsForPerson {
            // Authenticated AES-GCM: the correct content key opens this; a divergent one throws.
            if (try? BlobCrypto.open(embeddingCiphertext, with: candidateContentKey)) != nil {
                return true
            }
        }
        // EVERY embedding ciphertext for this person failed to open with the candidate content key — the
        // content key's bytes DIVERGE from the one the embedding was sealed under (issue #507). Privacy-safe
        // — ids + count only, never key/embedding bytes.
        Self.log.error(
            "Content-key embedding validation FAILED for person \(personID, privacy: .public) in Click \(clickID, privacy: .public): the candidate content key does NOT open this person's embedding (\(embeddingsForPerson.count, privacy: .public) embedding ciphertext(s) tested, none opened) — a DIVERGENT content key (issue #507). Refusing to wrap it.")
        return false
    }
}
