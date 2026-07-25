import Foundation
import CryptoKit
import RecognitionKit
import os

/// Local roster, encrypted at rest.
///
/// The persisted blob — every enrolled person's name plus their labelled face captures
/// (each carrying an embedding, the biometric) — is sealed with `AES.GCM` under a key held
/// in the Keychain (device-only, Secure-Enclave-wrapped where available). The plaintext only
/// ever exists in memory: `save()` encrypts, `load()` decrypts in-memory only. A one-time
/// migration re-encrypts a legacy plaintext `roster.json` in place so existing enrolments
/// survive — including the older unlabelled `templates` shape, which is upgraded to the
/// labelled-capture model at the same time.
///
/// See `docs/protocol/roster-encryption.md` for the cryptographic scheme. This type is
/// intentionally small and swappable so a richer Secure-Enclave-backed store can replace
/// it wholesale.
///
/// ## Thread safety (issue #143)
///
/// Every read and mutation of the in-memory `people` array, and every on-disk `save()`, is
/// serialised through one private serial `DispatchQueue`. The public API stays *synchronous* —
/// callers (SwiftUI views on the main thread, the recognition pipeline on the camera queue via
/// `ViewfinderModel.refreshRoster()`) keep calling `all()`/`add()`/`delete()` exactly as before;
/// the serialisation is invisible to them. This is deliberately a serial queue rather than an
/// `actor` so the synchronous call sites don't have to become `async` (an actor would force an
/// `await` across every consumer). It also guarantees two writers can never race on the same file:
/// a Delete immediately followed by an Add runs one `save()` fully before the next begins, so a
/// roster of biometric templates can never silently drop an entry to last-writer-wins.
///
/// Re-entrancy rule: the public methods are the ONLY callers that take the queue. The private
/// primitives (`save()`, `migratePlaintextIfNeeded()`) assume they already run on the queue — they
/// are invoked either from `init` (single-threaded by construction: no other thread can hold a
/// reference to a half-built instance) or from inside a public method's `queue.sync` block. They
/// must never call back into a public method, which would re-enter `queue.sync` and deadlock.
final class RosterStore {
    /// The on-disk roster file. A `var` only so the DEBUG multi-account switcher can re-point it at a
    /// per-account file (`usePerAccountFile`). Production never re-points it — the single account always
    /// uses the bare `roster.json` it was minted under, so the production path is byte-identical.
    private var fileURL: URL
    private let key: SymmetricKey
    private var people: [EnrolledPerson]

    /// The encrypted face-crop sidecar store this roster keeps in 1:1 lifecycle lock-step (ADR-0007 /
    /// PROTOCOL §4.8). The roster store is the shred chokepoint: EVERY mutation that drops a capture —
    /// a recapture's wholesale replacement (`upsert`/`replaceTemplates`), a correction's budget
    /// eviction (`appendCorrection`), a person delete — diffs the capture ids before/after and shreds
    /// the removed ids' sidecars, and `init` reconciles orphans against the live roster at launch.
    /// `nil` disables the sidecar integration entirely (unit tests that exercise pure roster logic);
    /// production always wires the real store via `production()`.
    let sidecars: CaptureSidecarStoring?

    /// The production roster store: the default on-disk roster plus the real encrypted sidecar store.
    /// Construction is a pure warm read — it does NOT run the §4.8 launch reconciliation (DP3), so
    /// building one mid-session cannot crypto-shred an in-flight enrolment sidecar. The app root builds
    /// the ONE shared store (via `RosterAuthority.production`) and calls `reconcileSidecarsAtLaunch()` on
    /// it exactly once; every surface then shares that same object.
    static func production() -> RosterStore {
        RosterStore(sidecars: CaptureSidecarStore.production())
    }

    /// Serialises every access to `people`, `loadFailure`, and `save()`. See the type doc above.
    private let queue = DispatchQueue(label: "app.myclick.rosterstore")

    /// True when an EXISTING roster file was present on disk but could not be decrypted/decoded into any
    /// known shape, so it was preserved aside (see `load`) and `people` is empty NOT because the user has
    /// no enrolments but because we could not read them. The UI can surface this loudly; crucially, while
    /// it is true the store must never let an enrolment overwrite the (preserved) original. nil/false means
    /// "legitimately empty" (no file yet) — the normal first-launch state.
    ///
    /// Read through `queue` (it is only mutated in `init`, but `save()` reads it on the queue, so the
    /// public accessor reads on the queue too to stay consistent with that ordering).
    private var _loadFailure: Error?
    var loadFailure: Error? { queue.sync { _loadFailure } }
    var hasUnreadableRoster: Bool { queue.sync { _loadFailure != nil } }

    /// Raised when an existing-but-unreadable roster file was found. The unreadable file is preserved aside
    /// (renamed to `roster.unreadable-<n>.bin`); we never silently empty-and-overwrite a present roster.
    struct UnreadableRosterError: Error {
        /// Where the original unreadable bytes were preserved.
        let preservedAt: URL
    }

    /// Raised when the roster encryption key could not be established from the Keychain (issue #525). The
    /// store recovers instead of terminating the app: it runs this session under an EPHEMERAL in-memory key
    /// (so recognition still functions on freshly-enrolled people) but records this failure so `save()`
    /// refuses to overwrite the on-disk roster — that file is sealed under the real, currently-unreachable
    /// key, and clobbering it under the ephemeral key would destroy the user's enrolments. The failure is
    /// logged at `.fault`; the roster reappears on the next launch that can reach the Keychain.
    struct KeyUnavailableError: Error {
        let underlying: Error
    }

