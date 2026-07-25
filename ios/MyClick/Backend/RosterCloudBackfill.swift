import Foundation
import RecognitionKit
import os

/// The LOCAL roster the cloud back-fill reads.
///
/// Deliberately an OBJECT-shaped seam (`AnyObject`), NOT a `() -> [EnrolledPerson]` closure. That
/// distinction IS the bug fix: the back-fill's previous source was a closure whose default built a
/// FRESH `RosterStore.production()` on the bare `roster.json`, so it read a DIFFERENT store from the
/// one the app enrols into (`RosterAuthority.store` — which the DEBUG account switcher re-points at a
/// per-account file via `usePerAccountFile`). The back-fill saw an empty roster, hit its
/// `people.isEmpty` guard, and silently migrated nothing. Requiring a store OBJECT makes "the same
/// store the app enrols into" structural: you cannot hand this a store you accidentally constructed,
/// because you have to hand it one that already exists. Mirrors the same fix `ClicksListView` /
/// `ClickDetailView` already took for their own `RosterStore.production().all()` defaults.
///
/// `loadFailure` is part of the seam on purpose. `all()` alone cannot tell "no one is enrolled"
/// (legitimately empty) apart from "an enrolled roster exists on disk but we could not decrypt it"
/// (`RosterStore.loadFailure` set, the bytes preserved aside). Those two must NOT be treated the
/// same: the first is a no-op, the second is a fail-loud refusal — migrating nothing because we
/// cannot READ the roster is exactly the silent no-op this whole fix exists to kill.
protocol LocalRosterSource: AnyObject {
    /// The device's locally-enrolled people. `[]` when nobody is enrolled — or when `loadFailure`
    /// is set, which is why the two are always read together.
    func all() -> [EnrolledPerson]
    /// Non-nil when a roster file EXISTS on disk but could not be decrypted/decoded, so `all()`
    /// returns `[]` for a reason that is NOT "nobody is enrolled".
    var loadFailure: Error? { get }
}

/// `RosterStore` already exposes exactly this shape — a zero-cost conformance, no new code path.
extension RosterStore: LocalRosterSource {}

/// Pushes locally-enrolled people UP into the account's home (family) Click — the idempotent
/// reconciliation that migrates people enrolled BEFORE cloud storage of Clicks shipped, or while
/// signed out (no account to opt under at the time).
///
/// ## Why this type exists
///
/// This was three private lines on `AuthSessionModel` (`backfillLocalRosterIntoFamilyClick`), and it
/// was silently doing nothing on the founder's device. Three defects compounded:
///
///   1. it read a FRESH `RosterStore.production()`, not the SHARED store the app enrols into, so its
///      roster was the wrong file (and, under the DEBUG account switcher, an empty one);
///   2. it discarded the importer's `Summary` (`_ = await importer.run(...)`), so every per-person
///      failure was invisible — a silent fallback, against the project's fail-loud law;
///   3. it only ever ran inside the sign-in provision, so a roster that failed to migrate stayed
///      un-migrated until the next sign-in.
///
/// Extracting it makes all three testable and gives the reconciliation one honest owner: the store
/// object is injected (1), the outcome is logged loudly AND published (2), and `run` is safely
/// re-runnable on every "we are signed in and online" seam (3).
///
/// ## Guarantees
///
///   - **Never re-mints a content key.** Writes go through the SAME idempotent `EnrolmentWriting`
///     (`EnrolmentBackendWriter`) the per-person enrolment dual-write uses, which checks server truth
///     and routes an already-enrolled person through its CK-REUSE path (ADR-0020). Nothing here
///     hand-rolls a write, and nothing here can orphan existing ciphertext.
///   - **Family Click only.** The writer opts a person into the account's HOME Click and nothing
///     else. Peer / school Clicks are a two-sided `can_capture` grant and are never touched here.
///   - **Ciphertext only.** Sealing is entirely the writer's (`CryptoCore`'s) job; this type never
///     sees a key, a template, or a plaintext field.
///   - **Fail-loud, never fatal.** The importer aggregates per-person failures rather than throwing,
///     and this type logs them and publishes them — but never throws into the provisioning flow, so
///     a back-fill blip can still not block sign-in. A failed run simply does not settle, so the
///     next reconcile seam retries it.
@MainActor
final class RosterCloudBackfill {
    private static let log = Logger(subsystem: "backend.myclick", category: "roster-backfill")

