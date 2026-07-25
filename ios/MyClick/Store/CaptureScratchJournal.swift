import Foundation
import os

/// The durable record of UNOBSCURED scratch movies on disk — the safety net that makes a crash between
/// recording a clip and sealing it recoverable instead of a silent leak.
///
/// ## The hole this closes
///
/// A Mode A video or Live Photo is recorded by an `AVAssetWriter` into `temporaryDirectory/video-capture/`.
/// That file is the raw, UNOBSCURED movie of whoever was in frame — the single most sensitive artifact the
/// capture path ever writes. `ViewfinderModel.processVideoCapture` deletes it in a `defer` once its bytes are
/// sealed into the pocket, which is correct on the normal path and ONLY on the normal path. A crash, a jetsam
/// kill, or a dead battery between the write and the seal left that movie sitting in the temp directory with
/// nothing recording that it existed and nothing that would ever look for it again.
///
/// ADR-0005 and PROTOCOL §8.4 already specified the answer — a journal committed BEFORE the OS is allowed to
/// create bytes, reconciled to empty on every launch — and it was simply never implemented for the baseline
/// video handoff. This is that journal.
///
/// ## The state machine (PROTOCOL §8.4, baseline-video subset)
///
///   - `registered` — committed BEFORE the recorder is started. A journal entry that appears after the file
///     is the same bug in a smaller window, so registration is a precondition of recording, not a follow-up:
///     `ViewfinderModel.recordVideo` refuses to record if this write fails.
///   - `unlinkPending` — the clear file may still exist; the app owes it a platform unlink plus a verified
///     absence check. Entered on the normal path once the movie's bytes are sealed, and at launch for any
///     entry that survived a crash.
///   - `reconciled` — the path is verified ABSENT and the record is removed. Terminal, and represented by the
///     entry's absence rather than by a stored value: a record that still exists is work still owed.
///
/// **The intermediate states of the full §8.4 machine are deliberately not implemented here.** There is no
/// `handoff_created` / `handoff_recorded` / `encrypted_committed`, because those exist to decide whether an
/// interrupted handoff may still be IMPORTED. This journal never imports after an interruption: every
/// surviving entry means "destroy the clear file". That is the fail-closed direction §8.4 itself requires
/// (only `handoff_recorded`, whose durable close fact was committed after successful recorder finalisation,
/// may be imported), reached by never recording the fact that would permit it. A clip interrupted mid-record
/// is lost, which is the right trade: the alternative is importing a movie whose finalisation nobody
/// witnessed.
///
/// ## Deletion language is state-specific — this is UNLINK, never crypto-shred
///
/// The scratch movie is a CLEAR file with no app-held key, so it can only be platform-unlinked and verified
/// path-absent. PROTOCOL §8.4 and §8.5 are explicit that this must never be described as a crypto-shred, and
/// this file never does. (The pocket item the movie becomes IS crypto-shreddable — it is app ciphertext under
/// a per-item key. That is a different artifact at a different stage.)
///
/// ## Durability posture, and one deliberate difference from the file it guards
///
/// Modelled on `DeletionTombstone`: plain JSON in Application Support, versioned envelope, atomic write,
/// excluded from backup. The contents are file paths inside our own container — no biometrics, no names, no
/// pixels; a leaked journal reveals only "this device recorded a clip at some point".
///
/// It is written `completeUntilFirstUserAuthentication` while the movie it guards is `complete`. That is
/// deliberate and the direction matters: **a safety net must be at least as available as the thing it
/// catches.** Under `complete` the journal would be unreadable in exactly the states where a stranded file is
/// most likely (a locked device, a background relaunch), so reconciliation could not run and — worse — a
/// naive read would see nothing and conclude there was nothing to clean. Under
/// `completeUntilFirstUserAuthentication` the journal is readable whenever the app can run at all, while the
/// movie itself stays under the stricter class.
///
/// The corollary is handled explicitly in `load`: a file that is PRESENT BUT UNREADABLE is never treated as
/// empty. `DeletionTombstone` can afford that reading (it is a forward-looking guard whose worst case is a
/// re-deletable resurrection); here it would mean silently forgetting an unobscured movie. Unreadable fails
/// loud and blocks reconciliation from claiming success.
final class CaptureScratchJournal: @unchecked Sendable {
    private static let log = Logger(subsystem: "camera.myclick", category: "CaptureScratchJournal")

    /// The production journal. One instance so the register/settle/reconcile paths share a lock and a file.
    static let shared = CaptureScratchJournal()