    private static let log = Logger(subsystem: "camera.myclick", category: "roster-store")

    init(fileURL: URL? = nil, cryptoKey: RosterCryptoKey = RosterCryptoKey(),
         sidecars: CaptureSidecarStoring? = nil) {
        self.sidecars = sidecars
        self.fileURL = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("roster.json")
        // Establish the roster encryption key. RECOVER, do not terminate, if the Keychain is unavailable
        // (issue #525): a Keychain failure (locked before first unlock, an accessibility downgrade after an
        // iOS upgrade, an iCloud-Keychain sync conflict, quota exhaustion) is an environmental condition,
        // not a programming error — `fatalError` here crashed the whole app on launch with no recovery. We
        // instead run this session under an EPHEMERAL in-memory key and record `KeyUnavailableError`, which
        // makes `save()` refuse to overwrite the on-disk roster (sealed under the real, unreachable key —
        // clobbering it under the ephemeral key would destroy the user's enrolments). The roster is empty
        // this session (fail-closed: unrecognised faces are obscured, the correct privacy outcome) and
        // reappears on the next launch that can reach the Keychain. Logged at `.fault` so it is never silent.
        let keyFailure: Error?
        do {
            self.key = try cryptoKey.loadOrCreate()
            keyFailure = nil
        } catch {
            Self.log.fault("RosterStore: could not establish roster encryption key — running this session under an ephemeral key; the persisted roster is untouched: \(error.localizedDescription, privacy: .public)")
            self.key = SymmetricKey(size: .bits256)   // ephemeral, in-memory only; never written to disk
            keyFailure = KeyUnavailableError(underlying: error)
        }
        // When the key is unavailable we cannot decrypt any existing file, so skip the load entirely and go
        // straight to the guarded-empty state — attempting `load()`/migration under the ephemeral key would
        // needlessly preserve-aside a roster that is perfectly readable once the real key returns.
        if let keyFailure {
            self.people = []
            self._loadFailure = keyFailure
        } else {
            // load() distinguishes "no file -> legitimately empty" from "file exists but unreadable -> error".
            // `init` runs single-threaded by construction (no other thread can reach a half-built instance), so
            // the migration's nested `save()` here is safe to call WITHOUT taking `queue` — taking it would be
            // harmless now but would deadlock the moment migration ran on the queue, so we keep init off-queue.
            switch Self.load(from: self.fileURL, key: self.key) {
            case .loaded(let people):
                self.people = people
                self._loadFailure = nil
                migratePlaintextIfNeeded()
            case .empty:
                self.people = []
                self._loadFailure = nil
                // A missing file may still be a legacy plaintext one waiting to migrate (it isn't, if it's
                // truly missing — migrate guards on `people.isEmpty` then re-reads the same path and no-ops).
                migratePlaintextIfNeeded()
            case .unreadable(let preservedAt):
                // An EXISTING roster we could not decrypt/decode in any known shape. Do NOT start empty in a
                // way that lets the next save() clobber it: keep `people` empty (we genuinely can't read the
                // enrolments) but record the failure so callers fail loud and never overwrite. The original
                // bytes are already preserved aside at `preservedAt`.
                self.people = []
                self._loadFailure = UnreadableRosterError(preservedAt: preservedAt)
            }
        }

        // §4.8 LAUNCH RECONCILIATION is DELIBERATELY NOT run here (DP3). It is a destructive sweep —
        // it crypto-shreds every sidecar with no matching live capture id — and running it as a
        // CONSTRUCTION SIDE EFFECT meant any ad-hoc `RosterStore.production()` built mid-session (a
        // name-source closure, an out-of-band read) re-ran it against that fresh instance's PRIVATE
        // snapshot of `roster.json`, which does not yet list an enrolment capture being harvested right
        // then — so the sweep saw its just-written sidecar as an orphan and shredded an IN-FLIGHT
        // enrolment crop. Reconciliation is now EXPLICIT and LAUNCH-SCOPED: the app root calls
        // `reconcileSidecarsAtLaunch()` exactly once, on the ONE shared store it enrols into (see
        // `RosterAuthority.production`). Constructing a store is now a pure warm read that never shreds.
    }

    /// §4.8 LAUNCH RECONCILIATION (DP3): shred any sidecar with no matching live capture id (an orphan
    /// from an abandoned enrolment session or an interrupted shred). This USED to run as a side effect of
    /// `init`; it is now an explicit, LAUNCH-ONLY step so it can never fire against a fresh mid-session
    /// construction's private snapshot and crypto-shred an in-flight enrolment sidecar.
    ///
    /// Call this EXACTLY ONCE at app launch, on the single shared store the app enrols into — never from
    /// an ad-hoc construction, never per read. `RosterAuthority.production()` is the one caller.
    ///
    /// Deliberately SKIPPED when the roster file exists but is unreadable — `people` is empty only because
    /// we cannot read it, and reconciling against that emptiness would crypto-shred every sidecar of a
    /// roster that may yet be recovered. The sidecar store logs loudly on any repair (no silent fallback).
    ///
    /// Reads `people`/`_loadFailure` under `queue` (it runs post-construction, on a fully-built instance,
    /// so taking the queue is safe and correct — unlike the off-queue `init` path).
    func reconcileSidecarsAtLaunch() {
        queue.sync {
            guard _loadFailure == nil else { return }
            sidecars?.reconcile(liveCaptureIDs: Set(people.flatMap { $0.captures.map(\.id) }))
        }
    }