    /// What kicked a run off. Log-only — it changes nothing about the work — but it is what tells a
    /// device log "this migrated on the sign-in provision" apart from "this self-healed on a later
    /// foreground", which is the whole point of no longer being sign-in-only.
    enum Trigger: String {
        /// The sign-in / cold-launch provision, once the home Click is ensured.
        case provision
        /// A later "signed in and online" seam — app foreground, or a reconnect that came back fresh.
        case reconcile
    }

    /// The outcome of the most recent run, published by `AuthSessionModel` so a surface can show it.
    /// Every non-`settled` case is a LOUD one: the whole defect this type replaces was an outcome
    /// nobody could see.
    enum State: Equatable {
        /// Never run for the current account.
        case idle
        /// A run is in flight.
        case running
        /// Everything the local roster holds is in the cloud. `added` is what THIS run pushed;
        /// `alreadyPresent` is what the idempotent writer no-op'd (already up there). Both zero is
        /// the honest "nobody is enrolled on this device" case.
        case settled(added: Int, alreadyPresent: Int)
        /// The run finished but some people did NOT land. Deliberately not settled — the next
        /// reconcile retries them.
        case incomplete(added: Int, alreadyPresent: Int, failures: [LocalRosterImporter.Failure])
        /// A roster file exists on disk but could not be decrypted, so we cannot know WHAT to
        /// migrate. Refused loudly rather than reporting a migration of zero people as success.
        case unreadableRoster(String)
        /// WIRING DEFECT: the model reached the back-fill step with no `RosterCloudBackfill` injected.
        /// Published by `AuthSessionModel` (there is no instance to hold it), and logged at `.fault`.
        /// Can only mean someone built the session model without wiring the shared roster store.
        case notWired

        /// A short, founder-voice line for the surface, or `nil` when there is nothing worth saying
        /// (idle, in-flight, or a clean run). Plain English, honest about the limit.
        var userFacingMessage: String? {
            switch self {
            case .idle, .running, .settled:
                return nil
            case .incomplete(_, _, let failures):
                let detail = failures.map { "\($0.name) (\($0.reason))" }.joined(separator: ", ")
                return "Couldn't add \(detail) to your family Click yet. Your camera still recognises them on this phone. We'll try again."
            case .unreadableRoster:
                return "We couldn't read the people saved on this phone, so nothing was added to your family Click."
            case .notWired:
                return "We couldn't check whether your people are in your family Click."
            }
        }
    }

    /// The last run that landed EVERYTHING, so a repeat call with nothing new to do is free.
    ///
    /// Fingerprinted on the person-id SET, not on captures: this type's job is strictly "people who
    /// never made it up". A person whose TEMPLATES changed (a recapture, a taught correction) is
    /// written by the enrolment dual-write's own server-first path, not by a reconcile — so a
    /// capture-level fingerprint would re-upload the whole roster on every foreground for no gain.
    /// Adding or removing a person DOES change the set, and re-runs.
    private struct Settled: Equatable {
        let accountID: UUID
        let personIDs: Set<UUID>
    }

    /// The SHARED local roster — the same object the app enrols into. See `LocalRosterSource`.
    private let roster: LocalRosterSource
    /// The idempotent enrolment writer: the SAME one the per-person enrolment dual-write uses, so the
    /// back-fill rides the proven seal-and-write path (never a parallel one) and inherits its
    /// content-key REUSE behaviour for already-enrolled people (ADR-0020).
    private let writer: EnrolmentWriting
    /// The embedder model version stamped on a back-filled person's templates (matches the live writer).
    private let modelVersion: String
    /// Maps a thrown write error to a short, user-facing reason — curated, never the raw error (which
    /// can name RPCs, internal fields, or SQL). The full technical error is logged privately.
    private let reason: (Error) -> String

    private(set) var state: State = .idle
    private var settled: Settled?
    /// Re-entrancy guard. `run` awaits the writer (an actor) per person, releasing the main actor
    /// between people — so a foreground reconcile could otherwise interleave with a sign-in provision
    /// and double-write the same roster. One run at a time; a second caller is a logged no-op.
    private var isRunning = false

    /// - Parameters:
    ///   - roster: the SHARED store the app enrols into (`RosterAuthority.store`). NO DEFAULT, and an
    ///     object rather than a closure, deliberately — a default here is precisely what broke this.
    init(roster: LocalRosterSource,
         writer: EnrolmentWriting = Backend.enrolmentWriter,
         modelVersion: String = Backend.embedderModelVersion,
         reason: @escaping (Error) -> String = {
             AuthDiagnostics.userFacingMessage(for: $0, context: .rosterBackfill)
         }) {
        self.roster = roster
        self.writer = writer
        self.modelVersion = modelVersion
        self.reason = reason
    }

