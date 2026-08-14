import Foundation
import RecognitionKit

/// CLICK-SCOPED duplicate-child detection at opt-in (#339).
///
/// When a guardian goes to bring one of their enrolled children into a Click, the same physical child
/// may ALREADY be enrolled in that Click by ANOTHER guardian (the classic "mum and dad both enrol the
/// same kid" case). Two uncoordinated guardians produce two Person records for one child, and the
/// system cannot auto-correlate them across accounts by design (that would be the global biometric
/// index the privacy posture refuses to build). But INSIDE one Click every member already shares the
/// group key, so a member's device may legitimately check a new enrolment against the roster it is
/// already allowed to see — and nudge the guardian to join the existing record as a co-guardian
/// instead of minting a duplicate (which would quietly break revocation and inflate consent counts,
/// #339's three sharp edges).
///
/// ## The hard privacy constraint
///
/// The check is **Click-scoped, never global**. It decrypts ONLY this Click's roster (via the held
/// group key) and scores the child against the persons already opted into THIS Click. It never reaches
/// into another Click, and it never tells anyone outside this Click that "a kid like yours is in here"
/// (that cross-boundary leak would itself be a breach). The roster it reads is exactly the one the
/// guardian's camera would recognise once they're an admitted member — no new visibility is created.
///
/// ## The decision
///
/// Reconstruct each NON-owned roster person from the decrypted template blobs (the same shape
/// `BackendRosterProvider` reconstructs for matching), then take the MAX cosine similarity between any
/// of the child's own embeddings and any of a roster person's embeddings. If that max clears
/// ``duplicateThreshold`` (0.55) for some person, that person is surfaced as a likely duplicate and the
/// guardian sees the co-guardian nudge instead of silently creating a second record. Below the bar, the
/// opt-in proceeds normally.
///
/// The child's OWN person id is excluded from the comparison: a guardian re-opening their own
/// already-opted-in child must never "match themselves" into a nudge. The genuine duplicate case is the
/// opposite — a DIFFERENT person id whose face matches — which is exactly what survives the exclusion.
///
/// Pure except for the injected ``RosterDecrypting`` seam, so it is unit-tested with a fake decrypter
/// (no live `CryptoCore` / Secure Enclave) — a match at >= 0.55 triggers the nudge; below it proceeds.
struct DuplicateChildDetector {
    /// The match bar a Click-scoped roster person must clear (max cosine against the child's embeddings)
    /// to be surfaced as a likely duplicate. **0.55** — deliberately ABOVE the recognition match
    /// threshold (`Matcher.defaultThreshold` = 0.40). This is a CONSENT-governance nudge, not a
    /// recognition decision: it should fire only on a confident same-face, since a false nudge wrongly
    /// implies "your child is already in this Click by someone else." 0.55 sits clear of the stranger
    /// band the bench measured (~0.32) and above the base recognition bar, trading a little recall for
    /// the precision a consent prompt needs. A TUNABLE first guess, like the other §13 tier bars.
    static let duplicateThreshold: Double = 0.55

    /// One likely-duplicate hit: the EXISTING (other guardian's) person already in this Click whose face
    /// matched the child being opted in, with the score that cleared the bar. The person id is what the
    /// co-guardian request is filed against (`request_guardianship`); the name (if the local roster knows
    /// it) is for honest copy, never required.
    struct Match: Equatable {
        let personID: UUID
        let name: String?
        let similarity: Double
    }

    private let crypto: RosterDecrypting
    private let threshold: Double

    init(crypto: RosterDecrypting = Backend.crypto,
         threshold: Double = DuplicateChildDetector.duplicateThreshold) {
        self.crypto = crypto
        self.threshold = threshold
    }

    /// Scan THIS Click's roster for a likely duplicate of `child`. Returns the strongest match at or
    /// above the threshold, or `nil` when none clears it (proceed with the normal opt-in).
    ///
    /// - Parameters:
    ///   - child: the child being opted in, carrying its on-device plaintext embeddings.
    ///   - clickID: the TARGET Click whose roster is decrypted and compared against (Click-scoped only).
    ///   - knownNames: optional person id -> display name, to name the matched record in the nudge copy
    ///     (the local roster's names; absent ids simply yield a `nil` name, never a leak).
    ///
    /// Throws only if the per-Click decrypt itself throws (transport / no held key) — the caller treats
    /// a throw as "couldn't check" and, per fail-closed discipline, does NOT silently proceed past a
    /// check it couldn't run (it surfaces the failure rather than risk minting a duplicate blindly).
    func findDuplicate(of child: EnrolledPerson,
                       inClick clickID: UUID,
                       knownNames: [UUID: String] = [:]) async throws -> Match? {
        let childEmbeddings = child.embeddings
        // No biometric on the child being opted in → nothing to compare → no duplicate (proceed).
        guard !childEmbeddings.isEmpty else { return nil }

        // Decrypt ONLY this Click's roster (held group key → content key → template). Click-scoped by
        // construction — `decryptRoster` reads a single Click and nothing else. We read `.roster` for
        // the duplicate scan; the fail-loud `undecryptablePersonIDs` (#457) is the recognition path's
        // concern, not the opt-in duplicate check (an undecryptable enrolment simply can't duplicate-match).
        let decrypted = try await crypto.decryptRoster(clickID: clickID).roster

        var best: Match?
        for (personID, blobs) in decrypted {
            // EXCLUDE the child's own record: re-opening your own opted-in child must not self-match.
            guard personID != child.id else { continue }
            let rosterEmbeddings = Self.embeddings(from: blobs)
            guard !rosterEmbeddings.isEmpty else { continue }

            // Max cosine over every (child embedding, roster embedding) pair — the most generous read
            // for "is this the same face," matching how the `Matcher` takes the max over a person's set.
            var personBest = -1.0
            for c in childEmbeddings {
                for r in rosterEmbeddings {
                    personBest = max(personBest, c.cosineSimilarity(to: r))
                }
            }
            guard personBest >= threshold else { continue }
            if best.map({ personBest > $0.similarity }) ?? true {
                best = Match(personID: personID, name: knownNames[personID], similarity: personBest)
            }
        }
        return best
    }

    /// Rebuild `Embedding`s from a roster person's decrypted template blobs — the same length-guarded
    /// reconstruction `BackendRosterProvider.reconstruct` does, but yielding bare embeddings (the
    /// detector only needs the math, never `QualityCapture` tiering). A blob that is not exactly 2048
    /// bytes is dropped (fail-closed — `Embedding(blob:)` throws on a wrong length).
    private static func embeddings(from blobs: [Data]) -> [Embedding] {
        blobs.compactMap { try? Embedding(blob: $0) }
    }
}