    #if MYCLICK_DEVELOPER
    /// Re-point this store at a PER-ACCOUNT roster file and reload `people` from it — the account
    /// switcher's local-roster isolation seam (mirrors `CryptoCore.repoint` for the per-account key
    /// material). The single fixed `roster.json` is device-wide, so without this every held account
    /// would see every other account's locally-enrolled people; this gives each held account its OWN
    /// file, exactly as each gets its own Keychain key tags.
    ///
    /// Gated on MYCLICK_DEVELOPER (not the switcher's own MYCLICK_ACCOUNT_SWITCHER flag) only because its
    /// caller chain `ViewfinderModel.repointLocalRoster` -> `localRosterGeneration` is read by RingNavShell
    /// under MYCLICK_DEVELOPER. In Release this method is present but INERT: its sole caller is the account
    /// switcher, which is compiled out of Release (ADR-0047), so nothing ever re-points the store there.
    ///
    /// `fileName` lives in the SAME Application Support directory as the bare `roster.json`. The
    /// legacy / first account passes the bare `"roster.json"` (so it is byte-identical to production —
    /// it is never re-pathed in practice, this just makes a switch BACK to it correct); an added
    /// account passes `"roster-<accountID>.json"`, derived the same way its key tags are.
    ///
    /// Reloads `people` from the new file via the same `Self.load` the initialiser uses: a missing
    /// file is a legitimately-empty roster (a fresh account starts with no local people), and a
    /// present-but-unreadable file sets `loadFailure` exactly as `init` would, so a switch can never
    /// clobber a roster it cannot read. The device-wide encryption `key` is reused unchanged
    /// (acceptable for this on-device dev rig — the partition is the FILE, not the key).
    ///
    /// Deliberately does NOT run the §4.8 sidecar reconciliation: the sidecar store is shared
    /// device-wide and keyed by capture id, and reconciling it against this single account's partial
    /// roster would crypto-shred every OTHER held account's sidecars (their capture ids look like
    /// orphans from here). Sidecars stay shared and safe — each account only ever requests its own
    /// capture ids, which are the only ones in its own roster.
    func usePerAccountFile(named fileName: String) {
        queue.sync {
            let dir = fileURL.deletingLastPathComponent()
            fileURL = dir.appendingPathComponent(fileName)
            switch Self.load(from: fileURL, key: key) {
            case .loaded(let loaded):
                people = loaded
                _loadFailure = nil
            case .empty:
                people = []
                _loadFailure = nil
            case .unreadable(let preservedAt):
                people = []
                _loadFailure = UnreadableRosterError(preservedAt: preservedAt)
            }
        }
    }
    #endif

    /// Crypto-shred the sidecars of every capture id present in `before` but absent from `after` — the
    /// single diff every capture-dropping mutation funnels through (ADR-0007's 1:1 lifecycle). Called
    /// AFTER a successful `save()`, never before: shredding first and then failing the save would
    /// destroy sidecars whose captures are still on disk (irreversible); the reverse order merely
    /// leaves orphans for the launch reconciliation to catch. PRECONDITION: caller holds `queue`.
    ///
    /// FAILS LOUD (issue #267): the underlying `shred` throws if a face crop was not actually destroyed
    /// (journal save failed, blob delete threw, or a blob remained on disk after deletion). This method
    /// propagates that throw so the enclosing mutation surfaces as a FAILED operation rather than
    /// reporting success on a silent shred failure (fail closed). The roster record was already saved
    /// without the dropped captures, so a thrown shred leaves a recoverable orphan that the launch
    /// reconciliation crypto-shreds — never a face crop reported as gone while its bytes remain.
    private func shredRemovedSidecars(before: [QualityCapture], after: [QualityCapture]) throws {
        guard let sidecars else { return }
        let removed = Set(before.map(\.id)).subtracting(after.map(\.id))
        if !removed.isEmpty { try sidecars.shred(captureIDs: removed) }
    }

    func all() -> [EnrolledPerson] { queue.sync { people } }

    func add(_ person: EnrolledPerson) throws {
        try queue.sync {
            people.append(person)
            try save()
        }
    }

    /// Idempotent persistence for the continuous-harvest enrolment flow. If a person with the same `id`
    /// already exists, replace their `captures` AND `name` in place; otherwise append. Then `save()`.
    /// Committing the same person repeatedly (the auto-save triggers all funnel here) therefore yields a
    /// single roster record — no duplicates — because the enrolment session holds one stable id.
    ///
    /// Respects the same fail-loud guard as every other writer: `save()` refuses to clobber a
    /// present-but-unreadable roster (`loadFailure` set), so this throws rather than silently overwrite.
    func upsert(_ person: EnrolledPerson) throws {
        try queue.sync {
            // Check the unreadable-file guard BEFORE mutating in-memory state (issue #448): `save()` refuses
            // to clobber a present-but-unreadable roster, but if we mutate `people` first and only then
            // discover we cannot save, the in-memory roster diverges from disk — a subsequent read returns
            // the never-persisted change. Fail before touching state so reads always reflect what is on disk.
            if let _loadFailure { throw _loadFailure }
            if let i = people.firstIndex(where: { $0.id == person.id }) {
                let previous = people[i]
                let before = previous.captures
                people[i].captures = person.captures
                people[i].name = person.name
                do {
                    try save()
                } catch {
                    people[i] = previous     // roll back so in-memory matches the last persisted state
                    throw error
                }
                // Sidecar lifecycle (ADR-0007): captures replaced out of the record — e.g. a scoped
                // recapture's replaced sweep captures — lose their sidecars the moment they are gone.
                try shredRemovedSidecars(before: before, after: person.captures)
            } else {
                people.append(person)
                do {
                    try save()
                } catch {
                    people.removeLast()      // roll back the append so a failed save leaves state unchanged
                    throw error
                }
            }
        }
    }

