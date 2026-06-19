import Foundation
import RecognitionKit
import os

/// The accountID seam the roster provider depends on — "am I signed in, and as whom?" The
/// production binding reads the locally-stored (auto-refreshed) auth session via `AuthService`;
/// a test substitutes an in-memory double. Returns `nil` rather than throwing when there is no
/// session, so the provider branches on "signed in?" without exception-driven control flow —
/// and a `nil` here is one of the fail-closed inputs (no session -> empty roster).
protocol AccountIDProviding {
    func currentAccountID() async -> UUID?
}

/// The production `AccountIDProviding`: the app's shared `AuthService`, which reads the stored
/// session id (the JWT `sub` / `auth.uid()`) with no network round-trip.
struct AuthServiceAccountIDProvider: AccountIDProviding {
    let auth: AuthService
    init(auth: AuthService = Backend.auth) { self.auth = auth }
    func currentAccountID() async -> UUID? { await auth.currentAccountID() }
}

/// The crypto seam the roster provider depends on — decrypt the active Click's opted-in roster
/// into `personID -> plaintext template blobs` (PROTOCOL.md §7.3). Named as a one-method
/// protocol so the provider can be unit-tested with a double instead of a live `CryptoCore` +
/// Secure Enclave. `CryptoCore` implements it (its `decryptRoster(clickID:)` seam), so the
/// production conformance adds nothing to its behaviour.
protocol RosterDecrypting {
    /// `personID -> plaintext 2048-byte template blobs` (in slot order). Throws when the core
    /// is not bootstrapped, or propagates any Storage-Port error — every throw is treated as
    /// fail-closed by the provider (an EMPTY recognition roster).
    ///
    /// Not declared `Sendable`: `CryptoCore` (the production conformer) is a reference type
    /// holding mutable key handles and is intentionally not `Sendable`; it is used here exactly
    /// as `EnrolmentBackendWriter` uses it (held as the app-wide `Backend.crypto` and called
    /// across `await`), which the project's Swift 5 concurrency mode allows.
    func decryptRoster(clickID: UUID) async throws -> [UUID: [Data]]
}

extension CryptoCore: RosterDecrypting {}

/// The id -> display-name source the roster provider bridges in. The decrypted roster ciphertext
/// carries the biometric templates but NOT the names (names are app-domain metadata, never sealed
/// into the recognition ciphertext), so the name is looked up by person id from the LOCAL roster —
/// which Slice 2's dual-write keeps populated and which is keyed by the SAME id end to end (the
/// phone owns the person id, migration 0013, so local id == server id). This is a NAME bridge only:
/// the local roster is read for the display string, NEVER for the recognition templates (those come
/// exclusively from the decrypted backend roster — the fail-closed contract).
protocol RosterNameSource {
    /// A snapshot map of person id -> display name. Absent ids fall back to a neutral placeholder.
    func nameByID() -> [UUID: String]
}