    /// Where a registered clear file has got to. `reconciled` is not a case — it is the absence of an entry.
    enum State: String, Codable, Sendable {
        /// Committed before the recorder started. The file may or may not exist yet.
        case registered
        /// The bytes are sealed (or abandoned); the clear file is owed an unlink + absence check.
        case unlinkPending
    }

    /// One outstanding clear file. `id` is the §8.4 random item id — carried for logging and to keep the
    /// record self-describing; `path` is the key, because the recorder's basename is already unique.
    struct Entry: Codable, Sendable {
        let id: UUID
        let path: String
        var state: State
        let registeredAt: Date
    }

    /// Raised when reconciliation could not prove the scratch directory is clear. Fail-loud, per project rule.
    enum ReconcileFailure: Error {
        /// The journal file exists but could not be read, so we cannot know what is owed.
        case journalUnreadable
        /// A clear file could not be unlinked, or was still present after the unlink.
        case pathSurvivedUnlink(path: String)
    }

    /// Serialises read/modify/write. The file holds at most a couple of entries (one in-flight recording, plus
    /// anything a crash left), so a coarse lock is simplest and correct — the `DeletionTombstone` idiom.
    private let lock = NSLock()
    private let fileURL: URL
    /// The directory reconciliation sweeps for UNJOURNALED orphans (§8.4: "an unjournaled clear file in the
    /// dedicated directory is unlinked and reported as an orphan"). Injected so tests can point it at a temp.
    private let scratchDirectory: URL
    private var entries: [String: Entry]
    /// True when the on-disk journal was present but unreadable. Latched: reconciliation must fail loud
    /// rather than report a clean sweep it cannot substantiate.
    private var loadFailed: Bool

    /// Production defaults put the journal beside the roster's tombstone and point the orphan sweep at the
    /// recorder's dedicated directory. Tests inject both.
    init(fileURL: URL? = nil, scratchDirectory: URL? = nil) {
        self.fileURL = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("capture-scratch-journal.json")
        self.scratchDirectory = scratchDirectory ?? Self.productionScratchDirectory
        let loaded = Self.load(from: self.fileURL)
        self.entries = loaded.entries
        self.loadFailed = loaded.failed
    }