    // NOTE: `reconcilePersonID(from:to:)` was removed when the phone took ownership of the person
    // id (migration 0013). The backend no longer mints a fresh canonical id, so the local roster
    // record and the backend records already share one id (the client-generated `EnrolledPerson.id`)
    // — there is nothing to reconcile after the enrolment write.

    func rename(_ id: UUID, to name: String) throws {
        try queue.sync {
            // Fail loud on an unknown id (issue #552): every other mutator (`delete`, `removeCapture`,
            // `appendCorrection`, …) throws `UnknownPersonError` for "person not found"; `rename` alone
            // used to silently no-op, giving a caller (e.g. an inline UI rename) a false success while the
            // roster was unchanged and the old name reappeared on next load. Consistent, typed refusal.
            guard let i = people.firstIndex(where: { $0.id == id }) else {
                throw UnknownPersonError(id: id)
            }
            people[i].name = name
            try save()
        }
    }

    /// Raised when a variant rename would collide with a DIFFERENT set the person already carries (the
    /// base set, or another named variant). A loud, typed refusal — never a silent merge of two distinct
    /// looks into one, which would conflate templates the user meant to keep apart.
    struct VariantNameClashError: Error {
        let personID: UUID
        let name: String
    }

    /// Rename one of a person's eyewear-variant SETS in place — the inline-rename behind the person card's
    /// look chip (item 53: a look minted with a sensible default is renamed inline, no blank form, no Save
    /// button). Every capture tagged `from` is re-tagged `to`; the captures' embeddings, scores, sidecars,
    /// and ids are untouched (only the variant label moves), so recognition and the 1:1 sidecar lifecycle
    /// are unaffected — nothing is dropped, so no sidecar is shredded. Fail-loud:
    ///
    ///   - The base set (`from == nil`) is NOT renamable: it is the mandatory no-glasses set and carries no
    ///     name. A nil `from` is a no-op (there is no named base label to move).
    ///   - An unknown person id is a no-op (no exception-driven control flow for the not-found case).
    ///   - A `to` that already names a DIFFERENT set the person carries throws `VariantNameClashError` and
    ///     touches nothing — two distinct looks must never silently fold into one. Renaming a set to its own
    ///     current name is a no-op (idempotent), never a clash.
    func renameVariant(personID: UUID, from: String, to rawName: String) throws {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != from else { return }
        try queue.sync {
            guard let i = people.firstIndex(where: { $0.id == personID }) else { return }
            let existingLabels = Set(people[i].captures.compactMap(\.variant))
            guard !existingLabels.contains(trimmed) else {
                throw VariantNameClashError(personID: personID, name: trimmed)
            }
            people[i].captures = people[i].captures.map { capture in
                guard capture.variant == from else { return capture }
                return QualityCapture(id: capture.id, pose: capture.pose, embedding: capture.embedding,
                                      score: capture.score, yaw: capture.yaw, pitch: capture.pitch,
                                      variant: trimmed, occludesEyes: capture.occludesEyes,
                                      isCorrection: capture.isCorrection, capturedAt: capture.capturedAt)
            }
            try save()
        }
    }

    /// The minimum composite `score` (0...1) a corrected crop must clear to be folded into the roster
    /// (PROTOCOL §4.7 step 2: "must pass the same quality gate as enrolment ... a poor crop is refused, so a
    /// bad capture cannot poison the set"). Mirrors the enrolment harvest's accept threshold
    /// (`EnrolmentModel.defaultCaptureThreshold`, 0.5) — declared here, not imported, so the at-rest store
    /// does not depend on the enrolment UI layer; both are the same 0...1 composite-quality scale. A crop
    /// scored below this (or carrying the `-1` unknown-score sentinel) is refused.
    /// A correction must be a DELIBERATELY-chosen, in-focus face, so an unscored crop is refused outright —
    /// unlike a legacy migrated capture, we have a live measurement here and require it to clear the gate.
    // TODO(tune-on-bench): correction quality gate — keep in lockstep with the enrolment accept threshold.
    static let correctionQualityGate: Double = 0.5

    /// Raised when a correction targets a person id that is not in the local roster. The §4.7 invariant is
    /// that correction can ONLY ever re-label among existing roster people the user owns — it can NEVER mint
    /// a new person or learn an unknown face. We surface this as a loud error (no silent fallback) so a
    /// caller can never accidentally create a persistent biometric for a non-consenting subject.
    struct UnknownPersonError: Error { let id: UUID }