/// The production `RosterNameSource`: the local `RosterStore`, read for names only. `RosterStore`
/// is thread-safe (its `all()` serialises through an internal queue), so this is safe to call from
/// the provider's async context.
struct RosterStoreNameSource: RosterNameSource {
    let store: RosterStore
    func nameByID() -> [UUID: String] {
        Dictionary(store.all().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }
}

/// Builds the camera's recognition roster from the DECRYPTED BACKEND roster (Slice 3) — the source
/// of the recognition universe is now "the people opted into my active Click, decrypted on-device
/// with my Secure Enclave identity key + held group keys", NOT the local plaintext roster.
///
/// ## Fail-closed is the load-bearing contract
///
/// Recognition is the gate that keeps a child VISIBLE; everything else is obscured. So every failure
/// path here yields an EMPTY roster (`RosterSnapshot.empty`), never a fallback to the local plaintext
/// roster:
///   * not signed in (no account id) -> empty;
///   * no active Click stamped -> empty;
///   * `decryptRoster` throws (core not bootstrapped, Storage-Port error, e.g. the SIMULATOR where the
///     software identity key cannot unwrap a device-Enclave-wrapped group key) -> empty;
///   * a decrypt that succeeds but yields no people -> empty.
/// In EVERY one of those, the camera obscures everyone. The provider reports the outcome
/// (`RosterOutcome`) so the viewfinder can raise a loud, non-blocking banner — the degraded state is
/// visible, never silent (CLAUDE.md "no silent fallbacks").
///
/// ## Reconstruction
///
/// For each `(personID, blobs)` the decrypt returns, an `EnrolledPerson` is rebuilt: the name comes
/// from the local id -> name bridge (a neutral placeholder when unknown — a freshly-synced person the
/// local roster has not yet named), and the templates are `blobs.map { Embedding(blob:) }` wrapped as
/// bare, non-corrected, non-occluding `QualityCapture`s carrying the legacy-pose sentinel + unknown
/// score — exactly the shape the migration path builds for unlabelled templates, so the `Matcher`
/// scores them on the base bar with no behaviour change. The recognition engine (Matcher / threshold /
/// RecognitionPipeline) is BYTE-FOR-BYTE UNCHANGED; only the SOURCE of the roster moved.
struct BackendRosterProvider {
    private let accountIDs: AccountIDProviding
    private let crypto: RosterDecrypting
    private let clickStamp: ClickStampStore
    private let names: RosterNameSource

    private static let log = Logger(subsystem: "camera.myclick", category: "BackendRoster")

    init(accountIDs: AccountIDProviding,
         crypto: RosterDecrypting,
         clickStamp: ClickStampStore,
         names: RosterNameSource) {
        self.accountIDs = accountIDs
        self.crypto = crypto
        self.clickStamp = clickStamp
        self.names = names
    }

    /// The production provider, wired to the app's shared collaborators: the auth session (account
    /// id), the bootstrapped `CryptoCore` (the decrypt), the per-account active-Click stamp, and the
    /// local roster as the NAME source only.
    static func production(store: RosterStore) -> BackendRosterProvider {
        BackendRosterProvider(
            accountIDs: AuthServiceAccountIDProvider(),
            crypto: Backend.crypto,
            clickStamp: AppSettingsClickStampStore(),
            names: RosterStoreNameSource(store: store))
    }

    /// Why the roster is what it is — surfaced to the viewfinder so a degraded (everyone-obscured)
    /// state is never silent. `.ready` carries a non-empty recognition roster; every other case is a
    /// fail-closed EMPTY roster with a reason for the loud banner.
    enum RosterOutcome: Equatable {
        /// The active Click's roster decrypted to at least one person — recognition is live.
        case ready
        /// No signed-in account — nothing to decrypt. (The app provisions a Click on sign-in.)
        case signedOut
        /// Signed in, but no active Click stamped — nothing to recognise against.
        case noActiveClick
        /// The decrypt could not run / failed (core not bootstrapped, Storage-Port error, or — on the
        /// simulator — the software identity key cannot unwrap a device-Enclave-wrapped group key).
        case decryptFailed
        /// The decrypt ran but the active Click's roster is empty (no one opted in yet).
        case emptyRoster
    }

    /// The result of one roster fetch: the recognition roster (EMPTY on every fail-closed path) and
    /// the outcome that produced it. The snapshot the camera matches against is ALWAYS `roster`; the
    /// `outcome` drives the banner only.
    struct RosterSnapshot: Equatable {
        let roster: [EnrolledPerson]
        let outcome: RosterOutcome

        /// The canonical fail-closed snapshot: an empty roster (everyone obscured) with a reason.
        static func empty(_ outcome: RosterOutcome) -> RosterSnapshot {
            RosterSnapshot(roster: [], outcome: outcome)
        }
    }

