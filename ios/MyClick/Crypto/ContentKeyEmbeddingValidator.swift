import Foundation
import CryptoKit
import os

/// Prove a candidate CONTENT KEY actually OPENS one of a person's existing server embeddings before a
/// re-import / re-enrolment re-uses it (issue #496/#507 — the content-key-divergence class).
///
/// This is the content-key analogue of `GroupKeyContentValidator` (which proves a GROUP key opens a
/// Click's roster content). The bug it guards: a re-enrol / re-import / reinstall that re-mints a NEW
/// per-person content key (CK') and re-writes only the family + vault wraps strands every peer / school
/// Click's content-key wrap on the OLD content key. The content key seals only STATIC enrolment data
/// (face embedding + name + age band); it must be minted ONCE per person and re-used forever (ADR-0020).
/// So before the re-use write site re-seals anything under a content key it recovered, it must PROVE the
/// recovered key is the SAME one the person's existing embeddings were sealed under — never write a wrap
/// of a key that opens nothing.
///
/// ## The witness
///
/// The owner can read their own person's roster ciphertext (`RosterCiphertextEntry`), which carries, per
/// slot, the embedding ciphertext sealed under the person's content key. Attempt to open one such embedding
/// with the candidate content key: AES-256-GCM is authenticated, so a key whose BYTES diverge from the one
/// the embedding was sealed under makes `BlobCrypto.open` THROW. That throw is exactly the field-proven
/// failure — a key the device recovered yet which decrypts nothing this person owns.
///
/// ## The no-witness carve-out (deliberate)
///
/// A person with NO embedding ciphertext to test against (a brand-new person with nothing on the server
/// yet) is treated as VALIDATED: there is nothing to silently break, and the genuinely-new path (which
/// mints a fresh content key) must still proceed. This mirrors `GroupKeyContentValidator`'s no-witness
/// carve-out exactly. The re-use write site only reaches this validator AFTER it has confirmed the person
/// EXISTS server-side (a vault wrap is present), so in practice a witness almost always exists.
enum ContentKeyEmbeddingValidator {

    private static let log = Logger(subsystem: "camera.myclick", category: "ContentKeyEmbeddingValidator")

    /// Whether `candidateKey` opens at least one of `embeddingCiphertexts` — or there is none to witness
    /// (the no-witness carve-out, treated as validated).
    ///
    /// - Parameters:
    ///   - candidateKey: the content key whose bytes are being proven against the person's embeddings.
    ///   - embeddingCiphertexts: the person's existing embedding ciphertexts (read once by the caller).
    ///   - personID: for the privacy-safe log line only.
    /// - Returns:
    ///   * `true`  — at least one embedding opened cleanly (the key is the person's content key), OR there
    ///               is NO embedding to test against (no-witness = validated).
    ///   * `false` — the person HAS embeddings but NONE opened with the candidate key (a divergent key).
    static func keyOpensEmbedding(
        _ candidateKey: SymmetricKey,
        against embeddingCiphertexts: [Data],
        personID: UUID
    ) -> Bool {
        // De-dup so a repeated slot ciphertext doesn't inflate the witness count; an empty ciphertext is
        // not a witness (a malformed/absent slot the server returned).
        var witnesses: [Data] = []
        var seen = Set<Int>()
        for ciphertext in embeddingCiphertexts where !ciphertext.isEmpty {
            if seen.insert(ciphertext.hashValue).inserted { witnesses.append(ciphertext) }
        }
        if witnesses.isEmpty {
            // No witness — nothing to silently break. Treat as validated (the genuinely-new person, or a
            // person whose embeddings haven't synced yet). Mirrors GroupKeyContentValidator's carve-out.
            return true
        }
        for ciphertext in witnesses {
            // Authenticated AES-GCM: the person's content key opens this; a divergent one throws.
            if (try? BlobCrypto.open(ciphertext, with: candidateKey)) != nil {
                return true
            }
        }
        // EVERY embedding failed to open with the candidate key — the key's bytes DIVERGE from the one the
        // person's embeddings were sealed under (issue #496/#507). Privacy-safe — id + count only.
        Self.log.error(
            "Content-key embedding validation FAILED for person \(personID, privacy: .public): the candidate content key does NOT decrypt any of this person's embeddings (\(witnesses.count, privacy: .public) tested, none opened) — a DIVERGENT content key (issue #496/#507).")
        return false
    }
}