    /// Raised when a corrected crop fails the quality gate (PROTOCOL §4.7 step 2). A loud refusal, not a
    /// silent skip — the caller knows the correction did not land and the set was not touched.
    struct CorrectionQualityError: Error {
        /// The crop's composite score (0...1, or -1 unknown) and the gate it failed to clear.
        let score: Double
        let gate: Double
    }

    /// Fold a DELIBERATE CORRECTION into an EXISTING roster person's capture set (PROTOCOL §4.7,
    /// deliberate-correction enrolment). The biometric write path — the most privacy-sensitive path in the
    /// app — so the guarantees are explicit and fail loud:
    ///
    ///   - **Existing person only — never mints.** `personID` MUST already be in the local roster, or this
    ///     throws `UnknownPersonError` and touches nothing. Correction can only ever re-label among people
    ///     already in the roster; it can never create a new person or learn an unknown face (§4.7 step 1).
    ///     In this local-only model every roster member is the user's own enrolment (themselves or a
    ///     dependent they enrolled), so "is in the local roster" IS the ownership-and-no-new-person guarantee.
    ///   - **Quality gate.** The capture's `score` must clear `correctionQualityGate` (the enrolment accept
    ///     threshold); a poorer crop throws `CorrectionQualityError` and is refused, so a bad capture cannot
    ///     poison the set (§4.7 step 2). A loud refusal, never a silent skip.
    ///   - **Provenance stamped.** The appended capture is re-stamped `isCorrection = true` regardless of the
    ///     passed value, so the Matcher holds it to the stricter corrected-contribution bar (§4.7 step 3).
    ///   - **Budget applied.** After appending, the set is bounded by the §4.7 TWO-SEAT budget
    ///     (`EnrolledPerson.budgeted`): each `(pose, variant)` cell holds at most two captures, one per
    ///     provenance class — the best sweep capture and the best deliberate correction. A correction never
    ///     evicts a sweep capture and a sweep capture never evicts a correction; within the correction
    ///     class the best composite score wins the seat, so re-teaching the same look replaces the previous
    ///     correction rather than piling on (legacy-sentinel captures exempt — they keep their own identity
    ///     until a real sweep replaces them). The SEAT-PROTECTED cap never evicts any seat-holder of an
    ///     occupied cell; it binds only on surplus. The corrected set stays inside the same false-accept
    ///     ceiling as a sweep-only set (§4.7).
    ///
    /// Takes an already-extracted `embedding` plus the capture's pose/angles/score and builds the
    /// `QualityCapture` here: this CORE never holds an image. Embedding extraction and crop zeroing are the
    /// UI layer's job (slice d2) — by the time the core is called the crop is already gone.
    ///
    /// `variant` and `occludesEyes` are REQUIRED (no defaults, deliberately): the teach seam must carry them
    /// end-to-end so they can never silently fall off the wiring again (review finding 5). At teach time the
    /// caller passes `variant: nil` (eyewear variants are user-declared at enrolment, never inferred from a
    /// correction) and the CONSERVATIVELY inferred `occludesEyes` (true when eye-landmark alignment was not
    /// possible on the corrected crop — which only ever tightens the capture's matching bar, spec §14).
    ///
    /// Returns the new capture's id IF it survived the §4.4 budget — the key the caller persists the
    /// correction's face-crop sidecar under (ADR-0007: sidecar on successful teach only) — or `nil`
    /// when the budget evicted the correction immediately (its cell's CORRECTION seat already holds a
    /// stronger correction; the sweep seat can never displace it), in which case there is nothing on
    /// disk to sidecar. Captures the budget evicts on the way in (a weaker same-cell correction losing
    /// its seat) have their sidecars shredded here, 1:1.
    ///
    /// - Note: TODO — when multi-account / Click sync lands, add the explicit own-or-dependent ownership
    ///   check from §3 (the key hierarchy). For now, local roster membership alone satisfies §4.7 because
    ///   every local roster member is the user's own enrolment.
    @discardableResult
    func appendCorrection(toPersonID personID: UUID,
                          embedding: Embedding,
                          pose: String,
                          score: Double,
                          yaw: Double,
                          pitch: Double,
                          variant: String?,
                          occludesEyes: Bool,
                          maxCaptures: Int = EnrolledPerson.defaultMaxCapturesPerPerson) throws -> UUID? {
        // Quality gate first (cheap, no lock needed): refuse a poor crop loudly before touching the roster.
        guard score >= Self.correctionQualityGate else {
            throw CorrectionQualityError(score: score, gate: Self.correctionQualityGate)
        }
        let correction = QualityCapture(pose: pose, embedding: embedding, score: score,
                                        yaw: yaw, pitch: pitch, variant: variant,
                                        occludesEyes: occludesEyes, isCorrection: true)
        return try queue.sync {
            // Existing-person-only: never mint. If the id is unknown, throw and touch nothing.
            guard let i = people.firstIndex(where: { $0.id == personID }) else {
                throw UnknownPersonError(id: personID)
            }
            let before = people[i].captures
            let appended = before + [correction]
            let budgeted = EnrolledPerson.budgeted(appended, maxCaptures: maxCaptures)
            people[i].captures = budgeted
            try save()
            // Sidecar lifecycle (ADR-0007): whatever the budget evicted — an older same-cell capture,
            // or surplus past the cap — loses its sidecar now. Diffed against the PRE-append set so the
            // brand-new correction (which has no sidecar yet) never shows up as "removed".
            try shredRemovedSidecars(before: before, after: budgeted)
            let survived = budgeted.contains { $0.id == correction.id }
            return survived ? correction.id : nil
        }
    }

