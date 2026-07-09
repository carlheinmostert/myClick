import Foundation
import RecognitionKit

/// A monotone fingerprint of "who is currently enrolled in this item's frozen Click set"
/// (PROTOCOL §8.16). Compared at develop (and before the tap→read→OK gate) so a roster
/// change forces re-render: revocation obscures, addition reveals.
///
/// The stamp is privacy-inert review metadata — opaque person ids only, no embeddings, no
/// names — and rides inside the already-encrypted per-item sidecar.
enum RosterVersionStamp {
    /// Build a stable stamp from the live roster filtered to the item's frozen `clickRefs`.
    /// Empty roster / nil clickRefs still produce a deterministic stamp so "nobody enrolled"
    /// is distinguishable from "stamp missing" (missing ⇒ always re-check, fail-closed).
    static func make(roster: [EnrolledPerson], clickRefs: [UUID]?) -> String {
        // Person ids only — sorted so order of enrolment never churns the stamp.
        let ids = roster.map(\.id.uuidString).sorted()
        let clicks = (clickRefs ?? []).map(\.uuidString).sorted()
        // Capture count per person so an enrolment-frame add/remove (same person id) also
        // advances the stamp — a new look can change match outcomes.
        let captureCounts = roster
            .map { "\($0.id.uuidString):\($0.captures.count)" }
            .sorted()
        let payload = (ids + clicks + captureCounts).joined(separator: "|")
        return sha256Hex(payload)
    }

    /// True when the cached render's stamp still matches the live roster — develop may use
    /// the cached render as-is. A nil cached stamp never matches (force re-check).
    static func matches(cached: String?, live: String) -> Bool {
        guard let cached, !cached.isEmpty else { return false }
        return cached == live
    }

    private static func sha256Hex(_ string: String) -> String {
        // CryptoKit SHA-256 — stable across launches on the same device. Equality within
        // one device's pocket lifetime is all we need (not cross-device crypto strength).
        StableDigest.hex(of: string)
    }
}

import CryptoKit

private enum StableDigest {
    static func hex(of string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
