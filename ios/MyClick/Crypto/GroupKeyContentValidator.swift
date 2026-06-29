import Foundation
import CryptoKit
import os

/// Prove a candidate group key actually OPENS a Click's content before it is propagated, escrowed, or
/// installed (issue #502 → #503). Shared by every write site that hands a group key onward:
///
///   * **recovery** (`GroupKeyDurabilityService.recoverAndReWrap`) — the #502 site: never re-wrap a
///     divergent escrow under the fresh identity and overwrite a working self-wrap;
///   * **admit** (`CryptoCore.distributeCurrentGroupKey`) — the #503 carrier: never hand a divergent
///     current key to a freshly-admitted member (which would propagate the breakage AND re-escrow it,
///     so BOTH members then hold a key that decrypts nothing);
///   * **escrow-write** (`CryptoCore.backUpGroupKey`) — never let a divergent key enter the escrow.
///
/// ## The witness
///
/// The roster carries, per opted-in person, that person's content key wrapped under a group-key version
/// (`RosterCiphertextEntry.wrappedContentKey`). For the version being checked, attempt to unwrap one such
/// content wrap with the candidate key: AES-256-GCM is authenticated, so a key whose BYTES diverge from the
/// one the content was sealed under makes `BlobCrypto.unwrap` THROW. That throw is exactly the field-proven
/// failure — a key the device "holds" yet which decrypts nothing.
///
/// ## The no-witness carve-out (deliberate)
///
/// A version with NO roster content wrap to test against (a brand-new / not-yet-opted-in childless Click)
/// is treated as VALIDATED: there is nothing the propagation could silently break, and refusing it would
/// defeat the legitimate cases — a childless Click can still be shared, and the genuine wipe-recovery case
/// (held key lost, correct escrow, roster yet to sync) must still recover. This mirrors the #502 carve-out
/// exactly.
enum GroupKeyContentValidator {

    private static let log = Logger(subsystem: "camera.myclick", category: "GroupKeyContentValidator")

    /// Whether `candidateKey` opens at least one roster content wrap for `versionID` — or there is no such
    /// wrap to witness (the no-witness carve-out, treated as validated).
    ///
    /// - Parameters:
    ///   - candidateKey: the group key whose bytes are being proven against the content.
    ///   - versionID: the `group_key_version` row id the key belongs to — only wraps for THIS version witness.
    ///   - rosterRows: the Click's roster ciphertext (read once by the caller).
    ///   - clickID: for the privacy-safe log line only.
    /// - Returns:
    ///   * `true`  — at least one content wrap for this version opened cleanly (the key is correct), OR
    ///               there is NO content wrap for this version to test against (no-witness = validated).
    ///   * `false` — this version HAS content wraps but NONE opened with the candidate key (a divergent key).
    static func keyOpensContent(
        _ candidateKey: SymmetricKey,
        forVersionID versionID: UUID,
        against rosterRows: [RosterCiphertextEntry],
        clickID: UUID
    ) -> Bool {
        // The content wraps the roster carries FOR THIS VERSION — the only witnesses the candidate key
        // must be able to open. Distinct wraps suffice (one per opted-in person); de-dup so a multi-slot
        // person doesn't inflate the witness count.
        var contentWrapsForVersion: [Data] = []
        var seen = Set<Int>()
        for row in rosterRows where row.groupKeyVersionID == versionID {
            let fingerprint = row.wrappedContentKey.hashValue
            if seen.insert(fingerprint).inserted { contentWrapsForVersion.append(row.wrappedContentKey) }
        }
        if contentWrapsForVersion.isEmpty {
            // No witness for this version — nothing to silently break. Treat as validated (the childless-
            // Click share and the genuine wipe-recovery case).
            return true
        }
        for wrappedContentKey in contentWrapsForVersion {
            // Authenticated AES-GCM: a correct key opens this; a divergent one throws.
            if (try? BlobCrypto.unwrap(wrappedContentKey, under: candidateKey)) != nil {
                return true
            }
        }
        // EVERY content wrap for this version failed to open with the candidate key — the key's bytes
        // DIVERGE from the one the content was sealed under (issue #502/#503). Privacy-safe — ids + count.
        Self.log.error(
            "Group-key content validation FAILED for Click \(clickID, privacy: .public) version-id \(versionID, privacy: .public): the candidate key does NOT decrypt this version's content (\(contentWrapsForVersion.count, privacy: .public) roster content wrap(s) tested, none opened) — a DIVERGENT key (issue #502/#503).")
        return false
    }
}