    /// Raised when a capture removal targets a capture id the person does not carry. Removal is a
    /// deliberate steward act on a SPECIFIC capture (the person card's "Remove" under a taught look), so
    /// a stale or wrong id is a loud, typed error — never a silent no-op that leaves the user believing
    /// a biometric was deleted when nothing changed.
    struct UnknownCaptureError: Error {
        let personID: UUID
        let captureID: UUID
    }

    /// Remove ONE capture from an EXISTING person — the steward-control path behind the person card's
    /// "Remove" on a taught look (device-feedback item 8): the capture's embedding leaves the roster and
    /// its encrypted face-crop sidecar is crypto-shredded with it (ADR-0007's 1:1 lifecycle, via the same
    /// shred-diff every capture-dropping mutation funnels through). Fail-loud, both ways:
    ///
    ///   - **Existing person only.** An unknown `personID` throws `UnknownPersonError` and touches nothing.
    ///   - **Capture must exist.** A `captureID` the person does not carry throws `UnknownCaptureError`
    ///     and touches nothing — a removal that did not happen is never reported as success.
    ///
    /// Persists via `save()` before shredding (shred-after-save, never before: a failed save must not
    /// have already destroyed a sidecar whose capture is still on disk).
    func removeCapture(personID: UUID, captureID: UUID) throws {
        try queue.sync {
            guard let i = people.firstIndex(where: { $0.id == personID }) else {
                throw UnknownPersonError(id: personID)
            }
            let before = people[i].captures
            guard before.contains(where: { $0.id == captureID }) else {
                throw UnknownCaptureError(personID: personID, captureID: captureID)
            }
            let after = before.filter { $0.id != captureID }
            people[i].captures = after
            try save()
            // Sidecar lifecycle (ADR-0007): the removed capture's crop is crypto-shredded with it.
            try shredRemovedSidecars(before: before, after: after)
        }
    }

    /// Raised when a look-removal targets the mandatory no-glasses BASE set (`variant == nil`). The bare
    /// set is the recognition foundation and is non-removable from the person card: you redo it by
    /// recapturing it, and you drop the whole person via "Remove from roster". A loud, typed refusal so
    /// the card can never crypto-shred the foundation set out from under a person and leave them with zero
    /// looks. (The card never offers "Remove this look" for the bare set, so this is a belt-and-braces
    /// store guard, not the normal path.)
    struct BaseSetNotRemovableError: Error { let personID: UUID }

    /// Raised when a look-removal names a variant the person does not carry. A loud, typed refusal — a
    /// removal that did not happen is never reported as success.
    struct UnknownVariantError: Error {
        let personID: UUID
        let variant: String
    }

    /// Raised when removing a variant WOULD leave the person with zero captures. This cannot happen through
    /// the card (the bare set is non-removable and always present, so a variant removal always leaves the
    /// bare set behind), but a malformed person carrying ONLY one variant and no bare set could trip it.
    /// We refuse loudly and persist NOTHING rather than ever writing a zero-capture person to disk.
    struct WouldLeaveZeroLooksError: Error { let personID: UUID }

    /// Remove ONE whole NAMED-VARIANT look from an EXISTING person — the steward-control path behind the
    /// person card's "Remove this look" (item B). EVERY capture tagged with that variant (its sweep
    /// captures AND any taught corrections in that set) leaves the roster, and each one's encrypted
    /// face-crop sidecar is crypto-shredded with it — via the SAME shred-diff (`shredRemovedSidecars`)
    /// every capture-dropping mutation funnels through (ADR-0007's 1:1 lifecycle, the existing replace/
    /// remove shred path; no new deletion path). The bare base set, every OTHER variant, and every taught
    /// correction outside the removed set ride through untouched. Fail-loud, four ways:
    ///
    ///   - **Existing person only.** An unknown `personID` throws `UnknownPersonError` and touches nothing.
    ///   - **Base set protected.** `variant == nil` throws `BaseSetNotRemovableError` and touches nothing —
    ///     the no-glasses foundation set is never removable here (to redo it, recapture; to drop everything,
    ///     delete the person). The card never offers it for the bare set; this is the belt-and-braces guard.
    ///   - **Variant must exist.** A `variant` the person does not carry throws `UnknownVariantError` and
    ///     touches nothing — a removal that did not happen is never reported as success.
    ///   - **Never leaves zero looks.** Because the bare set is non-removable and always present, removing a
    ///     variant can never empty the person; this asserts that invariant (fail loud) rather than ever
    ///     persisting a zero-capture person.
    ///
    /// Persists via `save()` BEFORE shredding (shred-after-save, never before: a failed save must not have
    /// already destroyed sidecars whose captures are still on disk).
    func removeVariant(personID: UUID, variant: String?) throws {
        // Base-set protection first (cheap, no lock): the foundation set is never removable here.
        guard let variant else {
            throw BaseSetNotRemovableError(personID: personID)
        }
        try queue.sync {
            guard let i = people.firstIndex(where: { $0.id == personID }) else {
                throw UnknownPersonError(id: personID)
            }
            let before = people[i].captures
            guard before.contains(where: { $0.variant == variant }) else {
                throw UnknownVariantError(personID: personID, variant: variant)
            }
            let after = before.filter { $0.variant != variant }
            // The bare set is always present and non-removable, so dropping a variant can never empty the
            // person. Assert it rather than ever persisting a zero-capture record (fail loud, never silent).
            guard !after.isEmpty else {
                throw WouldLeaveZeroLooksError(personID: personID)
            }
            people[i].captures = after
            try save()
            // Sidecar lifecycle (ADR-0007): every removed capture's crop is crypto-shredded with it, via the
            // same diff every capture-dropping mutation uses — the existing replace/remove shred path.
            try shredRemovedSidecars(before: before, after: after)
        }
    }

