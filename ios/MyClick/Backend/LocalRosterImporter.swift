import Foundation
import RecognitionKit

/// The single backend-write seam the one-time local-roster import depends on — "seal this person's
/// embeddings, register them, and opt them into the active Click." Named as a one-method protocol so the
/// import ORCHESTRATION can be unit-tested with an in-memory double instead of the live `CryptoCore` +
/// Secure Enclave + RPCs. `EnrolmentBackendWriter` is the production conformer — the SAME idempotent
/// writer the single-person enrolment dual-write uses, so the import re-uses the proven write path
/// rather than a parallel one.
protocol EnrolmentWriting: Sendable {
    func write(person: EnrolledPerson, accountID: UUID, modelVersion: String)
        async throws -> EnrolmentBackendWriter.Result
}

extension EnrolmentBackendWriter: EnrolmentWriting {}

/// The Slice-4 ONE-TIME local-roster import orchestration (CLAUDE.md: explicit, one-time, additive).
///
/// The local roster is NOT retired (the load-bearing privacy contract keeps recognition templates coming
/// only from the decrypted BACKEND roster). This is the additive bridge: an explicit, one-time push of the
/// device's legacy local people INTO the active Click as E2EE ciphertext, via the same idempotent
/// `EnrolmentBackendWriter` the single-person enrolment uses. Already-backend people return
/// `newlyWritten == false` (a no-op), so a retried or partially-completed run resends only what didn't land.
///
/// FAIL-LOUD + AGGREGATED: a per-person failure does NOT abort the run — the importer continues past it,
/// COLLECTS the failures with their reasons, and reports them in one summary. The caller stamps the
/// per-account "import done" flag ONLY when nothing failed (`allSucceeded`), so a partial-failure run stays
/// retriable. Pure orchestration over the injected `writer` + `reason` seams — no UserDefaults, no UI.
struct LocalRosterImporter {
    private let writer: EnrolmentWriting
    /// Maps a thrown write error to a short, user-facing reason. Production passes
    /// `AuthDiagnostics.userFacingMessage(for:context:)` (curated — never the raw error, which can name
    /// RPCs or SQL); tests pass a deterministic stub so the failure wording is pinned.
    private let reason: (Error) -> String

    init(writer: EnrolmentWriting, reason: @escaping (Error) -> String) {
        self.writer = writer
        self.reason = reason
    }

    /// One person's failure in the aggregated summary: their display name + the curated reason.
    struct Failure: Equatable {
        let name: String
        let reason: String
    }

    /// The aggregated outcome of an import run, across all three buckets.
    struct Summary: Equatable {
        /// People newly written to the backend this run (`newlyWritten == true`).
        let added: Int
        /// People already in the backend (`newlyWritten == false`) — idempotent no-ops, NOT failures.
        let alreadyPresent: Int
        /// Per-person failures, collected (the run never aborts on one).
        let failures: [Failure]

        /// True iff nothing failed. The caller stamps the per-account "import done" flag ONLY when this
        /// is true, so a partial-failure run is left retriable (the writer is idempotent on `person.id`).
        var allSucceeded: Bool { failures.isEmpty }

        /// The founder-voice one-line summary the confirmation alert shows. Names every non-empty bucket
        /// honestly; omits a zero bucket so the line stays plain. "Added 3 · 1 already in your Click ·
        /// couldn't add Bo (network down), Cy (...)".
        var summaryLine: String {
            var parts: [String] = []
            if added > 0 { parts.append("Added \(added)") }
            if alreadyPresent > 0 { parts.append("\(alreadyPresent) already in your Click") }
            if !failures.isEmpty {
                let detail = failures.map { "\($0.name) (\($0.reason))" }.joined(separator: ", ")
                parts.append("couldn't add \(detail)")
            }
            // An empty run (nothing to do) reads honestly rather than as a blank line.
            return parts.isEmpty ? "Nothing to add — your Click is already up to date." : parts.joined(separator: " · ")
        }
    }

    /// Run the import: write each person via the idempotent backend writer, continuing past any failure
    /// and aggregating the outcome. Sequential on purpose — the writer seals + RPCs per person, and a
    /// one-time migration of a handful of family members has no need to fan out; sequencing keeps the
    /// crypto core's access serial and the summary deterministic. Never throws — every error is folded
    /// into the summary (the caller decides what to surface and whether to stamp the done flag).
    func run(people: [EnrolledPerson], accountID: UUID, modelVersion: String) async -> Summary {
        var added = 0
        var alreadyPresent = 0
        var failures: [Failure] = []
        for person in people {
            do {
                let result = try await writer.write(person: person, accountID: accountID, modelVersion: modelVersion)
                if result.newlyWritten { added += 1 } else { alreadyPresent += 1 }
            } catch {
                // Fail loud but DON'T abort: collect the curated reason and carry on to the next person.
                failures.append(Failure(name: person.name, reason: reason(error)))
            }
        }
        return Summary(added: added, alreadyPresent: alreadyPresent, failures: failures)
    }
}