    /// Fetch and reconstruct the recognition roster for the active Click, fail-closed throughout.
    /// Never throws — every error is folded into a `.empty(...)` snapshot, because a recognition
    /// path that threw would have to be handled SOMEWHERE, and the only safe handling is "obscure
    /// everyone" — so the provider does that handling here and hands back a snapshot the caller can
    /// install unconditionally. The local plaintext roster is NEVER read for templates on any path.
    func currentRoster() async -> RosterSnapshot {
        // (1) Signed in? No session -> nothing to decrypt -> obscure everyone.
        guard let accountID = await accountIDs.currentAccountID() else {
            return .empty(.signedOut)
        }

        // (2) An active Click stamped? No Click -> nothing to recognise against -> obscure everyone.
        guard let clickID = clickStamp.activeClickID(forAccount: accountID) else {
            return .empty(.noActiveClick)
        }

        // (3) Decrypt the opted-in roster on-device with the identity + held group keys. ANY throw
        //     (core not bootstrapped, Storage-Port error, or the simulator's software-key unwrap
        //     failure) is fail-closed: log loudly (privacy-safe — no key/plaintext bytes), obscure
        //     everyone. NEVER fall back to the local plaintext roster for templates.
        let decrypted: [UUID: [Data]]
        do {
            decrypted = try await crypto.decryptRoster(clickID: clickID)
        } catch {
            Self.log.error(
                "Roster decrypt failed (fail-closed: empty roster, everyone obscured): \(String(describing: error), privacy: .public)")
            return .empty(.decryptFailed)
        }

        // (4) An empty decrypt -> no one opted in yet -> obscure everyone (still fail-closed copy).
        guard !decrypted.isEmpty else {
            return .empty(.emptyRoster)
        }

        // (5) Reconstruct [EnrolledPerson]: names from the local id->name bridge, templates from the
        //     decrypted blobs. The name bridge is a DISPLAY lookup only — the recognition templates
        //     come exclusively from the decrypted backend roster. A person whose every blob was
        //     malformed reconstructs to ZERO captures, which can never match anything (the Matcher
        //     scores nothing for a capture-less person); such a person is DROPPED from the recognition
        //     roster rather than carried as dead weight — fail-closed (they would be obscured anyway,
        //     and they must not count as a recognised member).
        let nameByID = names.nameByID()
        let roster: [EnrolledPerson] = decrypted.compactMap { personID, blobs -> EnrolledPerson? in
            let person = reconstruct(personID: personID, name: nameByID[personID], blobs: blobs)
            return person.captures.isEmpty ? nil : person
        }
        // A non-empty decrypt could still reconstruct to zero usable people if EVERY person's blobs
        // were malformed (a contract violation) — report it fail-closed rather than as a `.ready`
        // empty roster, so the banner never lies.
        guard !roster.isEmpty else { return .empty(.decryptFailed) }
        return RosterSnapshot(roster: roster, outcome: .ready)
    }

    /// A neutral placeholder name for a person the decrypted roster names by id but the local roster
    /// has not (a freshly-synced member). Founder-voice plain language; never a blank.
    static let unknownNamePlaceholder = "Someone in your Click"

    /// Rebuild one `EnrolledPerson` from the decrypted blobs. Each 2048-byte blob becomes an
    /// `Embedding(blob:)` wrapped as a bare, non-corrected, non-occluding `QualityCapture` carrying
    /// the legacy-pose sentinel + unknown score — the same neutral shape the local roster's
    /// unlabelled-template migration uses, so the `Matcher` scores them on the base bar unchanged. A
    /// blob that is not exactly 2048 bytes is skipped (defensive — `Embedding(blob:)` would trap on a
    /// wrong length; on a privacy path we drop the bad slot rather than crash).
    private func reconstruct(personID: UUID, name: String?, blobs: [Data]) -> EnrolledPerson {
        let captures: [QualityCapture] = blobs.compactMap { blob in
            guard blob.count == Embedding.byteLength else {
                Self.log.error(
                    "Skipping a roster template of wrong length \(blob.count, privacy: .public) (expected \(Embedding.byteLength, privacy: .public)) — fail-closed, that slot is not recognised")
                return nil
            }
            return QualityCapture(pose: EnrolledPerson.legacyPoseSentinel,
                                  embedding: Embedding(blob: blob),
                                  score: -1, yaw: 0, pitch: 0,
                                  capturedAt: QualityCapture.unknownCapturedAt)
        }
        let resolvedName = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? Self.unknownNamePlaceholder
        return EnrolledPerson(id: personID, name: resolvedName, captures: captures)
    }
}