    /// Replace an existing person's labelled captures in place, keeping their `id` and `name`.
    /// This is the persistence half of "recapture": re-running guided enrolment for someone who
    /// already exists overwrites their captures (there is no stored image to re-process). A no-op
    /// if the id is unknown, so callers don't need exception-driven control flow.
    func replaceTemplates(_ id: UUID, with captures: [QualityCapture]) throws {
        try queue.sync {
            guard let i = people.firstIndex(where: { $0.id == id }) else { return }
            let before = people[i].captures
            people[i].captures = captures
            try save()
            // Sidecar lifecycle (ADR-0007): the replaced captures' sidecars are shredded with them.
            try shredRemovedSidecars(before: before, after: captures)
        }
    }

    func delete(_ id: UUID) throws {
        try queue.sync {
            let before = people.first { $0.id == id }?.captures ?? []
            people.removeAll { $0.id == id }
            try save()
            // Sidecar lifecycle (ADR-0007): a person delete shreds EVERY sidecar the person carried.
            try shredRemovedSidecars(before: before, after: [])
        }
    }

    /// Encrypt the in-memory roster and write it to disk. PRECONDITION: the caller already holds `queue`
    /// (every public mutator wraps its body in `queue.sync`; `init` calls this single-threaded). It must
    /// never take `queue` itself, or a mutator's `queue.sync { ... save() }` would deadlock re-entrantly.
    private func save() throws {
        // Never let an enrolment clobber a present-but-unreadable roster. If load() found an existing file
        // it could not decrypt/decode, `_loadFailure` is set and the original bytes are preserved aside;
        // overwriting the file here would destroy them. Fail loud instead (no silent data loss).
        if let _loadFailure {
            throw _loadFailure
        }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plaintext = try JSONEncoder().encode(people)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else { throw CocoaError(.fileWriteUnknown) }
        // Write with `NSFileProtectionComplete` + backup exclusion via the shared at-rest primitive
        // (issues #442, #449): the roster is the most privacy-sensitive data the app holds and must carry
        // the SAME posture as every sibling encrypted store — previously it wrote `.atomic` only, missing
        // the protection class entirely (#442). `.atomic` (inside the helper) writes to a temp file and
        // renames over `fileURL`, so a crash mid-write can never leave a half-written (corrupt) roster on
        // disk — readers see either the old file or the complete new one. Serialisation through `queue`
        // additionally guarantees two saves never race on this path.
        try FileProtection.writeProtected(combined, to: fileURL)
    }

    /// The outcome of reading the on-disk roster, which the initialiser must tell apart so an enrolment
    /// can never silently empty-and-overwrite a roster that merely can't be read.
    private enum LoadResult {
        /// The current sealed labelled-capture shape decoded cleanly.
        case loaded([EnrolledPerson])
        /// No file on disk yet — legitimately empty (normal first launch). A subsequent save() is safe.
        case empty
        /// A file EXISTS but did not decode as the sealed shape OR any known legacy plaintext shape. The
        /// original bytes have been preserved aside at the associated URL; a save() must refuse to clobber.
        case unreadable(preservedAt: URL)
    }

    /// Reads the roster, distinguishing "no file" from "file present but unreadable". The sealed
    /// labelled-capture shape is decoded here. A present file that is NOT the sealed shape is left for
    /// `migratePlaintextIfNeeded` to recover (the two legacy plaintext shapes); only when it is neither a
    /// sealed roster NOR a recognised legacy shape is it treated as unreadable and preserved aside.
    private static func load(from url: URL, key: SymmetricKey) -> LoadResult {
        // No file -> legitimately empty (first launch). Use the path's existence, not a read failure, so a
        // genuinely missing file is never confused with a present-but-unreadable one.
        guard FileManager.default.fileExists(atPath: url.path) else { return .empty }
        guard let data = try? Data(contentsOf: url) else {
            // The path exists but the bytes can't be read at all. Treat as unreadable, preserve aside.
            return .unreadable(preservedAt: preserveUnreadable(at: url, data: nil))
        }

        // 1. Current sealed labelled-capture shape.
        if let box = try? AES.GCM.SealedBox(combined: data),
           let plaintext = try? AES.GCM.open(box, using: key),
           let decoded = try? JSONDecoder().decode([EnrolledPerson].self, from: plaintext) {
            return .loaded(decoded)
        }

        // 2. A present file that is NOT the sealed shape but IS a recognised legacy PLAINTEXT shape — leave
        //    it for migratePlaintextIfNeeded to recover + re-seal. We report .empty (people start empty,
        //    no loadFailure) so the migration path can re-read and upgrade it; the file is untouched here.
        let decoder = JSONDecoder()
        if let current = try? decoder.decode([EnrolledPerson].self, from: data), !current.isEmpty {
            return .empty
        }
        if let legacy = try? decoder.decode([LegacyPerson].self, from: data), !legacy.isEmpty {
            return .empty
        }

        // 3. A present file that is neither the sealed shape nor any known legacy shape (e.g. wrong key,
        //    truncated, or corrupted ciphertext). Do NOT return empty-and-overwritable: preserve the
        //    original bytes aside and flag it unreadable so a save() can never destroy a present roster.
        return .unreadable(preservedAt: preserveUnreadable(at: url, data: data))
    }