    /// The recorder's dedicated scratch directory. Single definition, shared with `ViewfinderModel` so the
    /// journal can never sweep a different directory from the one the recorder writes into.
    static var productionScratchDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("video-capture", isDirectory: true)
    }

    // MARK: - The normal path

    /// Commit a `registered` record for a clear file that is ABOUT TO BE WRITTEN, and report whether the
    /// commit is durable.
    ///
    /// FAIL-CLOSED CONTRACT: a `false` return means the record is not on disk, so the caller MUST NOT start
    /// the recorder. Recording without a registration is exactly the unrecoverable state this class exists to
    /// prevent — §8.4 puts it plainly: a capture mode that cannot satisfy pre-registration must not ship.
    @discardableResult
    func register(path: URL) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let entry = Entry(id: UUID(), path: path.path, state: .registered, registeredAt: Date())
        entries[entry.path] = entry
        guard save() else {
            // Roll the in-memory state back so we never believe in a record that isn't on disk.
            entries.removeValue(forKey: entry.path)
            Self.log.error("could not commit a scratch registration — the recording MUST NOT start")
            return false
        }
        return true
    }

    /// Move a registered file to `unlinkPending`. Called once its bytes are sealed (or once the clip is being
    /// abandoned), immediately BEFORE the unlink attempt — so a crash in the gap still leaves work on file.
    ///
    /// A no-op for an unknown path: this method advances an intent already on record, it does not invent one.
    func markUnlinkPending(path: URL) {
        lock.lock(); defer { lock.unlock() }
        guard var entry = entries[path.path], entry.state != .unlinkPending else { return }
        entry.state = .unlinkPending
        entries[entry.path] = entry
        _ = save()
    }

    /// The normal-path destroy: unlink the clear file, verify the path is ABSENT, then drop the record.
    ///
    /// The journal is a safety net, not a replacement for the delete — this IS the delete, with the record
    /// keeping it honest. On failure the entry deliberately survives so the next launch retries it, and the
    /// failure is thrown rather than swallowed.
    func destroy(path: URL) throws {
        markUnlinkPending(path: path)
        lock.lock(); defer { lock.unlock() }
        try Self.unlinkAndVerifyAbsent(path)
        entries.removeValue(forKey: path.path)
        _ = save()
    }

    // MARK: - Launch reconciliation

    /// What a reconciliation pass found. Reported so the caller can log honestly rather than silently.
    struct Outcome {
        /// Journaled entries that still had a clear file on disk — genuine strandings a crash left behind.
        var strandedDestroyed: Int = 0
        /// Journaled entries whose file was already gone (the ordinary case: we crashed after the unlink).
        var staleRecordsCleared: Int = 0
        /// Clear files in the scratch directory with no journal entry at all — pre-journal leftovers, or a
        /// path the journal never learned about. §8.4 requires these be unlinked and reported.
        var orphansDestroyed: Int = 0
    }

    /// Drive every outstanding record to `reconciled` and sweep the scratch directory for unjournaled orphans.
    ///
    /// PRE-AVAILABILITY (§8.4): call this before capture, review, or any media surface comes up. It is
    /// idempotent and resumes from the last durable state, so running it twice is free and running it after
    /// an interrupted pass is correct.
    ///
    /// FAILS LOUD. A journal we cannot read, or a file we cannot prove absent, throws — the caller surfaces
    /// it. What this deliberately does NOT do is block every media surface, which is the full §8.4 remedy: a
    /// hard product-wide block is a user-visible change beyond this fix's scope. The gap is real and named
    /// here rather than papered over.
    @discardableResult
    func reconcile() throws -> Outcome {
        lock.lock(); defer { lock.unlock() }
        if loadFailed {
            Self.log.fault("the scratch journal is present but unreadable — cannot prove there is no stranded unobscured movie")
            throw ReconcileFailure.journalUnreadable
        }
        var outcome = Outcome()
        var firstFailure: Error?
        // Deterministic order so a repeated failure logs the same sequence run to run.
        for entry in entries.values.sorted(by: { $0.path < $1.path }) {
            let url = URL(fileURLWithPath: entry.path)
            let existed = FileManager.default.fileExists(atPath: entry.path)
            do {
                try Self.unlinkAndVerifyAbsent(url)
                entries.removeValue(forKey: entry.path)
                if existed {
                    outcome.strandedDestroyed += 1
                    Self.log.error(
                        "destroyed a STRANDED unobscured scratch movie left by an interrupted capture (registered \(entry.registeredAt, privacy: .public), state \(entry.state.rawValue, privacy: .public))")
                } else {
                    outcome.staleRecordsCleared += 1
                }
            } catch {
                // Keep the entry: the work is still owed and the next launch must retry it.
                firstFailure = firstFailure ?? error
                Self.log.fault("could not destroy a registered scratch movie; the record is kept for the next launch")
            }
        }
        // §8.4's orphan sweep: a clear file in the dedicated directory that no record describes. Installs
        // that predate this journal have exactly this shape, so the first launch after the fix cleans them.
        for url in Self.clearFiles(in: scratchDirectory) where entries[url.path] == nil {
            do {
                try Self.unlinkAndVerifyAbsent(url)
                outcome.orphansDestroyed += 1
                Self.log.error("destroyed an UNJOURNALED clear file in the capture scratch directory (a pre-journal leftover, or a path the journal never saw)")
            } catch {
                firstFailure = firstFailure ?? error
                Self.log.fault("could not destroy an unjournaled clear file in the capture scratch directory")
            }
        }
        _ = save()
        if let firstFailure { throw firstFailure }
        if outcome.strandedDestroyed > 0 || outcome.orphansDestroyed > 0 {
            Self.log.error(
                "capture scratch reconciled: \(outcome.strandedDestroyed, privacy: .public) stranded, \(outcome.orphansDestroyed, privacy: .public) orphaned, \(outcome.staleRecordsCleared, privacy: .public) stale record(s)")
        }
        return outcome
    }

    /// SUPPORT RECOVERY (AN5 / OCD61): forcibly clear the journal and purge the scratch directory, then
    /// prove it empty. The escape hatch for the rare stuck state where `reconcile()` cannot make progress —
    /// an unreadable / undecodable journal file (`journalUnreadable`), or a residue the normal sweep keeps
    /// failing on — which is why it is offered behind a confirming, rarely-needed support affordance rather
    /// than run automatically.
    ///
    /// DESTRUCTIVE IN THE SAFE DIRECTION. Every file in the scratch directory is an UNOBSCURED clear movie
    /// whose only correct fate is unlink (§8.4), and the journal only ever records those files, so wiping
    /// both destroys sensitive bytes and loses nothing we would ever want to keep. Unlike `reconcile`, this
    /// does NOT read the on-disk journal first — the whole point is to survive a journal we cannot read — so
    /// it drops the in-memory records, deletes the journal file (a corrupt file must not re-poison the next
    /// load), sweeps the directory, and writes a fresh empty journal. Still FAILS LOUD: if a scratch file
    /// cannot be proven absent, the first such failure is thrown so the caller keeps the gate closed.
    @discardableResult
    func reset() throws -> Outcome {
        lock.lock(); defer { lock.unlock() }
        // Abandon whatever the (possibly corrupt) journal claimed and go straight to the ground truth on
        // disk. Clearing `loadFailed` is safe here: reset does not rely on a readable journal at all.
        entries.removeAll()
        loadFailed = false
        // Remove the journal file itself so an undecodable / unreadable file can't re-latch `loadFailed`
        // on the next launch's `load`. A missing file is the legitimate-empty state (`load` returns clean).
        try? FileManager.default.removeItem(at: fileURL)
        var outcome = Outcome()
        var firstFailure: Error?
        for url in Self.clearFiles(in: scratchDirectory) {
            do {
                try Self.unlinkAndVerifyAbsent(url)
                outcome.orphansDestroyed += 1
                Self.log.error("reset: destroyed a clear file in the capture scratch directory")
            } catch {
                firstFailure = firstFailure ?? error
                Self.log.fault("reset: could not destroy a clear file in the capture scratch directory")
            }
        }
        _ = save()
        if let firstFailure { throw firstFailure }
        Self.log.error("capture scratch journal RESET: \(outcome.orphansDestroyed, privacy: .public) file(s) destroyed")
        return outcome
    }

    /// The records still outstanding. Empty is the healthy resting state. Test/diagnostic read.
    func outstanding() -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        return entries.values.sorted { $0.path < $1.path }
    }

    // MARK: - File operations

    /// Platform-unlink `url` and VERIFY the path is absent afterwards. An already-absent path succeeds
    /// (idempotent — that is the whole point of a reconciler). Never called a crypto-shred: this file has no
    /// app-held key, and PROTOCOL §8.4/§8.5 require the distinction be kept in the language, not just the code.
    private static func unlinkAndVerifyAbsent(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        // The verification is the load-bearing half. A `removeItem` that reported success but left the path
        // present (a race, a permissions oddity) must not be recorded as reconciled.
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw ReconcileFailure.pathSurvivedUnlink(path: url.path)
        }
    }

    /// Every regular file currently in the scratch directory. A missing directory is simply empty.
    private static func clearFiles(in directory: URL) -> [URL] {
        guard let found = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        else { return [] }
        return found.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
    }

    // MARK: - Persistence (caller holds `lock`)

    /// The on-disk envelope. Versioned so a later shape change is a decode branch rather than a wipe.
    private struct Persisted: Codable {
        let version: Int
        let entries: [Entry]
    }

    private static let currentVersion = 1

    /// Atomically write the current entries. PRECONDITION: the caller holds `lock`.
    ///
    /// FAILS LOUD, unlike `DeletionTombstone.save` — and the difference is deliberate. There, a lost write
    /// costs a re-deletable resurrection. Here it costs the record of an unobscured movie, so `register`
    /// propagates the failure and the caller declines to record at all.
    @discardableResult
    private func save() -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let doc = Persisted(version: Self.currentVersion,
                                // Stable order so the file does not churn on every rewrite of the same content.
                                entries: entries.values.sorted { $0.path < $1.path })
            let data = try JSONEncoder().encode(doc)
            // `.atomic` writes to a temp file then renames, so a crash mid-write never leaves a torn file.
            // `.completeUntilFirstUserAuthentication` — see the type comment: the net must outlive the lock
            // state of the file it catches.
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = fileURL
            try? url.setResourceValues(values)
            return true
        } catch {
            Self.log.fault(
                "capture scratch journal write FAILED — an unobscured scratch movie may go unrecorded: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Read the entries from disk, distinguishing ABSENT (legitimately empty) from PRESENT-BUT-UNREADABLE
    /// (we cannot know what is owed). See the type comment: treating the second as empty would silently
    /// forget an unobscured movie, which is the one outcome this class exists to make impossible.
    private static func load(from url: URL) -> (entries: [String: Entry], failed: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([:], false) }
        guard let data = try? Data(contentsOf: url) else {
            log.fault("capture scratch journal present but could not be read — treating as UNKNOWN, not empty")
            return ([:], true)
        }
        guard let doc = try? JSONDecoder().decode(Persisted.self, from: data) else {
            log.fault("capture scratch journal present but could not be decoded — treating as UNKNOWN, not empty")
            return ([:], true)
        }
        return (Dictionary(doc.entries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first }), false)
    }
}