    /// Clear the settle-stamp so the next `run` genuinely re-reads the roster. Called on sign-out /
    /// account change: a stamp from a PREVIOUS account must never let the next account's roster skip
    /// its own migration. (`run` also re-checks the account id, so this is belt-and-braces.)
    func reset() {
        settled = nil
        state = .idle
    }

    /// Opt every locally-enrolled person into the account's home (family) Click, idempotently.
    ///
    /// Safe to call on every "we are signed in and online" seam: a run that already settled for this
    /// account, with this exact set of people, short-circuits without touching the network.
    ///
    /// Never throws. Every failure is logged loudly and folded into the returned/published `state`;
    /// a partial run is deliberately NOT settled, so the next seam retries it.
    @discardableResult
    func run(accountID: UUID, trigger: Trigger) async -> State {
        // One run at a time — see `isRunning`.
        guard !isRunning else {
            Self.log.info("roster back-fill (\(trigger.rawValue, privacy: .public)): a run is already in flight; skipping")
            return state
        }

        // FAIL LOUD on an unreadable roster (no silent fallback). `all()` would return `[]` here and
        // the old guard would have read that as "nothing to migrate" — reporting success for a roster
        // we could not even read. The bytes are preserved aside by the store; say so and refuse.
        if let failure = roster.loadFailure {
            Self.log.fault("roster back-fill (\(trigger.rawValue, privacy: .public)): REFUSED — the local roster exists but could not be decrypted, so we cannot know who to migrate; nothing was written: \(failure.localizedDescription, privacy: .public)")
            state = .unreadableRoster(reason(failure))
            return state
        }

        let people = roster.all()
        let fingerprint = Settled(accountID: accountID, personIDs: Set(people.map(\.id)))
        guard settled != fingerprint else {
            Self.log.debug("roster back-fill (\(trigger.rawValue, privacy: .public)): already settled for this account and roster; nothing to do")
            return state
        }

        // An empty roster is a legitimate no-op — but only now that we KNOW it is empty because
        // nobody is enrolled (the `loadFailure` refusal above already ruled out "we couldn't read
        // it"). Settle it so a foreground on a fresh account is free.
        guard !people.isEmpty else {
            Self.log.info("roster back-fill (\(trigger.rawValue, privacy: .public)): no one is enrolled on this device; nothing to migrate")
            settled = fingerprint
            state = .settled(added: 0, alreadyPresent: 0)
            return state
        }

        isRunning = true
        state = .running
        defer { isRunning = false }

        Self.log.info("roster back-fill (\(trigger.rawValue, privacy: .public)): reconciling \(people.count, privacy: .public) locally-enrolled person(s) into the family Click")

        let importer = LocalRosterImporter(writer: writer, reason: reason)
        let summary = await importer.run(people: people, accountID: accountID, modelVersion: modelVersion)

        // SURFACE THE RESULT — the second half of the defect. The old call site was
        // `_ = await importer.run(...)`: the summary went straight in the bin, so a roster that
        // failed to migrate looked exactly like one that had nothing to do.
        if summary.allSucceeded {
            settled = fingerprint
            state = .settled(added: summary.added, alreadyPresent: summary.alreadyPresent)
            Self.log.info("roster back-fill (\(trigger.rawValue, privacy: .public)): complete — \(summary.added, privacy: .public) added, \(summary.alreadyPresent, privacy: .public) already present")
        } else {
            // Deliberately NOT settled: the next reconcile seam retries the people that didn't land.
            state = .incomplete(added: summary.added,
                                alreadyPresent: summary.alreadyPresent,
                                failures: summary.failures)
            // The names are the user's own family — private. The COUNTS and the curated reasons are
            // safe to log publicly and are what makes the failure diagnosable from a device log.
            let reasons = summary.failures.map(\.reason).joined(separator: "; ")
            Self.log.error("roster back-fill (\(trigger.rawValue, privacy: .public)): INCOMPLETE — \(summary.added, privacy: .public) added, \(summary.alreadyPresent, privacy: .public) already present, \(summary.failures.count, privacy: .public) FAILED and are NOT in the cloud: \(reasons, privacy: .public)")
        }
        return state
    }
}