    /// Move an unreadable-but-present roster file aside to `roster.unreadable-<n>.bin` (the next free
    /// index) so an enrolment cannot overwrite it, and return where it landed. Best-effort copy: if even
    /// the copy fails we still report the would-be path, and `save()` still refuses to clobber the original
    /// in place because `loadFailure` is set regardless.
    private static func preserveUnreadable(at url: URL, data: Data?) -> URL {
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent   // "roster"
        var index = 1
        var dest = dir.appendingPathComponent("\(base).unreadable-\(index).bin")
        while FileManager.default.fileExists(atPath: dest.path) {
            index += 1
            dest = dir.appendingPathComponent("\(base).unreadable-\(index).bin")
        }
        if let data {
            try? data.write(to: dest, options: .atomic)
        } else {
            try? FileManager.default.copyItem(at: url, to: dest)
        }
        return dest
    }

    /// One-time upgrade for any on-disk roster that is still *plaintext* (the file pre-dates
    /// at-rest encryption). Tries two plaintext shapes, in priority order, and on a hit re-saves
    /// through the encrypting path so the file lands sealed. Idempotent — once the file is sealed
    /// the static `load` above succeeds, `people` is non-empty, and this reads nothing.
    ///
    /// 1. **Current model, plaintext.** A `roster.json` written before encryption but already in
    ///    the labelled-`captures` shape: decode and re-seal.
    /// 2. **Legacy templates bag, plaintext (double-legacy).** An even older `roster.json` that is
    ///    both plaintext *and* the pre-instrumentation unlabelled `templates: [Embedding]` shape,
    ///    which no longer decodes as `EnrolledPerson`. Wrap each embedding as a "legacy"
    ///    `QualityCapture` with the -1 unknown-score sentinel and zeroed angles — the labels/scores
    ///    genuinely aren't known, and recognition only needs the embeddings — then re-seal.
    ///
    /// PRECONDITION: only ever called from `init`, which is single-threaded by construction, so the
    /// nested `save()` runs without taking `queue`. Do NOT call this from a queue-serialised method.
    private func migratePlaintextIfNeeded() {
        guard people.isEmpty else { return } // sealed load already succeeded
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()

        // 1. Plaintext current model.
        if let current = try? decoder.decode([EnrolledPerson].self, from: data), !current.isEmpty {
            people = current
            resealMigratedPlaintext() // overwrite plaintext with the sealed form (loud on failure, #551)
            return
        }

        // 2. Plaintext legacy templates bag (double-legacy).
        if let legacy = try? decoder.decode([LegacyPerson].self, from: data), !legacy.isEmpty {
            people = legacy.map { p in
                let captures = p.templates.map {
                    // The sentinel pose marks these as unlabelled migrations: exempt from per-cell collapse
                    // in `EnrolledPerson.budgeted` (each keeps its own identity until a real sweep replaces
                    // them), so a first correction can never collapse N migrated templates to 1.
                    // capturedAt is genuinely unknown for a migrated legacy template — stamp the
                    // documented sentinel, never a fabricated "now" (the migration moment is not the
                    // capture moment).
                    QualityCapture(pose: EnrolledPerson.legacyPoseSentinel,
                                   embedding: $0, score: -1, yaw: 0, pitch: 0,
                                   capturedAt: QualityCapture.unknownCapturedAt)
                }
                return EnrolledPerson(id: p.id, name: p.name, captures: captures)
            }
            resealMigratedPlaintext() // overwrite plaintext with the sealed form (loud on failure, #551)
        }
    }

    /// Re-seal a just-migrated plaintext roster to the encrypted form, failing LOUD if the write is refused
    /// (issue #551). The migration's whole purpose is to protect cleartext biometric embeddings behind
    /// Keychain-backed encryption; a `try?`-swallowed `save()` failure (Keychain locked mid-migration, disk
    /// full, permissions) previously left `roster.json` in CLEARTEXT while the migration reported success and
    /// the app carried on none the wiser. We cannot throw from the `init`-only migration path, but the
    /// failure MUST be visible: log at `.fault` so it surfaces in crash reports / device diagnostics. The
    /// plaintext file is deliberately NOT deleted here — leaving it in place means the next launch that CAN
    /// write retries the migration (`people.isEmpty` gate re-reads the same plaintext), rather than losing the
    /// enrolments; `save()` itself writes atomically, so a successful re-seal replaces the plaintext in place.
    private func resealMigratedPlaintext() {
        do {
            try save()
        } catch {
            Self.log.fault("RosterStore: plaintext-roster migration could not write the encrypted form — biometric embeddings remain in cleartext on disk; will retry next launch: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The pre-instrumentation on-disk shape: `EnrolledPerson` carried an unlabelled
    /// `templates: [Embedding]` bag. Decode-only, used solely by the tolerant migration above.
    private struct LegacyPerson: Codable {
        let id: UUID
        let name: String
        let templates: [Embedding]
    }
}
